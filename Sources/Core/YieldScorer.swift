import Foundation

struct YieldCandidate: Equatable {
    let app: String
    let pids: [Int32]
    let totalMB: Int
    let totalCPU: Double
    let totalIO: Double
    let score: Double
}

enum YieldScorer {
    static func selectCandidates(
        procs: [ProcInfo],
        procByPid: [Int32: ProcInfo],
        frontmostApp: String,
        assertionPIDs: Set<Int32>,
        alreadyFrozenApps: Set<String>,
        leaseCooldownUntil: [String: Date],
        lastActiveAt: [String: Date],
        now: Date,
        config: GuardConfig,
        maxBatch: Int = 2
    ) -> [YieldCandidate] {
        var grouped: [String: (pids: [Int32], totalMB: Int, totalCPU: Double, totalIO: Double, hasAssertion: Bool)] = [:]

        for p in procs where !p.stat.contains("T") {
            if ProcessTree.isSystemBinary(p) { continue }
            if ProcessTree.isChromeMainProcess(p) { continue }
            let app = p.groupName
            if app == frontmostApp { continue }
            if GuardConfig.systemCoreWhitelist.contains(app) { continue }
            if ProcessTree.isVIPOrDescendant(pid: p.pid, procByPid: procByPid, config: config) { continue }
            if config.whitelistApps.contains(app) { continue }

            var entry = grouped[app] ?? ([], 0, 0.0, 0.0, false)
            entry.pids.append(p.pid)
            entry.totalMB += p.footprintMB
            entry.totalCPU += p.cpu
            entry.totalIO += p.diskIOMBps
            if assertionPIDs.contains(p.pid) { entry.hasAssertion = true }
            grouped[app] = entry
        }

        let delay = Double(config.bgThrottleDelaySeconds)
        let eligible = grouped.compactMap { (app, info) -> YieldCandidate? in
            if info.hasAssertion { return nil }
            if alreadyFrozenApps.contains(app) { return nil }
            if let cd = leaseCooldownUntil[app], now < cd { return nil }
            guard info.totalMB >= 80 || info.totalCPU >= 5.0 || info.totalIO >= 2.0 else { return nil }
            let idleSec = now.timeIntervalSince(lastActiveAt[app] ?? now.addingTimeInterval(-delay))
            guard idleSec >= delay else { return nil }
            let score = info.totalCPU * 5.0 + info.totalIO * 10.0 + Double(info.totalMB) / 10.0 + min(idleSec, 600.0) * 0.05
            return YieldCandidate(
                app: app,
                pids: info.pids,
                totalMB: info.totalMB,
                totalCPU: info.totalCPU,
                totalIO: info.totalIO,
                score: score
            )
        }.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.app < rhs.app
        }

        return Array(eligible.prefix(maxBatch))
    }
}
