import SwiftUI
import Cocoa
import Darwin

final class DashboardViewModel: ObservableObject {
    let engine: GuardEngine

    @Published var snapshot: SystemSnapshot
    @Published var topMemApps: [AppGroupMem] = []
    @Published var topCPUApps: [AppGroupMem] = []
    @Published var frozenProcs: [ProcInfo] = []
    @Published var devServices: [ProcInfo] = []
    @Published var listeningPorts: [ListeningPort] = []
    @Published var vipApps: [String] = []
    @Published var removableWhitelist: [String] = []
    @Published var guardEnabled: Bool = true
    @Published var bgAutoThrottle: Bool = true
    @Published var burstFreezeEnabled: Bool = true
    @Published var burstFrozenCount: Int = 0
    @Published var burstFrozenApps: [String] = []
    @Published var dndMode: Bool = false
    @Published var acKeepalive: Bool = true
    @Published var isCaffeinateRunning: Bool = false
    @Published var todayInterceptCount: Int = 0
    @Published var mysqlRunning: Bool = false
    @Published var redisRunning: Bool = false
    @Published var hasMySQLPlist: Bool = false
    @Published var hasRedisPlist: Bool = false
    @Published var crashArchivePath: String? = nil
    @Published var feedbackText: String? = nil
    @Published var confirmPortPid: Int32? = nil
    @Published var isOffline: Bool = false

    private let homeDir = NSHomeDirectory()
    private var mysqlPlistPath: String { "\(homeDir)/Library/LaunchAgents/homebrew.mxcl.mysql.plist" }
    private var redisPlistPath: String { "\(homeDir)/Library/LaunchAgents/homebrew.mxcl.redis.plist" }

    init(engine: GuardEngine) {
        self.engine = engine
        self.snapshot = engine.latestSnapshot
        syncFromEngine()
    }

    func syncFromEngine(includeLists: Bool = true) {
        if snapshot != engine.latestSnapshot { snapshot = engine.latestSnapshot }
        if guardEnabled != engine.config.guardEnabled { guardEnabled = engine.config.guardEnabled }
        if bgAutoThrottle != engine.config.bgAutoThrottle { bgAutoThrottle = engine.config.bgAutoThrottle }
        if burstFreezeEnabled != engine.config.burstFreezeEnabled { burstFreezeEnabled = engine.config.burstFreezeEnabled }
        if burstFrozenCount != engine.burstFrozenAppCount { burstFrozenCount = engine.burstFrozenAppCount }
        if dndMode != engine.config.dndMode { dndMode = engine.config.dndMode }
        if acKeepalive != engine.config.acDisplayKeepalive { acKeepalive = engine.config.acDisplayKeepalive }
        if isCaffeinateRunning != engine.isCaffeinateRunning { isCaffeinateRunning = engine.isCaffeinateRunning }
        if todayInterceptCount != engine.todayInterceptCount { todayInterceptCount = engine.todayInterceptCount }
        if crashArchivePath != engine.blackbox.lastArchivedCrashLog { crashArchivePath = engine.blackbox.lastArchivedCrashLog }

        guard includeLists else { return }

        topMemApps = engine.latestTopApps
        topCPUApps = engine.latestTopCPUApps
        frozenProcs = engine.latestFrozen
        devServices = engine.latestDevServices
        listeningPorts = engine.latestPorts
        vipApps = engine.config.vipApps
        removableWhitelist = engine.removableWhitelistApps
        burstFrozenApps = engine.burstFrozenAppNames
        hasMySQLPlist = FileManager.default.fileExists(atPath: mysqlPlistPath)
        hasRedisPlist = FileManager.default.fileExists(atPath: redisPlistPath)
        mysqlRunning = hasMySQLPlist && engine.isProcessActive("mysqld")
        redisRunning = hasRedisPlist && engine.isProcessActive("redis-server")
    }

    func showToast(_ msg: String) {
        feedbackText = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            if self?.feedbackText == msg {
                self?.feedbackText = nil
            }
        }
    }

    func refreshNow() {
        engine.scheduleTick(forceProcessRefresh: true)
    }

    // MARK: - Controls
    func toggleGuard() {
        engine.config.guardEnabled.toggle()
        engine.saveConfigInternal()
        engine.log("自动冻结保护已\(engine.config.guardEnabled ? "开启" : "暂停")")
        syncFromEngine()
        showToast(engine.config.guardEnabled ? "已开启自动冻结保护" : "已暂停自动冻结保护")
    }

    func toggleBgThrottle() {
        engine.config.bgAutoThrottle.toggle()
        engine.saveConfigInternal()
        if !engine.config.bgAutoThrottle {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.engine.restoreAllThrottledApps()
            }
        }
        engine.log("后台自动降级已\(engine.config.bgAutoThrottle ? "开启" : "关闭")")
        syncFromEngine()
        showToast(engine.config.bgAutoThrottle ? "已开启非核心后台自动降级" : "已关闭并恢复全部后台优先级")
    }

    func toggleBurstFreeze() {
        engine.config.burstFreezeEnabled.toggle()
        engine.saveConfigInternal()
        if !engine.config.burstFreezeEnabled {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.engine.unfreezeAllBurstApps(reason: "用户关闭开关")
                DispatchQueue.main.async { self?.refreshNow() }
            }
        }
        engine.log("VIP 弹性让路冻结已\(engine.config.burstFreezeEnabled ? "开启" : "关闭")")
        syncFromEngine()
        showToast(engine.config.burstFreezeEnabled ? "已开启核心应用弹性让路" : "已关闭弹性让路并解冻后台")
    }

    func unfreezeAllBurst() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.engine.unfreezeAllBurstApps(reason: "用户手动全量解冻")
            DispatchQueue.main.async {
                self?.showToast("已全部解冻弹性让路应用")
                self?.refreshNow()
            }
        }
    }

    func toggleKeepalive() {
        engine.config.acDisplayKeepalive.toggle()
        engine.saveConfigInternal()
        engine.syncCaffeinate(isAC: engine.latestSnapshot.isACPower)
        syncFromEngine()
        showToast(engine.config.acDisplayKeepalive ? "已开启通宵防核显断电" : "已关闭通宵保活")
    }

    func toggleDND() {
        engine.config.dndMode.toggle()
        engine.saveConfigInternal()
        engine.log("勿扰模式已\(engine.config.dndMode ? "开启" : "关闭")")
        syncFromEngine()
        showToast(engine.config.dndMode ? "已开启勿扰模式（屏蔽弹窗）" : "已关闭勿扰模式")
    }

    func oneClickReduce() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.engine.reniceBackgroundHeavy(manual: true)
            DispatchQueue.main.async {
                self?.showToast("已完成后台索引降级 (renice +20)")
            }
        }
    }

    func freezeGroup(_ app: AppGroupMem) {
        engine.manualFreezeGroup(app)
        showToast("已整组冻结 \(app.appName)")
        refreshNow()
    }

    func resumeGroup(_ app: AppGroupMem) {
        engine.manualResumeGroup(app)
        showToast("已整组恢复 \(app.appName)")
        refreshNow()
    }

    func reniceGroup(_ app: AppGroupMem) {
        engine.manualReniceGroup(app)
        showToast("已降级 \(app.appName) 优先级")
        refreshNow()
    }

    func killGroup(_ app: AppGroupMem) {
        engine.manualKillGroup(app)
        showToast("已发送退出信号给 \(app.appName)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.refreshNow() }
    }

    func toggleWhitelist(_ appName: String) {
        if engine.config.whitelistApps.contains(appName) {
            engine.removeFromWhitelist(appName)
            showToast("已移出白名单：\(appName)")
        } else {
            engine.addToWhitelist(appName)
            showToast("已加入白名单：\(appName)")
        }
        syncFromEngine()
    }

    func toggleVIP(_ appName: String) {
        if engine.config.isVIP(appName) {
            engine.removeFromVIP(appName)
            showToast("已移出核心应用：\(appName)")
        } else if engine.addToVIP(appName) {
            showToast("已设为核心应用：\(appName)")
        }
        syncFromEngine()
        refreshNow()
    }

    func addCustomVIP(_ rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if GuardConfig.systemCoreWhitelist.contains(trimmed) {
            showToast("\(trimmed) 已属系统底座，无需重复添加")
            return false
        }
        if engine.config.isVIP(trimmed) {
            showToast("\(trimmed) 已在核心应用列表中")
            return false
        }
        if engine.addToVIP(trimmed) {
            showToast("已添加核心应用：\(trimmed)")
            syncFromEngine()
            refreshNow()
            return true
        }
        return false
    }

    func removeVIP(_ appName: String) {
        engine.removeFromVIP(appName)
        showToast("已移出核心应用：\(appName)")
        syncFromEngine()
    }

    func resetDefaultVIP() {
        engine.resetDefaultVIPApps()
        showToast("已恢复默认核心应用列表")
        syncFromEngine()
    }

    func resumePid(_ pid: Int32, name: String) {
        engine.manualResumePid(pid)
        showToast("已恢复 \(name) (PID \(pid))")
        refreshNow()
    }

    func killPid(_ pid: Int32, name: String) {
        engine.killPidSafely(pid)
        confirmPortPid = nil
        showToast("已终止 \(name) (PID \(pid))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.refreshNow() }
    }

    func toggleMySQL() {
        let uid = String(getuid())
        let stopping = mysqlRunning
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            _ = SystemMetrics.runCommand("/bin/launchctl", [stopping ? "bootout" : "bootstrap", "gui/\(uid)", self.mysqlPlistPath])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                self.syncFromEngine()
                self.showToast(stopping ? "MySQL 已停止" : "MySQL 已启动")
            }
        }
    }

    func toggleRedis() {
        let uid = String(getuid())
        let stopping = redisRunning
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            _ = SystemMetrics.runCommand("/bin/launchctl", [stopping ? "bootout" : "bootstrap", "gui/\(uid)", self.redisPlistPath])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.syncFromEngine()
                self.showToast(stopping ? "Redis 已停止" : "Redis 已启动")
            }
        }
    }

    func openFile(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    /// 面板与菜单栏图标共用的唯一状态判定
    var panelState: PanelState {
        if isOffline { return .offline }
        if !guardEnabled { return .paused }
        let s = snapshot
        if s.pressure >= 4 || (s.pressure >= 2 && s.swapUsedMB >= 8192) { return .crit }
        if s.cpuSpeedLimit < 80 { return .thermal }
        if burstFrozenCount > 0 { return .burst }
        if s.pressure >= 2 || s.load1 >= 12 { return .warn }
        if dndMode { return .dnd }
        if s.uptimeSeconds < 240 { return .boot }
        return .normal
    }
}

// ============================================================
// UI 层：设计稿令牌与信息层级（动作全部调用 DashboardViewModel）
// ============================================================

enum WGColor {
    static let ok = Color(red: 0.204, green: 0.780, blue: 0.349)
    static let warn = Color(red: 1.0, green: 0.580, blue: 0.0)
    static let crit = Color(red: 1.0, green: 0.231, blue: 0.188)
    static let idle = Color.secondary
    static let accent = Color.accentColor
    static let burst = Color.purple

    static func forState(_ s: PanelState) -> Color {
        switch s {
        case .normal, .dnd, .boot: return ok
        case .warn, .thermal: return warn
        case .crit: return crit
        case .burst: return burst
        case .paused, .offline: return idle
        }
    }
}

enum PanelState: String {
    case normal, warn, crit, thermal, paused, dnd, boot, offline, burst

    var label: String {
        switch self {
        case .normal: return "运行中"
        case .warn: return "警告"
        case .crit: return "已拦截"
        case .thermal: return "热降频"
        case .paused: return "已暂停"
        case .dnd: return "勿扰中"
        case .boot: return "启动期"
        case .offline: return "无数据"
        case .burst: return "让路中"
        }
    }
}

enum PanelTab: Int, CaseIterable, Identifiable {
    case memory = 0, cpu, dev, settings

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .memory: return "内存"
        case .cpu: return "CPU"
        case .dev: return "开发"
        case .settings: return "设置"
        }
    }
}

extension Notification.Name {
    static let wgMoveFocus = Notification.Name("wgMoveFocus")
    static let wgToggleRow = Notification.Name("wgToggleRow")
    static let wgTabChanged = Notification.Name("wgTabChanged")
    static let wgSelectTab = Notification.Name("wgSelectTab")
}

private func fmtMB(_ mb: Int) -> String {
    mb >= 1024 ? String(format: "%.2f GB", Double(mb) / 1024.0) : "\(mb) MB"
}

private struct ShieldPulse: View {
    let size: CGFloat
    let color: Color

    var body: some View {
        let s = size / 24
        ZStack {
            Path { p in
                p.move(to: CGPoint(x: 12 * s, y: 2.6 * s))
                p.addLine(to: CGPoint(x: 4.2 * s, y: 5.8 * s))
                p.addLine(to: CGPoint(x: 4.2 * s, y: 11.5 * s))
                p.addCurve(to: CGPoint(x: 12 * s, y: 20.9 * s),
                           control1: CGPoint(x: 4.2 * s, y: 16.1 * s),
                           control2: CGPoint(x: 7.4 * s, y: 19.7 * s))
                p.addCurve(to: CGPoint(x: 19.8 * s, y: 11.5 * s),
                           control1: CGPoint(x: 16.6 * s, y: 19.7 * s),
                           control2: CGPoint(x: 19.8 * s, y: 16.1 * s))
                p.addLine(to: CGPoint(x: 19.8 * s, y: 5.8 * s))
                p.closeSubpath()
            }.stroke(color, lineWidth: 1.7 * s)
            Path { p in
                p.move(to: CGPoint(x: 7 * s, y: 12.4 * s))
                p.addLine(to: CGPoint(x: 9.3 * s, y: 12.4 * s))
                p.addLine(to: CGPoint(x: 10.7 * s, y: 9.2 * s))
                p.addLine(to: CGPoint(x: 12.8 * s, y: 14.8 * s))
                p.addLine(to: CGPoint(x: 14.2 * s, y: 12.4 * s))
                p.addLine(to: CGPoint(x: 17 * s, y: 12.4 * s))
            }.stroke(color, lineWidth: 1.7 * s)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct DashboardView: View {
    @ObservedObject var vm: DashboardViewModel
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedTab: PanelTab = .memory
    @State private var newVIPInput: String = ""
    @State private var memHistory: [Int] = []
    @State private var confirmID: String? = nil
    @State private var confirmTimer: Timer? = nil
    @State private var toastText: String? = nil
    @State private var toastUndo: (() -> Void)? = nil
    @State private var toastTimer: Timer? = nil
    @State private var hoveredID: String? = nil
    @State private var focusIndex: Int = 0
    @State private var keyboardFocused = false

    private var uptimeStr: String {
        let sec = vm.snapshot.uptimeSeconds
        return sec < 3600 ? "\(max(1, sec / 60)) 分钟" : String(format: "%.1f 小时", Double(sec) / 3600.0)
    }

    #if DEBUG_PREVIEW
    private var forceShowActions: Bool { CommandLine.arguments.contains("hover") }
    #else
    private var forceShowActions: Bool { false }
    #endif

    private var statusline: String {
        if vm.isOffline { return "引擎未响应 · 数据已陈旧" }
        let thermal = vm.snapshot.cpuSpeedLimit < 100 ? "降频 \(vm.snapshot.cpuSpeedLimit)%" : "未降频"
        return "已稳跑 \(uptimeStr) · 今日拦截 \(vm.todayInterceptCount) 次 · \(thermal)"
    }

    private func count(for tab: PanelTab) -> Int {
        switch tab {
        case .memory: return vm.topMemApps.count
        case .cpu: return vm.topCPUApps.count
        case .dev: return vm.devServices.count + vm.listeningPorts.count + (vm.hasMySQLPlist ? 1 : 0) + (vm.hasRedisPlist ? 1 : 0)
        case .settings: return vm.vipApps.count + vm.removableWhitelist.count
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            banner
            metricsCard
            Text(statusline)
                .font(.system(size: 11)).foregroundColor(.secondary).monospacedDigit()
                .padding(.horizontal, 12).padding(.top, 6)
            Divider().padding(.horizontal, 12)
            tabs
            listBody
            Divider().padding(.horizontal, 12)
            footer
        }
        .frame(width: 340)
        .overlay(alignment: .bottom) { toastOverlay }
        .onReceive(vm.$snapshot) { snap in
            memHistory.append(snap.memUsagePct)
            if memHistory.count > 120 { memHistory.removeFirst(memHistory.count - 120) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .wgMoveFocus)) { note in
            keyboardFocused = true
            focusIndex = max(0, min(listCount - 1, focusIndex + (note.object as? Int ?? 0)))
        }
        .onReceive(NotificationCenter.default.publisher(for: .wgToggleRow)) { _ in
            keyboardFocused = true
            if let id = visibleIDs[safe: focusIndex] { hoveredID = id }
        }
        .onReceive(NotificationCenter.default.publisher(for: .wgTabChanged)) { _ in
            focusIndex = 0
            keyboardFocused = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .wgSelectTab)) { note in
            if let raw = note.object as? Int, let tab = PanelTab(rawValue: raw) {
                selectedTab = tab
                focusIndex = 0
                keyboardFocused = false
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            ShieldPulse(size: 26, color: .accentColor)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("哮天犬").font(.system(size: 15, weight: .semibold))
                Text("v0.1.0 Beta").font(.system(size: 10, weight: .medium)).foregroundColor(.secondary)
                if vm.burstFrozenCount > 0 {
                    TagView(text: "让路 \(vm.burstFrozenCount)", color: WGColor.burst)
                }
            }
            Spacer()
            let state = vm.panelState
            HStack(spacing: 4) {
                Circle().fill(WGColor.forState(state)).frame(width: 6, height: 6)
                Text(state.label).font(.system(size: 11, weight: .medium))
            }
            .foregroundColor(WGColor.forState(state))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(WGColor.forState(state).opacity(0.12))
            .clipShape(Capsule())
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    // MARK: Banner（仅异常态）

    @ViewBuilder
    private var banner: some View {
        let state = vm.panelState
        switch state {
        case .crit:
            bannerRow(WGColor.crit, "已拦截高占用进程，内存压力危急", "日志") { vm.openFile(vm.engine.logPath) }
        case .warn:
            bannerRow(WGColor.warn, "Swap 已达 \(vm.snapshot.swapUsedMB) MB，接近冻结线", "日志") { vm.openFile(vm.engine.logPath) }
        case .thermal:
            bannerRow(WGColor.warn, "CPU 热降频至 \(vm.snapshot.cpuSpeedLimit)%，已降级后台重负载", nil) {}
        case .paused:
            bannerRow(WGColor.idle, "自动冻结保护已暂停，仅采集指标", "恢复") { vm.toggleGuard() }
        case .dnd:
            bannerRow(WGColor.idle, "勿扰模式已开启：弹窗与通知静默", "关闭") { vm.toggleDND() }
        case .boot:
            bannerRow(WGColor.idle, "开机保护期内不做自动冻结", nil) {}
        case .offline:
            bannerRow(WGColor.idle, "引擎无响应，数据已陈旧", "日志") { vm.openFile(vm.engine.logPath) }
        case .burst:
            bannerRow(WGColor.burst, "核心应用高负载，已暂冻 \(vm.burstFrozenCount) 个非核心应用让路", "解冻") { vm.unfreezeAllBurst() }
        case .normal:
            if let path = vm.crashArchivePath {
                bannerRow(WGColor.idle, "发现上次崩溃快照", "打开") { vm.openFile(path) }
            }
        }
    }

    @ViewBuilder
    private func bannerRow(_ color: Color, _ text: String, _ actionTitle: String?, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: color == WGColor.idle ? "info.circle" : "exclamationmark.triangle")
                .font(.system(size: 12))
            Text(text).font(.system(size: 11)).lineLimit(2)
            Spacer(minLength: 0)
            if let actionTitle {
                Button(action: action) { Text(actionTitle).font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain)
            }
        }
        .foregroundColor(color)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(color.opacity(0.10))
    }

    // MARK: 指标卡

    private var metricsCard: some View {
        let s = vm.snapshot
        let state = vm.panelState
        let offline = state == .offline
        return VStack(spacing: 8) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(Color.secondary.opacity(0.16), lineWidth: 6)
                    Circle().trim(from: 0, to: min(1, max(0, Double(offline ? 0 : s.memUsagePct) / 100.0)))
                        .stroke(WGColor.forState(state), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(offline ? "—" : "\(s.memUsagePct)%")
                        .font(.system(size: 17, weight: .semibold)).monospacedDigit()
                }
                .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(offline ? "内存压力 · 未知" : "内存压力 · \(s.pressure >= 4 ? "危急" : s.pressure >= 2 ? "警告" : "正常")")
                        .font(.system(size: 11)).foregroundColor(.secondary)
                    Text(offline ? "—" : String(format: "%.1f GB", s.memUsedGB))
                        .font(.system(size: 26, weight: .semibold)).monospacedDigit()
                    Text(offline ? "等待引擎响应" : "Swap \(String(format: "%.1f", Double(s.swapUsedMB) / 1024.0)) / \(String(format: "%.0f", Double(s.swapTotalMB) / 1024.0)) GB · 已用 \(s.memUsagePct)%")
                        .font(.system(size: 11)).foregroundColor(.secondary).monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            TrendChart(points: memHistory, tone: offline ? WGColor.idle : WGColor.forState(state))
            HStack(alignment: .top, spacing: 8) {
                VStack(spacing: 6) {
                    MetricCell(title: "CPU · 负载 \(String(format: "%.1f", s.load1))", value: offline ? "—" : "\(s.cpuUsagePct)%", unit: "", tone: s.load1 >= 12 ? WGColor.warn : .primary)
                    MetricCell(title: s.vmThrashPerSec >= 3000 ? "换页 \(s.vmThrashPerSec)/s" : "未换页", value: offline ? "—" : String(format: "%.1f", Double(s.swapUsedMB) / 1024.0), unit: "GB", tone: s.vmThrashPerSec >= 3000 ? WGColor.warn : .primary)
                }
                VStack(spacing: 6) {
                    MetricCell(title: s.cpuSpeedLimit < 100 ? "热降频中" : "未降频", value: offline ? "—" : "\(s.cpuSpeedLimit)%", unit: "", tone: s.cpuSpeedLimit < 80 ? WGColor.warn : .primary)
                    MetricCell(title: "今日拦截 \(vm.todayInterceptCount) 次", value: offline ? "—" : (s.uptimeSeconds < 3600 ? "\(max(1, s.uptimeSeconds / 60))" : String(format: "%.1f", Double(s.uptimeSeconds) / 3600.0)), unit: s.uptimeSeconds < 3600 ? "分钟" : "小时", tone: .primary)
                }
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12)
    }

    // MARK: Tabs

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(PanelTab.allCases) { tab in
                Button {
                    selectedTab = tab
                    NotificationCenter.default.post(name: .wgTabChanged, object: nil)
                } label: {
                    HStack(spacing: 3) {
                        Text(tab.title).font(.system(size: 12, weight: selectedTab == tab ? .semibold : .regular))
                        Text("\(count(for: tab))").font(.system(size: 10)).monospacedDigit().foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(selectedTab == tab ? Color.accentColor.opacity(0.12) : Color.clear)
                    .foregroundColor(selectedTab == tab ? Color.accentColor : Color.secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(tab.rawValue + 1)")), modifiers: .command)
            }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    // MARK: 列表

    private var listCount: Int { visibleIDs.count }

    private var visibleIDs: [String] {
        switch selectedTab {
        case .memory: return vm.frozenProcs.map { "frozen-\($0.pid)" } + vm.topMemApps.map(\.appName)
        case .cpu: return vm.frozenProcs.map { "frozen-\($0.pid)" } + vm.topCPUApps.map(\.appName)
        case .dev: return vm.devServices.map { "svc-\($0.pid)" } + vm.listeningPorts.map { "port-\($0.port)" }
        case .settings: return vm.vipApps + vm.removableWhitelist
        }
    }

    private var listContent: some View {
        VStack(spacing: 0) {
            switch selectedTab {
            case .memory: appRows(apps: vm.topMemApps, isCPU: false)
            case .cpu: appRows(apps: vm.topCPUApps, isCPU: true)
            case .dev: devRows
            case .settings: settingsRows
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    @ViewBuilder
    private var listBody: some View {
        #if DEBUG_PREVIEW
        listContent.frame(height: 164, alignment: .top).clipped()
        #else
        ScrollView { listContent }.frame(height: 164)
        #endif
    }

    @ViewBuilder
    private func appRows(apps: [AppGroupMem], isCPU: Bool) -> some View {
        let maxMB = max(1, apps.map(\.totalMB).max() ?? 1)
        if !vm.frozenProcs.isEmpty {
            SectionRow(title: "已冻结进程 · 恢复或杀死")
            ForEach(vm.frozenProcs.prefix(3), id: \.pid) { proc in
                let frozenID = "frozen-\(proc.pid)"
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("❄️ \(proc.groupName)").font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Text("PID \(proc.pid) · \(proc.rssMB) MB · 已暂停").font(.system(size: 11)).foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        IconButton(systemName: "play.fill", title: "恢复运行", tint: WGColor.ok) { vm.resumePid(proc.pid, name: proc.groupName) }
                        IconButton(systemName: "power", title: "彻底杀死", tint: WGColor.crit) { requestConfirm(frozenID) }
                    }
                    .frame(height: 44).padding(.horizontal, 4)
                    if confirmID == frozenID {
                        ConfirmBar(text: "杀死 \(proc.groupName)（PID \(proc.pid)）？", confirm: {
                            clearConfirm(); vm.killPid(proc.pid, name: proc.groupName)
                        }, cancel: clearConfirm)
                    }
                }
            }
            Divider().frame(height: 12)
        }
        ForEach(Array(apps.enumerated()), id: \.element.appName) { index, app in
            let id = app.appName
            let isSys = GuardConfig.systemCoreWhitelist.contains(id)
            let isVIP = vm.engine.config.isVIP(id)
            let isWL = !isSys && !isVIP && vm.removableWhitelist.contains(id)
            let isThrottled = vm.engine.isAppThrottled(id)
            let isBurst = vm.engine.isAppBurstFrozen(id)
            let frozen = app.hasFrozen
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(id).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            if frozen { TagView(text: "已冻结", color: .accentColor) }
                            if isVIP { TagView(text: "核心", color: WGColor.ok) }
                            if isSys { TagView(text: "系统", color: WGColor.idle) }
                            if isWL { TagView(text: "白", color: WGColor.idle) }
                            if isBurst { TagView(text: "让路", color: WGColor.burst) }
                            if isThrottled { TagView(text: "低优", color: .teal) }
                        }
                        Text(appSub(app: app, isCPU: isCPU)).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    let showActions = !isSys && (isHovered(id) || forceShowActions)
                    ZStack(alignment: .trailing) {
                        HStack(spacing: 8) {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.secondary.opacity(0.12))
                                    Capsule().fill(frozen ? Color.accentColor : isBurst ? WGColor.burst : app.totalCPU > 100 ? WGColor.warn : WGColor.idle)
                                        .frame(width: max(2, geo.size.width * CGFloat(app.totalMB) / CGFloat(maxMB)))
                                }
                            }
                            .frame(width: 52, height: 4)
                            Text(fmtMB(app.totalMB)).font(.system(size: 11)).monospacedDigit()
                                .foregroundColor(frozen ? Color.accentColor : Color.primary)
                                .frame(width: 58, alignment: .trailing)
                        }
                        .opacity(showActions ? 0 : 1)

                        if !isSys {
                            HStack(spacing: 2) {
                                IconButton(systemName: frozen ? "play.fill" : "snowflake", title: frozen ? "整组恢复" : "整组冻结",
                                           tint: frozen ? WGColor.ok : Color.secondary) { frozen ? vm.resumeGroup(app) : freezeWithUndo(app) }
                                IconButton(systemName: "arrow.down.circle", title: "整组降级", tint: Color.secondary) { vm.reniceGroup(app) }
                                IconButton(systemName: isVIP ? "star.fill" : "star", title: isVIP ? "移出核心应用" : "设为核心应用", tint: isVIP ? WGColor.ok : Color.secondary) {
                                    vm.toggleVIP(id)
                                }
                                IconButton(systemName: "xmark.circle", title: "退出整组", tint: WGColor.crit) { requestConfirm(id) }
                            }
                            .opacity(showActions ? 1 : 0)
                            .allowsHitTesting(showActions)
                        }
                    }
                    .frame(minWidth: 118, alignment: .trailing)
                }
                .frame(height: 44)
                if confirmID == id {
                    ConfirmBar(text: "确认退出 \(id)（\(app.procCount) 进程）？", confirm: {
                        clearConfirm()
                        vm.killGroup(app)
                    }, cancel: clearConfirm)
                }
            }
            .padding(.horizontal, 4)
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .background(isHovered(id) ? Color.accentColor.opacity(0.10) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .stroke(
                    keyboardFocused && focusIndex == index
                        ? Color.accentColor
                        : (isHovered(id) ? Color.accentColor.opacity(0.32) : Color.clear),
                    lineWidth: keyboardFocused && focusIndex == index ? 2 : 1
                ))
            .onHover { hovering in hoveredID = hovering ? id : (hoveredID == id ? nil : hoveredID) }
        }
    }

    private func appSub(app: AppGroupMem, isCPU: Bool) -> String {
        let mem = fmtMB(app.totalMB)
        let cpu = String(format: "%.0f%%", app.totalCPU)
        let io = app.totalDiskIOMBps >= 1.0 ? String(format: " · IO %.1fM/s", app.totalDiskIOMBps) : ""
        return isCPU ? "CPU \(cpu) · 内存 \(mem) · \(app.procCount) 进程\(io)"
                     : "内存 \(mem) · CPU \(cpu) · \(app.procCount) 进程\(io)"
    }

    @ViewBuilder
    private var devRows: some View {
        if vm.hasMySQLPlist || vm.hasRedisPlist {
            HStack(spacing: 8) {
                if vm.hasMySQLPlist { dbCard(name: "MySQL :3306", running: vm.mysqlRunning) { vm.toggleMySQL() } }
                if vm.hasRedisPlist { dbCard(name: "Redis :6379", running: vm.redisRunning) { vm.toggleRedis() } }
            }
        }
        SectionRow(title: "开发服务 (\(vm.devServices.count))")
        ForEach(vm.devServices.prefix(8), id: \.pid) { svc in
            let id = "svc-\(svc.pid)"
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(svc.groupName).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text("\(svc.rssMB) MB · PID \(svc.pid)").font(.system(size: 11)).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                IconButton(systemName: "power", title: "停止服务", tint: WGColor.crit) { requestConfirm(id) }
            }
            .frame(height: 44).padding(.horizontal, 4)
            if confirmID == id {
                ConfirmBar(text: "确认停止 \(svc.groupName)？", confirm: {
                    clearConfirm(); vm.killPid(svc.pid, name: svc.groupName)
                }, cancel: clearConfirm)
            }
        }
        SectionRow(title: "监听端口 (\(vm.listeningPorts.count))")
        ForEach(vm.listeningPorts.prefix(12), id: \.port) { port in
            let id = "port-\(port.port)"
            HStack(spacing: 8) {
                Text(":\(port.port)").font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundColor(.accentColor).frame(width: 48, alignment: .leading)
                Text("\(port.processName) · PID \(port.pid)").font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
                Spacer()
                IconButton(systemName: "power", title: "释放端口", tint: WGColor.crit) { requestConfirm(id) }
            }
            .frame(height: 44).padding(.horizontal, 4)
            if confirmID == id {
                ConfirmBar(text: "释放 :\(port.port)（结束 PID \(port.pid)）？", confirm: {
                    clearConfirm(); vm.killPid(port.pid, name: port.processName)
                }, cancel: clearConfirm)
            }
        }
        HStack {
            Button("⚡ 一键开发减负") { vm.oneClickReduce() }
                .font(.system(size: 11)).foregroundColor(Color.accentColor).buttonStyle(.plain)
            Spacer()
        }.frame(height: 32).padding(.horizontal, 4)
    }

    @ViewBuilder
    private var settingsRows: some View {
        SectionRow(title: "核心应用 · 永不降级 (\(vm.vipApps.count))")
        ForEach(vm.vipApps, id: \.self) { name in
            HStack(spacing: 8) {
                Image(systemName: "star.fill").font(.system(size: 11)).foregroundColor(WGColor.ok)
                Text(name).font(.system(size: 13)).lineLimit(1)
                Spacer()
                IconButton(systemName: "xmark.circle", title: "移出核心应用", tint: WGColor.crit) { vm.removeVIP(name) }
            }.frame(height: 40).padding(.horizontal, 4)
        }
        HStack(spacing: 6) {
            TextField("添加应用或进程名", text: $newVIPInput)
                .textFieldStyle(.plain).font(.system(size: 11))
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .onSubmit { if vm.addCustomVIP(newVIPInput) { newVIPInput = "" } }
            Button("加入") { if vm.addCustomVIP(newVIPInput) { newVIPInput = "" } }
                .font(.system(size: 11)).buttonStyle(.plain).foregroundColor(Color.accentColor)
        }.frame(height: 36).padding(.horizontal, 4)
        SectionRow(title: "免冻结白名单 (\(vm.removableWhitelist.count))")
        ForEach(vm.removableWhitelist, id: \.self) { name in
            HStack(spacing: 8) {
                Image(systemName: "shield.fill").font(.system(size: 11)).foregroundColor(.secondary)
                Text(name).font(.system(size: 13)).lineLimit(1)
                Spacer()
                IconButton(systemName: "xmark.circle", title: "移出白名单", tint: WGColor.crit) { vm.toggleWhitelist(name) }
            }.frame(height: 40).padding(.horizontal, 4)
        }
        SectionRow(title: "日志与配置")
        ForEach([("doc.text", "守护运行日志", vm.engine.logPath),
                 ("waveform.path.ecg", "黑匣子滚动快照", vm.engine.blackbox.ringPath),
                 ("slider.horizontal.3", "配置文件 config.json", GuardConfig.configPath)], id: \.1) { item in
            Button { vm.openFile(item.2) } label: {
                HStack(spacing: 8) {
                    Image(systemName: item.0).font(.system(size: 11)).foregroundColor(.secondary).frame(width: 18)
                    Text(item.1).font(.system(size: 12))
                    Spacer()
                    Image(systemName: "arrow.up.right.square").font(.system(size: 10)).foregroundColor(.secondary)
                }.frame(height: 36).padding(.horizontal, 4)
            }.buttonStyle(.plain)
        }
    }

    private func dbCard(name: String, running: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Circle().fill(running ? WGColor.ok : WGColor.idle).frame(width: 6, height: 6)
            Text(name).font(.system(size: 11)).lineLimit(1)
            Spacer()
            Button(running ? "停止" : "启动", action: action)
                .font(.system(size: 11)).buttonStyle(.plain).foregroundColor(running ? WGColor.crit : Color.accentColor)
        }
        .frame(height: 36).padding(.horizontal, 8)
        .background(Color.secondary.opacity(0.06)).clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                FooterToggle(title: "保护", on: vm.guardEnabled) { vm.toggleGuard() }
                FooterToggle(title: "降级", on: vm.bgAutoThrottle) { vm.toggleBgThrottle() }
                FooterToggle(title: "让路", on: vm.burstFreezeEnabled) { vm.toggleBurstFreeze() }
                FooterToggle(title: "保活", on: vm.acKeepalive && vm.isCaffeinateRunning) { vm.toggleKeepalive() }
                FooterToggle(title: "勿扰", on: vm.dndMode) { vm.toggleDND() }
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                GitHubIconButton(urlString: "https://github.com/msunh-dev", buttonSize: 22)
                IconButton(systemName: "arrow.clockwise", title: "立即刷新", tint: Color.secondary, buttonSize: 22) { vm.refreshNow() }
                IconButton(systemName: "power", title: "退出", tint: Color.secondary, buttonSize: 22) { vm.quitApp() }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    // MARK: Toast / Confirm

    private var toastOverlay: some View {
        Group {
            if let text = toastText {
                HStack(spacing: 8) {
                    Text(text).font(.system(size: 12)).foregroundColor(.white)
                    Spacer(minLength: 0)
                    if toastUndo != nil {
                        Button("撤销") { undoToast() }
                            .font(.system(size: 12, weight: .semibold)).foregroundColor(.white).buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Color.black.opacity(0.86))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 12).padding(.bottom, 44)
            }
        }
    }

    private func freezeWithUndo(_ app: AppGroupMem) {
        vm.freezeGroup(app)
        showToast("已冻结 \(app.appName)", undo: { self.vm.resumeGroup(app) })
    }

    private func showToast(_ text: String, undo: (() -> Void)? = nil) {
        toastText = text
        toastUndo = undo
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: false) { _ in
            self.toastText = nil
            self.toastUndo = nil
        }
    }

    private func undoToast() {
        toastUndo?()
        toastUndo = nil
        toastTimer?.invalidate()
        toastText = nil
    }

    private func requestConfirm(_ id: String) {
        confirmID = id
        confirmTimer?.invalidate()
        confirmTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { _ in
            self.confirmID = nil
        }
    }

    private func clearConfirm() {
        confirmID = nil
        confirmTimer?.invalidate()
        confirmTimer = nil
    }

    private func isHovered(_ id: String) -> Bool { hoveredID == id }
}

// MARK: - 小组件

private struct TagView: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.system(size: 10, weight: .medium)).foregroundColor(color)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(color.opacity(0.12)).clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

private struct SectionRow: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 22)
    }
}

private struct IconButton: View {
    let systemName: String
    let title: String
    let tint: Color
    var buttonSize: CGFloat = 26
    let action: () -> Void
    @State private var isHover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName).font(.system(size: 11, weight: .medium))
                .frame(width: buttonSize, height: buttonSize).foregroundStyle(tint)
                .background(isHover ? Color.primary.opacity(0.10) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHover = $0 }
        .help(title).accessibilityLabel(title)
    }
}

private struct GitHubIconButton: View {
    let urlString: String
    var buttonSize: CGFloat = 26
    @State private var isHover = false

    var body: some View {
        Button {
            if let url = URL(string: urlString) {
                NSWorkspace.shared.open(url)
            }
        } label: {
            GitHubMark()
                .fill(Color.secondary)
                .frame(width: 12, height: 12)
                .frame(width: buttonSize, height: buttonSize)
                .background(isHover ? Color.primary.opacity(0.10) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHover = $0 }
        .help("GitHub")
        .accessibilityLabel("GitHub")
    }
}

private struct GitHubMark: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 16.0
        let sy = rect.height / 16.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        var p = Path()
        p.move(to: pt(8, 0.2))
        p.addCurve(to: pt(0, 8.2), control1: pt(3.58, 0.2), control2: pt(0, 3.78))
        p.addCurve(to: pt(5.47, 15.79), control1: pt(0, 11.74), control2: pt(2.29, 14.73))
        p.addCurve(to: pt(6.13, 15.27), control1: pt(5.87, 15.86), control2: pt(6.02, 15.62))
        p.addLine(to: pt(6.13, 13.73))
        p.addCurve(to: pt(3.26, 12.69), control1: pt(3.91, 14.21), control2: pt(3.44, 12.79))
        p.addCurve(to: pt(2.38, 11.54), control1: pt(2.9, 11.77), control2: pt(2.38, 11.53))
        p.addCurve(to: pt(3.67, 12.24), control1: pt(3.1, 11.05), control2: pt(3.45, 11.54))
        p.addCurve(to: pt(6.18, 12.92), control1: pt(4.42, 13.52), control2: pt(5.63, 13.15))
        p.addCurve(to: pt(6.65, 11.86), control1: pt(6.25, 12.38), control2: pt(6.47, 12.01))
        p.addCurve(to: pt(2.99, 7.89), control1: pt(4.87, 11.66), control2: pt(2.99, 10.97))
        p.addCurve(to: pt(3.81, 5.68), control1: pt(2.99, 7.01), control2: pt(3.3, 6.29))
        p.addCurve(to: pt(3.89, 3.5), control1: pt(3.73, 5.48), control2: pt(3.45, 4.66))
        p.addCurve(to: pt(6.09, 4.33), control1: pt(4.56, 3.29), control2: pt(6.09, 4.33))
        p.addCurve(to: pt(9.91, 4.33), control1: pt(7.37, 3.98), control2: pt(8.63, 3.98))
        p.addCurve(to: pt(12.11, 3.5), control1: pt(11.44, 3.29), control2: pt(12.11, 3.5))
        p.addCurve(to: pt(12.19, 5.68), control1: pt(12.55, 4.66), control2: pt(12.27, 5.48))
        p.addCurve(to: pt(13.01, 7.89), control1: pt(12.7, 6.29), control2: pt(13.01, 7.01))
        p.addCurve(to: pt(9.35, 11.85), control1: pt(13.01, 10.98), control2: pt(11.13, 11.65))
        p.addCurve(to: pt(9.88, 13.34), control1: pt(9.65, 12.11), control2: pt(9.88, 12.62))
        p.addLine(to: pt(9.88, 15.27))
        p.addCurve(to: pt(10.54, 15.79), control1: pt(9.88, 15.62), control2: pt(10.14, 15.87))
        p.addCurve(to: pt(16, 8.2), control1: pt(13.71, 14.73), control2: pt(16, 11.74))
        p.addCurve(to: pt(8, 0.2), control1: pt(16, 3.78), control2: pt(12.42, 0.2))
        p.closeSubpath()
        return p
    }
}

private struct FooterToggle: View {
    let title: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 2) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11))
                    .foregroundColor(on ? Color.accentColor : Color.secondary)
                Text(title)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain).accessibilityLabel("\(title)：\(on ? "开启" : "关闭")")
    }
}

private struct ConfirmBar: View {
    let text: String
    let confirm: () -> Void
    let cancel: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Text(text).font(.system(size: 11)).foregroundColor(WGColor.crit).lineLimit(1)
            Spacer(minLength: 0)
            Button("取消", action: cancel).font(.system(size: 11)).buttonStyle(.plain)
            Button("确认", action: confirm).font(.system(size: 11, weight: .semibold)).foregroundColor(WGColor.crit).buttonStyle(.plain)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(WGColor.crit.opacity(0.08)).clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

private struct MetricCell: View {
    let title: String
    let value: String
    let unit: String
    let tone: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.system(size: 17, weight: .semibold)).monospacedDigit().foregroundColor(tone)
                if !unit.isEmpty { Text(unit).font(.system(size: 11)).foregroundColor(.secondary) }
            }
            Text(title).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TrendChart: View {
    let points: [Int]
    let tone: Color
    var body: some View {
        Group {
            if points.count < 2 {
                Text("采集中…").font(.system(size: 11)).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geo in
                    TrendPaths(points: points, width: geo.size.width, height: geo.size.height, tone: tone)
                }
            }
        }
        .frame(height: 44).accessibilityLabel("内存趋势")
    }
}

private struct TrendPaths: View {
    let points: [Int]
    let width: CGFloat
    let height: CGFloat
    let tone: Color
    private var coordinates: [CGPoint] {
        let step = width / CGFloat(points.count - 1)
        return points.enumerated().map { i, v in
            CGPoint(x: CGFloat(i) * step, y: height - 2 - CGFloat(v) / 100.0 * (height - 6))
        }
    }
    private var linePath: Path {
        var path = Path()
        for (i, p) in coordinates.enumerated() { i == 0 ? path.move(to: p) : path.addLine(to: p) }
        return path
    }
    private var areaPath: Path {
        var path = linePath
        path.addLine(to: CGPoint(x: width, y: height))
        path.addLine(to: CGPoint(x: 0, y: height))
        path.closeSubpath()
        return path
    }
    var body: some View {
        ZStack {
            areaPath.fill(tone.opacity(0.12))
            linePath.stroke(tone, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

#if DEBUG_PREVIEW
extension DashboardViewModel {
    func loadMock(_ state: String) {
        let base = SystemSnapshot(
            pressure: 1, load1: 3.2, cpuUsagePct: 47,
            memUsedGB: 10.5, memTotalGB: 16, memUsagePct: 66, vmThrashPerSec: 12,
            swapUsedMB: 2764, swapTotalMB: 4096,
            uptimeSeconds: 11520, bootEpoch: 0, isACPower: true, cpuSpeedLimit: 100
        )
        switch state {
        case "warn":
            snapshot = SystemSnapshot(pressure: 2, load1: 11.2, cpuUsagePct: 78, memUsedGB: 13.8, memTotalGB: 16, memUsagePct: 86, vmThrashPerSec: 4200, swapUsedMB: 6246, swapTotalMB: 8192, uptimeSeconds: 11520, bootEpoch: 0, isACPower: true, cpuSpeedLimit: 100)
        case "crit":
            snapshot = SystemSnapshot(pressure: 4, load1: 19.6, cpuUsagePct: 94, memUsedGB: 15.2, memTotalGB: 16, memUsagePct: 95, vmThrashPerSec: 18000, swapUsedMB: 9114, swapTotalMB: 12288, uptimeSeconds: 11520, bootEpoch: 0, isACPower: true, cpuSpeedLimit: 88)
        case "thermal":
            snapshot = SystemSnapshot(pressure: 1, load1: 8.8, cpuUsagePct: 66, memUsedGB: 11.4, memTotalGB: 16, memUsagePct: 71, vmThrashPerSec: 40, swapUsedMB: 3174, swapTotalMB: 4096, uptimeSeconds: 11520, bootEpoch: 0, isACPower: true, cpuSpeedLimit: 68)
        case "paused":
            snapshot = base; guardEnabled = false
        case "dnd":
            snapshot = base; dndMode = true
        case "boot":
            snapshot = SystemSnapshot(pressure: 1, load1: 14.2, cpuUsagePct: 82, memUsedGB: 8.3, memTotalGB: 16, memUsagePct: 52, vmThrashPerSec: 0, swapUsedMB: 410, swapTotalMB: 4096, uptimeSeconds: 30, bootEpoch: 0, isACPower: true, cpuSpeedLimit: 100)
        case "burst":
            snapshot = base; burstFrozenCount = 2; burstFrozenApps = ["node", "Spotify"]
        case "offline":
            snapshot = base; isOffline = true
        default:
            snapshot = base
        }
        topMemApps = [
            AppGroupMem(appName: "Google Chrome", totalMB: 2918, totalCPU: 12, totalDiskIOMBps: 0.4, procCount: 39, pids: [1001], hasFrozen: false, hasActive: true),
            AppGroupMem(appName: "node", totalMB: 2298, totalCPU: 165, totalDiskIOMBps: 2.1, procCount: 16, pids: [1002], hasFrozen: false, hasActive: true),
            AppGroupMem(appName: "CodeBuddy CN", totalMB: 1946, totalCPU: 9, totalDiskIOMBps: 0.2, procCount: 30, pids: [1003], hasFrozen: false, hasActive: true),
            AppGroupMem(appName: "Slack", totalMB: 1033, totalCPU: 4, totalDiskIOMBps: 0.1, procCount: 16, pids: [1004], hasFrozen: false, hasActive: true),
            AppGroupMem(appName: "WindowServer", totalMB: 412, totalCPU: 8, totalDiskIOMBps: 0, procCount: 2, pids: [1005], hasFrozen: false, hasActive: true)
        ]
        topCPUApps = topMemApps
        frozenProcs = state == "crit" ? [ProcInfo(pid: 41822, ppid: 1, stat: "T", cpu: 165, rssMB: 2298, footprintMB: 2400, diskIOMBps: 0, name: "node", fullCmd: "node", groupName: "node")] : []
        devServices = [
            ProcInfo(pid: 41822, ppid: 1, stat: "S", cpu: 12, rssMB: 412, footprintMB: 420, diskIOMBps: 0, name: "node", fullCmd: "vite dev", groupName: "vite dev"),
            ProcInfo(pid: 41903, ppid: 1, stat: "S", cpu: 3, rssMB: 388, footprintMB: 390, diskIOMBps: 0, name: "node", fullCmd: "vue-tsc --watch", groupName: "vue-tsc --watch")
        ]
        listeningPorts = [
            ListeningPort(port: "5173", pid: 41822, processName: "node"),
            ListeningPort(port: "3000", pid: 41903, processName: "node"),
            ListeningPort(port: "3306", pid: 1204, processName: "mysqld")
        ]
        engine.config.vipApps = ["node", "python3", "docker"]
        vipApps = engine.config.vipApps
        removableWhitelist = ["Google Chrome", "Slack"]
        todayInterceptCount = state == "crit" ? 7 : 4
        hasMySQLPlist = true; mysqlRunning = true
        hasRedisPlist = true; redisRunning = false
        isCaffeinateRunning = true
    }
}
#endif

#if DEBUG_PREVIEW
extension DashboardView {
    init(vm: DashboardViewModel, previewTab: PanelTab, previewConfirm: String? = nil,
         previewToast: String? = nil, previewHistory: [Int]? = nil) {
        self.init(vm: vm)
        _selectedTab = State(initialValue: previewTab)
        if let c = previewConfirm { _confirmID = State(initialValue: c) }
        if let t = previewToast { _toastText = State(initialValue: t) }
        if let h = previewHistory { _memHistory = State(initialValue: h) }
    }
}
#endif
