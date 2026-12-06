import Foundation
import Cocoa

typealias GuardCoordinator = GuardEngine

final class GuardEngine {
    var config: GuardConfig
    let blackbox = BlackboxRecorder()
    let ledger: FreezeLedger
    private lazy var actuator: ProcessActuator = ProcessActuator { [weak self] msg in
        self?.log(msg)
    }

    let logPath = "\(NSHomeDirectory())/Library/Logs/mac-hound.log"
    private let maxLogBytes: UInt64 = 5 * 1024 * 1024

    private var lastFreezeTime: Date = .distantPast
    private var lastGroupWarnTime: Date = .distantPast
    private var lastReniceTime: Date = .distantPast
    private var lastSlowCheckTime: Date = .distantPast
    private var lastBlackboxTime: Date = .distantPast
    private var lastPortScanTime: Date = .distantPast
    private var lastConfigMTime: Date? = nil

    private var cachedAC: Bool = true
    private var cachedThermal: Int = 100
    private var caffeinateTask: Process? = nil

    // 自动冻结超时追踪（单进程异常冻结）
    private var frozenSince: [Int32: Date] = [:]

    // 串行调度队列与防重入保护
    private let tickQueue = DispatchQueue(label: "io.machound.tick", qos: .utility)
    private let tickLock = NSLock()
    private var isTicking: Bool = false
    var isPopoverOpen: Bool = false

    // 内核内存压力事件源、休眠/唤醒钩子与 UI 卡顿探针
    private var memPressureSource: DispatchSourceMemoryPressure? = nil
    private var sleepObserver: NSObjectProtocol? = nil
    private var wakeObserver: NSObjectProtocol? = nil
    private var lastAssertionCheckTime: Date = .distantPast
    private var cachedAssertionPIDs: Set<Int32> = []
    private var hangProbeTimer: DispatchSourceTimer? = nil
    private var lastHangSnapshotTime: Date = .distantPast

    // 后台自动降级与三态滞回状态（状态由 PolicyEvaluator 演进，冻结记录统一交 FreezeLedger）
    private let stateLock = NSLock()
    private var frontmostAppName: String = ""
    private var engineState = EngineState()
    private var throttledApps: Set<String> = []
    private var throttledPidsByApp: [String: Set<Int32>] = [:]
    private var isStaggeredUnfreezing: Bool = false
    private var workspaceObserver: NSObjectProtocol? = nil

    // 内存态进程快照缓存
    private var latestProcNames: Set<String> = []
    private var latestProcByPid: [Int32: ProcInfo] = [:]

    // 今日拦截次数统计
    private(set) var todayInterceptCount: Int = 0
    private var todayDateStr: String = ""

    private(set) var latestSnapshot: SystemSnapshot
    private(set) var latestTopApps: [AppGroupMem] = []
    private(set) var latestTopCPUApps: [AppGroupMem] = []
    private(set) var latestFrozen: [ProcInfo] = []
    private(set) var latestDevServices: [ProcInfo] = []
    private(set) var latestPorts: [ListeningPort] = []

    var onStateChanged: (() -> Void)?

    init() {
        self.config = GuardConfig.load()
        self.config.save()
        self.lastConfigMTime = GuardConfig.fileMTime()
        self.ledger = FreezeLedger(configDir: GuardConfig.configDir)
        self.latestSnapshot = SystemMetrics.collectSnapshot(checkSlowMetrics: true, cachedAC: true, cachedThermal: 100)
        self.cachedAC = self.latestSnapshot.isACPower
        self.cachedThermal = self.latestSnapshot.cpuSpeedLimit
        self.todayDateStr = Self.currentDayString()
        self.frontmostAppName = Self.resolveAppName(NSWorkspace.shared.frontmostApplication)
        if !frontmostAppName.isEmpty {
            engineState.lastActiveAt[frontmostAppName] = Date()
        }

        let recovered = ledger.recoverOrphaned(actuator: actuator)
        if recovered > 0 {
            log("防孤儿冻结恢复: 启动时检测到上次异常残留的冻结进程，已自动 SIGCONT 恢复 \(recovered) 个 PID")
        }

        setupFrontmostObserver()
        setupKernelAndPowerHooks()
        startUIHangProbe()
        log("哮天犬 (Mac-hound) v0.1.0 Beta 内核事件驱动引擎启动 (interval=\(Int(config.checkIntervalSeconds))s, core=\(config.vipApps.count), bgThrottle=\(config.bgAutoThrottle), burstFreeze=\(config.burstFreezeEnabled), dnd=\(config.dndMode))")
        if let crashArchive = blackbox.lastArchivedCrashLog {
            log("检测到上次异常重启，已自动归档黑匣子快照至: \(crashArchive)")
        }
        syncCaffeinate(isAC: cachedAC)
    }

    deinit {
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let obs = sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        memPressureSource?.cancel()
        hangProbeTimer?.cancel()
        stopCaffeinate()
    }

    func shutdownCleanly() {
        memPressureSource?.cancel()
        hangProbeTimer?.cancel()
        let result = ledger.unfreezeAll(actuator: actuator)
        if result.pidCount > 0 {
            log("冻结账本全量解冻(优雅退出): 已恢复 \(result.appCount) 个应用 (\(result.pidCount) 进程)")
        }
        restoreAllThrottledApps()
        stopCaffeinate()
        blackbox.markCleanExit()
        log("哮天犬 (Mac-hound) v0.1.0 Beta 优雅退出，已恢复所有冻结与后台降级进程")
    }

    func isProcessActive(_ exactName: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return latestProcNames.contains(exactName)
    }

    private func makeSafetyContext(
        procByPid: [Int32: ProcInfo]? = nil,
        isManualUserAction: Bool = false,
        allowFrontmostChromeRenderer: Bool = false
    ) -> SafetyContext {
        stateLock.lock()
        let front = frontmostAppName
        let cachedProcs = latestProcByPid
        stateLock.unlock()
        return SafetyContext(
            selfPid: getpid(),
            frontmostApp: front,
            procByPid: procByPid ?? cachedProcs,
            config: config,
            isManualUserAction: isManualUserAction,
            allowFrontmostChromeRenderer: allowFrontmostChromeRenderer
        )
    }

    // MARK: - UI Manual Actuation Entrypoints (All routed through ProcessActuator & FreezeLedger)
    func manualFreezeGroup(_ app: AppGroupMem) {
        let ctx = makeSafetyContext(isManualUserAction: true)
        let stopped = actuator.stop(pids: app.pids, context: ctx)
        if !stopped.isEmpty {
            ledger.record(source: .manual, appName: app.appName, pids: stopped)
        }
    }

    func manualResumeGroup(_ app: AppGroupMem) {
        _ = actuator.resume(pids: app.pids)
        _ = ledger.removeAppAllSources(app.appName)
        for pid in app.pids {
            frozenSince.removeValue(forKey: pid)
        }
    }

    func manualReniceGroup(_ app: AppGroupMem) {
        actuator.renice(pids: app.pids, priority: 20)
    }

    func manualKillGroup(_ app: AppGroupMem) {
        let ctx = makeSafetyContext(isManualUserAction: true)
        _ = actuator.terminate(pids: app.pids, context: ctx)
        _ = ledger.removeAppAllSources(app.appName)
    }

    func manualResumePid(_ pid: Int32) {
        _ = actuator.resume(pid: pid)
        ledger.removePid(pid)
        frozenSince.removeValue(forKey: pid)
    }

    private func setupKernelAndPowerHooks() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: tickQueue)
        src.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.log("内核内存压力事件触发: 立即执行高压巡检与弹性让路")
            self.scheduleTick(forceProcessRefresh: true)
        }
        src.resume()
        memPressureSource = src

        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.tickQueue.async {
                self.unfreezeAllBurstApps(reason: "系统休眠前安全解冻", includeAllSources: true)
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.stateLock.lock()
            self.engineState.wakeGraceUntil = Date().addingTimeInterval(30.0)
            self.engineState.highLoadStreak = 0
            self.engineState.highLoadSince = nil
            self.stateLock.unlock()
            self.log("系统已唤醒: 启动 30 秒弹性冻结宽限期")
        }
    }

    private func startUIHangProbe() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 5.0, repeating: 3.0)
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            let start = Date()
            let sem = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { sem.signal() }
            if sem.wait(timeout: .now() + 1.5) == .timedOut {
                let delay = Date().timeIntervalSince(start)
                let now = Date()
                guard now.timeIntervalSince(self.lastHangSnapshotTime) >= 30.0 else { return }
                self.lastHangSnapshotTime = now
                self.blackbox.recordHangSnapshot(
                    delaySec: delay,
                    snapshot: self.latestSnapshot,
                    topMemApps: self.latestTopApps,
                    topCPUApps: self.latestTopCPUApps
                )
                self.log("UI卡顿探针: 主线程响应延迟 > \(String(format: "%.1f", delay))s，已记录瞬时黑匣子微快照")
            }
        }
        timer.resume()
        hangProbeTimer = timer
    }

    func scheduleTick(forceProcessRefresh: Bool = false) {
        tickLock.lock()
        if isTicking && !forceProcessRefresh {
            tickLock.unlock()
            return
        }
        isTicking = true
        tickLock.unlock()

        tickQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.tickLock.lock()
                self.isTicking = false
                self.tickLock.unlock()
            }
            self.tick(forceProcessRefresh: forceProcessRefresh)
        }
    }

    private static func resolveAppName(_ app: NSRunningApplication?) -> String {
        guard let app = app else { return "" }
        if let url = app.bundleURL {
            return SystemMetrics.appGroupName(from: url.path + "/")
        }
        return app.localizedName ?? ""
    }

    private func setupFrontmostObserver() {
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let name = Self.resolveAppName(app)
            guard !name.isEmpty else { return }

            let now = Date()
            self.stateLock.lock()
            let prevFront = self.frontmostAppName
            if !prevFront.isEmpty {
                self.engineState.lastActiveAt[prevFront] = now
            }
            self.frontmostAppName = name
            self.engineState.lastActiveAt[name] = now
            let pidsToRestore = self.throttledPidsByApp.removeValue(forKey: name)
            self.throttledApps.remove(name)
            self.engineState.frozenApps.removeValue(forKey: name)
            self.stateLock.unlock()

            let burstPidsToResume = self.ledger.remove(source: .burst, appName: name)
            if !burstPidsToResume.isEmpty {
                DispatchQueue.global(qos: .userInitiated).async {
                    for pid in burstPidsToResume {
                        self.actuator.resume(pid: pid)
                        self.actuator.setBackgroundThrottle(pid: pid, enable: false)
                    }
                    self.log("弹性解冻(前台切回): 已毫秒级恢复 \(name) (\(burstPidsToResume.count) 进程)")
                    DispatchQueue.main.async { self.onStateChanged?() }
                }
            } else if let pids = pidsToRestore, !pids.isEmpty {
                DispatchQueue.global(qos: .userInitiated).async {
                    for pid in pids {
                        self.actuator.setBackgroundThrottle(pid: pid, enable: false)
                    }
                }
            }
        }
    }

    func isAppThrottled(_ appName: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return throttledApps.contains(appName)
    }

    func isAppBurstFrozen(_ appName: String) -> Bool {
        return ledger.isBurstFrozen(appName)
    }

    var burstFrozenAppCount: Int {
        return ledger.burstAppCount
    }

    var burstFrozenAppNames: [String] {
        return ledger.burstAppNames
    }

    func markBurstAppResumed(_ appName: String) {
        stateLock.lock()
        engineState.frozenApps.removeValue(forKey: appName)
        stateLock.unlock()
        _ = ledger.remove(source: .burst, appName: appName)
    }

    func markBurstPidResumed(_ pid: Int32) {
        ledger.removePid(pid)
    }

    func unfreezeAllBurstApps(reason: String, includeAllSources: Bool = false) {
        stateLock.lock()
        engineState.frozenApps.removeAll()
        engineState.highLoadStreak = 0
        engineState.highLoadSince = nil
        engineState.lowLoadStreak = 0
        engineState.lowLoadSince = nil
        isStaggeredUnfreezing = false
        stateLock.unlock()

        let sources: Set<FreezeSource>? = includeAllSources ? nil : [.burst]
        let result = ledger.unfreezeAll(sources: sources, actuator: actuator)
        guard result.pidCount > 0 else { return }
        log("弹性全量解冻(\(reason)): 已恢复 \(result.appCount) 个应用 (\(result.pidCount) 进程)")
    }

    private func staggeredUnfreezeNext() {
        stateLock.lock()
        guard engineState.lowLoadStreak >= 3 else {
            isStaggeredUnfreezing = false
            stateLock.unlock()
            return
        }
        let activeMap = engineState.lastActiveAt
        stateLock.unlock()

        guard let next = ledger.popNextBurstApp(by: activeMap) else {
            stateLock.lock()
            isStaggeredUnfreezing = false
            stateLock.unlock()
            return
        }

        stateLock.lock()
        engineState.frozenApps.removeValue(forKey: next.appName)
        if !next.hasMore {
            isStaggeredUnfreezing = false
        }
        stateLock.unlock()

        _ = actuator.resume(pids: Array(next.pids))
        log("弹性解冻(负载回落错峰): 已恢复 \(next.appName) (\(next.pids.count) 进程)")
        DispatchQueue.main.async { [weak self] in self?.onStateChanged?() }

        if next.hasMore {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.staggeredUnfreezeNext()
            }
        }
    }

    private func manageBurstFreeze(frame: TelemetryFrame, procByPid: [Int32: ProcInfo]) {
        let activePids = Set(frame.processes.map { $0.pid })
        let stoppedPids = Set(frame.processes.filter { $0.stat.contains("T") }.map { $0.pid })
        ledger.pruneBurst(activePids: activePids, stoppedPids: stoppedPids)

        let burstSnap = ledger.burstSnapshot()

        stateLock.lock()
        engineState.frozenApps = burstSnap.sinceByApp
        let coreCount = max(1.0, Double(ProcessInfo.processInfo.activeProcessorCount))
        let actions = PolicyEvaluator.evaluateBurst(
            frame: frame,
            config: config,
            state: &engineState,
            coreCount: coreCount
        )
        stateLock.unlock()

        let safetyCtx = makeSafetyContext(procByPid: procByPid)

        for action in actions {
            switch action {
            case .unfreeze(let app, let reason):
                let pids = ledger.remove(source: .burst, appName: app)
                if !pids.isEmpty {
                    _ = actuator.resume(pids: Array(pids))
                    log("弹性解冻(\(reason)): \(app) 临时恢复 \(config.burstCooldownAfterLeaseSeconds)s 心跳保活")
                }

            case .burstFreeze(let pids, let app, let totalMB, let reason):
                let frozenSet = actuator.stop(pids: pids, context: safetyCtx)
                if !frozenSet.isEmpty {
                    ledger.record(source: .burst, appName: app, pids: frozenSet, since: frame.timestamp)
                    stateLock.lock()
                    engineState.frozenApps[app] = frame.timestamp
                    stateLock.unlock()
                    incrementIntercept()
                    log("弹性让路冻结: \(reason)，暂冻后台 \(app) (\(frozenSet.count)进程, \(totalMB)MB)")
                }

            case .startStaggeredUnfreeze:
                stateLock.lock()
                let shouldStart = !isStaggeredUnfreezing && ledger.burstAppCount > 0
                if shouldStart { isStaggeredUnfreezing = true }
                stateLock.unlock()
                if shouldStart {
                    staggeredUnfreezeNext()
                }

            default:
                break
            }
        }
    }

    func restoreAllThrottledApps() {
        stateLock.lock()
        let allPids = throttledPidsByApp.values.flatMap { $0 }
        throttledPidsByApp.removeAll()
        throttledApps.removeAll()
        stateLock.unlock()

        for pid in allPids {
            actuator.setBackgroundThrottle(pid: pid, enable: false)
        }
    }

    private func applyBackgroundAutoThrottle(procs: [ProcInfo], procByPid: [Int32: ProcInfo]) {
        guard config.bgAutoThrottle else { return }
        let now = Date()

        var appPids: [String: [Int32]] = [:]
        for p in procs where !p.stat.contains("T") {
            if ProcessTree.isVIPOrDescendant(pid: p.pid, procByPid: procByPid, config: config) { continue }
            appPids[p.groupName, default: []].append(p.pid)
        }

        stateLock.lock()
        let currentFront = frontmostAppName
        stateLock.unlock()

        for (appName, pids) in appPids {
            if appName == currentFront { continue }
            if GuardConfig.systemCoreWhitelist.contains(appName) { continue }
            if config.isVIP(appName) { continue }
            if config.whitelistApps.contains(appName) { continue }

            guard let sample = procs.first(where: { $0.groupName == appName }) else { continue }
            if ProcessTree.isSystemBinary(sample) { continue }

            stateLock.lock()
            if engineState.lastActiveAt[appName] == nil {
                engineState.lastActiveAt[appName] = now.addingTimeInterval(-Double(config.bgThrottleDelaySeconds))
            }
            let idleSec = now.timeIntervalSince(engineState.lastActiveAt[appName] ?? now)
            let existing = throttledPidsByApp[appName] ?? []
            stateLock.unlock()

            guard idleSec >= Double(config.bgThrottleDelaySeconds) else { continue }

            let newPids = pids.filter { !existing.contains($0) }
            if !newPids.isEmpty {
                for pid in newPids {
                    actuator.setBackgroundThrottle(pid: pid, enable: true)
                }
                stateLock.lock()
                throttledApps.insert(appName)
                var merged = throttledPidsByApp[appName] ?? []
                for pid in newPids { merged.insert(pid) }
                throttledPidsByApp[appName] = merged
                stateLock.unlock()
            }
        }
    }

    private static func currentDayString() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: Date())
    }

    private func incrementIntercept() {
        let day = Self.currentDayString()
        if day != todayDateStr {
            todayDateStr = day
            todayInterceptCount = 0
        }
        todayInterceptCount += 1
    }

    func log(_ msg: String) {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: logPath),
           let size = attrs[.size] as? UInt64, size > maxLogBytes {
            try? fm.removeItem(atPath: "\(logPath).old")
            try? fm.moveItem(atPath: logPath, toPath: "\(logPath).old")
        }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "[\(fmt.string(from: Date()))] \(msg)\n"
        if let handle = FileHandle(forWritingAtPath: logPath) {
            handle.seekToEndOfFile()
            if let data = line.data(using: .utf8) { handle.write(data) }
            try? handle.close()
        } else {
            try? line.write(toFile: logPath, atomically: true, encoding: .utf8)
        }
    }

    private func notify(_ msg: String) {
        guard !config.dndMode else { return }
        let safe = msg.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\\", with: "")
        DispatchQueue.global(qos: .utility).async {
            _ = SystemMetrics.runCommand("/usr/bin/osascript", ["-e", "display notification \"\(safe)\" with title \"哮天犬 系统保护\""])
        }
    }

    // MARK: - Caffeinate (AC Power Display Keepalive)
    var isCaffeinateRunning: Bool {
        return caffeinateTask?.isRunning == true
    }

    func syncCaffeinate(isAC: Bool) {
        if config.acDisplayKeepalive && isAC {
            if caffeinateTask?.isRunning != true {
                let task = Process()
                task.launchPath = "/usr/bin/caffeinate"
                task.arguments = ["-d", "-i", "-w", "\(getpid())"]
                try? task.run()
                caffeinateTask = task
                log("通宵保活已开启: AC Power 下启动 caffeinate -d -i (PID=\(task.processIdentifier))")
            }
        } else {
            stopCaffeinate()
        }
    }

    func stopCaffeinate() {
        if let task = caffeinateTask, task.isRunning {
            let pid = task.processIdentifier
            task.terminate()
            caffeinateTask = nil
            log("通宵保活已停止 (PID=\(pid))")
        }
    }

    // MARK: - Background Throttling
    func reniceBackgroundHeavy(manual: Bool = false) {
        let targets: Set<String> = [
            "mds_stores", "mdworker_shared", "rsync", "rsync.samba",
            "spotlightknowledged", "mediaanalysisd", "photoanalysisd", "bird", "cloudd",
            "StorageManagementService", "DeveloperStorageExtension",
            "ApplicationsStorageExtension", "CacheDeleteExtension"
        ]
        stateLock.lock()
        var snapshotProcs = Array(latestProcByPid.values)
        stateLock.unlock()
        if snapshotProcs.isEmpty {
            snapshotProcs = SystemMetrics.fetchProcesses().all
        }
        var count = 0
        for proc in snapshotProcs where targets.contains(proc.name) {
            actuator.renice(pid: proc.pid, priority: 20)
            count += 1
        }
        if manual {
            log("一键开发减负: 已将 \(count) 个系统后台索引/分析进程优先级降至最低 (renice +20)")
        }
    }

    private func reloadConfigIfModified() {
        guard let mtime = GuardConfig.fileMTime() else { return }
        if lastConfigMTime == nil || mtime > lastConfigMTime! {
            lastConfigMTime = mtime
            self.config = GuardConfig.load()
            syncCaffeinate(isAC: cachedAC)
            if !config.bgAutoThrottle {
                restoreAllThrottledApps()
            }
            if !config.burstFreezeEnabled {
                unfreezeAllBurstApps(reason: "配置关闭弹性冻结")
            }
            log("配置热重载: 检测到 config.json 更新，已自动重新加载生效")
        }
    }

    // MARK: - Main Tick (Every 5s)
    func tick(forceProcessRefresh: Bool = false) {
        let now = Date()
        reloadConfigIfModified()

        let needSlow = now.timeIntervalSince(lastSlowCheckTime) >= 60.0
        if needSlow { lastSlowCheckTime = now }

        let snap = SystemMetrics.collectSnapshot(checkSlowMetrics: needSlow, cachedAC: cachedAC, cachedThermal: cachedThermal)
        cachedAC = snap.isACPower
        cachedThermal = snap.cpuSpeedLimit
        latestSnapshot = snap

        if needSlow {
            syncCaffeinate(isAC: snap.isACPower)
        }

        if forceProcessRefresh || (isPopoverOpen && now.timeIntervalSince(lastPortScanTime) >= 15.0) {
            lastPortScanTime = now
            latestPorts = SystemMetrics.fetchListeningPorts()
        }

        if config.burstFreezeEnabled && now.timeIntervalSince(lastAssertionCheckTime) >= 15.0 {
            lastAssertionCheckTime = now
            let pids = SystemMetrics.getAssertionProtectedPIDs()
            stateLock.lock()
            cachedAssertionPIDs = pids
            stateLock.unlock()
        }

        let needBlackbox = now.timeIntervalSince(lastBlackboxTime) >= 30.0
        let needHeavyScan = forceProcessRefresh || needBlackbox || config.bgAutoThrottle || config.burstFreezeEnabled || burstFrozenAppCount > 0 || snap.pressure >= 2 || snap.vmThrashPerSec >= 15000 || snap.load1 >= 6.0 || snap.cpuUsagePct >= 60 || snap.cpuSpeedLimit < 85 || !frozenSince.isEmpty

        if needHeavyScan {
            let procs = SystemMetrics.fetchProcesses()
            let procByPid = Dictionary(uniqueKeysWithValues: procs.all.map { ($0.pid, $0) })

            stateLock.lock()
            latestProcNames = Set(procs.all.map { $0.name })
            latestProcByPid = procByPid
            let currentFront = frontmostAppName
            let assertionPids = cachedAssertionPIDs
            stateLock.unlock()

            latestTopApps = procs.topMemApps
            latestTopCPUApps = procs.topCPUApps
            latestFrozen = procs.frozen
            latestDevServices = procs.devServices

            if needBlackbox {
                lastBlackboxTime = now
                blackbox.record(snapshot: snap, topMemApps: procs.topMemApps, topCPUApps: procs.topCPUApps)
            }

            let frame = TelemetryFrame(
                timestamp: now,
                system: snap,
                processes: procs.all,
                assertionPIDs: assertionPids,
                frontmostApp: currentFront
            )

            if config.bgAutoThrottle {
                applyBackgroundAutoThrottle(procs: procs.all, procByPid: procByPid)
            }

            manageBurstFreeze(frame: frame, procByPid: procByPid)

            if config.guardEnabled {
                runProtectionRules(frame: frame, procByPid: procByPid, topApps: procs.topMemApps)
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.onStateChanged?()
        }
    }

    private func runProtectionRules(frame: TelemetryFrame, procByPid: [Int32: ProcInfo], topApps: [AppGroupMem]) {
        let now = frame.timestamp
        let snap = frame.system

        let severeSwapThrash = snap.swapUsedMB >= max(config.genericFreezeSwapMB, 7168) && snap.vmThrashPerSec >= 20000
        if (snap.cpuSpeedLimit < 80 || snap.cpuUsagePct >= 60 || snap.load1 >= 6.0 || snap.pressure >= 2 || severeSwapThrash) &&
            now.timeIntervalSince(lastReniceTime) >= 60.0 {
            lastReniceTime = now
            reniceBackgroundHeavy()
            if snap.cpuSpeedLimit < 80 {
                log("热降频预警: CPU_Speed_Limit=\(snap.cpuSpeedLimit)%，已自动降级后台索引与分析进程")
                notify("检测到 CPU 热降频 (\(snap.cpuSpeedLimit)%)，已自动降级后台重负载进程。")
            }
        }

        reclaimStaleFrozen(snap: snap, procs: frame.processes, procByPid: procByPid)

        if snap.uptimeSeconds < config.bootGraceSeconds {
            return
        }

        if freezeSingleRogueIfNeeded(frame: frame, procByPid: procByPid) {
            return
        }

        checkBloatedAppGroup(frame: frame, topApps: topApps)
    }

    private func reclaimStaleFrozen(snap: SystemSnapshot, procs: [ProcInfo], procByPid: [Int32: ProcInfo]) {
        let now = Date()
        let activePids = Set(procs.map { $0.pid })
        let frozenPids = Set(procs.filter { $0.stat.contains("T") }.map { $0.pid })
        let ctx = makeSafetyContext(procByPid: procByPid)

        for (pid, since) in frozenSince {
            if !activePids.contains(pid) || !frozenPids.contains(pid) {
                frozenSince.removeValue(forKey: pid)
                ledger.removePid(pid)
                continue
            }
            let elapsedMin = now.timeIntervalSince(since) / 60.0
            if elapsedMin >= Double(config.frozenAutoReclaimMinutes) &&
                (snap.pressure >= 2 || snap.swapUsedMB >= max(config.genericFreezeSwapMB, 7168)) {
                if actuator.terminate(pid: pid, context: ctx) {
                    frozenSince.removeValue(forKey: pid)
                    ledger.removePid(pid)
                    incrementIntercept()
                    log("超时僵死回收: PID=\(pid) 已冻结超过 \(config.frozenAutoReclaimMinutes) 分钟且当前内存/Swap高压，已执行 SIGTERM 回收")
                }
            }
        }
    }

    private func freezeSingleRogueIfNeeded(frame: TelemetryFrame, procByPid: [Int32: ProcInfo]) -> Bool {
        let now = frame.timestamp
        guard now.timeIntervalSince(lastFreezeTime) >= Double(config.freezeCooldownSeconds) else { return false }

        guard case let .freezeSingleRogue(target, reason, allowFrontChrome)? =
            PolicyEvaluator.evaluateSingleRogue(frame: frame, config: config) else {
            return false
        }

        lastFreezeTime = now
        incrementIntercept()

        if config.dndMode {
            actuator.renice(pid: target.pid, priority: 20)
            log("勿扰模式静默降级: renice +20 \(target.groupName) (PID=\(target.pid), CPU=\(Int(target.cpu))%, RSS=\(target.rssMB)MB) | \(reason)")
            return true
        }

        let ctx = makeSafetyContext(
            procByPid: procByPid,
            allowFrontmostChromeRenderer: allowFrontChrome
        )
        if actuator.stop(pid: target.pid, context: ctx) {
            frozenSince[target.pid] = now
            ledger.record(source: .rogue, appName: target.groupName, pids: [target.pid], since: now)
            log("触发通用冻结: SIGSTOP 暂停 \(target.groupName) (PID=\(target.pid), CPU=\(Int(target.cpu))%, RSS=\(target.rssMB)MB) | \(reason)")
            promptSingleFreeze(proc: target, reason: reason)
            return true
        }
        return false
    }

    private func checkBloatedAppGroup(frame: TelemetryFrame, topApps: [AppGroupMem]) {
        let now = frame.timestamp
        guard now.timeIntervalSince(lastGroupWarnTime) >= Double(config.groupWarnCooldownSeconds) else { return }

        guard case let .warnBloatedGroup(hog)? =
            PolicyEvaluator.evaluateBloatedGroup(frame: frame, topApps: topApps, config: config) else {
            return
        }

        lastGroupWarnTime = now
        incrementIntercept()

        if config.dndMode {
            actuator.renice(pids: hog.pids, priority: 20)
            log("勿扰模式整组降级: \(hog.appName) (\(hog.totalMB)MB, \(hog.procCount)进程) 超过整组阈值，已静默 renice +20")
            return
        }

        log("触发多进程整组预警: \(hog.appName) 合计占用 \(hog.totalMB)MB (\(hog.procCount) 进程)")
        promptGroupAction(group: hog)
    }

    // MARK: - Interactive Dialogs (Native Non-blocking Panel)
    private func promptSingleFreeze(proc: ProcInfo, reason: String) {
        let msg = """
        检测到非核心进程疑似拖死系统，已先冻结暂停：

        应用：\(proc.groupName) (PID: \(proc.pid))
        占用：CPU \(Int(proc.cpu))% | 内存 \(proc.rssMB) MB
        原因：\(reason)

        请选择处理方式（60 秒未操作将保持冻结）：
        """
        AlertPanel.show(
            title: "哮天犬 系统保护",
            message: msg,
            buttons: ["保持冻结", "仅恢复运行", "恢复并加白", "杀死进程"],
            defaultButton: "杀死进程",
            timeoutSeconds: 60.0
        ) { [weak self] choice in
            guard let self = self else { return }
            switch choice {
            case "杀死进程":
                self.killPidSafely(proc.pid)
                self.frozenSince.removeValue(forKey: proc.pid)
                self.ledger.removePid(proc.pid)
                self.log("用户弹窗确认: 已杀死冻结进程 \(proc.groupName) (PID=\(proc.pid))")
            case "仅恢复运行":
                self.actuator.resume(pid: proc.pid)
                self.frozenSince.removeValue(forKey: proc.pid)
                self.ledger.removePid(proc.pid)
                self.log("用户弹窗选择: 已仅恢复运行 \(proc.groupName) (PID=\(proc.pid))")
            case "恢复并加白":
                self.actuator.resume(pid: proc.pid)
                self.frozenSince.removeValue(forKey: proc.pid)
                self.ledger.removePid(proc.pid)
                self.addToWhitelist(proc.groupName)
                self.log("用户弹窗选择: 已恢复运行并将 \(proc.groupName) 加入免冻结白名单")
            default:
                self.log("用户保持冻结或弹窗超时: \(proc.groupName) (PID=\(proc.pid))")
            }
        }
    }

    private func promptGroupAction(group: AppGroupMem) {
        let gb = String(format: "%.2f GB", Double(group.totalMB) / 1024.0)
        let msg = """
        检测到非核心后台多进程应用总内存过高：

        应用：\(group.appName)
        总占用：\(gb)（共 \(group.procCount) 个进程）

        是否立即整组冻结或退出，以保障核心应用流畅？
        """
        AlertPanel.show(
            title: "哮天犬 多进程预警",
            message: msg,
            buttons: ["忽略", "整组冻结", "退出整组"],
            defaultButton: "整组冻结",
            timeoutSeconds: 60.0
        ) { [weak self] choice in
            guard let self = self else { return }
            let ctx = self.makeSafetyContext(isManualUserAction: true)
            if choice == "整组冻结" {
                let now = Date()
                let stopped = self.actuator.stop(pids: group.pids, context: ctx)
                for pid in stopped {
                    self.frozenSince[pid] = now
                }
                self.ledger.record(source: .manual, appName: group.appName, pids: stopped, since: now)
                self.log("用户确认整组冻结: \(group.appName) (\(stopped.count) 进程)")
            } else if choice == "退出整组" {
                let killed = self.actuator.terminate(pids: group.pids, context: ctx)
                _ = self.ledger.removeAppAllSources(group.appName)
                self.log("用户确认退出整组: \(group.appName) (\(killed) 进程)")
            }
        }
    }

    // MARK: - Helpers
    func killPidSafely(_ pid: Int32) {
        let ctx = makeSafetyContext(isManualUserAction: true)
        actuator.killSafely(pid: pid, context: ctx)
        ledger.removePid(pid)
    }

    func saveConfigInternal() {
        config.save()
        lastConfigMTime = GuardConfig.fileMTime()
    }

    func addToWhitelist(_ appName: String) {
        if !config.whitelistApps.contains(appName) {
            config.whitelistApps.append(appName)
            saveConfigInternal()
            log("白名单更新: 已将 \(appName) 加入免冻结白名单")
        }
    }

    func removeFromWhitelist(_ appName: String) {
        guard !GuardConfig.systemCoreWhitelist.contains(appName) else { return }
        if let idx = config.whitelistApps.firstIndex(of: appName) {
            config.whitelistApps.remove(at: idx)
            saveConfigInternal()
            log("白名单更新: 已将 \(appName) 移出免冻结白名单")
        }
    }

    var removableWhitelistApps: [String] {
        return config.whitelistApps.filter {
            !GuardConfig.systemCoreWhitelist.contains($0) && !config.isVIP($0)
        }.sorted()
    }

    // MARK: - Dynamic VIP Management
    @discardableResult
    func addToVIP(_ rawName: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        guard !GuardConfig.systemCoreWhitelist.contains(name) else { return false }
        if config.isVIP(name) { return false }

        config.vipApps.append(name)
        config.whitelistApps.removeAll { $0.lowercased() == name.lowercased() }
        saveConfigInternal()

        let burstPids = ledger.removeAppAllSources(name)

        stateLock.lock()
        let throttleKey = throttledPidsByApp.keys.first { $0.lowercased() == name.lowercased() }
        let throttledPids = throttleKey.flatMap { throttledPidsByApp.removeValue(forKey: $0) }
        if let tk = throttleKey { throttledApps.remove(tk) }
        engineState.frozenApps.removeValue(forKey: name)
        stateLock.unlock()

        let pidsToRestore = burstPids.union(throttledPids ?? [])
        if !pidsToRestore.isEmpty {
            DispatchQueue.global(qos: .userInitiated).async {
                for pid in pidsToRestore {
                    self.actuator.resume(pid: pid)
                    self.actuator.setBackgroundThrottle(pid: pid, enable: false)
                }
            }
        }

        log("VIP 名单更新: 已将 \(name) 加入 VIP 核心应用" + (pidsToRestore.isEmpty ? "" : "（并即时恢复 \(pidsToRestore.count) 个进程）"))
        return true
    }

    func removeFromVIP(_ appName: String) {
        let before = config.vipApps.count
        config.vipApps.removeAll { $0.lowercased() == appName.lowercased() }
        if config.vipApps.count != before {
            saveConfigInternal()
            log("VIP 名单更新: 已将 \(appName) 移出 VIP 核心应用")
        }
    }

    func resetDefaultVIPApps() {
        config.vipApps = GuardConfig.defaultVIPApps
        for vip in config.vipApps {
            config.whitelistApps.removeAll { $0.lowercased() == vip.lowercased() }
        }
        saveConfigInternal()
        log("VIP 名单更新: 已恢复默认 VIP 核心列表 (\(config.vipApps.joined(separator: ", ")))")
    }
}
