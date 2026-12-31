import Foundation

private func combined(_ a: Bytes?, _ b: Bytes) -> Bytes {
    guard let a = a else { return b }
    return Bytes(
        received: a.received + b.received, sent: a.sent + b.sent,
        retransmit: a.retransmit.flatMap { x in b.retransmit.map { x + $0 } })
}

// nettop on macOS prints a new header for each observation. The first block is
// a cumulative baseline, not traffic from the current observation window.
struct NetworkParser {
    let base: Date
    let interval: Int
    private(set) var points: [NetworkPoint] = []
    private(set) var incomplete = false
    private var columns: [String: Int] = [:]
    private var block = -1
    private var current: NetworkPoint?
    init(base: Date, interval: Int) {
        self.base = base
        self.interval = interval
    }
    mutating func ingest(_ line: String, mapping: [Int: Product]) {
        let a = line.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: ",")
        guard a.count > 2 else { return }
        if a.contains("bytes_in") && a.contains("bytes_out") {
            finishBlock()
            columns = [:]
            for (i, key) in a.enumerated() where !key.isEmpty { columns[key] = i }
            block += 1
            if block > 0 {
                current = NetworkPoint(
                    time: base.addingTimeInterval(Double(interval * block)), total: nil, products: [:])
            }
            return
        }
        guard block > 0, var slot = current else { return }
        // Unknown applications are never stored. Resolve the PID suffix even if
        // nettop has truncated the process name or it contains a comma.
        guard let i = columns["bytes_in"], let j = columns["bytes_out"] else {
            incomplete = true
            return
        }
        let shift = max(0, a.count - ((columns.values.max() ?? 3) + 1) - (a.last == "" ? 1 : 0))
        func field(_ n: Int) -> Int64? {
            guard n + shift < a.count, let x = Int64(a[n + shift].trimmingCharacters(in: .whitespaces)), x >= 0
            else { return nil }
            return x
        }
        guard let r = field(i), let s = field(j) else {
            incomplete = true
            return
        }
        let size = Bytes(received: r, sent: s, retransmit: columns["re-tx"].flatMap(field))
        slot.total = combined(slot.total, size)
        let label = a.prefix(1 + shift).joined(separator: ",")
        if let split = label.lastIndex(of: "."), let pid = Int(label[label.index(after: split)...]) {
            let name = String(label[..<split])
            let p = mapping[pid] ?? productForProcess(name)
            if let p = p { slot.products[p] = combined(slot.products[p], size) }
        }
        current = slot
    }
    mutating func finishBlock() {
        if let slot = current {
            points.append(slot)
            if slot.total == nil { incomplete = true }
        }
        current = nil
    }
}

// Only supervises the nettop child launched here. No packet capture or probes.
final class NetworkReader {
    private let process = Process()
    private let pipe = Pipe()
    private let lock = NSLock()
    private var mapping = [Int: Product]()
    private var running = false
    private var issuedStop = false
    private let group = DispatchGroup()
    private var partial = false
    private var tooFew = false
    private var result = [NetworkPoint]()
    private var expected = 0
    private(set) var base: Date?
    func update(_ s: Snapshot) {
        var latest = [Int: Product]()
        for (product, tasks) in s.tasks { for task in tasks { latest[task.pid] = product } }
        if !latest.isEmpty {
            lock.lock()
            mapping = latest
            lock.unlock()
        }
    }
    func start(seconds: Int, interval: Int) {
        expected = seconds / interval
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        process.arguments = [
            "-P", "-n", "-x", "-L", String(expected + 1), "-s", String(interval), "-d", "-t", "external", "-J",
            "bytes_in,bytes_out,re-tx",
        ]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let now = Date()
        do { try process.run() } catch { return }
        base = now
        running = true
        group.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { group.leave() }
            var parser = NetworkParser(base: now, interval: interval)
            var pending = Data()
            let stream = pipe.fileHandleForReading
            while true {
                let chunk = stream.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                lock.lock()
                let known = mapping
                lock.unlock()
                while let i = pending.firstIndex(of: 10) {
                    let line = String(decoding: pending[..<i], as: UTF8.self)
                    parser.ingest(line, mapping: known)
                    pending.removeSubrange(...i)
                }
                if pending.count > 65536 {
                    pending.removeAll()
                    tooFew = true
                }
            }
            process.waitUntilExit()
            lock.lock()
            let cut = issuedStop
            lock.unlock()
            if !cut && process.terminationStatus == 0 { parser.finishBlock() } else { tooFew = true }
            result = parser.points
            partial = parser.incomplete
        }
    }
    func finish(stopped: Bool, into session: inout SessionData) {
        guard running else {
            session.notices.append("無法啟動 nettop，沒有網路資料。")
            return
        }
        if group.wait(timeout: .now() + (stopped ? 0.05 : 3.0)) == .timedOut {
            lock.lock()
            issuedStop = true
            lock.unlock()
            if process.isRunning { process.terminate() }
            if group.wait(timeout: .now() + 1.5) == .timedOut {
                if process.isRunning { process.interrupt() }
                session.notices.append("網路查詢逾時，本輪未納入網路統計。")
                return
            }
        }
        if result.isEmpty || !result.contains(where: { $0.total != nil }) {
            session.notices.append("nettop 未傳回可用的外部流量。可能受系統權限限制，無法由此判定流量為零。")
            return
        }
        session.networkBase = base
        session.network = result
        if tooFew || result.count < expected { session.notices.append("網路取樣提前結束，僅保留已完成的區間。") }
        if partial { session.notices.append("部分網路列缺少欄位，僅彙總可解析的資料。") }
    }
}
