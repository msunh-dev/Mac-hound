import Foundation

func runProcessTreeTests() {
    TestRunner.runSuite("ProcessTreeTests") {
        let cfg = GuardConfig()

        // 1. 正向链路：node -> npm -> esbuild 均判定为 VIP
        let pNode = makeProc(pid: 100, ppid: 1, name: "node", fullCmd: "/usr/local/bin/node", groupName: "node")
        let pNpm = makeProc(pid: 200, ppid: 100, name: "npm", fullCmd: "/usr/local/bin/npm", groupName: "npm")
        let pEsbuild = makeProc(pid: 300, ppid: 200, name: "esbuild", fullCmd: "/tmp/demo/node_modules/.bin/esbuild", groupName: "esbuild")
        let mapForward: [Int32: ProcInfo] = [100: pNode, 200: pNpm, 300: pEsbuild]

        TestRunner.expect(ProcessTree.isVIPOrDescendant(pid: 100, procByPid: mapForward, config: cfg), "node 自身应为 VIP")
        TestRunner.expect(ProcessTree.isVIPOrDescendant(pid: 200, procByPid: mapForward, config: cfg), "npm 应为 VIP")
        TestRunner.expect(ProcessTree.isVIPOrDescendant(pid: 300, procByPid: mapForward, config: cfg), "esbuild 继承 node->npm 应为 VIP")

        // 2. 反向链路：npm -> node -> worker 均判定为 VIP
        let rNpm = makeProc(pid: 400, ppid: 1, name: "npm", fullCmd: "/usr/local/bin/npm", groupName: "npm")
        let rNode = makeProc(pid: 500, ppid: 400, name: "node", fullCmd: "/usr/local/bin/node", groupName: "node")
        let rWorker = makeProc(pid: 600, ppid: 500, name: "tsx", fullCmd: "/tmp/demo/tsx", groupName: "tsx")
        let mapReverse: [Int32: ProcInfo] = [400: rNpm, 500: rNode, 600: rWorker]

        TestRunner.expect(ProcessTree.isVIPOrDescendant(pid: 400, procByPid: mapReverse, config: cfg), "反向链路 npm 应为 VIP")
        TestRunner.expect(ProcessTree.isVIPOrDescendant(pid: 500, procByPid: mapReverse, config: cfg), "反向链路 node 应为 VIP")
        TestRunner.expect(ProcessTree.isVIPOrDescendant(pid: 600, procByPid: mapReverse, config: cfg), "反向链路 tsx 子进程应继承 VIP")

        // 3. 普通非 VIP 应用不应误判
        let pChromeHelper = makeProc(
            pid: 700,
            ppid: 1,
            name: "Google Chrome Helper (Renderer)",
            fullCmd: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper (Renderer)",
            groupName: "Google Chrome"
        )
        TestRunner.expect(!ProcessTree.isVIPOrDescendant(pid: 700, procByPid: [700: pChromeHelper], config: cfg), "Chrome Helper 不应判定为 VIP")

        // 4. Chrome 主进程必须受保护
        let pChromeMain = makeProc(
            pid: 701,
            ppid: 1,
            name: "Google Chrome",
            fullCmd: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            groupName: "Google Chrome"
        )
        TestRunner.expect(ProcessTree.isProtected(proc: pChromeMain, procByPid: [701: pChromeMain], config: cfg), "Chrome 主进程必须受保护")
    }
}
