import Cocoa

final class AlertPanel: NSObject {
    private static var activePanels: [AlertPanel] = []

    private let panel: NSPanel
    private var timeoutTimer: Timer?
    private let onSelect: (String) -> Void
    private var completed = false

    static func show(
        title: String,
        message: String,
        buttons: [String],
        defaultButton: String,
        timeoutSeconds: Double = 60.0,
        onSelect: @escaping (String) -> Void
    ) {
        DispatchQueue.main.async {
            let instance = AlertPanel(
                title: title,
                message: message,
                buttons: buttons,
                defaultButton: defaultButton,
                timeoutSeconds: timeoutSeconds,
                onSelect: onSelect
            )
            activePanels.append(instance)
            instance.present()
        }
    }

    private init(
        title: String,
        message: String,
        buttons: [String],
        defaultButton: String,
        timeoutSeconds: Double,
        onSelect: @escaping (String) -> Void
    ) {
        self.onSelect = onSelect
        let width: CGFloat = 460
        let height: CGFloat = 215
        self.panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.title = title
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.center()

        let contentView = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let iconView = NSImageView(frame: NSRect(x: 20, y: height - 74, width: 48, height: 48))
        iconView.image = NSImage(named: NSImage.cautionName)
        contentView.addSubview(iconView)

        let textField = NSTextField(wrappingLabelWithString: message)
        textField.frame = NSRect(x: 82, y: 66, width: width - 102, height: height - 86)
        textField.font = NSFont.systemFont(ofSize: 13)
        textField.isEditable = false
        textField.isSelectable = false
        contentView.addSubview(textField)

        // 从右往左排布按钮
        var rightX: CGFloat = width - 20
        for btnTitle in buttons.reversed() {
            let btn = NSButton(title: btnTitle, target: self, action: #selector(buttonClicked(_:)))
            btn.bezelStyle = .rounded
            btn.sizeToFit()
            let btnW = max(btn.frame.width + 14, 86)
            rightX -= btnW
            btn.frame = NSRect(x: rightX, y: 18, width: btnW, height: 28)
            if btnTitle == defaultButton {
                btn.keyEquivalent = "\r"
            } else if btnTitle == "保持冻结" {
                btn.keyEquivalent = "\u{1b}"
            }
            contentView.addSubview(btn)
            rightX -= 8
        }

        panel.contentView = contentView

        timeoutTimer = Timer.scheduledTimer(withTimeInterval: timeoutSeconds, repeats: false) { [weak self] _ in
            self?.finish(with: "timeout")
        }
    }

    private func present() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func buttonClicked(_ sender: NSButton) {
        finish(with: sender.title)
    }

    private func finish(with choice: String) {
        guard !completed else { return }
        completed = true
        timeoutTimer?.invalidate()
        timeoutTimer = nil
        panel.orderOut(nil)
        onSelect(choice)
        AlertPanel.activePanels.removeAll { $0 === self }
    }
}
