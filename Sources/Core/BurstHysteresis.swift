import Foundation

enum BurstLoadState: Equatable {
    case high
    case low
    case neutral
}

enum BurstHysteresis {
    /// 触发维度：CPU 高载 / 内存压力 / 极端 VM 换页风暴(>=15000/s 且 Swap>=3G 或内存警告) / 散热功耗墙降频
    static func classify(snap: SystemSnapshot, vipNormCPU: Double, config: GuardConfig) -> BurstLoadState {
        let isHighLoad =
            (snap.cpuUsagePct >= config.burstTriggerCPUPct && vipNormCPU >= Double(config.burstTriggerVIPCPUPct))
            || (snap.pressure >= 2 && vipNormCPU >= 25.0)
            || (snap.vmThrashPerSec >= 15000 && (snap.swapUsedMB >= 3072 || snap.pressure >= 2) && vipNormCPU >= 25.0)
            || (snap.cpuSpeedLimit < 85 && vipNormCPU >= 25.0)

        if isHighLoad {
            return .high
        }

        let isLowLoad =
            snap.cpuUsagePct <= config.burstReleaseCPUPct
            && snap.pressure < 2
            && snap.vmThrashPerSec < 5000
            && snap.cpuSpeedLimit >= 85

        return isLowLoad ? .low : .neutral
    }

    static let minHighLoadDurationSeconds: TimeInterval = 5.0
    static let minLowLoadDurationSeconds: TimeInterval = 10.0

    static func shouldTriggerFreeze(highLoadStreak: Int, highLoadDuration: TimeInterval, pressure: Int32) -> Bool {
        if pressure >= 2 { return true }
        return highLoadStreak >= 2 && highLoadDuration >= minHighLoadDurationSeconds
    }

    static func shouldStartStaggeredUnfreeze(lowLoadStreak: Int, lowLoadDuration: TimeInterval, hasFrozenApps: Bool) -> Bool {
        return hasFrozenApps && lowLoadStreak >= 3 && lowLoadDuration >= minLowLoadDurationSeconds
    }
}
