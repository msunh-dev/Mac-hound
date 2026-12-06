import Foundation

enum ProcessTree {
    static let systemPrefixes: [String] = [
        "/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/bin/"
    ]

    static func isSystemBinary(_ proc: ProcInfo) -> Bool {
        return systemPrefixes.contains(where: { proc.fullCmd.hasPrefix($0) })
    }

    static func isChromeMainProcess(_ proc: ProcInfo) -> Bool {
        return proc.fullCmd.hasSuffix("Google Chrome.app/Contents/MacOS/Google Chrome")
    }

    static func isChromeRenderer(_ proc: ProcInfo) -> Bool {
        return proc.fullCmd.contains("Google Chrome Helper (Renderer)")
    }

    /// 进程树（PPID）继承判断：自身或任意祖先命中 VIP 即享有 VIP 豁免
    static func isVIPOrDescendant(pid: Int32, procByPid: [Int32: ProcInfo], config: GuardConfig) -> Bool {
        var curPid = pid
        var visited: Set<Int32> = []
        for _ in 0..<12 {
            guard curPid > 1, !visited.contains(curPid), let info = procByPid[curPid] else { break }
            visited.insert(curPid)
            if config.isVIP(info.groupName) || config.isVIP(info.name) {
                return true
            }
            curPid = info.ppid
        }
        return false
    }

    /// 综合判断是否受保护（不可被自动冻结/终止）
    static func isProtected(proc: ProcInfo, procByPid: [Int32: ProcInfo], config: GuardConfig) -> Bool {
        if isSystemBinary(proc) { return true }
        if isChromeMainProcess(proc) { return true }
        if GuardConfig.systemCoreWhitelist.contains(proc.groupName) || GuardConfig.systemCoreWhitelist.contains(proc.name) {
            return true
        }
        if isVIPOrDescendant(pid: proc.pid, procByPid: procByPid, config: config) {
            return true
        }
        return config.whitelistApps.contains(proc.groupName) || config.whitelistApps.contains(proc.name)
    }

    /// 计算 VIP 核心（含子进程树继承）归一化 CPU 占比（0...100+）
    static func vipNormalizedCPU(procs: [ProcInfo], procByPid: [Int32: ProcInfo], config: GuardConfig, coreCount: Double) -> Double {
        let cores = max(1.0, coreCount)
        let raw = procs
            .filter { isVIPOrDescendant(pid: $0.pid, procByPid: procByPid, config: config) }
            .reduce(0.0) { $0 + $1.cpu }
        return raw / cores
    }
}
