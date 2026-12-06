import Foundation

struct ProcInfo: Equatable {
    let pid: Int32
    let ppid: Int32
    let stat: String
    let cpu: Double
    let rssMB: Int
    let footprintMB: Int
    let diskIOMBps: Double
    let name: String
    let fullCmd: String
    let groupName: String
}

struct AppGroupMem: Equatable {
    let appName: String
    let totalMB: Int
    let totalCPU: Double
    let totalDiskIOMBps: Double
    let procCount: Int
    let pids: [Int32]
    let hasFrozen: Bool
    let hasActive: Bool
}

struct ListeningPort: Equatable {
    let port: String
    let pid: Int32
    let processName: String
}

struct SystemSnapshot: Equatable {
    let pressure: Int32
    let load1: Double
    let cpuUsagePct: Int
    let memUsedGB: Double
    let memTotalGB: Double
    let memUsagePct: Int
    let vmThrashPerSec: Int
    let swapUsedMB: Int
    let swapTotalMB: Int
    let uptimeSeconds: Int
    let bootEpoch: Int
    let isACPower: Bool
    let cpuSpeedLimit: Int
}

struct TelemetryFrame {
    let timestamp: Date
    var system: SystemSnapshot
    var processes: [ProcInfo]
    var assertionPIDs: Set<Int32>
    var frontmostApp: String
    var temperatureC: Double? = nil
}
