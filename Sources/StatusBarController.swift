import Cocoa
import SwiftUI
import QuartzCore

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class StatusBarController: NSObject, NSWindowDelegate {
    private let panel: FloatingPanel
    private let hostingView: NSHostingView<DashboardView>
    private let visualEffect: NSVisualEffectView
    private let borderLayer = CAShapeLayer()
    private let panelWidth: CGFloat = 340
    private let cornerRadius: CGFloat = 12

    private let statusItem: NSStatusItem
    private let viewModel: DashboardViewModel
    private var rightMenu: NSMenu!
    private var localRightMouseMonitor: Any?
    private var globalClickMonitor: Any?
    private var keyMonitor: Any?
    private var offlineTimer: Timer?

    private var lastDataTime = Date()
    private var committedState: PanelState = .normal
    private var pendingState: PanelState = .normal
    private var pendingHits = 0
    private var lastChange = Date.distantPast

    var onOpenChanged: ((Bool) -> Void)?

    var isShown: Bool { panel.isVisible }

    init(viewModel: DashboardViewModel) {
        self.viewModel = viewModel
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        let initialSize = NSSize(width: 340, height: 530)
        let p = FloatingPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isMovable = false
        self.panel = p

        let vfx = NSVisualEffectView(frame: NSRect(origin: .zero, size: initialSize))
        vfx.material = .popover
        vfx.state = .active
        vfx.blendingMode = .behindWindow
        vfx.wantsLayer = true
        vfx.maskImage = Self.makeRoundedMaskImage(cornerRadius: 12)
        self.visualEffect = vfx

        let hosting = NSHostingView(rootView: DashboardView(vm: viewModel))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        vfx.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: vfx.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: vfx.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: vfx.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: vfx.bottomAnchor)
        ])
        self.hostingView = hosting

        super.init()

        p.delegate = self
        p.contentView = vfx

        borderLayer.fillColor = NSColor.clear.cgColor
        borderLayer.lineWidth = 1.0
        vfx.layer?.addSublayer(borderLayer)

        statusItem.button?.wantsLayer = true
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

        buildRightMenu()
        installMonitors()

        offlineTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let stale = Date().timeIntervalSince(self.lastDataTime) > 15
            self.viewModel.isOffline = stale
            self.applyIcon(state: self.viewModel.panelState, force: stale)
        }
        applyIcon(state: .normal, force: true)
    }

    deinit {
        if let localRightMouseMonitor { NSEvent.removeMonitor(localRightMouseMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        offlineTimer?.invalidate()
    }

    /// 9-slice 圆角遮罩：macOS NSVisualEffectView 官方标准圆角裁切，杜绝四角毛玻璃溢出
    private static func makeRoundedMaskImage(cornerRadius r: CGFloat) -> NSImage {
        let edge = 2 * r + 2
        let size = NSSize(width: edge, height: edge)
        let img = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        img.resizingMode = .stretch
        return img
    }

    private func updateBorderPath(for size: NSSize) {
        let rect = NSRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
        borderLayer.frame = NSRect(origin: .zero, size: size)
        borderLayer.path = CGPath(roundedRect: rect, cornerWidth: cornerRadius - 0.5, cornerHeight: cornerRadius - 0.5, transform: nil)
        borderLayer.strokeColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
    }

    private func currentPanelSize() -> NSSize {
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let h = max(420, min(680, ceil(fitting.height)))
        return NSSize(width: panelWidth, height: h)
    }

    func refresh() {
        lastDataTime = Date()
        applyIcon(state: viewModel.panelState, force: false)
        if panel.isVisible, let button = statusItem.button {
            let targetSize = currentPanelSize()
            if abs(panel.frame.height - targetSize.height) >= 2 {
                let origin = computePanelOrigin(relativeTo: button, size: targetSize)
                panel.setFrame(NSRect(origin: origin, size: targetSize), display: true)
                updateBorderPath(for: targetSize)
                panel.invalidateShadow()
            }
        }
    }

    func closePopover() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        statusItem.button?.isHighlighted = false
        onOpenChanged?(false)
    }

    func windowDidResignKey(_ notification: Notification) {
        closePopover()
    }

    private func computePanelOrigin(relativeTo button: NSStatusBarButton, size: NSSize) -> NSPoint {
        let buttonWindowFrame = button.window?.frame ?? .zero
        let screen = button.window?.screen
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let screen else {
            return NSPoint(x: buttonWindowFrame.midX - size.width / 2, y: buttonWindowFrame.minY - size.height - 6)
        }

        let screenFrame = screen.frame
        let visibleFrame = screen.visibleFrame
        let margin: CGFloat = 8

        var x = buttonWindowFrame.midX - size.width / 2
        x = max(visibleFrame.minX + margin, min(x, visibleFrame.maxX - size.width - margin))

        // 垂直定位：独立于菜单栏自动隐藏动画，锚定在屏幕顶部安全区下方，避免菜单栏收起时面板跟着上移裁切
        let menuBarHeight = max(24, screenFrame.maxY - visibleFrame.maxY)
        let safeTop = screenFrame.maxY - menuBarHeight - 6
        let anchoredTop: CGFloat
        if buttonWindowFrame.minY > 0 && buttonWindowFrame.minY <= screenFrame.maxY - 18 {
            anchoredTop = min(buttonWindowFrame.minY - 6, safeTop)
        } else {
            anchoredTop = safeTop
        }

        let maxOriginY = screenFrame.maxY - size.height - 28
        let minOriginY = visibleFrame.minY + margin
        let y = max(minOriginY, min(anchoredTop - size.height, maxOriginY))
        return NSPoint(x: round(x), y: round(y))
    }

    @objc private func togglePopover() {
        if panel.isVisible {
            closePopover()
        } else {
            rightMenu?.cancelTracking()
            guard let button = statusItem.button else { return }
            let size = currentPanelSize()
            let origin = computePanelOrigin(relativeTo: button, size: size)
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            updateBorderPath(for: size)
            panel.invalidateShadow()
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            button.isHighlighted = true
            onOpenChanged?(true)
        }
    }

    private func buildRightMenu() {
        rightMenu = NSMenu()
        let guardItem = NSMenuItem(title: "", action: #selector(menuGuard), keyEquivalent: "")
        guardItem.target = self
        let dndItem = NSMenuItem(title: "", action: #selector(menuDND), keyEquivalent: "")
        dndItem.target = self
        let configItem = NSMenuItem(title: "打开配置…", action: #selector(menuConfig), keyEquivalent: ",")
        configItem.target = self
        let quitItem = NSMenuItem(title: "退出 哮天犬", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        rightMenu.items = [guardItem, dndItem, NSMenuItem.separator(), configItem, quitItem]
    }

    private func syncRightMenu() {
        guard let items = rightMenu?.items, items.count >= 5 else { return }
        items[0].title = viewModel.guardEnabled ? "暂停自动冻结保护" : "恢复自动冻结保护"
        items[1].title = viewModel.dndMode ? "关闭勿扰模式" : "开启勿扰模式"
    }

    @objc private func menuGuard() { viewModel.toggleGuard() }
    @objc private func menuDND() { viewModel.toggleDND() }
    @objc private func menuConfig() { viewModel.openFile(GuardConfig.configPath) }
    @objc private func menuQuit() { viewModel.quitApp() }

    private func installMonitors() {
        localRightMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard let self,
                  let button = self.statusItem.button,
                  event.window === button.window else { return event }
            self.closePopover()
            self.syncRightMenu()
            self.rightMenu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            return nil
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            let loc = NSEvent.mouseLocation
            if !self.panel.frame.contains(loc) {
                if let btnWin = self.statusItem.button?.window, btnWin.frame.contains(loc) {
                    return
                }
                self.closePopover()
            }
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            if event.keyCode == 53 {
                self.closePopover()
                return nil
            }
            if event.modifierFlags.contains(.command),
               let chars = event.characters,
               let number = Int(chars),
               (1...4).contains(number) {
                NotificationCenter.default.post(name: .wgSelectTab, object: number - 1)
                return nil
            }
            switch event.keyCode {
            case 125:
                NotificationCenter.default.post(name: .wgMoveFocus, object: 1)
                return nil
            case 126:
                NotificationCenter.default.post(name: .wgMoveFocus, object: -1)
                return nil
            case 49:
                NotificationCenter.default.post(name: .wgToggleRow, object: nil)
                return nil
            default:
                return event
            }
        }
    }

    // MARK: - 1:1 还原设计稿 24x24 矢量菜单栏图标

    private func applyIcon(state: PanelState, force: Bool) {
        if force {
            commit(state)
        } else if state == committedState {
            applyTitleAndAlpha(state)
        } else if [.paused, .crit, .offline].contains(state) || [.paused, .crit, .offline].contains(committedState) {
            commit(state)
        } else if state == pendingState {
            pendingHits += 1
            if pendingHits >= 2 && Date().timeIntervalSince(lastChange) >= 0.3 { commit(state) }
        } else {
            pendingState = state
            pendingHits = 1
        }
    }

    private func commit(_ state: PanelState) {
        committedState = state
        pendingState = state
        pendingHits = 0
        lastChange = Date()
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.15
        statusItem.button?.layer?.add(fade, forKey: "wgIconFade")
        applyTitleAndAlpha(state)
        statusItem.button?.image = Self.renderDesignIcon(for: state, size: 17)
        syncRightMenu()
    }

    private static func makeShieldPath(scale s: CGFloat) -> NSBezierPath {
        // 设计稿 SHIELD: M12 2.6 4.2 5.8v5.7c0 4.6 3.2 8.2 7.8 9.4 4.6-1.2 7.8-4.8 7.8-9.4V5.8z
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 12 * s, y: 2.6 * s))
        p.line(to: NSPoint(x: 4.2 * s, y: 5.8 * s))
        p.line(to: NSPoint(x: 4.2 * s, y: 11.5 * s))
        p.curve(
            to: NSPoint(x: 12 * s, y: 20.9 * s),
            controlPoint1: NSPoint(x: 4.2 * s, y: 16.1 * s),
            controlPoint2: NSPoint(x: 7.4 * s, y: 19.7 * s)
        )
        p.curve(
            to: NSPoint(x: 19.8 * s, y: 11.5 * s),
            controlPoint1: NSPoint(x: 16.6 * s, y: 19.7 * s),
            controlPoint2: NSPoint(x: 19.8 * s, y: 16.1 * s)
        )
        p.line(to: NSPoint(x: 19.8 * s, y: 5.8 * s))
        p.close()
        return p
    }

    private static func makePulsePath(scale s: CGFloat) -> NSBezierPath {
        // 设计稿 PULSE: M7 12.4h2.3l1.4-3.2 2.1 5.6 1.4-2.4H17
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 7 * s, y: 12.4 * s))
        p.line(to: NSPoint(x: 9.3 * s, y: 12.4 * s))
        p.line(to: NSPoint(x: 10.7 * s, y: 9.2 * s))
        p.line(to: NSPoint(x: 12.8 * s, y: 14.8 * s))
        p.line(to: NSPoint(x: 14.2 * s, y: 12.4 * s))
        p.line(to: NSPoint(x: 17 * s, y: 12.4 * s))
        return p
    }

    private static func configureStroke(_ path: NSBezierPath, scale s: CGFloat) {
        path.lineWidth = 1.7 * s
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
    }

    private static func renderDesignIcon(for state: PanelState, size: CGFloat) -> NSImage {
        let s = size / 24.0
        let isTemplate: Bool
        let primaryColor: NSColor

        switch state {
        case .normal, .dnd, .boot:
            isTemplate = true
            primaryColor = .labelColor
        case .warn, .thermal:
            isTemplate = false
            primaryColor = .systemOrange
        case .crit:
            isTemplate = false
            primaryColor = .systemRed
        case .burst:
            isTemplate = false
            primaryColor = .systemPurple
        case .paused, .offline:
            isTemplate = false
            primaryColor = .systemGray
        }

        let img = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            switch state {
            case .normal, .burst:
                primaryColor.setStroke()
                let shield = makeShieldPath(scale: s)
                configureStroke(shield, scale: s)
                shield.stroke()
                let pulse = makePulsePath(scale: s)
                configureStroke(pulse, scale: s)
                pulse.stroke()

            case .dnd:
                primaryColor.setStroke()
                let shield = makeShieldPath(scale: s)
                configureStroke(shield, scale: s)
                shield.stroke()
                let pulse = makePulsePath(scale: s)
                configureStroke(pulse, scale: s)
                pulse.stroke()
                // 设计稿角标: M18.6 3.2 a2.4 2.4 -> 中心 (18.6, 5.6), 半径 2.4
                let badge = NSBezierPath(ovalIn: NSRect(x: (18.6 - 2.4) * s, y: (5.6 - 2.4) * s, width: 4.8 * s, height: 4.8 * s))
                configureStroke(badge, scale: s)
                badge.stroke()

            case .warn:
                primaryColor.setStroke()
                let shield = makeShieldPath(scale: s)
                configureStroke(shield, scale: s)
                shield.stroke()
                let line = NSBezierPath()
                line.move(to: NSPoint(x: 12 * s, y: 8.2 * s))
                line.line(to: NSPoint(x: 12 * s, y: 12.8 * s))
                configureStroke(line, scale: s)
                line.stroke()
                let dot = NSBezierPath()
                dot.move(to: NSPoint(x: 12 * s, y: 16.2 * s))
                dot.line(to: NSPoint(x: 12 * s, y: 16.3 * s))
                configureStroke(dot, scale: s)
                dot.stroke()

            case .crit:
                primaryColor.setFill()
                primaryColor.setStroke()
                let shield = makeShieldPath(scale: s)
                configureStroke(shield, scale: s)
                shield.fill()
                shield.stroke()
                NSColor.white.setStroke()
                let line = NSBezierPath()
                line.move(to: NSPoint(x: 12 * s, y: 8.2 * s))
                line.line(to: NSPoint(x: 12 * s, y: 12.8 * s))
                configureStroke(line, scale: s)
                line.stroke()
                let dot = NSBezierPath()
                dot.move(to: NSPoint(x: 12 * s, y: 16.2 * s))
                dot.line(to: NSPoint(x: 12 * s, y: 16.3 * s))
                configureStroke(dot, scale: s)
                dot.stroke()

            case .thermal:
                primaryColor.setStroke()
                // 设计稿火焰路径: M12 2.8 c0 0 5.4 4.2 5.4 9.4 a5.4 5.4 ...
                let flame = NSBezierPath()
                flame.move(to: NSPoint(x: 12 * s, y: 2.8 * s))
                flame.curve(
                    to: NSPoint(x: 17.4 * s, y: 12.2 * s),
                    controlPoint1: NSPoint(x: 12 * s, y: 2.8 * s),
                    controlPoint2: NSPoint(x: 17.4 * s, y: 7.0 * s)
                )
                flame.curve(
                    to: NSPoint(x: 12 * s, y: 17.6 * s),
                    controlPoint1: NSPoint(x: 17.4 * s, y: 15.18 * s),
                    controlPoint2: NSPoint(x: 14.98 * s, y: 17.6 * s)
                )
                flame.curve(
                    to: NSPoint(x: 6.6 * s, y: 12.2 * s),
                    controlPoint1: NSPoint(x: 9.02 * s, y: 17.6 * s),
                    controlPoint2: NSPoint(x: 6.6 * s, y: 15.18 * s)
                )
                flame.curve(
                    to: NSPoint(x: 8.5 * s, y: 7.8 * s),
                    controlPoint1: NSPoint(x: 6.6 * s, y: 10.2 * s),
                    controlPoint2: NSPoint(x: 7.5 * s, y: 8.8 * s)
                )
                flame.curve(
                    to: NSPoint(x: 10.4 * s, y: 10.7 * s),
                    controlPoint1: NSPoint(x: 8.5 * s, y: 9.5 * s),
                    controlPoint2: NSPoint(x: 9.4 * s, y: 10.5 * s)
                )
                flame.curve(
                    to: NSPoint(x: 12 * s, y: 2.8 * s),
                    controlPoint1: NSPoint(x: 9.9 * s, y: 7.8 * s),
                    controlPoint2: NSPoint(x: 10.7 * s, y: 4.8 * s)
                )
                flame.close()
                configureStroke(flame, scale: s)
                flame.stroke()

            case .paused:
                primaryColor.setStroke()
                let shield = makeShieldPath(scale: s)
                configureStroke(shield, scale: s)
                shield.stroke()
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: 4.4 * s, y: 19.6 * s))
                slash.line(to: NSPoint(x: 19.6 * s, y: 4.4 * s))
                configureStroke(slash, scale: s)
                slash.stroke()

            case .boot:
                primaryColor.setStroke()
                let shield = makeShieldPath(scale: s)
                configureStroke(shield, scale: s)
                shield.stroke()
                for x in [8.4, 12.0, 15.6] {
                    let dot = NSBezierPath()
                    dot.move(to: NSPoint(x: x * s, y: 12.4 * s))
                    dot.line(to: NSPoint(x: (x + 0.1) * s, y: 12.4 * s))
                    configureStroke(dot, scale: s)
                    dot.stroke()
                }

            case .offline:
                primaryColor.setStroke()
                let shield = makeShieldPath(scale: s)
                configureStroke(shield, scale: s)
                shield.stroke()
                // 问号上半弧 + 底部圆点
                let q = NSBezierPath()
                q.move(to: NSPoint(x: 9.8 * s, y: 9.8 * s))
                q.curve(
                    to: NSPoint(x: 12 * s, y: 7.6 * s),
                    controlPoint1: NSPoint(x: 9.8 * s, y: 8.58 * s),
                    controlPoint2: NSPoint(x: 10.78 * s, y: 7.6 * s)
                )
                q.curve(
                    to: NSPoint(x: 14.2 * s, y: 9.8 * s),
                    controlPoint1: NSPoint(x: 13.22 * s, y: 7.6 * s),
                    controlPoint2: NSPoint(x: 14.2 * s, y: 8.58 * s)
                )
                q.curve(
                    to: NSPoint(x: 12.9 * s, y: 11.8 * s),
                    controlPoint1: NSPoint(x: 14.2 * s, y: 10.75 * s),
                    controlPoint2: NSPoint(x: 13.65 * s, y: 11.45 * s)
                )
                q.curve(
                    to: NSPoint(x: 11.9 * s, y: 13.4 * s),
                    controlPoint1: NSPoint(x: 12.2 * s, y: 12.2 * s),
                    controlPoint2: NSPoint(x: 11.9 * s, y: 12.7 * s)
                )
                configureStroke(q, scale: s)
                q.stroke()
                let dot = NSBezierPath()
                dot.move(to: NSPoint(x: 12 * s, y: 16.2 * s))
                dot.line(to: NSPoint(x: 12 * s, y: 16.3 * s))
                configureStroke(dot, scale: s)
                dot.stroke()
            }
            return true
        }
        img.isTemplate = isTemplate
        img.accessibilityDescription = state.label
        return img
    }

    private func applyTitleAndAlpha(_ state: PanelState) {
        guard let button = statusItem.button else { return }
        let snap = viewModel.snapshot
        switch state {
        case .offline: button.title = " —"
        case .boot: button.title = " 启动中"
        case .paused: button.title = " 暂停"
        case .thermal: button.title = " \(snap.cpuSpeedLimit)%"
        case .burst: button.title = " 让路(\(viewModel.burstFrozenCount))"
        case .dnd, .normal, .warn, .crit: button.title = " M:\(snap.memUsagePct)%"
        }
        button.alphaValue = state == .boot ? 0.6 : 1.0
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    }
}
