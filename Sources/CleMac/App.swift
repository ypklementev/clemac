import AppKit
import CleMacCore
import SwiftUI

@main
enum Entry {
    static func main() {
        // Сухой прогон в терминале: ничего не удаляет.
        if CommandLine.arguments.contains("--map") { printMap() } else if CommandLine.arguments.contains("--scan") { printScan() } else { CleMacApp.main() }
    }

    private static func printMap() {
        let progress = ScanProgress(), start = Date()
        guard let root = DiskMapScanner().scan(progress: progress) else { return }
        DiskAdvisor(leftovers: (try? LeftoverScanner().scan()) ?? []).annotate(root)
        let summary = DiskSummary(root)
        print("Файлов: \(progress.files), размер: \(formatBytes(root.size)), закрытых папок: \(progress.denied), секунд: \(Int(-start.timeIntervalSinceNow))")
        for verdict in Verdict.allCases {
            print("\n\(verdict.rawValue): \(formatBytes(summary.totals[verdict] ?? 0))")
            for n in (summary.items[verdict] ?? []).prefix(14) {
                print("  \(formatBytes(n.size))\t\(n.advice.canTrash ? "+" : "-") \(n.path)  | \(n.advice.reason)")
            }
        }
    }

    private static func printScan() {
        print("КЕШИ")
        for i in CacheScanner().scan() {
            let lock = i.owners.contains(where: isRunning) ? "  [запущено]" : ""
            print("  \(formatBytes(i.size))\t\(i.title)  (\(i.risk.rawValue))\(lock)")
        }
        print("ОСТАТКИ")
        do {
            for g in try LeftoverScanner().scan() {
                print("  \(g.confidence == .high ? "ВЫС" : "низ")  \(formatBytes(g.size))\t\(g.title)  [\(g.files.count)] \(g.reason)")
            }
        } catch { print("  \(error.localizedDescription)") }
        let m = MemorySnapshot.current()
        print("ПАМЯТЬ  занято \(Int(m.usedFraction * 100))%, давление: \(m.pressure.title), swap \(formatBytes(m.swapUsed, memory: true))")
        for a in ProcessMemory.byApp().prefix(10) {
            print("  \(formatBytes(a.bytes, memory: true))\t\(a.name)  [\(a.processes)]")
        }
    }
}

struct CleMacApp: App {
    @StateObject private var clean = CleanModel()
    @StateObject private var memory = MemoryModel()
    @StateObject private var disk = DiskModel()

    var body: some Scene {
        Window("CleMac", id: "main") {
            RootView().environmentObject(clean).environmentObject(memory).environmentObject(disk)
                .frame(minWidth: 780, minHeight: 500)
        }
        .defaultSize(width: 920, height: 620)
        MenuBarExtra {
            MenuPanel().environmentObject(memory)
        } label: {
            Image(systemName: memory.snapshot.pressure == .normal ? "memorychip" : "memorychip.fill")
            Text("\(Int(memory.snapshot.usedFraction * 100))%")
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuPanel: View {
    @EnvironmentObject var memory: MemoryModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PressureHeader(snapshot: memory.snapshot)
            Divider()
            ForEach(memory.apps.prefix(6)) { app in
                HStack {
                    AppIcon(app: app, size: 18)
                    Text(app.name).lineLimit(1)
                    if memory.growth(app) != nil {
                        Image(systemName: "arrow.up.right").foregroundStyle(.orange).help("Заметно выросла")
                    }
                    Spacer()
                    Text(formatBytes(app.bytes, memory: true)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Button("Открыть CleMac") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Выйти") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}
