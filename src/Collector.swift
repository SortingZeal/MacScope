import Darwin
import Foundation

// Keep this allow-list narrow. Names truncated to 15 characters by nettop
// are used only as a fallback to matching a PID from ps.
func productForProcess(_ basename: String) -> Product? {
    let name = (basename as NSString).lastPathComponent.lowercased()
    switch name {
    case "kavd", "klnagent", "klcsexec", "kav_agent", "kavagent", "kaspersky",
        "kaspersky endpoint protection", "kaspersky endpoint security", "com.kaspersky.k":
        return .kaspersky
    case "wdavdaemon", "wdavdaemon_unprivileged", "wdavdaemon_enterprise",
        "wdavdaemon_unpr", "wdavdaemon_ente", "epsext", "netext",
        "microsoft defender", "microsoft defender helper", "microsoft defen":
        return .defender
    case "symdaemon", "symsharedsettingsd", "symseplps", "symantec endpoint protection",
        "symantec endpoi", "com.broadcom.me", "symsharedsettin":
        return .symantec
    default:
        if name.hasPrefix("com.kaspersky.kav.") { return .kaspersky }
        if name.hasPrefix("com.microsoft.wdav.") { return .defender }
        if name.hasPrefix("com.broadcom.mes.") || name.hasPrefix("com.symantec.") { return .symantec }
        return nil
    }
}

// Drain the pipe concurrently so a large process list cannot fill it and
// block the child. Only data from these fixed local commands is read.
private final class CollectorOutput: @unchecked Sendable {
    var data: Data?
    let finished = DispatchSemaphore(value: 0)
}
private func collectCommand(_ path: String, _ args: [String], timeout: Double = 3.0) -> String? {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = args
    task.environment = ["LANG": "C", "LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    task.standardInput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    let pipe = Pipe()
    task.standardOutput = pipe
    let ended = DispatchSemaphore(value: 0)
    task.terminationHandler = { _ in ended.signal() }
    do { try task.run() } catch { return nil }
    let result = CollectorOutput()
    let output = pipe.fileHandleForReading
    DispatchQueue.global(qos: .utility).async {
        result.data = try? output.readToEnd()
        try? output.close()
        result.finished.signal()
    }
    if ended.wait(timeout: .now() + timeout) == .timedOut {
        // Only the diagnostic child created above can be terminated here.
        if task.isRunning { task.terminate() }
        if ended.wait(timeout: .now() + 0.25) == .timedOut && task.isRunning {
            _ = Darwin.kill(task.processIdentifier, SIGKILL)
        }
        return nil
    }
    guard result.finished.wait(timeout: .now() + 1.0) == .success,
        task.terminationStatus == 0, let outputData = result.data
    else { return nil }
    return String(decoding: outputData, as: UTF8.self)
}

enum CollectorParse {
    // Convert top-style memory quantities to MiB. Bare numbers represent bytes.
    static func memory(_ value: String) -> Double? {
        var s = value.uppercased().trimmingCharacters(in: CharacterSet(charactersIn: " +-\n\t"))
        if s.hasSuffix("IB") { s.removeLast(2) } else if s.hasSuffix("B") { s.removeLast() }
        let scale: [Character: Double] = ["K": 1 / 1024.0, "M": 1, "G": 1024, "T": 1_048_576]
        var multiplier = 1.0 / 1_048_576
        if let suffix = s.last, let unit = scale[suffix] {
            multiplier = unit
            s.removeLast()
        }
        guard let n = Double(s), n.isFinite, n >= 0 else { return nil }
        return n * multiplier
    }

    static func cpuTime(_ value: String) -> Double? {
        // TIME can be minutes:seconds.hundredths or hours:minutes:seconds.
        let components = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(components.count) else { return nil }
        var seconds = 0.0
        for (i, item) in components.enumerated() {
            guard let n = Double(item), n.isFinite, n >= 0, i == 0 || n < 60 else { return nil }
            seconds = seconds * 60 + n
        }
        return seconds
    }

    static func volumes(_ text: String, into s: inout Snapshot) {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 5 else { continue }
            if parts.last == "/System/Volumes/Data", let k = Double(parts[3]), k >= 0 {
                s.dataFreeMiB = k / 1024
            }
            if parts.last == "/System/Volumes/VM", let k = Double(parts[2]), k >= 0 { s.vmVolumeMiB = k / 1024 }
        }
    }

    static func first(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
            let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text)
        else { return nil }
        return String(text[r])
    }

    static func tasks(_ text: String) -> [Product: [TaskReading]] {
        var result = [Product: [TaskReading]]()
        for row in text.split(whereSeparator: \.isNewline) {
            let parts = row.split(maxSplits: 3, whereSeparator: \.isWhitespace)
            guard parts.count == 4, let pid = Int(parts[0]), pid > 0 else { continue }
            let name = (String(parts[3]).trimmingCharacters(in: .whitespaces) as NSString).lastPathComponent
            guard let product = productForProcess(name) else { continue }
            let item = TaskReading(
                pid: pid, name: name, cpu: Double(parts[1]),
                rssMiB: Double(parts[2]).map { $0 / 1024 })
            result[product, default: []].append(item)
        }
        return result
    }

    static func top(_ text: String, pid: Int, into value: inout Snapshot) {
        for row in text.split(whereSeparator: \.isNewline) {
            let parts = row.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 5, Int(parts[0]) == pid, parts[1].lowercased() == "kavd" else { continue }
            value.memMiB = memory(String(parts[2]))
            value.compressedMiB = memory(String(parts[3]))
            value.cpuSeconds = cpuTime(String(parts[4]))
            return
        }
    }

    static func assertions(_ text: String, into value: inout Snapshot) -> Set<Int> {
        var pids = Set<Int>()
        guard text.contains("Assertion status system-wide") || text.contains("Listed by owning process") else {
            return pids
        }
        var found = Set<String>()
        for row in text.split(whereSeparator: \.isNewline) where row.contains("Virus scan task with id") {
            let line = String(row)
            guard let p = first(#"pid\s+([0-9]+)\(kavd\)"#, in: line), let pid = Int(p),
                let id = first(#"Virus scan task with id\s+([0-9]+)"#, in: line)
            else { continue }
            pids.insert(pid)
            found.insert(id)
        }
        value.scanIDs = found.sorted()
        return pids
    }

    static func battery(_ text: String, into value: inout Snapshot) {
        if text.contains("'Battery Power'") {
            value.onBattery = true
        } else if text.contains("'AC Power'") {
            value.onBattery = false
        }
        if let row = text.split(whereSeparator: \.isNewline).first(where: { $0.contains("InternalBattery") }),
            let pct = first(#"([0-9]{1,3})%"#, in: String(row)), let charge = Int(pct),
            (0...100).contains(charge)
        {
            value.battery = charge
            let state = row.split(separator: ";").dropFirst().first?.trimmingCharacters(in: .whitespaces)
                .lowercased()
            switch state {
            case "charging", "finishing charge": value.charging = true
            case "charged", "discharging", "not charging", "ac attached": value.charging = false
            default: break
            }
        }
    }

    static func extensions(_ text: String, into value: inout Machine) {
        var kind = ""
        for row in text.split(whereSeparator: \.isNewline) {
            let line = String(row).lowercased()
            if line.hasPrefix("---") {
                if line.contains("com.apple.system_extension.endpoint_security") {
                    kind = "endpoint"
                } else if line.contains("com.apple.system_extension.network_extension") {
                    kind = "network"
                } else {
                    kind = ""
                }
                continue
            }
            guard kind != "" else { continue }
            let product: Product
            if line.contains("com.kaspersky.") {
                product = .kaspersky
            } else if line.contains("com.microsoft.wdav.") {
                product = .defender
            } else if line.contains("com.broadcom.mes.") || line.contains("com.symantec.") {
                product = .symantec
            } else {
                continue
            }
            let state: String
            if line.contains("[activated enabled]") {
                state = "已啟用"
            } else if line.contains("waiting for user") {
                state = "待核准"
            } else if line.contains("disabled]") {
                state = "未啟用"
            } else {
                state = "已列出，狀態未明"
            }
            if kind == "endpoint" {
                if value.extensions[product] != "已啟用" { value.extensions[product] = state }
            } else if value.netExt[product] != "已啟用" {
                value.netExt[product] = state
            }
        }
        if text.contains("extension(s)") || text.contains("com.apple.system_extension.") {
            for product in Product.allCases {
                if value.extensions[product] == nil { value.extensions[product] = "未列出" }
                if value.netExt[product] == nil { value.netExt[product] = "未列出" }
            }
        } else {
            value.notices.append("系統延伸清單格式無法判讀。")
        }
    }
}

func readSnapshot() -> Snapshot {
    var s = Snapshot()
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: s.thermal = "正常"
    case .fair: s.thermal = "略高"
    case .serious: s.thermal = "嚴重"
    case .critical: s.thermal = "危急"
    @unknown default: s.notices.append("未取得熱狀態。")
    }
    var asserted = Set<Int>()
    if let assertions = collectCommand("/usr/bin/pmset", ["-g", "assertions"]) {
        asserted = CollectorParse.assertions(assertions, into: &s)
    }
    if s.scanIDs == nil { s.notices.append("未取得掃描防睡要求。") }
    if let batt = collectCommand("/usr/bin/pmset", ["-g", "batt"]) {
        CollectorParse.battery(batt, into: &s)
    }
    if s.battery == nil { s.notices.append("未取得內建電池讀值，桌機可忽略。") }
    if let output = collectCommand("/usr/sbin/sysctl", ["-n", "kern.memorystatus_vm_pressure_level"]) {
        s.pressure = Int(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    if s.pressure == nil { s.notices.append("未取得記憶體壓力。") }
    if let output = collectCommand("/usr/sbin/sysctl", ["vm.swapusage"]),
        let qty = CollectorParse.first(#"\bused\s*=\s*([0-9.]+[KMGT]?)"#, in: output)
    {
        s.swapMiB = CollectorParse.memory(qty)
    }
    if s.swapMiB == nil { s.notices.append("未取得全機交換空間用量。") }
    if let disks = collectCommand("/bin/df", ["-k", "/System/Volumes/Data", "/System/Volumes/VM"]) {
        CollectorParse.volumes(disks, into: &s)
    }
    if s.dataFreeMiB == nil || s.vmVolumeMiB == nil {
        s.notices.append("無法取得完整的資料卷或 VM 卷空間。")
    }
    guard let ps = collectCommand("/bin/ps", ["-A", "-o", "pid=,pcpu=,rss=,comm="]) else {
        s.notices.append("無法讀取程序清單，CPU 與程序記憶體欄位留空。")
        return s
    }
    s.tasks = CollectorParse.tasks(ps)
    let candidates = (s.tasks[.kaspersky] ?? []).filter { $0.name.lowercased() == "kavd" }
    // Prefer the running scan's owner. A short-lived query process may also
    // be called kavd. Do not launch the antivirus executable to query it.
    let selected = candidates.max {
        let a = (asserted.contains($0.pid) ? 1 : 0, $0.cpu ?? -1, $0.rssMiB ?? -1)
        let b = (asserted.contains($1.pid) ? 1 : 0, $1.cpu ?? -1, $1.rssMiB ?? -1)
        return a < b
    }
    guard let pid = selected?.pid else {
        s.notices.append("未見 kavd 程序。")
        return s
    }
    s.kavdPID = pid
    if let top = collectCommand(
        "/usr/bin/top", ["-l", "1", "-pid", String(pid), "-stats", "pid,command,mem,cmprs,time"], timeout: 5.0)
    {
        CollectorParse.top(top, pid: pid, into: &s)
    }
    if s.memMiB == nil || s.compressedMiB == nil || s.cpuSeconds == nil {
        s.notices.append("top 未回傳完整的 kavd 記憶體或 CPU 時間。")
    }
    return s
}

func readMachine() -> Machine {
    let system = ProcessInfo.processInfo
    let os = system.operatingSystemVersion
    var m = Machine(
        system: "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
        ramGiB: Double(system.physicalMemory) / 1_073_741_824, cores: system.processorCount,
        networkInterfaces: [], extensions: [:], netExt: [:])
    if let info = collectCommand("/usr/sbin/scutil", ["--nwi"]),
        let list = CollectorParse.first(#"Network interfaces:\s*([a-zA-Z0-9_ .-]+)"#, in: info)
    {
        m.networkInterfaces = list.split(whereSeparator: \.isWhitespace).map(String.init)
    }
    if m.networkInterfaces.isEmpty { m.notices.append("未讀到作用中的網路介面。") }
    if let route = collectCommand("/sbin/route", ["-n", "get", "default"]) {
        m.defaultInterface = CollectorParse.first(#"\binterface:\s*([A-Za-z0-9_.-]+)"#, in: route)
    }
    if m.defaultInterface == nil { m.notices.append("未讀到 IPv4 預設介面。") }
    if let list = collectCommand("/usr/bin/systemextensionsctl", ["list"], timeout: 5.0) {
        CollectorParse.extensions(list, into: &m)
    } else {
        m.notices.append("未取得系統延伸清單。")
    }
    return m
}
