import Foundation

// All test data is synthetic. No system queries, real reports or network access.
let start = Date(timeIntervalSinceReferenceDate: 0)

func check(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
    guard condition() else {
        FileHandle.standardError.write(Data("FAIL at line \(line): \(message)\n".utf8))
        exit(1)
    }
}

func checkMachine() -> Machine {
    var machine = Machine(
        system: "macOS", ramGiB: 8, cores: 4, networkInterfaces: ["test0"],
        defaultInterface: "test0", extensions: [:], netExt: [:]
    )
    CollectorParse.extensions(
        """
        --- com.apple.system_extension.endpoint_security
        * * test com.microsoft.wdav.epsext [activated enabled]
        --- com.apple.system_extension.network_extension
        * * test com.kaspersky.kav.netext [activated waiting for user]
        """, into: &machine)
    check(machine.extensions[.defender] == "已啟用", "endpoint status")
    check(machine.netExt[.defender] == "未列出", "independent network status")
    check(machine.netExt[.kaspersky] == "待核准", "extension waiting for approval")
    return machine
}

func checkProcesses(pid: Int) -> Snapshot {
    var s = Snapshot(time: start)
    s.tasks = CollectorParse.tasks(
        """
        \(pid) 125.0 102400 /fixture/Local Folder/kavd
        201 60.0 55438 /fixture/wdavdaemon
        202 3.5 10128 /fixture/epsext
        301 15.0 3432 /fixture/UnrelatedEditor
        """)
    let saved = s.tasks.values.flatMap { $0 }
    check(saved.count == 3 && !saved.contains { $0.pid == 301 }, "exclude unrelated processes")
    check(saved.allSatisfy { !$0.name.contains("/") }, "discard executable paths")
    check(s.tasks[.kaspersky]?.first?.pid == pid, "read current PID")
    check(s.tasks[.kaspersky]?.first?.rssMiB == 100, "RSS unit conversion")
    s.kavdPID = pid
    check(s.cpu(.kaspersky) == 125 && s.cpu(.defender) == 63.5, "select and sum CPU readings")
    check(s.cpu(.symantec) == nil, "missing CPU is not a zero reading")

    CollectorParse.top(
        """
        PID COMMAND MEM CMPRS TIME
        302 kavd 1G 1G 01:10:00
        \(pid) kavd 3G 2G 00:10:15
        """, pid: pid, into: &s)
    check(s.memMiB == 3072 && s.compressedMiB == 2048 && s.cpuSeconds == 615, "selected PID only")
    check(CollectorParse.cpuTime("22:10.12") == 1330.12, "fractional CPU time")
    check(CollectorParse.memory("730M+") == 730 && CollectorParse.memory("0B") == 0, "memory units")
    check(CollectorParse.memory("unknown") == nil, "unknown memory")

    let ids = CollectorParse.assertions(
        """
        Assertion status system-wide
        pid 301(UnrelatedEditor): Virus scan task with id 42 is running.
        pid \(pid)(kavd): Virus scan task with id 43 is running.
        """, into: &s)
    check(ids == [pid] && s.scanIDs == ["43"], "retain only matching scan assertions")
    return s
}

func checkResources(_ s: inout Snapshot) {
    CollectorParse.volumes(
        """
        Filesystem 1024-blocks Used Available Capacity iused ifree %iused Mounted on
        /dev/sample1 4294967296 1234 888832 48% 1 15 0% /System/Volumes/Data
        /dev/sample2 4294967296 5120 888832 50% 1 15 0% /System/Volumes/VM
        /dev/sample3 4294967296 9999 999999 50% 1 15 0% /Volumes/UnrelatedDisk
        """, into: &s)
    check(s.dataFreeMiB == 868 && s.vmVolumeMiB == 5, "Data available and VM used in MiB")
    CollectorParse.battery(
        """
        Now drawing from 'AC Power'
        -InternalBattery-0 (id=1)  69%; charging; 1:00 remaining present: true
        """, into: &s)
    check(s.battery == 69 && s.charging == true && s.onBattery == false, "battery status")
}

func checkNetwork() -> [NetworkPoint] {
    var parser = NetworkParser(base: start, interval: 2)
    let header = ",bytes_in,bytes_out,re-tx,"
    parser.ingest(header, mapping: [:])
    parser.ingest("kavd.101,9000,6000,0,", mapping: [:])
    parser.ingest(header, mapping: [:])
    check(parser.points.isEmpty, "skip cumulative baseline")

    // Unrelated traffic counts toward the aggregate, not the product breakdown.
    parser.ingest("kavd.101,100,5,3,", mapping: [:])
    parser.ingest("shortname.102,200,5,3,", mapping: [102: .kaspersky])
    parser.ingest("Unrelated,Editor.301,100,15,0,", mapping: [:])
    parser.ingest("com.broadcom.me.401,0,0,0,", mapping: [:])
    parser.ingest(",bytes_out,bytes_in,re-tx,", mapping: [:])
    parser.ingest("shortname.103,16,19,0,", mapping: [103: .defender])
    parser.finishBlock()

    check(parser.points.count == 2, "two complete intervals")
    let first = parser.points[0]
    check(first.total?.total == 425 && first.products[.kaspersky]?.total == 310, "aggregate and attribution")
    check(first.products[.kaspersky]?.retransmit == 6, "retransmissions counted separately")
    check(first.products[.symantec]?.total == 0, "explicit zero traffic")
    check(first.products[.defender] == nil, "missing process row")
    let last = parser.points[1]
    check(last.products[.defender]?.received == 19, "updated PID mapping and reordered columns")
    check(last.time.timeIntervalSince(start) == 4, "interval timestamp")
    return parser.points
}

func checkReport() {
    var machine = checkMachine()
    let domain = "fixture.invalid"
    let address = "192.0.2.1"
    let path = "/fixture/LocalFolder/PrivateReading"
    let mailbox = "sample@" + domain
    machine.networkInterfaces += [address, domain]
    machine.notices = ["聯絡 \(mailbox)，來源 \(address)，位置 \(path)"]
    var session = SessionData(start: start, end: start, requestedSeconds: 10, machine: machine, netInterval: 2)
    let empty = makeHTML(session)
    check(empty.contains("無法讀取防睡") && empty.contains("磁碟空間的變化"), "empty report")

    var initial = checkProcesses(pid: 101)
    checkResources(&initial)
    var later = initial
    later.time = start.addingTimeInterval(10)
    later.cpuSeconds = 630
    later.dataFreeMiB = 864
    session.end = later.time
    session.snapshots = [initial, later]
    session.network = checkNetwork()
    session.networkBase = start
    let report = makeHTML(session)
    check(report.contains("1.50 個核心"), "same-PID cumulative CPU")
    check(report.contains("868.0 MiB") && report.contains("864.0 MiB"), "disk readings")
    check(report.contains("test0"), "keep valid interface labels")
    for value in [
        address, domain, mailbox, path, "PrivateReading", "UnrelatedDisk", "UnrelatedEditor", "wdavdaemon.201",
    ] {
        check(!report.contains(value), "omit unrelated and private details")
    }

    var restarted = checkProcesses(pid: 105)
    restarted.time = later.time
    restarted.cpuSeconds = 635
    session.snapshots = [initial, restarted]
    session.stopped = true
    let partial = makeHTML(session)
    check(partial.contains("提前停止"), "partial session marked")
    check(!partial.contains("區間平均約為") && !partial.contains("同一個 kavd 程序首末"), "separate different PIDs")

    for html in [empty, report, partial] {
        check(html.contains("default-src 'none'"), "local content policy")
        for token in [
            "<script", "<iframe", "<link ", " src=", " href=", "url(", "@import", "http://", "https://",
        ] {
            check(!html.lowercased().contains(token), "self-contained report")
        }
    }
}

checkReport()
print("PASS  Process selection, resources, network intervals, privacy and offline reports")
