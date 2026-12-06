import Cocoa
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusController: StatusBarController!
    private var timer: Timer?
    private let engine = GuardEngine()
    private var viewModel: DashboardViewModel!
    private let popoverRefreshInterval: TimeInterval = 2.0

    func applicationDidFinishLaunching(_ notification: Notification) {
        viewModel = DashboardViewModel(engine: engine)
        statusController = StatusBarController(viewModel: viewModel)
        statusController.onOpenChanged = { [weak self] isOpen in
            guard let self = self else { return }
            self.engine.isPopoverOpen = isOpen
            if isOpen {
                self.viewModel.syncFromEngine(includeLists: true)
                self.engine.scheduleTick(forceProcessRefresh: true)
                self.rescheduleTimer(interval: min(self.popoverRefreshInterval, self.engine.config.checkIntervalSeconds))
            } else {
                self.rescheduleTimer(interval: self.engine.config.checkIntervalSeconds)
            }
        }

        engine.onStateChanged = { [weak self] in
            guard let self = self else { return }
            self.viewModel.syncFromEngine(includeLists: self.engine.isPopoverOpen)
            self.statusController.refresh()
        }

        engine.scheduleTick(forceProcessRefresh: true)
        rescheduleTimer(interval: engine.config.checkIntervalSeconds)
    }

    private func rescheduleTimer(interval: TimeInterval) {
        let clamped = max(1.0, interval)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: clamped, repeats: true) { [weak self] _ in
            self?.engine.scheduleTick(forceProcessRefresh: false)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.shutdownCleanly()
    }
}
