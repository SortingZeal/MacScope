import Foundation

func reportHome() -> URL {
    let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    return root.appendingPathComponent("MacScope/Reports", isDirectory: true)
}
func stamp(_ d: Date, _ format: String = "yyyy-MM-dd HH:mm:ss Z") -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = format
    return formatter.string(from: d)
}
func ntext(_ x: Double?, _ places: Int = 1) -> String {
    guard let x = x, x.isFinite else { return "" }
    return String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"), places, x)
}
func numText<T: BinaryInteger>(_ n: T?) -> String { n.map { String($0) } ?? "" }
func taskSignal(_ s: Snapshot) -> String {
    guard let ids = s.scanIDs else { return "無法取得" }
    return ids.isEmpty ? "未見防睡要求" : "工作 " + ids.joined(separator: "、")
}
func energySource(_ s: Snapshot) -> String {
    guard let batt = s.onBattery else { return "" }
    return batt ? "電池" : (s.charging == true ? "充電中" : "外接電源")
}
private func row(_ fields: [String]) -> String {
    fields.map { v in
        var text = v.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        if let first = text.first, "=+@-\t".contains(first), Double(text) == nil { text = "'" + text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }.joined(separator: ",") + "\r\n"
}
private let cpuHeader = [
    "時間_本機含時區", "kavd_PID", "MEM_MiB", "CMPRS_MiB", "kavd_RSS_MiB", "kavd_CPU_pct", "Defender_CPU_pct",
    "Symantec_MES_CPU_pct", "kavd_累計CPU秒", "Swap_MiB_全機", "資料卷可用_MiB", "VM卷已用_MiB", "壓力代碼", "熱狀態", "電量_pct",
    "供電", "防睡訊號", "已觀察產品及PID", "備註",
]
private func snapshotLine(_ s: Snapshot) -> String {
    let rss = s.tasks[.kaspersky]?.first(where: { $0.pid == s.kavdPID })?.rssMiB
    var fields = [
        stamp(s.time), numText(s.kavdPID), ntext(s.memMiB, 2), ntext(s.compressedMiB, 2), ntext(rss, 2),
    ]
    fields += Product.allCases.map { ntext(s.cpu($0)) }
    fields += [
        ntext(s.cpuSeconds, 2), ntext(s.swapMiB, 2), ntext(s.dataFreeMiB, 2), ntext(s.vmVolumeMiB, 2),
        numText(s.pressure), s.thermal ?? "", numText(s.battery), energySource(s), taskSignal(s),
    ]
    let labels = Product.allCases.flatMap { key in
        (s.tasks[key] ?? []).map { key.rawValue + "." + String($0.pid) }
    }
    fields += [labels.joined(separator: " / "), s.notices.joined(separator: " ")]
    return row(fields)
}
private func networkCSV(_ s: SessionData) -> String {
    var names = ["區間終點_本機含時區_估計", "間隔秒", "類別", "接收_B", "傳送_B", "re_tx"]
    names.append("狀態")
    var csv = "\u{FEFF}" + row(names)
    for point in s.network {
        func line(_ label: String, _ b: Bytes?) -> String {
            row([
                stamp(point.time), String(s.netInterval), label, numText(b?.received), numText(b?.sent),
                numText(b?.retransmit), b == nil ? "未觀察到獨立列" : "區間差值",
            ])
        }
        csv += line("全部可見程序", point.total)
        for key in Product.allCases { csv += line(key.rawValue, point.products[key]) }
    }
    if s.network.isEmpty { csv += row(["", String(s.netInterval), "全部可見程序", "", "", "", "無可用樣本"]) }
    return csv
}
final class RunControl {
    private let lock = NSLock()
    private var cancel = false
    func stop() {
        lock.lock()
        cancel = true
        lock.unlock()
    }
    var stopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancel
    }
}
struct Outcome {
    var data: SessionData
    var folder: URL
}
func collect(seconds: Int, root: URL, control: RunControl, onReading: @escaping (Snapshot, Int, Int) -> Void)
    throws -> Outcome
{
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let folder = root.appendingPathComponent(
        stamp(Date(), "yyyyMMdd-HHmmss") + "-" + UUID().uuidString.prefix(6), isDirectory: true)
    try fm.createDirectory(
        at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let cpuFile = folder.appendingPathComponent("samples.csv")
    try ("\u{FEFF}" + row(cpuHeader)).write(to: cpuFile, atomically: true, encoding: .utf8)
    let stream = try FileHandle(forWritingTo: cpuFile)
    defer { try? stream.close() }
    _ = try stream.seekToEnd()
    let machine = readMachine()
    let period = seconds <= 60 ? 5 : (seconds <= 600 ? 15 : 30)
    let interval = seconds <= 60 ? 2 : (seconds <= 600 ? 5 : 10)
    let t0 = Date()
    var data = SessionData(
        start: t0, end: t0, requestedSeconds: seconds, machine: machine, netInterval: interval)
    let reader = NetworkReader()
    reader.start(seconds: seconds, interval: interval)
    var finished = false
    defer { if !finished { reader.finish(stopped: true, into: &data) } }
    var next = 0.0
    let duration = Double(seconds)
    var last = 0.0
    while !control.stopped {
        let elapsed = Date().timeIntervalSince(t0)
        if elapsed < -1 {
            data.notices.append("系統時間往回調整，取樣已結束。")
            control.stop()
            break
        }
        if elapsed < next {
            Thread.sleep(forTimeInterval: min(0.2, next - elapsed))
            continue
        }
        if elapsed - last > Double(period) * 1.8 { data.notices.append("取樣出現較長間隔，可能曾睡眠或系統忙碌。網路時間點依設定間隔估算。") }
        last = elapsed
        let s = readSnapshot()
        reader.update(s)
        data.snapshots.append(s)
        try stream.write(contentsOf: Data(snapshotLine(s).utf8))
        onReading(s, min(seconds, Int(elapsed)), period)
        if elapsed >= duration - 0.05 { break }
        next = min(
            duration, (floor(max(elapsed, Date().timeIntervalSince(t0)) / Double(period)) + 1) * Double(period))
    }
    data.stopped = control.stopped
    data.end = Date()
    reader.finish(stopped: data.stopped, into: &data)
    finished = true
    if data.end.timeIntervalSince(t0) > duration + max(8, duration * 0.1) {
        data.notices.append("實際時間超過預定時間，網路樣本可能沒有涵蓋整段觀測。")
    }
    try networkCSV(data).write(
        to: folder.appendingPathComponent("network.csv"), atomically: true, encoding: .utf8)
    try makeHTML(data).write(
        to: folder.appendingPathComponent("report.html"), atomically: true, encoding: .utf8)
    return Outcome(data: data, folder: folder)
}
