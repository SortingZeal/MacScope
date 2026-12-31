import Foundation

enum Product: String, CaseIterable, Codable {
    case kaspersky = "Kaspersky"
    case defender = "Defender"
    case symantec = "Symantec"
}

struct TaskReading {
    var pid: Int
    var name: String
    var cpu: Double?  // percentage, 100 = 1 CPU core
    var rssMiB: Double?
}
struct Snapshot {
    var time = Date()
    var tasks: [Product: [TaskReading]] = [:]
    var kavdPID: Int?
    var memMiB: Double?
    var compressedMiB: Double?
    var cpuSeconds: Double?
    var swapMiB: Double?
    var dataFreeMiB: Double?
    var vmVolumeMiB: Double?
    var pressure: Int?
    var thermal: String?
    var battery: Int?
    var onBattery: Bool?
    var charging: Bool?
    var scanIDs: [String]?  // [] = successful read, no assertion. nil = unavailable
    var notices: [String] = []
}
struct Machine {
    var system: String
    var ramGiB: Double
    var cores: Int
    var networkInterfaces: [String]
    var defaultInterface: String?
    var extensions: [Product: String]  // endpoint extension status, in Chinese
    var netExt: [Product: String]  // network extension status, in Chinese
    var notices: [String] = []
}
struct Bytes {
    var received: Int64
    var sent: Int64
    var retransmit: Int64?
    var total: Int64 { received + sent }
}
struct NetworkPoint {
    var time: Date
    var total: Bytes?
    var products: [Product: Bytes]
}

extension Snapshot {
    // CPU metrics cover the main scan services. Network usage includes companion processes.
    func cpu(_ product: Product) -> Double? {
        let selected = (tasks[product] ?? []).filter { t in
            switch product {
            case .kaspersky: return t.pid == kavdPID && t.name.lowercased() == "kavd"
            case .defender:
                return ["wdavdaemon", "wdavdaemon_unprivileged", "epsext", "com.microsoft.wdav.epsext"]
                    .contains(t.name.lowercased())
            case .symantec: return t.name.lowercased() == "com.broadcom.mes.systemextension"
            }
        }
        let known = selected.compactMap(\.cpu)
        return known.isEmpty ? nil : known.reduce(0, +)
    }
}
struct SessionData {
    var start: Date
    var end: Date
    var requestedSeconds: Int
    var machine: Machine
    var snapshots: [Snapshot] = []
    var network: [NetworkPoint] = []  // deltas only
    var networkBase: Date?
    var netInterval: Int
    var notices: [String] = []
    var stopped: Bool = false
    var networkSeconds: Double? {
        guard let a = networkBase, let b = network.last?.time, b > a else { return nil }
        return b.timeIntervalSince(a)
    }
}
