import AppKit
import Darwin
import Foundation
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    let model = DashboardState()
    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let first = menu.addItem(withTitle: "Mac 效能觀測", action: nil, keyEquivalent: "")
        let main = NSMenu()
        main.addItem(
            withTitle: "關於 Mac 效能觀測", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: "")
        main.addItem(.separator())
        main.addItem(withTitle: "隱藏 Mac 效能觀測", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        main.addItem(
            withTitle: "結束 Mac 效能觀測", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        first.submenu = main
        NSApp.mainMenu = menu
        let vc = NSHostingController(rootView: Dashboard(model: model))
        window = NSWindow(contentViewController: vc)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.title = "Mac 效能觀測"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.setContentSize(vc.view.fittingSize)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.running else { return true }
        NSApp.terminate(nil)
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.running else { return .terminateNow }
        if model.closed == nil {
            model.closed = { NSApp.reply(toApplicationShouldTerminate: true) }
            model.stop()
        }
        return .terminateLater
    }
}

umask(0o077)
let args = Array(CommandLine.arguments.dropFirst())
let usage = """
    Mac 效能觀測 1.0
    雙擊 .app 開啟視窗。命令列也可直接執行 MacScope --seconds 30 [--output 資料夾]
    支援 10 至 7200 秒。輸出 report.html、samples.csv、network.csv。
    """
if args.contains("--help") || args.contains("-h") {
    print(usage)
    exit(0)
} else if args.contains("--seconds") {
    guard args.count == 2 || args.count == 4, args[0] == "--seconds", let seconds = Int(args[1]),
        (10...7200).contains(seconds),
        args.count == 2 || (args[2] == "--output" && !args[3].isEmpty)
    else {
        print(usage)
        exit(2)
    }
    let root = args.count == 4 ? URL(fileURLWithPath: args[3], isDirectory: true) : reportHome()
    let control = RunControl()
    signal(SIGINT, SIG_IGN)
    let signalSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: DispatchQueue.global())
    signalSource.setEventHandler { control.stop() }
    signalSource.resume()
    do {
        let outcome = try collect(seconds: seconds, root: root, control: control) { s, t, _ in
            print(
                "+\(t)s  kavd PID \(numText(s.kavdPID))  CPU \(ntext(s.cpu(.kaspersky)))  MEM MiB \(ntext(s.memMiB))  \(taskSignal(s))"
            )
            fflush(stdout)
        }
        let all =
            outcome.data.notices + outcome.data.machine.notices + outcome.data.snapshots.flatMap(\.notices)
        for warning in Set(all).sorted() { print("提示　" + warning) }
        print("網路區間數　\(outcome.data.network.count)")
        print(outcome.folder.path)
        signalSource.cancel()
    } catch {
        print(error.localizedDescription)
        exit(1)
    }
} else if args.first?.hasPrefix("--") == true {
    print(usage)
    exit(2)
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    app.run()
}
