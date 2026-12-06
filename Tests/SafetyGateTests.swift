import Foundation

func runSafetyGateTests() {
    TestRunner.runSuite("SafetyGateTests") {
        let cfg = GuardConfig()
        let selfPid: Int32 = 9999

        let pWin = makeProc(pid: 145, ppid: 1, name: "WindowServer", fullCmd: "/System/Library/PrivateFrameworks/SkyLight/WindowServer", groupName: "WindowServer")
        let pNode = makeProc(pid: 500, ppid: 1, name: "node", fullCmd: "/usr/local/bin/node", groupName: "node")
        let pEsbuild = makeProc(pid: 501, ppid: 500, name: "esbuild", fullCmd: "/tmp/demo/esbuild", groupName: "esbuild")
        let pFront = makeProc(pid: 600, ppid: 1, name: "WeChat", groupName: "WeChat")
        let pBgApp = makeProc(pid: 700, ppid: 1, name: "QQ", groupName: "QQ")
        let pChromeMain = makeProc(
            pid: 800,
            ppid: 1,
            name: "Google Chrome",
            fullCmd: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            groupName: "Google Chrome"
        )

        let procByPid: [Int32: ProcInfo] = [
            145: pWin, 500: pNode, 501: pEsbuild, 600: pFront, 700: pBgApp, 800: pChromeMain
        ]

        let ctx = SafetyContext(
            selfPid: selfPid,
            frontmostApp: "WeChat",
            procByPid: procByPid,
            config: cfg
        )

        TestRunner.expect(!SafetyGate.check(pid: 0, signal: .stop, context: ctx).allowed, "应拦截 pid=0")
        TestRunner.expect(!SafetyGate.check(pid: 1, signal: .terminate, context: ctx).allowed, "应拦截 launchd pid=1")
        TestRunner.expect(!SafetyGate.check(pid: selfPid, signal: .stop, context: ctx).allowed, "应拦截 MacHound 自身 PID")
        TestRunner.expect(!SafetyGate.check(pid: 145, signal: .stop, context: ctx).allowed, "应拦截系统底座 WindowServer")
        TestRunner.expect(!SafetyGate.check(pid: 500, signal: .stop, context: ctx).allowed, "应拦截 VIP node")
        TestRunner.expect(!SafetyGate.check(pid: 501, signal: .terminate, context: ctx).allowed, "应拦截 VIP 子进程 esbuild")
        TestRunner.expect(!SafetyGate.check(pid: 600, signal: .stop, context: ctx).allowed, "应拦截当前前台应用 WeChat")
        TestRunner.expect(!SafetyGate.check(pid: 800, signal: .stop, context: ctx).allowed, "应拦截 Chrome 主进程")
        TestRunner.expect(SafetyGate.check(pid: 700, signal: .stop, context: ctx).allowed, "后台非核心应用 QQ 应允许通过门禁")
    }
}
