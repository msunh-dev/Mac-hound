import Foundation

final class BlackboxRecorder {
    private let statePath = "\(NSHomeDirectory())/.local/share/mac-hound/blackbox-state.json"
    let ringPath = "\(NSHomeDirectory())/.local/share/mac-hound/blackbox-ring.log"
    private let logDir = "\(NSHomeDirectory())/Library/Logs"
    private var entries: [String] = []
    private let maxEntries = 20 // 30s * 20 = 最近 10 分钟
    var lastArchivedCrashLog: String? = nil

    struct RunState: Codable {
        var bootEpoch: Int
        var cleanExit: Bool
        var lastTimestamp: String
    }

    init() {
        checkPreviousCrashAndArchive()
        markRunning()
    }

    private func checkPreviousCrashAndArchive() {
        let fm = FileManager.default
        let currentBoot = SystemMetrics.getBootEpoch()
        guard let data = fm.contents(atPath: statePath),
              let prev = try? JSONDecoder().decode(RunState.self, from: data) else {
            return
        }
        // 如果 bootEpoch 变了，且上次没有标记 cleanExit，说明发生了意外重启/内核崩溃
        if prev.bootEpoch != currentBoot && !prev.cleanExit && fm.fileExists(atPath: ringPath) {
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyyMMdd-HHmmss"
            let archiveName = "mac-hound-blackbox-\(fmt.string(from: Date())).log"
            let archivePath = "\(logDir)/\(archiveName)"
            try? fm.createDirectory(atPath: logDir, withIntermediateDirectories: true)
            if (try? fm.copyItem(atPath: ringPath, toPath: archivePath)) != nil {
                lastArchivedCrashLog = archivePath
            }
        }
    }

    func markRunning() {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let state = RunState(
            bootEpoch: SystemMetrics.getBootEpoch(),
            cleanExit: false,
            lastTimestamp: fmt.string(from: Date())
        )
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: URL(fileURLWithPath: statePath))
        }
    }

    func markCleanExit() {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let state = RunState(
            bootEpoch: SystemMetrics.getBootEpoch(),
            cleanExit: true,
            lastTimestamp: fmt.string(from: Date())
        )
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: URL(fileURLWithPath: statePath))
        }
    }

    func record(snapshot: SystemSnapshot, topMemApps: [AppGroupMem], topCPUApps: [AppGroupMem]) {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let memTop = topMemApps.prefix(5).map { "\($0.appName):\($0.totalMB)M" }.joined(separator: ", ")
        let cpuTop = topCPUApps.prefix(3).map { "\($0.appName):\(Int($0.totalCPU))%" }.joined(separator: ", ")
        let ioTop = topMemApps.sorted { $0.totalDiskIOMBps > $1.totalDiskIOMBps }
            .prefix(2)
            .filter { $0.totalDiskIOMBps >= 1.0 }
            .map { String(format: "%@:%.1fM/s", $0.appName, $0.totalDiskIOMBps) }
            .joined(separator: ", ")
        let ioStr = ioTop.isEmpty ? "" : " | TopIO: \(ioTop)"
        let memStr = String(format: "%.1f/%.0fG", snapshot.memUsedGB, snapshot.memTotalGB)
        let line = "[\(fmt.string(from: Date()))] CPU=\(snapshot.cpuUsagePct)% Mem=\(snapshot.memUsagePct)%(\(memStr)) P=\(snapshot.pressure) Thrash=\(snapshot.vmThrashPerSec)/s L=\(String(format: "%.1f", snapshot.load1)) Swap=\(snapshot.swapUsedMB)/\(snapshot.swapTotalMB)M | TopMem: \(memTop) | TopCPU: \(cpuTop)\(ioStr)"
        entries.append(line)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        let content = entries.joined(separator: "\n") + "\n"
        try? content.write(toFile: ringPath, atomically: true, encoding: .utf8)
        markRunning()
    }

    func recordHangSnapshot(delaySec: Double, snapshot: SystemSnapshot, topMemApps: [AppGroupMem], topCPUApps: [AppGroupMem]) {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let memTop = topMemApps.prefix(4).map { "\($0.appName):\($0.totalMB)M" }.joined(separator: ", ")
        let cpuTop = topCPUApps.prefix(3).map { "\($0.appName):\(Int($0.totalCPU))%" }.joined(separator: ", ")
        let ioTop = topMemApps.sorted { $0.totalDiskIOMBps > $1.totalDiskIOMBps }
            .prefix(3)
            .filter { $0.totalDiskIOMBps >= 0.5 }
            .map { String(format: "%@:%.1fM/s", $0.appName, $0.totalDiskIOMBps) }
            .joined(separator: ", ")
        let line = "[\(fmt.string(from: Date()))] [UI-HANG \(String(format: "%.2f", delaySec))s] CPU=\(snapshot.cpuUsagePct)% P=\(snapshot.pressure) Thrash=\(snapshot.vmThrashPerSec)/s | TopMem: \(memTop) | TopCPU: \(cpuTop) | TopIO: \(ioTop.isEmpty ? "none" : ioTop)"
        entries.append(line)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        let content = entries.joined(separator: "\n") + "\n"
        try? content.write(toFile: ringPath, atomically: true, encoding: .utf8)
    }
}
