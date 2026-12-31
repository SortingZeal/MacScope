import Foundation

// Self-contained report. Typeset fields here, leaving unknown measurements absent.
private struct HTMLReport {
    let s: SessionData
    private var rows: [Snapshot] { s.snapshots }
    private let none = "—"
    private let colors = ["#006f68", "#315eac", "#b54927"]
    private let products = Product.allCases
    private let date: DateFormatter = {
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX")
        d.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return d
    }()
    init(_ session: SessionData) { s = session }

    private func stamp(_ value: Date) -> String { date.string(from: value) }
    private func clock(_ value: Date) -> String { String(stamp(value).suffix(8)) }
    private func n(_ value: Double, _ places: Int = 1) -> String {
        guard value.isFinite else { return none }
        return String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"), places, value)
    }
    private func digits(_ value: Int64) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        f.groupingSize = 3
        return f.string(from: NSNumber(value: value)) ?? String(value)
    }
    private func duration(_ seconds: Double) -> String {
        let t = max(0, Int(seconds.rounded()))
        if t < 60 { return "\(t) 秒" }
        return "\(t/60) 分 \(t%60) 秒"
    }
    private func median(_ numbers: [Double]) -> Double? {
        let a = numbers.filter(\.isFinite).sorted()
        guard !a.isEmpty else { return nil }
        return (a[(a.count - 1) / 2] + a[a.count / 2]) / 2
    }
    private func clean(_ value: String) -> String {
        // These inputs should be short summaries; never include raw command output.
        let text = String(value.prefix(240))
        let sensitive =
            #"(https?://\S+|/[^\s，。；）]+|[a-zA-Z0-9._+-]+@[a-zA-Z0-9._-]+|\b(?:\d{1,3}\.){3}\d{1,3}\b|(?:[A-Fa-f0-9]{0,4}:){3,}[A-Fa-f0-9:]+|\b(?:[a-zA-Z0-9_-]+\.)+[A-Za-z]{2,}\b)"#
        return text.replacingOccurrences(of: sensitive, with: "［隱去］", options: .regularExpression)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
    private func iface(_ text: String) -> String? {
        text.range(of: #"^[a-zA-Z]{1,12}[0-9]{1,5}$"#, options: .regularExpression) == nil ? nil : text
    }
    private func bullet(_ index: Int) -> String {
        "<i style='background:\(colors[index])'></i>\(products[index].rawValue)"
    }
    private func cpuReadings(_ product: Product) -> [Double] {
        rows.compactMap { $0.cpu(product) }.filter { $0.isFinite && $0 >= 0 }
    }
    private func percent(_ value: Double?) -> String { value.map { n($0) + "%" } ?? none }
    private func memory(_ value: Double?) -> String {
        guard let v = value, v.isFinite else { return none }
        return v >= 1024 ? n(v / 1024, 2) + " GiB" : n(v) + " MiB"
    }
    private func card(_ title: String, _ number: String, _ foot: String) -> String {
        "<div class='card'><span>\(title)</span><b>\(number)</b><small>\(foot)</small></div>"
    }
    private func heading(_ num: String, _ title: String) -> String { "<h2><em>\(num)</em>\(title)</h2>" }
    private func table(_ header: [String], _ data: [[String]]) -> String {
        let th = header.map { "<th scope='col'>" + $0 + "</th>" }.joined()
        var html = "<div class='wrap'><table><thead><tr>\(th)</tr></thead><tbody>"
        for row in data {
            html += "<tr><th scope='row'>" + row[0] + "</th>"
            html += row.dropFirst().map { "<td>" + $0 + "</td>" }.joined() + "</tr>"
        }
        return html + "</tbody></table></div>"
    }
    private func energy(_ r: Snapshot) -> String {
        guard let mode = r.onBattery else { return "供電未知" }
        if mode { return "電池供電" }
        return r.charging == true ? "接電充電中" : "外接電源"
    }
    private func summary() -> String {
        let cpu = cpuReadings(.kaspersky)
        let a = card("kavd CPU 中位數", percent(median(cpu)), "有效取樣 \(cpu.count) / \(rows.count)")
        let b = card("kavd 最後一次 MEM", memory(rows.last?.memMiB), "含壓縮資料，與 RSS 分開看")
        let bat = rows.compactMap(\.battery)
        var power = none
        if let begin = bat.first, let end = bat.last, bat.count > 1 {
            let diff = end - begin
            power = (diff > 0 ? "+" : "") + String(diff) + " 個百分點"
        }
        let desc =
            bat.count > 1 ? "\(bat.first!)% → \(bat.last!)%　全機電量" : (bat.first.map { "\($0)%　僅一筆" } ?? "未取得電量")
        return "<div class='cards'>\(a)\(b)\(card("首末有效電量差",power,desc))</div>"
    }

    private func cpuChart() -> String {
        let series = products.map { p in rows.map { $0.cpu(p) } }
        let all = series.flatMap { $0 }.compactMap { $0 }.filter { $0.isFinite && $0 >= 0 }
        guard let first = rows.first, let last = rows.last, let mx = all.max(), last.time > first.time else {
            return "<p class='note'>尚無足夠的時間序列可繪製 CPU 趨勢。</p>"
        }
        let cap = max(100, (mx / 100).rounded(.up) * 100)
        let span = last.time.timeIntervalSince(first.time)
        let intervals = zip(rows, rows.dropFirst()).map { $1.time.timeIntervalSince($0.time) }
        let cutoff = 2.1 * (median(intervals.filter { $0 > 0 }) ?? span)
        var content = "<svg viewBox='0 0 720 150' role='img' aria-label='依實際取樣時間顯示三套防護的 CPU 百分比'>"
        for j in 0...2 {
            let y = 13 + 49 * j
            content +=
                "<line x1='54' y1='\(y)' x2='713' y2='\(y)' stroke='#d5e3e7'/><text x='45' y='\(y+4)' text-anchor='end'>\(n(cap*Double(2-j)/2,0))%</text>"
        }
        for j in 0...4 {
            let time = first.time.addingTimeInterval(span * Double(j) / 4)
            let pos = j == 0 ? "start" : (j == 4 ? "end" : "middle")
            if j == 0 || j == 4 || span >= 4 {
                content += "<text x='\(54+659*j/4)' y='135' text-anchor='\(pos)'>\(clock(time))</text>"
            }
        }
        for (index, values) in series.enumerated() {
            var path = ""
            var dots = ""
            var previous: Date?
            for (i, v) in values.enumerated() {
                guard let value = v, value.isFinite, value >= 0 else {
                    previous = nil
                    continue
                }
                let time = rows[i].time
                let x = n(54 + 659 * time.timeIntervalSince(first.time) / span)
                let y = n(111 - 98 * value / cap)
                let connected = previous.map { time.timeIntervalSince($0) <= cutoff } ?? false
                path += (connected ? "L" : "M") + x + " " + y
                if !connected || rows.count <= 60 {
                    dots += "<circle cx='\(x)' cy='\(y)' r='2.4'/>"
                }
                previous = time
            }
            content +=
                "<g fill='\(colors[index])'><path d='\(path)' fill='none' stroke='\(colors[index])' stroke-width='2' stroke-linejoin='round'/>\(dots)</g>"
        }
        return content + "</svg>"
    }
    private func cpuSection() -> String {
        var t = [[String]]()
        for (i, product) in products.enumerated() {
            let values = cpuReadings(product)
            t.append([
                bullet(i), "\(values.count) / \(rows.count)", percent(values.min()), percent(median(values)),
                percent(values.max()),
            ])
        }
        var cumulative = ""
        if let a = rows.first, let b = rows.last, let pid = a.kavdPID, rows.allSatisfy({ $0.kavdPID == pid }),
            let c0 = a.cpuSeconds, let c1 = b.cpuSeconds, c1 >= c0, b.time.timeIntervalSince(a.time) >= 5
        {
            let elapsed = b.time.timeIntervalSince(a.time)
            let cores = (c1 - c0) / elapsed
            if cores.isFinite {
                cumulative =
                    "<p>kavd（PID \(pid)）在 \(n(elapsed)) 秒內累計使用 \(n(c1-c0)) 秒 CPU 時間，區間平均約為 \(n(cores,2)) 個核心。</p>"
            }
        }
        return heading("01", "防護程序的 CPU 用量") + cpuChart() + table(["取樣範圍", "有效筆數", "最低", "中位數", "最高"], t)
            + cumulative + """
                <p class="fine">100% 約為一個 CPU 核心。Kaspersky 計 kavd，Defender 合計取樣時可見的 wdavdaemon、wdavdaemon_unprivileged 與 epsext，Symantec 計 Broadcom MES 延伸。各列只納入有效讀值，取樣範圍和筆數可能不同。</p>
                """
    }
    private func memorySection() -> String {
        var t = [[String]]()
        let pids = Set(rows.compactMap(\.kavdPID))
        let stable = pids.count == 1 && rows.allSatisfy { $0.kavdPID != nil }
        let valid = rows.compactMap(\.memMiB)
        var findings = "kavd 的 MEM 可用取樣不足，無法比較首末差異。"
        if let a = valid.first, let b = valid.last, valid.count > 1 {
            if stable {
                let change = b - a
                findings =
                    change == 0
                    ? "同一個 kavd 程序首末 MEM 讀值相同。"
                    : "同一個 kavd 程序首末 MEM 相差 \(memory(abs(change)))，末值較\(change>0 ? "高" : "低")。"
            } else {
                findings = "程序編號改變或部分時點缺失，無法確認前後為同一個 kavd。"
            }
        }
        let fields: [(String, (Snapshot) -> Double?)] = [
            ("kavd MEM", { $0.memMiB }), ("kavd CMPRS", { $0.compressedMiB }),
            ("kavd RSS", { r in r.tasks[.kaspersky]?.first(where: { $0.pid == r.kavdPID })?.rssMiB }),
            ("全機 Swap", { $0.swapMiB }),
        ]
        for (name, extract) in fields {
            let values = rows.compactMap(extract)
            t.append([
                name, memory(values.first), memory(values.last), memory(values.max()), String(values.count),
            ])
        }
        let pressures = rows.compactMap(\.pressure)
        let o = pressures.filter { $0 == 2 }.count
        let c = pressures.filter { $0 == 4 }.count
        let pressure = pressures.isEmpty ? "未取得記憶體壓力。" : "記憶體壓力共 \(pressures.count) 筆，警告 \(o) 筆、危急 \(c) 筆。"
        let thermal = Set(rows.compactMap(\.thermal)).sorted().map(clean)
        let heat = thermal.isEmpty ? "未取得熱狀態。" : "系統熱狀態包含" + thermal.joined(separator: "、") + "。"
        return heading("02", "記憶體與系統負載") + table(["指標", "首筆有效值", "末筆有效值", "最高值", "筆數"], t) + """
            <p class="note">\(findings)\(pressure)\(heat)</p>
            <p class="fine">MEM 與壓縮記憶體 CMPRS 有重疊，請勿相加。RSS 只計當時常駐的部分。Swap 涵蓋全機。首末差異不足以證明記憶體洩漏。</p>
            """
    }
    private func batterySection() -> String {
        let modes = rows.compactMap(\.onBattery)
        let battery = rows.filter { $0.battery != nil }
        let detail: String
        if let first = battery.first, let last = battery.last, battery.count > 1 {
            let dt = last.time.timeIntervalSince(first.time)
            let drop = first.battery! - last.battery!
            let text = "\(clock(first.time)) 至 \(clock(last.time))，電量由 \(first.battery!)% 變為 \(last.battery!)%。"
            if modes.count == rows.count && modes.allSatisfy({ $0 }) && dt >= 600 && drop > 0 {
                detail = text + "各次取樣均為電池供電，兩端估算每小時下降 \(n(Double(drop)*3600/dt)) 個百分點。無法據此估算單一程序耗電。"
            } else {
                detail = text + "僅在所有取樣都使用電池、首末間隔至少 10 分鐘且電量下降時，估算放電速度。"
            }
        } else {
            detail = "電量有效取樣不足兩筆，無法比較起訖差異。"
        }
        let power = rows.last.map(energy) ?? none
        let signals = rows.compactMap(\.scanIDs)
        var state = "無法讀取防睡要求。"
        if !signals.isEmpty {
            let count = signals.filter { !$0.isEmpty }.count
            let last = rows.last?.scanIDs.map { $0.isEmpty ? "未見要求" : "仍有要求" } ?? "讀值缺失"
            let ids = Set(
                signals.flatMap { $0 }.filter {
                    $0.range(of: #"^[0-9]{1,16}$"#, options: .regularExpression) != nil
                }
            ).sorted()
            state = "\(signals.count) 筆有效查詢中有 \(count) 筆可見掃描防睡要求，最後一次取樣\(last)。"
            if !ids.isEmpty {
                let subset = ids.prefix(4).joined(separator: "、")
                state += "觀察到工作編號 " + subset + (ids.count > 4 ? " 等。" : "。")
            }
        }
        return heading("03", "供電狀態與掃描訊號") + """
            <p><strong>最後一次供電狀態　\(power)</strong></p><p>\(detail)</p>
            <p>\(state)防睡訊號只表示程序向 macOS 提出避免閒置睡眠的要求，無法判斷掃描進度或是否完成。</p>
            """
    }
    private func networkSection() -> String {
        let points = s.network
        var t = [[String]]()
        var summary = "未取得可用的網路區間。"
        if let a = s.networkBase, let b = points.last?.time, let dt = s.networkSeconds {
            summary = "約 \(clock(a)) 至 \(clock(b))，共 \(points.count) 個區間，涵蓋 \(duration(dt))。"
        }
        for i in 0...products.count {
            let aggregate = i == products.count
            let label = aggregate ? "全部可見程序" : bullet(i)
            let values = points.compactMap { p in aggregate ? p.total : p.products[products[i]] }
            let valid = "\(values.count) / \(points.count)"
            guard !values.isEmpty else {
                t.append([label, points.isEmpty ? none : valid, none, none, none, none])
                continue
            }
            let rx = values.reduce(Int64(0)) { $0 + $1.received }
            let tx = values.reduce(Int64(0)) { $0 + $1.sent }
            let rt = values.compactMap(\.retransmit)
            let retr = rt.count == values.count ? digits(rt.reduce(0, +)) : none
            var speed = none
            if values.count == points.count, let secs = s.networkSeconds {
                let v = Double(rx + tx) * 8 / 1_000_000 / secs
                speed = (v > 0 && v < 0.001) ? "&lt;0.001" : n(v, 3)
            }
            t.append([label, valid, digits(rx), digits(tx), retr, speed])
        }
        return heading("04", "外部網路流量") + "<p>\(summary)</p>"
            + table(["程序歸屬", "可見區間", "接收 B", "送出 B", "re-tx", "Mbps"], t) + """
                <p class="fine">nettop 排除基準列，依約 \(s.netInterval) 秒的間隔估計時間。收發欄只加總可見的程序差值。末列已包含各產品。可見區間完整時，平均速率按收發合計位元數除以估計秒數計算。re-tx 為工具的重傳欄合計，不另加回流量。</p>
                <p class="note">未見程序列時無法判定流量為零。網路欄彙總各產品可辨識的相關程序，範圍可能比 CPU 表更廣。這些資料不能判定線路頻寬、延遲、丟包率或應用程式耗電量。</p>
                """
    }
    private func machineSection() -> String {
        let machine = s.machine
        let items = machine.networkInterfaces.compactMap(iface)
        let route = machine.defaultInterface.flatMap(iface) ?? none
        let header = "<p>系統列出的介面　\(items.isEmpty ? none:items.joined(separator:"、"))　 ·　預設路由介面　\(route)</p>"
        let t = products.enumerated().map { i, p in
            [bullet(i), machine.extensions[p].map(clean) ?? none, machine.netExt[p].map(clean) ?? none]
        }
        return heading("05", "網路介面與防護延伸功能") + header + table(["產品", "端點安全性延伸", "網路延伸"], t) + """
            <p class="fine">以上是查詢當下的狀態。端點延伸啟用無法單獨證明多套防護同時過濾連線或反覆檢查同一檔案。此報告只列程序彙總，不包含封包、連線位址或連接埠。</p>
            """
    }
    private func diskSection() -> String {
        let fields: [(String, (Snapshot) -> Double?)] = [
            ("資料卷可用", { $0.dataFreeMiB }), ("VM 卷已用", { $0.vmVolumeMiB }), ("全機 Swap 已用", { $0.swapMiB }),
        ]
        var t = [[String]]()
        for (name, extract) in fields {
            let values = rows.compactMap(extract)
            let delta: String
            if values.count >= 2, let a = values.first, let b = values.last {
                delta = (b == a ? "持平" : (b > a ? "+" : "−") + memory(abs(b - a)))
            } else {
                delta = none
            }
            t.append([
                name, memory(values.first), memory(values.last), memory(values.min()), memory(values.max()),
                delta,
            ])
        }
        let comparable = rows.filter { $0.dataFreeMiB != nil && $0.vmVolumeMiB != nil && $0.swapMiB != nil }
        var description = "至少需要兩筆同時具備三項讀值的樣本，才能比較磁碟與交換空間。"
        if let a = comparable.first, let b = comparable.last, comparable.count > 1 {
            let lost = a.dataFreeMiB! - b.dataFreeMiB!
            let vm = b.vmVolumeMiB! - a.vmVolumeMiB!
            let swap = b.swapMiB! - a.swapMiB!
            let movement = lost == 0 ? "持平" : (lost > 0 ? "減少" : "增加") + memory(abs(lost))
            description = "從 " + clock(a.time) + " 到 " + clock(b.time) + "，資料卷可用空間" + movement + "。"
            if lost > 0 && vm > 0 && swap > 0 {
                description += "同時段 VM 卷占用與 Swap 讀值都增加。可再比對記憶體壓力及其他程式的檔案變化。"
            } else if lost > 0 && vm <= 0 {
                description += "VM 卷占用未同步增加，若趨勢持續，請由 IT 核對日誌、快取、暫存及其他大型檔案。"
            } else {
                description += "請對照不同時段的最低可用空間，確認容量變化是否持續。"
            }
        }
        let valid = rows.compactMap(\.dataFreeMiB)
        let floorValue = valid.min()
        let lowTime = rows.first(where: { $0.dataFreeMiB == floorValue })?.time
        let caveat =
            (floorValue != nil && lowTime != nil)
            ? "本輪最低可用空間為 " + memory(floorValue) + "，首次出現在 " + clock(lowTime!) + "。" : ""
        var chart = ""
        if valid.count > 1, let lo = valid.min(), let hi = valid.max(), let first = rows.first,
            let last = rows.last, last.time > first.time
        {
            let low = floor(lo / 1024)
            let high = max(low + 1, ceil(hi / 1024))
            let span = last.time.timeIntervalSince(first.time)
            var path = ""
            var prior: Date?
            let gaps = zip(rows, rows.dropFirst()).map { $1.time.timeIntervalSince($0.time) }
            let limit = 2.1 * (median(gaps) ?? span)
            for sample in rows {
                guard let x = sample.dataFreeMiB else {
                    prior = nil
                    continue
                }
                let join = prior.map { sample.time.timeIntervalSince($0) < limit } ?? false
                path +=
                    (join ? "L" : "M") + n(64 + 641 * sample.time.timeIntervalSince(first.time) / span) + " "
                    + n(103 - 88 * (x / 1024 - low) / (high - low))
                prior = sample.time
            }
            chart =
                "<svg viewBox='0 0 720 140' role='img' aria-label='資料卷可用空間，以 GiB 顯示'><path d='M64 15H705 M64 59H705 M64 103H705' stroke='#d5e3e7' stroke-width='1'/><text x='58' y='19' text-anchor='end'>"
                + n(high, 0) + " GiB</text><text x='58' y='107' text-anchor='end'>" + n(low, 0)
                + " GiB</text><path d='" + path
                + "' fill='none' stroke='#006f68' stroke-width='2.5'/><text x='64' y='126'>" + clock(first.time)
                + "</text><text x='705' y='126' text-anchor='end'>" + clock(last.time) + "</text></svg>"
        }
        return heading("06", "資料卷可用空間與虛擬記憶體") + chart + table(["全機指標", "首筆", "末筆", "最低", "最高", "首末變化"], t) + """
            <p class="note">\(description)\(caveat)</p>
            <p>可用空間取自 df 的 Data 卷。VM 卷空間與系統 Swap 用量互有重疊。請勿相加，也不要把全機空間變化直接歸因於單一防護程式。</p>
            <p class="fine">磁碟寫入量包含重複改寫，無法代表新增的檔案容量。工具不檢查檔案內容，未讀取產品的隔離區或私人目錄。</p>
            """
    }
    private func notes() -> String {
        var unique = Set<String>()
        let messages = (s.machine.notices + s.notices + rows.flatMap(\.notices)).map(clean).filter {
            !$0.isEmpty && unique.insert($0).inserted
        }
        let text =
            messages.isEmpty
            ? "<p>本輪沒有工具回報的額外警示。</p>" : "<ul>" + messages.map { "<li>\($0)</li>" }.joined() + "</ul>"
        return heading("07", "取樣紀錄與限制") + text + """
            <p class="fine">「—」表示未取得或無法計算。讀值為 0 代表該欄在觀測期間回報零值。CPU、記憶體、電量和網路各自取樣，請依時間比對。若要查證影響，可在相同亮度、電源與工作內容下重做測試，並保留兩次的 CSV。</p>
            """
    }
    func render() -> String {
        let machine = s.machine
        let ram = machine.ramGiB > 0 ? n(machine.ramGiB, 1) + " GiB RAM" : "RAM 未知"
        let cores = machine.cores > 0 ? "\(machine.cores) 核心" : "核心數未知"
        let mode = s.stopped ? "提前停止" : "取樣結束"
        let tz = TimeZone.current.secondsFromGMT(for: s.start)
        let zone = String(format: "UTC%@%02d:%02d", tz >= 0 ? "+" : "−", abs(tz) / 3600, abs(tz) / 60 % 60)
        let start = stamp(s.start)
        let end = stamp(s.end)
        let title = "Mac 效能分析　" + start
        return """
            <!doctype html><html lang="zh-Hant-TW"><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
            <title>\(title)</title><style>
            *{box-sizing:border-box}body{margin:0;background:#e7eef1;color:#193845;font:15px/1.55 -apple-system,BlinkMacSystemFont,"PingFang TC",sans-serif;font-variant-numeric:tabular-nums}
            main{max-width:965px;margin:28px auto}article{background:#fff;padding:42px 46px;margin:0 0 20px;border-radius:16px;box-shadow:0 6px 24px #1738460e}
            header{border-top:4px solid #006f68;padding-top:13px}header div,footer{display:flex;flex-wrap:wrap;gap:6px;justify-content:space-between;font-size:.85em;font-weight:600;color:#006f68}
            h1{font-size:2em;line-height:1.23;margin:.3em 0 .2em;color:#0d2f43;letter-spacing:-.02em}h2{font-size:1.25em;color:#103348;margin:1.3em 0 .55em}em{font-size:.8em;font-weight:650;color:#006f68;margin-right:.9em;font-style:normal}p{margin:.5em 0}
            .cards{display:grid;grid-template-columns:repeat(3,1fr);gap:12px;margin:1.15em 0}.card{padding:14px 16px;background:#edf6f5;border-radius:9px;color:#005c56;border:1px solid #d8eae8}
            .card b{display:block;font-size:1.6em;letter-spacing:-.03em}.card span{font-size:.9em;font-weight:600}.card:last-child{color:#993d21;background:#fff3eb;border-color:#f7e1d4}
            .wrap{overflow-x:auto}table{border-collapse:collapse;width:100%;font-size:.93em;white-space:nowrap}
            td,th{padding:.5em .8em;text-align:right;border-bottom:1px solid #d7e4e7}th:first-child{text-align:left}thead th{background:#103348;color:#fff}tbody tr:nth-child(even){background:#f2f6f8}
            i{display:inline-block;width:.62em;height:.62em;border-radius:50%;margin-right:.5em}svg{display:block;width:100%;margin:6px 0;color:#4c626f}text{font-size:11px;fill:#4c626f}
            .fine,small{color:#47616f;font-size:.88em}small{display:block}.note{border-left:3px solid #006f68;background:#eff7f6;padding:.65em 1em;font-size:.95em;margin:.8em 0}
            footer{margin-top:1.5em;padding-top:.8em;border-top:1px solid #d1e1e4;color:#4b6571}ul{padding-left:1.4em;font-size:.92em}li{margin:.3em 0;overflow-wrap:anywhere}
            @media screen and (max-width:720px){main{margin:0}article{padding:22px 16px;border-radius:0}body{font-size:14px}.cards{grid-template-columns:1fr}.card{padding:10px 14px}.card b{font-size:1.4em}h1{font-size:1.65em}text{font-size:13px}}
            @page{size:A4;margin:13mm 14mm}
            @media print{*{-webkit-print-color-adjust:exact;print-color-adjust:exact}body{background:white;font-size:9.4pt;line-height:1.4}main{margin:0;max-width:none}article{margin:0;padding:0;box-shadow:none;border-radius:0}article+article{break-before:page}
            header{padding-top:7px}thead th{background:#f0f5f7;color:#103348}section,h2,svg,table,.cards,.note{break-inside:avoid}h2{break-after:avoid;margin:.95em 0 .45em}.card{padding:8px 11px}.cards{margin:.9em 0}.wrap{overflow:visible}td,th{padding:.37em .55em}svg{max-height:136px}footer{margin-top:1em}}
            </style></head><body><main>
            <article>
            <header><div><span>MAC　／　效能觀測</span><span>\(mode)　·　\(rows.count) 筆系統取樣</span></div>
            <h1>防護程序與系統負載</h1><p>\(start) 至 \(end)　\(zone)</p>
            <p class="fine">\(clean(machine.system))　·　\(cores)　·　\(ram)　·　預定 \(duration(Double(s.requestedSeconds)))　·　實際 \(duration(s.end.timeIntervalSince(s.start)))</p></header>
            \(summary())
            <section>\(cpuSection())</section><section>\(memorySection())</section>
            <footer><span>Mac 效能分析　／　本機觀測報告</span><span>\(start)</span></footer>
            </article>
            <article><header><div><span>MAC　／　供電與連線</span><span>\(start)　\(zone)</span></div><h1>電池、網路與防護狀態</h1></header>
            <section>\(batterySection())</section><section>\(networkSection())</section>
            <section>\(machineSection())</section>
            <footer><span>Mac 效能分析　／　本機觀測報告</span><span>\(start)</span></footer></article>
            <article><header><div><span>MAC　／　儲存空間</span><span>\(start)　\(zone)</span></div><h1>磁碟空間的變化</h1></header>
            <section>\(diskSection())</section>\(notes())
            <footer><span>Mac 效能分析　／　本機觀測報告</span><span>\(start)</span></footer></article></main></body></html>
            """
    }
}

func makeHTML(_ session: SessionData) -> String { HTMLReport(session).render() }
