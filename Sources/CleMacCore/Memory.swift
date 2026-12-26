import Darwin
import Foundation

public enum MemoryPressure: Int, Sendable {
    case normal = 1, warning = 2, critical = 4
    public var title: String {
        switch self {
        case .normal: return "Норма"
        case .warning: return "Повышенное"
        case .critical: return "Критическое"
        }
    }
}

public struct MemorySnapshot: Sendable {
    public var total: Int64 = 0
    public var app: Int64 = 0
    public var wired: Int64 = 0
    public var compressed: Int64 = 0
    public var compressedOriginal: Int64 = 0
    public var fileCache: Int64 = 0
    public var free: Int64 = 0
    public var swapUsed: Int64 = 0
    public var pressure: MemoryPressure = .normal
    public init() {}

    /// Занято без учёта файлового кеша, как в «Мониторинге системы».
    public var used: Int64 { app + wired + compressed }
    public var usedFraction: Double { total > 0 ? min(1, Double(used) / Double(total)) : 0 }

    public static func current() -> MemorySnapshot {
        var s = MemorySnapshot()
        s.total = Int64(ProcessInfo.processInfo.physicalMemory)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            let page = Int64(getpagesize())
            s.app = max(0, Int64(stats.internal_page_count) - Int64(stats.purgeable_count)) * page
            s.wired = Int64(stats.wire_count) * page
            s.compressed = Int64(stats.compressor_page_count) * page
            s.compressedOriginal = Int64(stats.total_uncompressed_pages_in_compressor) * page
            s.fileCache = (Int64(stats.external_page_count) + Int64(stats.purgeable_count)) * page
            s.free = max(0, Int64(stats.free_count) - Int64(stats.speculative_count)) * page
        }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 { s.swapUsed = Int64(swap.xsu_used) }
        var level: Int32 = 1
        size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            s.pressure = MemoryPressure(rawValue: Int(level)) ?? .normal
        }
        return s
    }
}

public struct AppMemory: Identifiable, Sendable {
    /// Путь к .app или к исполняемому файлу.
    public let id: String
    public let name: String
    public let isApp: Bool
    public var bytes: Int64
    public var processes: Int
}

public enum ProcessMemory {
    /// Память по приложениям. Чужие (системные) процессы без root недоступны и пропускаются.
    public static func byApp() -> [AppMemory] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return [] }
        var groups: [String: AppMemory] = [:]
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(min(count, capacity)) where pid > 0 {
            guard let bytes = footprint(pid), proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
            let owner = Self.owner(ofExecutable: String(cString: buffer))
            groups[owner.id, default: AppMemory(id: owner.id, name: owner.name, isApp: owner.isApp, bytes: 0, processes: 0)].bytes += bytes
            groups[owner.id]!.processes += 1
        }
        return groups.values.sorted { $0.bytes > $1.bytes }
    }

    /// Внешний .app в пути: все Helper-процессы Chrome попадают в Google Chrome.
    public static func owner(ofExecutable path: String) -> (id: String, name: String, isApp: Bool) {
        let parts = path.split(separator: "/").map(String.init)
        if let index = parts.dropLast().firstIndex(where: { $0.hasSuffix(".app") }) {
            return ("/" + parts[...index].joined(separator: "/"), String(parts[index].dropLast(4)), true)
        }
        // ~/.local/share/claude/versions/2.1.358 → claude
        if parts.count >= 3, parts[parts.count - 2] == "versions" { return (path, parts[parts.count - 3], false) }
        return (path, parts.last ?? path, false)
    }

    private static func footprint(_ pid: pid_t) -> Int64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Int64(info.ri_phys_footprint) : nil
    }
}

/// Запоминает расход по приложениям и находит те, что заметно разрослись с начала наблюдения.
public struct GrowthTracker: Sendable {
    struct Sample: Sendable { let date: Date; let bytes: Int64 }
    public static let minimumSpan: TimeInterval = 30 * 60
    public static let minimumBytes: Int64 = 400_000_000
    public static let factor = 1.5
    private var history: [String: [Sample]] = [:]

    public init() {}

    public mutating func record(_ apps: [AppMemory], at date: Date = Date()) {
        // Закрытое приложение начинает историю с нуля.
        let alive = Set(apps.map(\.id))
        history = history.filter { alive.contains($0.key) }
        for app in apps {
            var samples = history[app.id] ?? []
            if let last = samples.last, date.timeIntervalSince(last.date) < 55 { continue }
            samples.append(Sample(date: date, bytes: app.bytes))
            samples.removeAll { date.timeIntervalSince($0.date) > 24 * 3600 }
            history[app.id] = samples
        }
    }

    /// Во сколько раз выросло приложение, если рост заслуживает внимания.
    public func growth(of app: AppMemory) -> Double? {
        guard app.bytes >= Self.minimumBytes, let samples = history[app.id],
              let first = samples.first, let last = samples.last,
              last.date.timeIntervalSince(first.date) >= Self.minimumSpan else { return nil }
        let early = samples.prefix(10).map(\.bytes).sorted()
        let baseline = early[early.count / 2]
        guard baseline > 0 else { return nil }
        let ratio = Double(app.bytes) / Double(baseline)
        return ratio >= Self.factor ? ratio : nil
    }

    public mutating func forget(_ id: String) { history[id] = nil }
}
