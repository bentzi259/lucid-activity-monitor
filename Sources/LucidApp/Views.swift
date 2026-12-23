import AppKit
import LucidDesign
import LucidCore

/// The pages of the sidebar. `overview` is a panel; every other page is a table.
extension Snapshot {
    /// The one app count of the whole UI (title, sidebar, strip, heroes): the app groups of this snapshot, not System / Other.
    var appCount: Int { groups.reduce(0) { $0 + ($1.kind == .app ? 1 : 0) } }
}

enum ViewKind: String, CaseIterable {
    case overview, apps, processes, cpu, memory, energy, gpu, disk, network, battery, fans

    /// Battery needs a battery, Fans need at least one fan; every other page is on every Mac.
    func isAvailable(hasBattery: Bool, hasFans: Bool) -> Bool {
        switch self {
        case .battery: return hasBattery
        case .fans: return hasFans
        default: return true
        }
    }

    /// The ⌘ shortcut of the View menu. Written out per page, so adding a page never shifts the keys people already know.
    var shortcut: String {
        switch self {
        case .overview: return "1"
        case .apps: return "2"
        case .processes: return "3"
        case .cpu: return "4"
        case .memory: return "5"
        case .energy: return "6"
        case .gpu: return "7"
        case .disk: return "8"
        case .network: return "9"
        case .battery: return "0"
        case .fans: return ""
        }
    }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .apps: return "Apps"
        case .processes: return "Processes"
        case .cpu: return "CPU"
        case .memory: return "Memory"
        case .energy: return "Energy"
        case .gpu: return "GPU"
        case .disk: return "Storage"
        case .network: return "Network"
        case .battery: return "Battery"
        case .fans: return "Fans"
        }
    }

    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .apps: return "macwindow"
        case .processes: return "list.bullet"
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .energy: return "bolt.fill"
        case .gpu: return "cube.transparent"
        case .disk: return "internaldrive"
        case .network: return "arrow.up.arrow.down"
        case .battery: return "battery.100percent"
        case .fans: return "fan"
        }
    }

    /// Token colour of a resource page (nil for the "Now" pages).
    @MainActor var tint: NSColor? {
        switch self {
        case .cpu: return Tokens.cpu
        case .memory: return Tokens.memory
        case .energy: return Tokens.energy
        case .gpu: return Tokens.gpu
        case .disk: return Tokens.disk
        case .network: return Tokens.network
        case .battery: return Tokens.gpu
        case .fans: return Tokens.dynamic(dark: 0x6EB5FF, light: 0x1F63C9)   // the same as FanTone.sky
        default: return nil
        }
    }

    var isTable: Bool { self != .overview && self != .battery && self != .fans && self != .gpu }
    /// One flat list of processes instead of apps with children.
    /// Pages that read the Overview model's live values (CPU cores, GPU rankings): the shell publishes to it every 2 s while they show.
    var readsOverviewModel: Bool { self == .overview || self == .gpu || self == .cpu }
    var isFlat: Bool { self == .processes }
    var showsMemoryStrip: Bool { self == .apps || self == .memory }

    var defaultSort: (SortKey, Bool) {
        switch self {
        case .overview, .apps, .memory: return (.memory, false)
        case .processes, .cpu: return (.cpu, false)
        case .energy: return (.energy, false)
        case .gpu: return (.gpu, false)
        case .disk: return (.disk, false)
        case .network: return (.netIn, false)
        case .battery, .fans: return (.memory, false)
        }
    }

    var columns: [ColumnSpec] {
        let name = ColumnSpec(.name, "Name", 250, 200, .name)
        switch self {
        case .overview, .battery, .fans: return []
        case .apps:
            return [name, ColumnSpec(.cpu, "CPU \u{00B7} 60 s", 150, 120, .cpu), ColumnSpec(.memory, "Memory", 124, 100, .memory),
                    ColumnSpec(.energy, "Energy", 92, 80, .metric(.energy)), ColumnSpec(.procs, "Procs", 62, 52, .metric(.procs)),
                    ColumnSpec(.running, "Running", 108, 96, .metric(.running))]
        case .processes:
            return [name, ColumnSpec(.cpu, "CPU", 112, 96, .metric(.cpu)), ColumnSpec(.memory, "Memory", 124, 100, .memory),
                    ColumnSpec(.energy, "Energy", 92, 80, .metric(.energy)), ColumnSpec(.threads, "Threads", 76, 64, .metric(.threads)),
                    ColumnSpec(.pid, "PID", 70, 58, .metric(.pid)), ColumnSpec(.running, "Running", 108, 96, .metric(.running))]
        case .cpu:
            return [name, ColumnSpec(.cpu, "CPU \u{00B7} 60 s", 200, 150, .cpu), ColumnSpec(.threads, "Threads", 80, 64, .metric(.threads)),
                    ColumnSpec(.procs, "Procs", 56, 48, .metric(.procs))]
        case .memory:
            return [name, ColumnSpec(.memory, "Memory", 180, 120, .memory), ColumnSpec(.procs, "Procs", 56, 48, .metric(.procs)),
                    ColumnSpec(.running, "Running", 86, 76, .metric(.running))]
        case .energy:
            return [name, ColumnSpec(.energy, "Energy", 110, 80, .metric(.energy)), ColumnSpec(.cpu, "CPU", 96, 80, .metric(.cpu)),
                    ColumnSpec(.procs, "Procs", 56, 48, .metric(.procs))]
        case .gpu:
            return [name, ColumnSpec(.gpu, "GPU", 110, 80, .metric(.gpu)), ColumnSpec(.procs, "Procs", 56, 48, .metric(.procs))]
        case .disk:
            return [name, ColumnSpec(.disk, "Disk", 120, 90, .metric(.disk)), ColumnSpec(.procs, "Procs", 56, 48, .metric(.procs))]
        case .network:
            return [name, ColumnSpec(.netIn, "Received", 110, 90, .metric(.netIn)), ColumnSpec(.netOut, "Sent", 110, 90, .metric(.netOut)),
                    ColumnSpec(.procs, "Procs", 56, 48, .metric(.procs))]
        }
    }
}

enum CellKind {
    case name, cpu, memory
    case metric(MetricKind)
}

struct ColumnSpec {
    let key: SortKey
    let title: String
    let width: CGFloat
    let minWidth: CGFloat
    let cell: CellKind
    init(_ key: SortKey, _ title: String, _ width: CGFloat, _ minWidth: CGFloat, _ cell: CellKind) {
        self.key = key; self.title = title; self.width = width; self.minWidth = minWidth; self.cell = cell
    }
    /// Names sort A to Z first; numbers biggest first.
    var ascendingFirst: Bool { key == .name }
    var rightAligned: Bool { key != .name }
}


/// Which sampler sources a page needs. Chip watts (IOReport) feed the Overview, the GPU page and the Energy hero; the hottest sensor only the Overview.
enum PageDemand {
    static func sources(for kind: ViewKind) -> SamplerSources {
        switch kind {
        case .overview: return .all
        case .gpu, .energy: return SamplerSources.all.subtracting([.hid])
        default: return SamplerSources.all.subtracting([.power, .hid])
        }
    }
}
