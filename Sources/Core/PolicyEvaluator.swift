import Foundation

enum ControlAction: Equatable {
    case throttle(pids: [Int32], app: String)
    case restore(pids: [Int32], app: String)
    case burstFreeze(pids: [Int32], app: String, totalMB: Int, reason: String)
    case unfreeze(app: String, reason: String)
    case startStaggeredUnfreeze
    case freezeSingleRogue(proc: ProcInfo, reason: String, allowFrontmostChromeRenderer: Bool)
    case warnBloatedGroup(group: AppGroupMem)
    case notify(message: String)
}

struct EngineState {
    var highLoadStreak: Int = 0
    var lowLoadStreak: Int = 0
    var highLoadSince: Date? = nil
    var lowLoadSince: Date? = nil
    var frozenApps: [String: Date] = [:]
    var leaseCooldownUntil: [String: Date] = [:]
    var wakeGraceUntil: Date = .distantPast
    var lastActiveAt: [String: Date] = [:]
}

enum PolicyEvaluator {
    /// 评估一帧遥测数据中的弹性让路决策（纯函数，无副作用）
    static func evaluateBurst(
        frame: TelemetryFrame,
        config: GuardConfig,
        state: inout EngineState,
        coreCount: Double
    ) -> [ControlAction] {
        var actions: [ControlAction] = []
        let now = frame.timestamp
        let snap = frame.system

        // 1. 仅对 IM 类应用执行租约到期心跳保活解冻
        let expired = LeasePolicy.expiredApps(
            frozenSince: state.frozenApps,
            now: now,
            maxFreezeSeconds: config.burstMaxFreezeSeconds
        )
        for app in expired {
            state.frozenApps.removeValue(forKey: app)
            state.leaseCooldownUntil[app] = now.addingTimeInterval(Double(config.burstCooldownAfterLeaseSeconds))
            actions.append(.unfreeze(
                app: app,
                reason: "租约到期保活(\(config.burstMaxFreezeSeconds)s)"
            ))
        }

        // 2. 总开关、开机宽限期或唤醒宽限期内不触发新的弹性冻结
        guard config.burstFreezeEnabled,
              snap.uptimeSeconds >= config.bootGraceSeconds,
              now >= state.wakeGraceUntil else {
            return actions
        }

        let procByPid = Dictionary(uniqueKeysWithValues: frame.processes.map { ($0.pid, $0) })
        let vipNormCPU = ProcessTree.vipNormalizedCPU(
            procs: frame.processes,
            procByPid: procByPid,
            config: config,
            coreCount: coreCount
        )

        let loadState = BurstHysteresis.classify(snap: snap, vipNormCPU: vipNormCPU, config: config)

        switch loadState {
        case .high:
            if state.highLoadSince == nil { state.highLoadSince = now }
            state.highLoadStreak += 1
            state.lowLoadStreak = 0
            state.lowLoadSince = nil
            let highDuration = now.timeIntervalSince(state.highLoadSince ?? now)
            guard BurstHysteresis.shouldTriggerFreeze(
                highLoadStreak: state.highLoadStreak,
                highLoadDuration: highDuration,
                pressure: snap.pressure
            ) else {
                return actions
            }
            let candidates = YieldScorer.selectCandidates(
                procs: frame.processes,
                procByPid: procByPid,
                frontmostApp: frame.frontmostApp,
                assertionPIDs: frame.assertionPIDs,
                alreadyFrozenApps: Set(state.frozenApps.keys),
                leaseCooldownUntil: state.leaseCooldownUntil,
                lastActiveAt: state.lastActiveAt,
                now: now,
                config: config,
                maxBatch: 2
            )
            let reason = "VIP高负载(CPU=\(snap.cpuUsagePct)%, VIP=\(Int(vipNormCPU))%, Thrash=\(snap.vmThrashPerSec)/s, Limit=\(snap.cpuSpeedLimit)%)"
            for c in candidates {
                actions.append(.burstFreeze(pids: c.pids, app: c.app, totalMB: c.totalMB, reason: reason))
            }

        case .low:
            if state.lowLoadSince == nil { state.lowLoadSince = now }
            state.highLoadStreak = 0
            state.highLoadSince = nil
            state.lowLoadStreak += 1
            let lowDuration = now.timeIntervalSince(state.lowLoadSince ?? now)
            if BurstHysteresis.shouldStartStaggeredUnfreeze(
                lowLoadStreak: state.lowLoadStreak,
                lowLoadDuration: lowDuration,
                hasFrozenApps: !state.frozenApps.isEmpty
            ) {
                actions.append(.startStaggeredUnfreeze)
            }

        case .neutral:
            state.highLoadStreak = 0
            state.highLoadSince = nil
            state.lowLoadStreak = 0
            state.lowLoadSince = nil
        }

        return actions
    }

    /// 评估单进程异常冻结（含 P=1 Swap+Thrash 兜底与前台超大 Chrome 单标签页保底）
    static func evaluateSingleRogue(
        frame: TelemetryFrame,
        config: GuardConfig
    ) -> ControlAction? {
        let snap = frame.system
        guard snap.uptimeSeconds >= config.bootGraceSeconds else { return nil }

        let procByPid = Dictionary(uniqueKeysWithValues: frame.processes.map { ($0.pid, $0) })
        let currentFront = frame.frontmostApp
        let severeSwapMB = max(config.genericFreezeSwapMB, 7168)
        let severeSwapThrash = snap.swapUsedMB >= severeSwapMB && snap.vmThrashPerSec >= 20000

        if snap.pressure >= 4 || (snap.pressure >= 2 && snap.swapUsedMB >= config.genericFreezeSwapMB) || severeSwapThrash {
            let reason = "内存高压/Swap抖动过载 (P=\(snap.pressure), Swap=\(snap.swapUsedMB)M, Thrash=\(snap.vmThrashPerSec)/s)"
            if let candidate = frame.processes
                .filter({ !ProcessTree.isProtected(proc: $0, procByPid: procByPid, config: config) && $0.groupName != currentFront && !$0.stat.contains("T") })
                .filter({ p in
                    let minMB = p.fullCmd.contains("Google Chrome Helper") ? config.chromeHelperMinRSSMB : config.singleProcMinRSSMB
                    return p.footprintMB >= minMB
                })
                .max(by: { $0.footprintMB < $1.footprintMB }) {
                return .freezeSingleRogue(proc: candidate, reason: reason, allowFrontmostChromeRenderer: false)
            }

            if snap.swapUsedMB >= 8192 && snap.vmThrashPerSec >= 20000 {
                let chromeCapMB = max(config.chromeHelperMinRSSMB, 1536)
                let fallbackReason = "极端Swap抖动兜底 (P=\(snap.pressure), Swap=\(snap.swapUsedMB)M, Thrash=\(snap.vmThrashPerSec)/s)"
                if let candidate = frame.processes
                    .filter({ !ProcessTree.isProtected(proc: $0, procByPid: procByPid, config: config) && !$0.stat.contains("T") })
                    .filter({ ProcessTree.isChromeRenderer($0) && $0.footprintMB >= chromeCapMB })
                    .max(by: { $0.footprintMB < $1.footprintMB }) {
                    return .freezeSingleRogue(proc: candidate, reason: fallbackReason, allowFrontmostChromeRenderer: true)
                }
            }
        } else if snap.pressure >= 2 && snap.load1 >= 16.0 {
            let reason = "高负载且内存吃紧 (L=\(Int(snap.load1)), P=\(snap.pressure))"
            if let candidate = frame.processes
                .filter({ !ProcessTree.isProtected(proc: $0, procByPid: procByPid, config: config) && $0.groupName != currentFront && !$0.stat.contains("T") && $0.cpu >= 90.0 })
                .max(by: { $0.cpu < $1.cpu }) {
                return .freezeSingleRogue(proc: candidate, reason: reason, allowFrontmostChromeRenderer: false)
            }
        } else if snap.pressure == 1 && snap.load1 >= 35.0 {
            let reason = "极端 CPU 过载 (L=\(Int(snap.load1)), P=1)"
            if let candidate = frame.processes
                .filter({ !ProcessTree.isProtected(proc: $0, procByPid: procByPid, config: config) && $0.groupName != currentFront && !$0.stat.contains("T") })
                .filter({ $0.cpu >= 130.0 && $0.footprintMB >= 100 })
                .max(by: { $0.cpu < $1.cpu }) {
                return .freezeSingleRogue(proc: candidate, reason: reason, allowFrontmostChromeRenderer: false)
            }
        }

        return nil
    }

    /// 评估多进程「蚂蚁搬家」整组超限预警
    static func evaluateBloatedGroup(
        frame: TelemetryFrame,
        topApps: [AppGroupMem],
        config: GuardConfig
    ) -> ControlAction? {
        let snap = frame.system
        guard snap.uptimeSeconds >= config.bootGraceSeconds else { return nil }
        let severeSwapThrash = snap.swapUsedMB >= max(config.genericFreezeSwapMB, 7168) && snap.vmThrashPerSec >= 20000
        guard snap.pressure >= 2 || severeSwapThrash else { return nil }

        guard let hog = topApps.first(where: {
            $0.appName != frame.frontmostApp &&
            !GuardConfig.systemCoreWhitelist.contains($0.appName) &&
            !config.isVIP($0.appName) &&
            !config.whitelistApps.contains($0.appName) &&
            $0.totalMB >= config.groupTotalMemLimitMB &&
            $0.procCount >= 3 &&
            $0.hasActive
        }) else {
            return nil
        }
        return .warnBloatedGroup(group: hog)
    }
}
