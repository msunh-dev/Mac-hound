import Foundation

enum TestRunner {
    static var passed = 0
    static var failed = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
        if condition() {
            passed += 1
        } else {
            failed += 1
            let name = URL(fileURLWithPath: file).lastPathComponent
            fputs("❌ FAIL [\(name):\(line)] \(message)\n", stderr)
        }
    }

    static func runSuite(_ name: String, _ block: () -> Void) {
        let beforeFailed = failed
        block()
        if failed == beforeFailed {
            print("✅ \(name)")
        } else {
            print("❌ \(name)")
        }
    }
}

func makeProc(
    pid: Int32,
    ppid: Int32 = 1,
    stat: String = "S",
    cpu: Double = 5.0,
    rssMB: Int = 200,
    footprintMB: Int? = nil,
    diskIO: Double = 0.0,
    name: String,
    fullCmd: String? = nil,
    groupName: String? = nil
) -> ProcInfo {
    return ProcInfo(
        pid: pid,
        ppid: ppid,
        stat: stat,
        cpu: cpu,
        rssMB: rssMB,
        footprintMB: footprintMB ?? rssMB,
        diskIOMBps: diskIO,
        name: name,
        fullCmd: fullCmd ?? "/Applications/\(groupName ?? name).app/Contents/MacOS/\(name)",
        groupName: groupName ?? name
    )
}

func makeSnap(
    pressure: Int32 = 1,
    load1: Double = 2.0,
    cpuUsagePct: Int = 30,
    vmThrashPerSec: Int = 500,
    swapUsedMB: Int = 1024,
    uptimeSeconds: Int = 3600,
    cpuSpeedLimit: Int = 100
) -> SystemSnapshot {
    return SystemSnapshot(
        pressure: pressure,
        load1: load1,
        cpuUsagePct: cpuUsagePct,
        memUsedGB: 8.0,
        memTotalGB: 16.0,
        memUsagePct: 50,
        vmThrashPerSec: vmThrashPerSec,
        swapUsedMB: swapUsedMB,
        swapTotalMB: max(swapUsedMB, 2048),
        uptimeSeconds: uptimeSeconds,
        bootEpoch: 1700000000,
        isACPower: true,
        cpuSpeedLimit: cpuSpeedLimit
    )
}

@main
struct TestMain {
    static func main() {
        runProcessTreeTests()
        runPolicyEvaluatorTests()
        runSafetyGateTests()

        print("\n=== Test Summary: \(TestRunner.passed) passed, \(TestRunner.failed) failed ===")
        if TestRunner.failed > 0 {
            exit(1)
        }
    }
}
