import Foundation

func runPolicyEvaluatorTests() {
    TestRunner.runSuite("PolicyEvaluatorTests") {
        let cfg = GuardConfig()
        let now = Date()

        let vipNode = makeProc(pid: 100, ppid: 1, cpu: 320.0, rssMB: 500, name: "node", fullCmd: "/usr/local/bin/node", groupName: "node")
        let bgChrome = makeProc(
            pid: 200,
            ppid: 1,
            cpu: 20.0,
            rssMB: 2200,
            footprintMB: 2200,
            diskIO: 10.0,
            name: "Google Chrome Helper (Renderer)",
            fullCmd: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper (Renderer)",
            groupName: "Google Chrome"
        )
        let bgWeChat = makeProc(pid: 201, ppid: 1, cpu: 8.0, rssMB: 600, name: "WeChat", groupName: "WeChat")
        let sysWin = makeProc(pid: 145, ppid: 1, cpu: 40.0, rssMB: 300, name: "WindowServer", fullCmd: "/System/Library/PrivateFrameworks/SkyLight/WindowServer", groupName: "WindowServer")

        // 1. 低负载不误冻：CPU 35%、P=1、Thrash=1500/s 时不得输出 burstFreeze
        do {
            var state = EngineState()
            state.highLoadStreak = 5
            let frame = TelemetryFrame(
                timestamp: now,
                system: makeSnap(pressure: 1, cpuUsagePct: 35, vmThrashPerSec: 1500, swapUsedMB: 2048),
                processes: [vipNode, bgChrome, bgWeChat],
                assertionPIDs: [],
                frontmostApp: "iTerm2"
            )
            let actions = PolicyEvaluator.evaluateBurst(frame: frame, config: cfg, state: &state, coreCount: 8)
            let hasBurst = actions.contains { if case .burstFreeze = $0 { return true }; return false }
            TestRunner.expect(!hasBurst, "低负载 (CPU=35%, P=1, Thrash=1500/s) 不得输出 burstFreeze")
        }

        // 2. 换页风暴阈值：Thrash >= 15000/s 但 Swap < 3 GB 且 P=1 时不触发
        do {
            var state = EngineState()
            state.highLoadStreak = 2
            let frame = TelemetryFrame(
                timestamp: now,
                system: makeSnap(pressure: 1, cpuUsagePct: 45, vmThrashPerSec: 20000, swapUsedMB: 2048),
                processes: [vipNode, bgChrome],
                assertionPIDs: [],
                frontmostApp: "iTerm2"
            )
            let actions = PolicyEvaluator.evaluateBurst(frame: frame, config: cfg, state: &state, coreCount: 8)
            let hasBurst = actions.contains { if case .burstFreeze = $0 { return true }; return false }
            TestRunner.expect(!hasBurst, "Thrash>=15000/s 但 Swap<3GB 且 P=1 时不得触发 burstFreeze")
        }

        // 3. 浏览器不定时唤醒：Chrome 冻结满 180 秒不得输出 unfreeze，微信需输出
        do {
            var state = EngineState()
            let expiredTime = now.addingTimeInterval(-200)
            state.frozenApps = [
                "Google Chrome": expiredTime,
                "WeChat": expiredTime
            ]
            let frame = TelemetryFrame(
                timestamp: now,
                system: makeSnap(pressure: 1, cpuUsagePct: 60, vmThrashPerSec: 1000, swapUsedMB: 1024),
                processes: [vipNode, bgChrome, bgWeChat],
                assertionPIDs: [],
                frontmostApp: "iTerm2"
            )
            let actions = PolicyEvaluator.evaluateBurst(frame: frame, config: cfg, state: &state, coreCount: 8)
            let unfrozenApps = actions.compactMap { action -> String? in
                if case let .unfreeze(app, _) = action { return app }
                return nil
            }
            TestRunner.expect(!unfrozenApps.contains("Google Chrome"), "Chrome 冻结满 180s 不得被定时唤醒")
            TestRunner.expect(unfrozenApps.contains("WeChat"), "WeChat 冻结满 180s 应触发租约保活唤醒")
        }

        // 4. 安全底线：systemCore、前台应用与 VIP 不出现在冻结指令中
        do {
            var state = EngineState()
            state.highLoadStreak = 2
            let frontApp = makeProc(pid: 300, ppid: 1, cpu: 90.0, rssMB: 1800, name: "Sublime Text", groupName: "Sublime Text")
            let frame = TelemetryFrame(
                timestamp: now,
                system: makeSnap(pressure: 2, cpuUsagePct: 90, vmThrashPerSec: 25000, swapUsedMB: 5000),
                processes: [sysWin, vipNode, frontApp, bgWeChat],
                assertionPIDs: [],
                frontmostApp: "Sublime Text"
            )
            let actions = PolicyEvaluator.evaluateBurst(frame: frame, config: cfg, state: &state, coreCount: 8)
            let frozenApps = actions.compactMap { action -> String? in
                if case let .burstFreeze(_, app, _, _) = action { return app }
                return nil
            }
            TestRunner.expect(!frozenApps.contains("WindowServer"), "systemCore 不得出现在冻结指令中")
            TestRunner.expect(!frozenApps.contains("node"), "VIP 不得出现在冻结指令中")
            TestRunner.expect(!frozenApps.contains("Sublime Text"), "当前前台应用不得出现在冻结指令中")
            TestRunner.expect(frozenApps.contains("WeChat"), "后台非核心应用应正常进入冻结候选")
        }

        // 5. P=1 场景 Swap>=8GB + Thrash>=20000/s 前台超大 Chrome 单标签页兜底（绝不冻主进程）
        do {
            let chromeMain = makeProc(
                pid: 400,
                ppid: 1,
                cpu: 10.0,
                rssMB: 3000,
                footprintMB: 3000,
                name: "Google Chrome",
                fullCmd: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                groupName: "Google Chrome"
            )
            let chromeBigTab = makeProc(
                pid: 401,
                ppid: 400,
                cpu: 50.0,
                rssMB: 2100,
                footprintMB: 2100,
                name: "Google Chrome Helper (Renderer)",
                fullCmd: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper (Renderer)",
                groupName: "Google Chrome"
            )
            let frame = TelemetryFrame(
                timestamp: now,
                system: makeSnap(pressure: 1, cpuUsagePct: 40, vmThrashPerSec: 30000, swapUsedMB: 8500),
                processes: [chromeMain, chromeBigTab],
                assertionPIDs: [],
                frontmostApp: "Google Chrome"
            )
            let action = PolicyEvaluator.evaluateSingleRogue(frame: frame, config: cfg)
            if case let .freezeSingleRogue(proc, _, allowFront)? = action {
                TestRunner.expect(proc.pid == 401 && allowFront, "极端 Swap+Thrash 下应定向冻结超大 Chrome Renderer 而非主进程")
            } else {
                TestRunner.expect(false, "P=1 但 Swap=8.5GB + Thrash=30000/s 应触发前台超大 Chrome Renderer 兜底")
            }
        }

        // 6. 双频采样防抖：2 秒高频下连续 2 次（仅 2 秒）不得触发冻结，满 6 秒才触发；低载仅 4 秒不得解冻，满 10 秒才触发
        do {
            var state = EngineState()
            let t0 = now
            let highSnap = makeSnap(pressure: 1, cpuUsagePct: 85, vmThrashPerSec: 1000, swapUsedMB: 1024)
            let highFrame0 = TelemetryFrame(timestamp: t0, system: highSnap, processes: [vipNode, bgWeChat], assertionPIDs: [], frontmostApp: "iTerm2")
            let highFrame2 = TelemetryFrame(timestamp: t0.addingTimeInterval(2), system: highSnap, processes: [vipNode, bgWeChat], assertionPIDs: [], frontmostApp: "iTerm2")
            let highFrame6 = TelemetryFrame(timestamp: t0.addingTimeInterval(6), system: highSnap, processes: [vipNode, bgWeChat], assertionPIDs: [], frontmostApp: "iTerm2")

            let a0 = PolicyEvaluator.evaluateBurst(frame: highFrame0, config: cfg, state: &state, coreCount: 8)
            let a2 = PolicyEvaluator.evaluateBurst(frame: highFrame2, config: cfg, state: &state, coreCount: 8)
            let a6 = PolicyEvaluator.evaluateBurst(frame: highFrame6, config: cfg, state: &state, coreCount: 8)
            let hasFreeze0 = a0.contains { if case .burstFreeze = $0 { return true }; return false }
            let hasFreeze2 = a2.contains { if case .burstFreeze = $0 { return true }; return false }
            let hasFreeze6 = a6.contains { if case .burstFreeze = $0 { return true }; return false }
            TestRunner.expect(!hasFreeze0 && !hasFreeze2, "2 秒高频下仅持续 2 秒不得误冻")
            TestRunner.expect(hasFreeze6, "2 秒高频下高载持续满 6 秒（>=5s）应正常触发冻结")

            state.frozenApps["WeChat"] = t0
            let lowSnap = makeSnap(pressure: 1, cpuUsagePct: 20, vmThrashPerSec: 500, swapUsedMB: 1024)
            let low0 = PolicyEvaluator.evaluateBurst(frame: TelemetryFrame(timestamp: t0.addingTimeInterval(10), system: lowSnap, processes: [vipNode], assertionPIDs: [], frontmostApp: "iTerm2"), config: cfg, state: &state, coreCount: 8)
            let low2 = PolicyEvaluator.evaluateBurst(frame: TelemetryFrame(timestamp: t0.addingTimeInterval(12), system: lowSnap, processes: [vipNode], assertionPIDs: [], frontmostApp: "iTerm2"), config: cfg, state: &state, coreCount: 8)
            let low4 = PolicyEvaluator.evaluateBurst(frame: TelemetryFrame(timestamp: t0.addingTimeInterval(14), system: lowSnap, processes: [vipNode], assertionPIDs: [], frontmostApp: "iTerm2"), config: cfg, state: &state, coreCount: 8)
            let low10 = PolicyEvaluator.evaluateBurst(frame: TelemetryFrame(timestamp: t0.addingTimeInterval(20), system: lowSnap, processes: [vipNode], assertionPIDs: [], frontmostApp: "iTerm2"), config: cfg, state: &state, coreCount: 8)
            TestRunner.expect(!low0.contains(.startStaggeredUnfreeze) && !low2.contains(.startStaggeredUnfreeze) && !low4.contains(.startStaggeredUnfreeze), "2 秒高频下低载仅 4 秒不得过早解冻")
            TestRunner.expect(low10.contains(.startStaggeredUnfreeze), "2 秒高频下低载持续满 10 秒应触发错峰解冻")
        }

        // 7. Chrome 弹性让路必须排除 Chrome 主进程，只冻结 Helper 子进程
        do {
            var state = EngineState()
            state.highLoadStreak = 2
            state.highLoadSince = now.addingTimeInterval(-10)
            let chromeMain = makeProc(
                pid: 900,
                ppid: 1,
                cpu: 15.0,
                rssMB: 400,
                name: "Google Chrome",
                fullCmd: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                groupName: "Google Chrome"
            )
            let chromeHelper = makeProc(
                pid: 901,
                ppid: 900,
                cpu: 35.0,
                rssMB: 1800,
                name: "Google Chrome Helper (Renderer)",
                fullCmd: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper (Renderer)",
                groupName: "Google Chrome"
            )
            let frame = TelemetryFrame(
                timestamp: now,
                system: makeSnap(pressure: 2, cpuUsagePct: 90, vmThrashPerSec: 20000, swapUsedMB: 5000),
                processes: [vipNode, chromeMain, chromeHelper],
                assertionPIDs: [],
                frontmostApp: "iTerm2"
            )
            let actions = PolicyEvaluator.evaluateBurst(frame: frame, config: cfg, state: &state, coreCount: 8)
            let chromeFreezePids = actions.flatMap { action -> [Int32] in
                if case let .burstFreeze(pids, app, _, _) = action, app == "Google Chrome" { return pids }
                return []
            }
            TestRunner.expect(!chromeFreezePids.contains(900), "弹性让路冻结列表不得包含 Chrome 主进程")
            TestRunner.expect(chromeFreezePids.contains(901), "弹性让路冻结列表应包含 Chrome Helper 子进程")
        }
    }
}
