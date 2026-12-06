import Foundation

enum SignalKind: String {
    case stop = "SIGSTOP"
    case terminate = "SIGTERM"
    case forceKill = "SIGKILL"
}

struct SafetyContext {
    let selfPid: Int32
    let frontmostApp: String
    let procByPid: [Int32: ProcInfo]
    let config: GuardConfig
    let isManualUserAction: Bool
    let allowFrontmostChromeRenderer: Bool

    init(
        selfPid: Int32,
        frontmostApp: String,
        procByPid: [Int32: ProcInfo],
        config: GuardConfig,
        isManualUserAction: Bool = false,
        allowFrontmostChromeRenderer: Bool = false
    ) {
        self.selfPid = selfPid
        self.frontmostApp = frontmostApp
        self.procByPid = procByPid
        self.config = config
        self.isManualUserAction = isManualUserAction
        self.allowFrontmostChromeRenderer = allowFrontmostChromeRenderer
    }
}

struct SafetyCheckResult: Equatable {
    let allowed: Bool
    let reason: String?

    static let ok = SafetyCheckResult(allowed: true, reason: nil)
    static func blocked(_ reason: String) -> SafetyCheckResult {
        return SafetyCheckResult(allowed: false, reason: reason)
    }
}

/// 不可绕过的安全门禁：任何 SIGSTOP / SIGTERM / SIGKILL 执行前必须通过校验
enum SafetyGate {
    static func check(pid: Int32, signal: SignalKind, context: SafetyContext) -> SafetyCheckResult {
        if pid <= 1 {
            return .blocked("禁止对系统根进程 pid=\(pid) 发送 \(signal.rawValue)")
        }
        if pid == context.selfPid {
            return .blocked("禁止对 MacHound 自身 pid=\(pid) 发送 \(signal.rawValue)")
        }

        guard let proc = context.procByPid[pid] else {
            // 若调用时快照不含该 PID（例如用户手动按端口终止），仅确保非 pid<=1 与非自身
            return .ok
        }

        if GuardConfig.systemCoreWhitelist.contains(proc.groupName) || GuardConfig.systemCoreWhitelist.contains(proc.name) {
            return .blocked("禁止对系统底座 \(proc.groupName) (pid=\(pid)) 发送 \(signal.rawValue)")
        }

        if !context.isManualUserAction {
            if ProcessTree.isSystemBinary(proc) {
                return .blocked("禁止自动对系统二进制 \(proc.name) (pid=\(pid)) 发送 \(signal.rawValue)")
            }
            if ProcessTree.isChromeMainProcess(proc) {
                return .blocked("禁止自动对 Chrome 主进程 (pid=\(pid)) 发送 \(signal.rawValue)")
            }
            if ProcessTree.isVIPOrDescendant(pid: pid, procByPid: context.procByPid, config: context.config) {
                return .blocked("禁止自动对 VIP 或其子进程 \(proc.groupName)/\(proc.name) (pid=\(pid)) 发送 \(signal.rawValue)")
            }
            if !context.frontmostApp.isEmpty && proc.groupName == context.frontmostApp {
                let isAllowedChromeRenderer = context.allowFrontmostChromeRenderer && ProcessTree.isChromeRenderer(proc)
                if !isAllowedChromeRenderer {
                    return .blocked("禁止自动对当前前台应用 \(proc.groupName) (pid=\(pid)) 发送 \(signal.rawValue)")
                }
            }
        }

        return .ok
    }
}
