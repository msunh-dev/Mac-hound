import Foundation

enum FreezeSource: String, Codable {
    case burst
    case manual
    case rogue
}

struct FreezeRecord: Codable {
    let source: FreezeSource
    let appName: String
    var pids: [Int32]
    let since: Date
}

/// 统一冻结账本：记录所有来源的冻结 PID，集中负责持久化、休眠前/退出/启动防孤儿恢复
final class FreezeLedger {
    private let lock = NSLock()
    private let ledgerPath: String
    private let legacyBurstPath: String
    private var records: [String: FreezeRecord] = [:] // key: "\(source.rawValue):\(appName)"

    init(configDir: String = GuardConfig.configDir) {
        self.ledgerPath = "\(configDir)/freeze-ledger.json"
        self.legacyBurstPath = "\(configDir)/burst-frozen.json"
    }

    private static func key(source: FreezeSource, appName: String) -> String {
        return "\(source.rawValue):\(appName)"
    }

    func record(source: FreezeSource, appName: String, pids: Set<Int32>, since: Date = Date()) {
        guard !pids.isEmpty else { return }
        lock.lock()
        let k = Self.key(source: source, appName: appName)
        var merged = Set(records[k]?.pids ?? [])
        merged.formUnion(pids)
        records[k] = FreezeRecord(source: source, appName: appName, pids: Array(merged).sorted(), since: records[k]?.since ?? since)
        persistLocked()
        lock.unlock()
    }

    @discardableResult
    func remove(source: FreezeSource, appName: String) -> Set<Int32> {
        lock.lock()
        let removed = records.removeValue(forKey: Self.key(source: source, appName: appName))
        persistLocked()
        lock.unlock()
        return Set(removed?.pids ?? [])
    }

    @discardableResult
    func removeAppAllSources(_ appName: String) -> Set<Int32> {
        lock.lock()
        var collected: Set<Int32> = []
        let keysToRemove = records.keys.filter { records[$0]?.appName.lowercased() == appName.lowercased() }
        for k in keysToRemove {
            if let r = records.removeValue(forKey: k) {
                collected.formUnion(r.pids)
            }
        }
        if !keysToRemove.isEmpty {
            persistLocked()
        }
        lock.unlock()
        return collected
    }

    func removePid(_ pid: Int32) {
        lock.lock()
        var mutated = false
        for (k, var rec) in records {
            if let idx = rec.pids.firstIndex(of: pid) {
                rec.pids.remove(at: idx)
                if rec.pids.isEmpty {
                    records.removeValue(forKey: k)
                } else {
                    records[k] = rec
                }
                mutated = true
            }
        }
        if mutated { persistLocked() }
        lock.unlock()
    }

    func burstSnapshot() -> (pidsByApp: [String: Set<Int32>], sinceByApp: [String: Date]) {
        lock.lock()
        defer { lock.unlock() }
        var pidsByApp: [String: Set<Int32>] = [:]
        var sinceByApp: [String: Date] = [:]
        for rec in records.values where rec.source == .burst {
            pidsByApp[rec.appName] = Set(rec.pids)
            sinceByApp[rec.appName] = rec.since
        }
        return (pidsByApp, sinceByApp)
    }

    func pruneBurst(activePids: Set<Int32>, stoppedPids: Set<Int32>) {
        lock.lock()
        var mutated = false
        for (k, var rec) in records where rec.source == .burst {
            let aliveFrozen = rec.pids.filter { activePids.contains($0) && stoppedPids.contains($0) }
            if aliveFrozen.isEmpty {
                records.removeValue(forKey: k)
                mutated = true
            } else if aliveFrozen.count != rec.pids.count {
                rec.pids = aliveFrozen
                records[k] = rec
                mutated = true
            }
        }
        if mutated { persistLocked() }
        lock.unlock()
    }

    func isBurstFrozen(_ appName: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let rec = records[Self.key(source: .burst, appName: appName)] else { return false }
        return !rec.pids.isEmpty
    }

    var burstAppCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return records.values.filter { $0.source == .burst && !$0.pids.isEmpty }.count
    }

    var burstAppNames: [String] {
        lock.lock()
        defer { lock.unlock() }
        return records.values.filter { $0.source == .burst && !$0.pids.isEmpty }.map { $0.appName }.sorted()
    }

    func popNextBurstApp(by lastActiveAt: [String: Date]) -> (appName: String, pids: Set<Int32>, hasMore: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        let burstRecs = records.values.filter { $0.source == .burst && !$0.pids.isEmpty }
        guard let next = burstRecs.max(by: { a, b in
            let ta = lastActiveAt[a.appName] ?? .distantPast
            let tb = lastActiveAt[b.appName] ?? .distantPast
            return ta < tb
        }) else {
            return nil
        }
        records.removeValue(forKey: Self.key(source: .burst, appName: next.appName))
        persistLocked()
        let hasMore = records.values.contains { $0.source == .burst && !$0.pids.isEmpty }
        return (next.appName, Set(next.pids), hasMore)
    }

    /// 休眠前或优雅退出时统一全量解冻（覆盖 burst / manual / rogue）
    func unfreezeAll(sources: Set<FreezeSource>? = nil, actuator: ProcessActuator) -> (appCount: Int, pidCount: Int) {
        lock.lock()
        var targetRecords: [FreezeRecord] = []
        for (k, rec) in records {
            if let filter = sources, !filter.contains(rec.source) { continue }
            targetRecords.append(rec)
            records.removeValue(forKey: k)
        }
        persistLocked()
        lock.unlock()

        guard !targetRecords.isEmpty else { return (0, 0) }
        var allPids: Set<Int32> = []
        var apps: Set<String> = []
        for rec in targetRecords {
            apps.insert(rec.appName)
            allPids.formUnion(rec.pids)
        }
        let resumed = actuator.resume(pids: Array(allPids))
        return (apps.count, resumed)
    }

    /// 启动时防孤儿恢复：同时兼容新版 freeze-ledger.json 与旧版 burst-frozen.json
    func recoverOrphaned(actuator: ProcessActuator) -> Int {
        var pidsToRecover: Set<Int32> = []

        if let data = FileManager.default.contents(atPath: ledgerPath),
           let saved = try? JSONDecoder().decode([FreezeRecord].self, from: data) {
            for rec in saved {
                pidsToRecover.formUnion(rec.pids)
            }
        }
        try? FileManager.default.removeItem(atPath: ledgerPath)

        if let legacyData = FileManager.default.contents(atPath: legacyBurstPath),
           let legacyPids = try? JSONDecoder().decode([Int32].self, from: legacyData) {
            pidsToRecover.formUnion(legacyPids)
        }
        try? FileManager.default.removeItem(atPath: legacyBurstPath)

        guard !pidsToRecover.isEmpty else { return 0 }
        return actuator.resume(pids: Array(pidsToRecover))
    }

    private func persistLocked() {
        let active = Array(records.values).filter { !$0.pids.isEmpty }
        if active.isEmpty {
            try? FileManager.default.removeItem(atPath: ledgerPath)
        } else if let data = try? JSONEncoder().encode(active) {
            try? data.write(to: URL(fileURLWithPath: ledgerPath))
        }
    }
}
