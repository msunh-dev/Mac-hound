import Foundation

struct GuardConfig: Codable {
    var checkIntervalSeconds: Double = 5.0
    var bootGraceSeconds: Int = 240
    var freezeCooldownSeconds: Int = 15
    var notifyCooldownSeconds: Int = 120
    var groupWarnCooldownSeconds: Int = 180

    var genericFreezeSwapMB: Int = 6144
    var hardKillSwapMB: Int = 10240
    var singleProcMinRSSMB: Int = 400
    var chromeHelperMinRSSMB: Int = 1024
    var groupTotalMemLimitMB: Int = 2560
    var frozenAutoReclaimMinutes: Int = 30

    var guardEnabled: Bool = true
    var bgAutoThrottle: Bool = true
    var bgThrottleDelaySeconds: Int = 30
    var burstFreezeEnabled: Bool = true
    var burstTriggerCPUPct: Int = 75
    var burstTriggerVIPCPUPct: Int = 40
    var burstReleaseCPUPct: Int = 50
    var burstMaxFreezeSeconds: Int = 180
    var burstCooldownAfterLeaseSeconds: Int = 20
    var dndMode: Bool = false
    var acDisplayKeepalive: Bool = true

    var whitelistApps: [String] = [
        "WindowServer", "kernel_task", "launchd", "loginwindow",
        "Finder", "Dock", "SystemUIServer", "ControlCenter", "NotificationCenter",
        "iTerm", "iTerm2", "Terminal", "MacHound"
    ]

    static let systemCoreWhitelist: Set<String> = [
        "WindowServer", "kernel_task", "launchd", "loginwindow",
        "Finder", "Dock", "SystemUIServer", "ControlCenter", "NotificationCenter",
        "iTerm", "iTerm2", "Terminal", "MacHound"
    ]

    static let defaultVIPApps: [String] = [
        "node", "npm", "pnpm", "yarn", "python", "python3",
        "git", "docker", "mysqld", "redis-server"
    ]

    // 第一梯队 VIP 核心工作流应用（可配置，永不降级/冻结/误杀，且作为爆发让路触发源）
    var vipApps: [String] = GuardConfig.defaultVIPApps

    func isVIP(_ name: String) -> Bool {
        let lower = name.lowercased()
        return vipApps.contains(where: { $0.lowercased() == lower })
    }

    static let configDir = "\(NSHomeDirectory())/.local/share/mac-hound"
    static let configPath = "\(configDir)/config.json"

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GuardConfig()
        checkIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .checkIntervalSeconds) ?? d.checkIntervalSeconds
        bootGraceSeconds = try c.decodeIfPresent(Int.self, forKey: .bootGraceSeconds) ?? d.bootGraceSeconds
        freezeCooldownSeconds = try c.decodeIfPresent(Int.self, forKey: .freezeCooldownSeconds) ?? d.freezeCooldownSeconds
        notifyCooldownSeconds = try c.decodeIfPresent(Int.self, forKey: .notifyCooldownSeconds) ?? d.notifyCooldownSeconds
        groupWarnCooldownSeconds = try c.decodeIfPresent(Int.self, forKey: .groupWarnCooldownSeconds) ?? d.groupWarnCooldownSeconds
        genericFreezeSwapMB = try c.decodeIfPresent(Int.self, forKey: .genericFreezeSwapMB) ?? d.genericFreezeSwapMB
        hardKillSwapMB = try c.decodeIfPresent(Int.self, forKey: .hardKillSwapMB) ?? d.hardKillSwapMB
        singleProcMinRSSMB = try c.decodeIfPresent(Int.self, forKey: .singleProcMinRSSMB) ?? d.singleProcMinRSSMB
        chromeHelperMinRSSMB = try c.decodeIfPresent(Int.self, forKey: .chromeHelperMinRSSMB) ?? d.chromeHelperMinRSSMB
        groupTotalMemLimitMB = try c.decodeIfPresent(Int.self, forKey: .groupTotalMemLimitMB) ?? d.groupTotalMemLimitMB
        frozenAutoReclaimMinutes = try c.decodeIfPresent(Int.self, forKey: .frozenAutoReclaimMinutes) ?? d.frozenAutoReclaimMinutes
        guardEnabled = try c.decodeIfPresent(Bool.self, forKey: .guardEnabled) ?? d.guardEnabled
        bgAutoThrottle = try c.decodeIfPresent(Bool.self, forKey: .bgAutoThrottle) ?? d.bgAutoThrottle
        bgThrottleDelaySeconds = try c.decodeIfPresent(Int.self, forKey: .bgThrottleDelaySeconds) ?? d.bgThrottleDelaySeconds
        burstFreezeEnabled = try c.decodeIfPresent(Bool.self, forKey: .burstFreezeEnabled) ?? d.burstFreezeEnabled
        burstTriggerCPUPct = try c.decodeIfPresent(Int.self, forKey: .burstTriggerCPUPct) ?? d.burstTriggerCPUPct
        burstTriggerVIPCPUPct = try c.decodeIfPresent(Int.self, forKey: .burstTriggerVIPCPUPct) ?? d.burstTriggerVIPCPUPct
        burstReleaseCPUPct = try c.decodeIfPresent(Int.self, forKey: .burstReleaseCPUPct) ?? d.burstReleaseCPUPct
        burstMaxFreezeSeconds = try c.decodeIfPresent(Int.self, forKey: .burstMaxFreezeSeconds) ?? d.burstMaxFreezeSeconds
        burstCooldownAfterLeaseSeconds = try c.decodeIfPresent(Int.self, forKey: .burstCooldownAfterLeaseSeconds) ?? d.burstCooldownAfterLeaseSeconds
        dndMode = try c.decodeIfPresent(Bool.self, forKey: .dndMode) ?? d.dndMode
        acDisplayKeepalive = try c.decodeIfPresent(Bool.self, forKey: .acDisplayKeepalive) ?? d.acDisplayKeepalive
        whitelistApps = try c.decodeIfPresent([String].self, forKey: .whitelistApps) ?? d.whitelistApps
        vipApps = try c.decodeIfPresent([String].self, forKey: .vipApps) ?? d.vipApps
    }

    static func fileMTime() -> Date? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: configPath) else { return nil }
        return attrs[.modificationDate] as? Date
    }

    static func load() -> GuardConfig {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: configDir, withIntermediateDirectories: true)
        if let data = fm.contents(atPath: configPath),
           let cfg = try? JSONDecoder().decode(GuardConfig.self, from: data) {
            return cfg
        }
        let def = GuardConfig()
        def.save()
        return def
    }

    func save() {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: Self.configDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: URL(fileURLWithPath: Self.configPath))
        }
    }
}
