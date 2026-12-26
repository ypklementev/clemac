import AppKit
import CleMacCore
import SwiftUI

enum Section: String, CaseIterable, Identifiable {
    case disk = "Весь диск", caches = "Кеши и логи", leftovers = "Остатки программ", memory = "Память"
    var id: Self { self }
    var icon: String {
        switch self {
        case .disk: return "internaldrive"
        case .caches: return "archivebox"
        case .leftovers: return "puzzlepiece.extension"
        case .memory: return "memorychip"
        }
    }
}

struct RootView: View {
    @EnvironmentObject var clean: CleanModel
    @EnvironmentObject var memory: MemoryModel
    // Для проверки: open dist/CleMac.app --args --memory | --scan-now
    @State private var section: Section? = CommandLine.arguments.contains("--memory") ? .memory : .disk

    var body: some View {
        NavigationSplitView {
            List(Section.allCases, selection: $section) { Label($0.rawValue, systemImage: $0.icon) }
                .navigationSplitViewColumnWidth(200)
        } detail: {
            Group {
                switch section ?? .disk {
                case .disk: DiskView()
                case .caches: CachesView()
                case .leftovers: LeftoversView()
                case .memory: MemoryView()
                }
            }
            .navigationTitle((section ?? .disk).rawValue)
            .toolbar {
                if section == .caches || section == .leftovers {
                    Button { clean.scan() } label: { Label("Сканировать", systemImage: "arrow.clockwise") }
                        .disabled(clean.busy)
                }
            }
        }
        .onAppear { if !clean.scanned { clean.scan() } }
        .alert("CleMac", isPresented: Binding(get: { clean.message != nil }, set: { if !$0 { clean.message = nil } })) {
            Button("Открыть Корзину") {
                NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
            }
            Button("OK", role: .cancel) {}
        } message: { Text(clean.message ?? "") }
        .alert("CleMac", isPresented: Binding(get: { memory.message != nil }, set: { if !$0 { memory.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(memory.message ?? "") }
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption).padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule()).foregroundStyle(color)
    }
}

struct FooterBar: View {
    let count: Int
    let size: Int64
    let confirmation: String
    let action: () -> Void
    @EnvironmentObject var clean: CleanModel
    @State private var asking = false

    var body: some View {
        HStack {
            if clean.busy { ProgressView().controlSize(.small); Text("Подождите…").foregroundStyle(.secondary) }
            Spacer()
            Text(count == 0 ? "Ничего не выбрано" : "Выбрано: \(count), \(formatBytes(size))").foregroundStyle(.secondary)
            Button("Переместить в Корзину…") { asking = true }
                .buttonStyle(.borderedProminent).disabled(count == 0 || clean.busy)
        }
        .padding(12).background(.bar)
        .confirmationDialog("Переместить в Корзину \(formatBytes(size))?", isPresented: $asking) {
            Button("Переместить в Корзину", role: .destructive, action: action)
            Button("Отмена", role: .cancel) {}
        } message: { Text(confirmation) }
    }
}

private func toggle(_ set: Binding<Set<String>>, _ id: String) -> Binding<Bool> {
    Binding(get: { set.wrappedValue.contains(id) },
            set: { if $0 { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) } })
}

func reveal(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }

struct CachesView: View {
    @EnvironmentObject var clean: CleanModel

    var body: some View {
        VStack(spacing: 0) {
            List(clean.caches) { item in
                let locked = clean.isLocked(item)
                HStack {
                    Toggle("", isOn: toggle($clean.selectedCaches, item.id)).labelsHidden().disabled(locked)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                        Text(item.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if locked { Badge(text: "Сначала закройте программу", color: .secondary) }
                    Badge(text: item.risk.rawValue, color: item.risk == .safe ? .green : item.risk == .review ? .orange : .blue)
                    Text(formatBytes(item.size)).monospacedDigit().frame(width: 80, alignment: .trailing)
                }
                .padding(.vertical, 2)
                .contextMenu { Button("Показать в Finder") { reveal([item.url]) } }
            }
            HStack {
                Button("Выбрать безопасные") {
                    clean.refreshRunning()
                    clean.selectedCaches = Set(clean.caches.filter { $0.risk == .safe && !clean.isLocked($0) }.map(\.id))
                }
                Button("Снять выбор") { clean.selectedCaches = [] }
                Spacer()
                Text("Всего: \(formatBytes(clean.caches.reduce(0) { $0 + $1.size }))").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            FooterBar(count: clean.cacheSelection.count, size: clean.cacheSelection.reduce(0) { $0 + $1.size },
                      confirmation: "Программы создадут кеши заново. Первый запуск может быть медленнее.",
                      action: clean.cleanCaches)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            clean.refreshRunning()
        }
    }
}

struct LeftoversView: View {
    @EnvironmentObject var clean: CleanModel

    var body: some View {
        VStack(spacing: 0) {
            if let error = clean.scanError { Text(error).foregroundStyle(.red).padding() }
            List {
                group("Скорее всего остатки", .high)
                group("Проверьте вручную", .low)
            }
            FooterBar(count: clean.leftoverSelection.count, size: clean.leftoverSelection.reduce(0) { $0 + $1.size },
                      confirmation: "Среди файлов могут быть настройки, лицензии и сохранения. Проверьте список: до очистки Корзины всё можно вернуть.",
                      action: clean.cleanLeftovers)
        }
    }

    @ViewBuilder private func group(_ title: String, _ confidence: Confidence) -> some View {
        let items = clean.leftovers.filter { $0.confidence == confidence }
        if !items.isEmpty {
            SwiftUI.Section(title) {
                ForEach(items) { item in
                    DisclosureGroup {
                        ForEach(item.files, id: \.path) { url in
                            Text((url.path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    } label: {
                        HStack {
                            Toggle("", isOn: toggle($clean.selectedLeftovers, item.id)).labelsHidden()
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                Text(item.reason).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(formatBytes(item.size)).monospacedDigit()
                        }
                        .contextMenu { Button("Показать в Finder") { reveal(item.files) } }
                    }
                }
            }
        }
    }
}

struct AppIcon: View {
    let app: AppMemory
    let size: CGFloat
    var body: some View {
        if app.isApp {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.id)).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: "terminal").frame(width: size, height: size).foregroundStyle(.secondary)
        }
    }
}

struct PressureHeader: View {
    let snapshot: MemorySnapshot
    private var color: Color {
        switch snapshot.pressure {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Давление на память").font(.headline)
                Spacer()
                Badge(text: snapshot.pressure.title, color: color)
            }
            ProgressView(value: snapshot.usedFraction).tint(color)
            Text("Занято \(formatBytes(snapshot.used, memory: true)) из \(formatBytes(snapshot.total, memory: true)), swap \(formatBytes(snapshot.swapUsed, memory: true))")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct MemoryView: View {
    @EnvironmentObject var memory: MemoryModel
    @State private var candidate: AppMemory?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                PressureHeader(snapshot: memory.snapshot)
                HStack(spacing: 24) {
                    metric("Программы", memory.snapshot.app)
                    metric("Ядро и драйверы", memory.snapshot.wired)
                    metric("Сжато", memory.snapshot.compressed)
                    metric("Файловый кеш", memory.snapshot.fileCache)
                }
                Text("Файловый кеш система отдаёт сама, чистить его не нужно. Если давление повышено, помогает перезапуск самых тяжёлых программ.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            List(memory.apps.prefix(30)) { app in
                HStack {
                    AppIcon(app: app, size: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name)
                        Text("Процессов: \(app.processes)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let ratio = memory.growth(app) {
                        Badge(text: "Выросла в \(ratio.formatted(.number.precision(.fractionLength(1)))) раза", color: .orange)
                    }
                    Text(formatBytes(app.bytes, memory: true)).monospacedDigit().frame(width: 80, alignment: .trailing)
                    Group {
                        if memory.restarting.contains(app.id) {
                            ProgressView().controlSize(.small)
                        } else if memory.canRestart(app) {
                            Button("Перезапустить…") { candidate = app }
                        }
                    }
                    .frame(width: 130, alignment: .trailing)
                }
            }
        }
        .confirmationDialog("Перезапустить \(candidate?.name ?? "")?",
                            isPresented: Binding(get: { candidate != nil }, set: { if !$0 { candidate = nil } }),
                            presenting: candidate) { app in
            Button("Перезапустить") { memory.restart(app) }
            Button("Отмена", role: .cancel) {}
        } message: { _ in Text("Программа закроется обычным способом и откроется снова. Сохраните работу заранее.") }
    }

    private func metric(_ title: String, _ value: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(formatBytes(value, memory: true)).font(.title3).monospacedDigit()
        }
    }
}
