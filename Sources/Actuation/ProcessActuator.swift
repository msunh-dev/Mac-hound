import Foundation
import Darwin

/// 全工程唯一的系统调用出口：所有 kill() 与 setpriority() 均收敛于此
final class ProcessActuator {
    private let logger: (String) -> Void

    init(logger: @escaping (String) -> Void) {
        self.logger = logger
    }

    @discardableResult
    func stop(pid: Int32, context: SafetyContext) -> Bool {
        let verdict = SafetyGate.check(pid: pid, signal: .stop, context: context)
        guard verdict.allowed else {
            logger("[SafetyGate BLOCKED] \(verdict.reason ?? "stop pid=\(pid)")")
            return false
        }
        return kill(pid, SIGSTOP) == 0
    }

    func stop(pids: [Int32], context: SafetyContext) -> Set<Int32> {
        var stopped: Set<Int32> = []
        for pid in pids {
            if stop(pid: pid, context: context) {
                stopped.insert(pid)
            }
        }
        return stopped
    }

    @discardableResult
    func resume(pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        return kill(pid, SIGCONT) == 0
    }

    @discardableResult
    func resume(pids: [Int32]) -> Int {
        var count = 0
        for pid in pids {
            if resume(pid: pid) {
                count += 1
            }
        }
        return count
    }

    @discardableResult
    func terminate(pid: Int32, context: SafetyContext) -> Bool {
        let verdict = SafetyGate.check(pid: pid, signal: .terminate, context: context)
        guard verdict.allowed else {
            logger("[SafetyGate BLOCKED] \(verdict.reason ?? "terminate pid=\(pid)")")
            return false
        }
        return kill(pid, SIGTERM) == 0
    }

    func terminate(pids: [Int32], context: SafetyContext) -> Int {
        var count = 0
        for pid in pids {
            if terminate(pid: pid, context: context) {
                count += 1
            }
        }
        return count
    }

    func killSafely(pid: Int32, context: SafetyContext) {
        guard terminate(pid: pid, context: context) else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self = self else { return }
            if kill(pid, 0) == 0 {
                let verdict = SafetyGate.check(pid: pid, signal: .forceKill, context: context)
                if verdict.allowed {
                    _ = kill(pid, SIGKILL)
                } else {
                    self.logger("[SafetyGate BLOCKED] \(verdict.reason ?? "sigkill pid=\(pid)")")
                }
            }
        }
    }

    /// 通过 Darwin setpriority 调整进程 CPU + 后台 I/O 调度域
    func setBackgroundThrottle(pid: Int32, enable: Bool) {
        guard pid > 1 else { return }
        if enable {
            setpriority(PRIO_PROCESS, id_t(pid), 18)
            setpriority(PRIO_DARWIN_PROCESS, id_t(pid), PRIO_DARWIN_BG)
        } else {
            setpriority(PRIO_DARWIN_PROCESS, id_t(pid), 0)
            setpriority(PRIO_PROCESS, id_t(pid), 0)
        }
    }

    func renice(pid: Int32, priority: Int32 = 20) {
        guard pid > 1 else { return }
        setpriority(PRIO_PROCESS, id_t(pid), priority)
    }

    func renice(pids: [Int32], priority: Int32 = 20) {
        for pid in pids {
            renice(pid: pid, priority: priority)
        }
    }
}
