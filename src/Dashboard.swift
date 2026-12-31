import AppKit
import SwiftUI

private let dark = Color(red: 0.06, green: 0.18, blue: 0.26)
private let green = Color(red: 0, green: 0.42, blue: 0.38)
private let gray = Color(red: 0.27, green: 0.36, blue: 0.42)
private let surface = Color(red: 0.94, green: 0.96, blue: 0.97)
private let pale = Color(red: 0.57, green: 0.90, blue: 0.82)
private let stroke = Color(red: 0.84, green: 0.89, blue: 0.90)
func durationLabel(_ sec: Int) -> String {
    if sec >= 3600 && sec % 3600 == 0 { return "\(sec/3600) 小時" }
    return sec < 60 ? "\(sec) 秒" : "\(sec/60) 分鐘"
}
private func gib(_ mb: Double?) -> String {
    guard let x = mb else { return "—" }
    return ntext(x / 1024, 2) + " GiB"
}
private func pct(_ value: Double?) -> String {
    guard let v = value else { return "—" }
    return ntext(v) + "%"
}

final class DashboardState: ObservableObject {
    @Published var seconds = 30
    @Published var readings = [Snapshot]()
    @Published var control: RunControl?
    @Published var cancelling = false
    @Published var outcome: Outcome?
    @Published var errorText: String?
    @Published var started: Date?
    @Published var interval = 0
    var closed: (() -> Void)?
    var running: Bool { control != nil }
    var last: Snapshot? { readings.last }
    func start() {
        guard !running else { return }
        let token = RunControl()
        control = token
        started = nil
        readings.removeAll()
        outcome = nil
        cancelling = false
        errorText = nil
        let length = seconds
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let res = Result {
                try collect(seconds: length, root: reportHome(), control: token) { sample, sec, step in
                    DispatchQueue.main.async { [self] in
                        readings.append(sample)
                        interval = step
                        if started == nil { started = sample.time.addingTimeInterval(-Double(sec)) }
                    }
                }
            }
            DispatchQueue.main.async { [self] in
                switch res {
                case .success(let v): outcome = v
                case .failure(let error): errorText = "未能儲存報告。" + error.localizedDescription
                }
                control = nil
                cancelling = false
                if let close = closed {
                    closed = nil
                    close()
                }
            }
        }
    }
    func stop() {
        cancelling = true
        control?.stop()
    }
    func open(_ url: URL) {
        if !NSWorkspace.shared.open(url) {
            errorText = "無法開啟檔案。請在 Finder 的「前往檔案夾」輸入 ~/Library/Application Support/MacScope/Reports。"
        }
    }
    func showHistory() {
        let url = reportHome()
        do {
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            open(url)
        } catch { errorText = "無法開啟報告資料夾。" + error.localizedDescription }
    }
}
private struct Stat: View {
    let title: String
    let value: String
    let foot: String
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundColor(gray)
            Text(value).font(.system(size: 29, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundColor(dark).lineLimit(1).minimumScaleFactor(0.6)
            Text(foot).font(.system(size: 12)).foregroundColor(gray).lineLimit(1).minimumScaleFactor(0.78)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(17).background(Color.white).cornerRadius(12)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(stroke, lineWidth: 1))
    }
}
private struct Trend: View {
    let source: [Snapshot]
    var points: [(Date, Double, Int)] {
        source.compactMap { r in
            guard let m = r.memMiB, let id = r.kavdPID else { return nil }
            return (r.time, m / 1024, id)
        }
    }
    var body: some View {
        let dots = points
        let peak = dots.map { $0.1 }.max() ?? 0
        let ceiling = max(1, ceil(peak * 1.08))
        return VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("卡巴斯基記憶體").font(.system(size: 15, weight: .semibold)).foregroundColor(dark)
                Spacer()
                Text("MEM  /  GiB").font(.system(size: 11, weight: .medium)).foregroundColor(gray)
            }
            ZStack {
                Canvas { ctx, size in
                    let x0: CGFloat = 33
                    let x1 = size.width - 7
                    let y0: CGFloat = 9
                    let y1 = size.height - 10
                    for i in 0...2 {
                        let v = Double(i) / 2
                        let y = y1 - v * (y1 - y0)
                        var line = Path()
                        line.move(to: CGPoint(x: x0, y: y))
                        line.addLine(to: CGPoint(x: x1, y: y))
                        ctx.stroke(line, with: .color(stroke), lineWidth: 0.8)
                        if !dots.isEmpty {
                            ctx.draw(
                                Text(ntext(ceiling * v, i == 1 && ceiling < 10 ? 1 : 0)).font(.system(size: 10))
                                    .foregroundColor(gray), at: CGPoint(x: x0 - 6, y: y), anchor: .trailing)
                        }
                    }
                    guard let first = dots.first, let last = dots.last else { return }
                    let span = max(1, last.0.timeIntervalSince(first.0))
                    let typical = span / Double(max(1, source.count - 1))
                    var path = Path()
                    for (i, pt) in dots.enumerated() {
                        let dot = CGPoint(
                            x: x0 + (x1 - x0) * pt.0.timeIntervalSince(first.0) / span,
                            y: y1 - (y1 - y0) * pt.1 / ceiling)
                        if i == 0 || dots[i - 1].2 != pt.2
                            || pt.0.timeIntervalSince(dots[i - 1].0) > typical * 1.85
                        {
                            path.move(to: dot)
                        } else {
                            path.addLine(to: dot)
                        }
                        if dots.count < 75 || i == dots.count - 1 {
                            ctx.fill(
                                Path(ellipseIn: CGRect(x: dot.x - 2.5, y: dot.y - 2.5, width: 5, height: 5)),
                                with: .color(green))
                        }
                    }
                    ctx.stroke(path, with: .color(green), lineWidth: 2)
                }
                if dots.isEmpty {
                    Text(source.isEmpty ? "開始後顯示即時趨勢" : "尚未取得 kavd 記憶體").font(.system(size: 13))
                        .foregroundColor(gray).padding(9).background(.white)
                }
            }
            HStack {
                Text(dots.first.map { stamp($0.0, "HH:mm:ss") } ?? "含壓縮與換出資料")
                Spacer()
                Text(dots.last.map { stamp($0.0, "HH:mm:ss") } ?? "本機取樣")
            }.font(.system(size: 11)).monospacedDigit().foregroundColor(gray)
        }.padding(17).background(Color.white).cornerRadius(12).overlay(
            RoundedRectangle(cornerRadius: 12).stroke(stroke, lineWidth: 1))
    }
}
struct Dashboard: View {
    @ObservedObject var model: DashboardState
    private func pair(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundColor(gray)
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit().foregroundColor(dark).lineLimit(1)
                .minimumScaleFactor(0.74)
        }.font(.system(size: 12.5))
    }
    private var details: some View {
        let s = model.last
        return VStack(alignment: .leading, spacing: 8) {
            Text("防護程序與系統").font(.system(size: 15, weight: .semibold)).foregroundColor(dark)
            pair("Defender CPU", pct(s?.cpu(.defender)))
            pair("Symantec MES CPU", pct(s?.cpu(.symantec)))
            pair("全機 Swap", gib(s?.swapMiB))
            pair("磁碟可用空間", gib(s?.dataFreeMiB))
            pair("系統熱狀態", s?.thermal ?? "—")
            Divider()
            pair("掃描訊號", s.map(taskSignal) ?? "—")
        }.frame(maxHeight: .infinity).padding(17).background(Color.white).cornerRadius(12).overlay(
            RoundedRectangle(cornerRadius: 12).stroke(stroke, lineWidth: 1))
    }
    private func status(_ date: Date) -> some View {
        let elapsed = max(0, min(model.seconds, Int(date.timeIntervalSince(model.started ?? date))))
        let secondsLeft = model.seconds - elapsed
        let text: String
        if model.cancelling {
            text = "正在停止並儲存已完成的樣本…"
        } else if model.started == nil {
            text = "正在辨識防護程序及網路介面…"
        } else if secondsLeft == 0 {
            text = "正在彙整網路資料與報告…"
        } else {
            text =
                "剩餘 " + String(format: "%02d:%02d", secondsLeft / 60, secondsLeft % 60)
                + "　·　已取樣 \(model.readings.count) 筆"
        }
        return VStack(alignment: .leading, spacing: 5) {
            Text(text).font(.system(size: 13, weight: .medium)).monospacedDigit()
            GeometryReader { box in
                ZStack(alignment: .leading) {
                    Capsule().fill(stroke)
                    Capsule().fill(green).frame(width: box.size.width * Double(elapsed) / Double(model.seconds))
                }
            }.frame(height: 5)
        }
    }
    private var bottom: some View {
        HStack(spacing: 14) {
            if model.running {
                TimelineView(.periodic(from: .now, by: 1)) { context in status(context.date) }
                Button("停止並儲存") { model.stop() }.controlSize(.large).disabled(model.cancelling)
            } else {
                if let out = model.outcome {
                    VStack(alignment: .leading, spacing: 4) {
                        let count = out.data.network.count
                        Text((out.data.stopped ? "已提前儲存" : "報告已儲存") + "　·　\(model.readings.count) 筆效能取樣")
                            .fontWeight(.semibold)
                        Text(count == 0 ? "網路資料不足，請查看報告說明。" : "網路取樣共 \(count) 個區間，詳見報告。").font(
                            .system(size: 12)
                        ).foregroundColor(gray)
                    }
                    Spacer()
                    Button("開啟報告") { model.open(out.folder.appendingPathComponent("report.html")) }.controlSize(
                        .large
                    ).keyboardShortcut("o")
                    Button("查看 CSV") { model.open(out.folder) }.controlSize(.large)
                } else {
                    Label("只讀取本機統計，不會變更防護設定。", systemImage: "lock.shield").foregroundColor(gray)
                    Spacer()
                }
                Button(action: model.start) {
                    Label(model.outcome == nil ? "開始分析" : "再測一次", systemImage: "play.fill").padding(
                        .horizontal, 7)
                }.controlSize(.large).buttonStyle(.borderedProminent).tint(green).keyboardShortcut(
                    .defaultAction)
            }
        }.font(.system(size: 13)).foregroundColor(dark).frame(height: 50)
    }
    var body: some View {
        let s = model.last
        let battery = s?.battery.map { String($0) + "%" } ?? "—"
        let source = s.map(energySource) ?? ""
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "waveform.path.ecg").font(.system(size: 27, weight: .medium)).foregroundColor(
                    pale
                ).frame(width: 44, height: 44).background(Color.white.opacity(0.08)).cornerRadius(12)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Mac 效能觀測").font(.system(size: 22, weight: .semibold)).foregroundColor(.white)
                    Text("端點防護  /  記憶體  /  儲存空間  /  電量  /  外部流量").font(.system(size: 12)).foregroundColor(pale)
                }
                Spacer()
                Button(action: model.showHistory) {
                    Label("歷次報告", systemImage: "folder").font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 13).padding(.vertical, 8).background(Color.white.opacity(0.13))
                        .cornerRadius(8)
                }.buttonStyle(.plain)
            }.padding(.horizontal, 25).padding(.vertical, 19).background(dark)
            VStack(spacing: 15) {
                HStack(spacing: 16) {
                    Text("取樣時間").font(.system(size: 13, weight: .semibold)).foregroundColor(dark)
                    HStack(spacing: 3) {
                        ForEach([30, 300, 1800, 7200], id: \.self) { v in
                            Button {
                                model.seconds = v
                            } label: {
                                Text(durationLabel(v)).font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(model.seconds == v ? Color.white : gray)
                                    .frame(width: 78, height: 26)
                                    .background(model.seconds == v ? green : Color.clear)
                                    .cornerRadius(6)
                            }.buttonStyle(.plain).accessibilityValue(model.seconds == v ? "已選取" : "未選取")
                        }
                    }.padding(3).background(stroke.opacity(0.65)).cornerRadius(8).disabled(model.running)
                    Spacer()
                    Text(model.running ? "觀測中" : (model.outcome == nil ? "準備就緒" : "已停止取樣")).foregroundColor(
                        green
                    ).font(.system(size: 12, weight: .medium))
                    Circle().fill(green).frame(width: 8, height: 8)
                }
                HStack(spacing: 12) {
                    Stat(
                        title: "卡巴斯基 CPU", value: pct(s?.cpu(.kaspersky)),
                        foot: s?.kavdPID.map { "kavd  ·  PID \($0)" } ?? "100% 約為一個核心")
                    Stat(
                        title: "卡巴斯基 MEM", value: gib(s?.memMiB),
                        foot: "常駐  " + gib(s?.tasks[.kaspersky]?.first(where: { $0.pid == s?.kavdPID })?.rssMiB)
                    )
                    Stat(title: "電池電量", value: battery, foot: source.isEmpty ? "等候電源讀值" : source)
                }
                HStack(spacing: 12) {
                    Trend(source: model.readings)
                    details.frame(width: 265)
                }.frame(height: 218)
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                    Text("網路統計在取樣結束時彙整。掃描訊號代表防睡要求，無法確認掃描進度。")
                    Spacer()
                }.font(.system(size: 12)).foregroundColor(gray)
                Divider()
                bottom
            }.padding(.horizontal, 25).padding(.top, 21).padding(.bottom, 14)
        }.frame(width: 766).background(surface).preferredColorScheme(.light)
            .alert(
                "儲存或開啟報告時遇到問題",
                isPresented: Binding(get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } })
            ) {
                Button("好") { model.errorText = nil }
            } message: {
                Text(model.errorText ?? "")
            }
    }
}
