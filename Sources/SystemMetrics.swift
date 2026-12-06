import Foundation
import Darwin

final class SystemMetrics {
    private static var prevCPUTicks: (user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)? = nil
    private static let cpuLock = NSLock()
    private static var prevVMThrash: (count: UInt64, time: Date)? = nil
    private static let vmLock = NSLock()
    private static var prevDiskIO: [Int32: (bytes: UInt64, time: Date)] = [:]
    private static let ioLock = NSLock()
    static func runCommand(_ launchPath: String, _ args: [String], timeoutSec: Double = 4.0) -> String {
        let task = Process()
        task.launchPath = launchPath
        task.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LANG"] = "zh_CN.UTF-8"
        env["LC_ALL"] = "zh_CN.UTF-8"
        task.environment = env
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do {
            try task.run()
            let group = DispatchGroup()
            var data = Data()
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                data = pipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            if group.wait(timeout: .now() + timeoutSec) == .timedOut {
                if task.isRunning { task.terminate() }
                return ""
            }
            task.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }

    static func getMemoryPressureLevel() -> Int32 {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        return level
    }

    static func getLoad1() -> Double {
        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) > 0 {
            return loads[0]
        }
        return 0.0
    }

    static func getSwapUsageMB() -> (used: Int, total: Int) {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            return (Int(swap.xsu_used / (1024 * 1024)), Int(swap.xsu_total / (1024 * 1024)))
        }
        return (0, 0)
    }

    static func getBootEpoch() -> Int {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 {
            return Int(tv.tv_sec)
        }
        return 0
    }

    static func getUptimeSeconds() -> Int {
        let boot = getBootEpoch()
        let now = Int(Date().timeIntervalSince1970)
        return max(0, now - boot)
    }

    static func isACPower() -> Bool {
        let out = runCommand("/usr/bin/pmset", ["-g", "batt"])
        return out.contains("AC Power")
    }

    static func getCPUSpeedLimit() -> Int {
        let out = runCommand("/usr/bin/pmset", ["-g", "therm"], timeoutSec: 2.0)
        for line in out.split(separator: "\n") {
            if line.contains("CPU_Speed_Limit") {
                let parts = line.split(separator: "=")
                if parts.count == 2, let val = Int(parts[1].trimmingCharacters(in: .whitespaces)) {
                    return val
                }
            }
        }
        return 100
    }

    /// 读取持有音频、防休眠或下载/会议电源断言的 PID（免于弹性冻结）
    static func getAssertionProtectedPIDs() -> Set<Int32> {
        let out = runCommand("/usr/bin/pmset", ["-g", "assertions"], timeoutSec: 2.0)
        var protected: Set<Int32> = []
        let keywords = ["PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "PreventUserIdleDisplaySleep", "audio", "coreaudiod"]
        for line in out.split(separator: "\n") {
            let s = String(line)
            guard s.contains("pid ") else { continue }
            guard keywords.contains(where: { s.localizedCaseInsensitiveContains($0) }) else { continue }
            if s.contains("caffeinate") || s.contains("MacHound") || s.contains("powerd") { continue }
            if let range = s.range(of: "pid ") {
                let tail = s[range.upperBound...]
                let digits = tail.prefix { $0.isNumber }
                if let pid = Int32(digits) {
                    protected.insert(pid)
                }
            }
        }
        return protected
    }

    /// 通过 XNU 原生 proc_pid_rusage(RUSAGE_INFO_V4) 零开销获取真实物理内存足迹与磁盘 I/O
    static func getProcessRusage(pid: Int32) -> (footprintMB: Int, diskIOBytes: UInt64)? {
        var rusage = rusage_info_v4()
        let rc: Int32 = withUnsafeMutablePointer(to: &rusage) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self))
            }
        }
        guard rc == 0 else { return nil }
        let fpMB = Int(rusage.ri_phys_footprint / (1024 * 1024))
        let ioBytes = rusage.ri_diskio_bytesread &+ rusage.ri_diskio_byteswritten
        return (fpMB, ioBytes)
    }

    static func isProcessRunning(_ exactName: String) -> Bool {
        let out = runCommand("/usr/bin/pgrep", ["-x", exactName])
        return !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func getSystemCPUUsagePercent() -> Int {
        cpuLock.lock()
        defer { cpuLock.unlock() }

        var cpuInfo = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &cpuInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }

        let u = UInt64(cpuInfo.cpu_ticks.0)
        let s = UInt64(cpuInfo.cpu_ticks.1)
        let i = UInt64(cpuInfo.cpu_ticks.2)
        let n = UInt64(cpuInfo.cpu_ticks.3)

        defer { prevCPUTicks = (u, s, i, n) }
        guard let prev = prevCPUTicks else { return 0 }

        let du = u >= prev.user ? u - prev.user : 0
        let ds = s >= prev.sys ? s - prev.sys : 0
        let di = i >= prev.idle ? i - prev.idle : 0
        let dn = n >= prev.nice ? n - prev.nice : 0
        let total = du + ds + di + dn
        guard total > 0 else { return 0 }
        return Int(((du + ds + dn) * 100) / total)
    }

    static func getRealMemoryUsage() -> (usedGB: Double, totalGB: Double, pct: Int, thrashPerSec: Int) {
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)
        let totalGB = totalBytes / (1024.0 * 1024.0 * 1024.0)

        var vmStat = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vmStat) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS, totalBytes > 0 else { return (0.0, totalGB, 0, 0) }

        let pageSize = Double(vm_kernel_page_size)
        let usedPages = Double(vmStat.active_count) + Double(vmStat.wire_count) + Double(vmStat.compressor_page_count)
        let usedBytes = usedPages * pageSize
        let usedGB = usedBytes / (1024.0 * 1024.0 * 1024.0)
        let pct = min(100, max(0, Int((usedBytes / totalBytes) * 100.0)))

        // 计算 VM 换页与解压抖动速率（pages/sec）
        let thrashCount = UInt64(vmStat.pageins) &+ UInt64(vmStat.pageouts) &+ UInt64(vmStat.decompressions)
        let now = Date()
        var thrashRate = 0
        vmLock.lock()
        if let prev = prevVMThrash {
            let dt = now.timeIntervalSince(prev.time)
            if dt >= 0.5 && thrashCount >= prev.count {
                thrashRate = Int(Double(thrashCount - prev.count) / dt)
            }
        }
        prevVMThrash = (thrashCount, now)
        vmLock.unlock()

        return (usedGB, totalGB, pct, thrashRate)
    }

    static func collectSnapshot(checkSlowMetrics: Bool, cachedAC: Bool, cachedThermal: Int) -> SystemSnapshot {
        let swap = getSwapUsageMB()
        let boot = getBootEpoch()
        let now = Int(Date().timeIntervalSince1970)
        let ac = checkSlowMetrics ? isACPower() : cachedAC
        let thermal = checkSlowMetrics ? getCPUSpeedLimit() : cachedThermal
        let cpuPct = getSystemCPUUsagePercent()
        let mem = getRealMemoryUsage()
        return SystemSnapshot(
            pressure: getMemoryPressureLevel(),
            load1: getLoad1(),
            cpuUsagePct: cpuPct,
            memUsedGB: mem.usedGB,
            memTotalGB: mem.totalGB,
            memUsagePct: mem.pct,
            vmThrashPerSec: mem.thrashPerSec,
            swapUsedMB: swap.used,
            swapTotalMB: swap.total,
            uptimeSeconds: max(0, now - boot),
            bootEpoch: boot,
            isACPower: ac,
            cpuSpeedLimit: thermal
        )
    }

    static func appGroupName(from fullCmd: String) -> String {
        if let appRange = fullCmd.range(of: ".app/") {
            let prefix = String(fullCmd[..<appRange.lowerBound])
            return URL(fileURLWithPath: prefix).lastPathComponent
        }
        let firstToken = fullCmd.split(separator: " ").first.map(String.init) ?? fullCmd
        return URL(fileURLWithPath: firstToken).lastPathComponent
    }

    static func fetchProcesses() -> (all: [ProcInfo], frozen: [ProcInfo], topMemApps: [AppGroupMem], topCPUApps: [AppGroupMem], devServices: [ProcInfo]) {
        let out = runCommand("/bin/ps", ["-ww", "-eo", "pid=,ppid=,stat=,pcpu=,rss=,args="])
        let now = Date()
        var all: [ProcInfo] = []
        var alivePids: Set<Int32> = []
        var grouped: [String: (mb: Int, cpu: Double, ioMBps: Double, count: Int, pids: [Int32], hasFrozen: Bool, hasActive: Bool)] = [:]

        ioLock.lock()
        let oldIO = prevDiskIO
        var newIO: [Int32: (bytes: UInt64, time: Date)] = [:]
        ioLock.unlock()

        for line in out.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
            guard parts.count == 6,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]),
                  let cpu = Double(parts[3]),
                  let rssKB = Int(parts[4]) else { continue }

            alivePids.insert(pid)
            let stat = String(parts[2])
            let fullCmd = String(parts[5])
            let firstToken = fullCmd.split(separator: " ").first.map(String.init) ?? fullCmd
            let name = URL(fileURLWithPath: firstToken).lastPathComponent
            let rssMB = rssKB / 1024
            let isFrozen = stat.contains("T")
            let gName = appGroupName(from: fullCmd)

            // 用 XNU proc_pid_rusage 获取真实 phys_footprint 与磁盘 I/O 增量
            var footprintMB = rssMB
            var diskIOMBps = 0.0
            if let ru = getProcessRusage(pid: pid) {
                if ru.footprintMB > 0 { footprintMB = ru.footprintMB }
                newIO[pid] = (ru.diskIOBytes, now)
                if let prev = oldIO[pid] {
                    let dt = now.timeIntervalSince(prev.time)
                    if dt >= 0.5 && ru.diskIOBytes >= prev.bytes {
                        diskIOMBps = Double(ru.diskIOBytes - prev.bytes) / (1024.0 * 1024.0) / dt
                    }
                }
            }

            let info = ProcInfo(
                pid: pid, ppid: ppid, stat: stat, cpu: cpu,
                rssMB: rssMB, footprintMB: footprintMB, diskIOMBps: diskIOMBps,
                name: name, fullCmd: fullCmd, groupName: gName
            )
            all.append(info)

            var cur = grouped[gName] ?? (0, 0.0, 0.0, 0, [], false, false)
            cur.mb += footprintMB
            cur.cpu += cpu
            cur.ioMBps += diskIOMBps
            cur.count += 1
            cur.pids.append(pid)
            if isFrozen { cur.hasFrozen = true } else { cur.hasActive = true }
            grouped[gName] = cur
        }

        ioLock.lock()
        prevDiskIO = newIO.filter { alivePids.contains($0.key) }
        ioLock.unlock()

        let frozen = all.filter { $0.stat.contains("T") && $0.footprintMB >= 20 }
        let allGroups = grouped.map {
            AppGroupMem(
                appName: $0.key,
                totalMB: $0.value.mb,
                totalCPU: $0.value.cpu,
                totalDiskIOMBps: $0.value.ioMBps,
                procCount: $0.value.count,
                pids: $0.value.pids,
                hasFrozen: $0.value.hasFrozen,
                hasActive: $0.value.hasActive
            )
        }
        let topMemApps = Array(allGroups.sorted { $0.totalMB > $1.totalMB }.prefix(10))
        let topCPUApps = Array(allGroups.sorted { $0.totalCPU > $1.totalCPU }.prefix(10))

        let devServices = all.filter { p in
            p.fullCmd.contains("vite") ||
            p.fullCmd.contains("tsc --watch") ||
            p.fullCmd.contains("vue-tsc") ||
            p.fullCmd.contains("pnpm dev") ||
            p.fullCmd.contains("next dev") ||
            p.fullCmd.contains("uni.js")
        }.sorted { $0.rssMB > $1.rssMB }

        return (all, frozen, topMemApps, topCPUApps, devServices)
    }

    static func fetchListeningPorts() -> [ListeningPort] {
        let ignoredProcs: Set<String> = [
            "ControlCe", "ControlCenter", "rapportd",
            "mysqld", "redis-ser", "redis-server", "mDNSRespo",
            "sharingd", "AirPlayXP", "identitys", "loginwind"
        ]
        let out = runCommand("/usr/sbin/lsof", ["-iTCP", "-sTCP:LISTEN", "-nP"], timeoutSec: 2.0)
        var seen = Set<String>()
        var result: [ListeningPort] = []

        for line in out.split(separator: "\n").dropFirst() {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 9, let pid = Int32(parts[1]) else { continue }
            let procName = String(parts[0])
            if ignoredProcs.contains(where: { procName.hasPrefix($0) }) { continue }
            let addrField = String(parts[8])
            guard let colonIdx = addrField.lastIndex(of: ":") else { continue }
            let port = String(addrField[addrField.index(after: colonIdx)...])
            let key = "\(port)-\(pid)"
            if seen.insert(key).inserted {
                result.append(ListeningPort(port: port, pid: pid, processName: procName))
            }
        }
        return result.sorted { (Int($0.port) ?? 0) < (Int($1.port) ?? 0) }
    }
}
