import AppKit
import CleMacCore
import SwiftUI

extension Verdict {
    var color: Color {
        switch self {
        case .deletable: return .green
        case .review: return .orange
        case .viaApp: return .blue
        case .forbidden: return .red
        case .mixed: return .gray
        }
    }
}

@MainActor
final class DiskModel: ObservableObject {
    @Published var root: DiskNode?
    @Published var current: DiskNode?
    @Published var summary: DiskSummary?
    @Published var scanning = false
    @Published var files = 0
    @Published var bytes: Int64 = 0
    @Published var denied = 0
    @Published var selected: Set<String> = []
    @Published var message: String?
    @Published var used: Int64 = 0
    @Published var available: Int64 = 0
    @Published var cleaning = false
    private var progress: ScanProgress?

    func scan() {
        guard !scanning, !cleaning else { return }
        let progress = ScanProgress()
        self.progress = progress
        scanning = true
        files = 0
        bytes = 0
        let previous = current?.path
        Task {
            let ticker = Task {
                while !Task.isCancelled {
                    files = progress.files
                    bytes = progress.bytes
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            let result = await Task.detached { () -> (DiskNode, DiskSummary)? in
                guard let root = DiskMapScanner().scan(progress: progress) else { return nil }
                DiskAdvisor(leftovers: (try? LeftoverScanner().scan()) ?? []).annotate(root)
                return (root, DiskSummary(root))
            }.value
            ticker.cancel()
            if let (root, summary) = result {
                self.root = root
                self.summary = summary
                current = previous.flatMap(root.find) ?? root
                selected = []
                denied = progress.denied
                updateCapacity()
            }
            scanning = false
        }
    }

    func cancel() { progress?.cancel() }

    private func updateCapacity() {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        guard let v = try? URL(fileURLWithPath: DiskMapScanner.dataVolume).resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacity else { return }
        used = Int64(total - free)
        available = Int64(free)
    }

    /// Выбранное без вложенных дублей: если выбрана папка, её содержимое не считаем второй раз.
    var selection: [DiskNode] {
        guard let root else { return [] }
        return selected.compactMap(root.find).filter { node in
            var up = node.parent
            while let parent = up {
                if selected.contains(parent.path) { return false }
                up = parent.parent
            }
            return true
        }.sorted { $0.size > $1.size }
    }

    private func isLocked(_ node: DiskNode) -> Bool {
        let parent = (node.path as NSString).deletingLastPathComponent
        // Unity держит этот файл, пока проект открыт.
        if FileManager.default.fileExists(atPath: parent + "/Temp/UnityLockfile")
            || FileManager.default.fileExists(atPath: node.path + "/Temp/UnityLockfile") { return true }
        guard parent.hasSuffix("/Library/Caches") || parent.hasSuffix("/.cache") else { return false }
        return CacheScanner.owners(of: node.name).contains(where: isRunning)
    }

    func clean() {
        let nodes = selection.filter { $0.advice.canTrash }
        let locked = nodes.filter(isLocked)
        let ready = nodes.filter { node in !locked.contains { $0 === node } }
        cleaning = true
        Task {
            let urls = ready.map { URL(fileURLWithPath: $0.path) }
            let report = await Task.detached { Cleaner().moveToTrash(urls, userFiles: true) }.value
            let done = Set(report.trashed.map(\.path))
            var freed: Int64 = 0
            for node in ready where done.contains(node.path) {
                freed += node.size
                // Если открыта удалённая папка, поднимаемся выше.
                if let open = current, open.path == node.path || open.path.hasPrefix(node.path + "/") { current = node.parent }
                node.detach()
            }
            if let root { summary = DiskSummary(root) }
            var lines = ["В Корзину перемещено объектов: \(done.count), \(formatBytes(freed)). Место освободится после очистки Корзины."]
            if !locked.isEmpty { lines.append("Пропущено, программа запущена: " + locked.map(\.name).joined(separator: ", ")) }
            lines += report.failures.prefix(5).map { "Не удалось: \($0.url.lastPathComponent), \($0.message)" }
            message = lines.joined(separator: "\n\n")
            selected = []
            cleaning = false
        }
    }
}

struct DiskView: View {
    @EnvironmentObject var disk: DiskModel
    /// nil — просмотр по папкам.
    @State private var filter: Verdict?
    @State private var asking = false

    var body: some View {
        VStack(spacing: 0) {
            if disk.scanning { scanningView } else if let summary = disk.summary { results(summary) } else { welcome }
        }
        .onAppear {
            if disk.root == nil, CommandLine.arguments.contains("--scan-now") {
                NSApp.activate(ignoringOtherApps: true)
                disk.scan()
            }
        }
        .alert("CleMac", isPresented: Binding(get: { disk.message != nil }, set: { if !$0 { disk.message = nil } })) {
            Button("Открыть Корзину") {
                NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
            }
            Button("OK", role: .cancel) {}
        } message: { Text(disk.message ?? "") }
    }

    private var welcome: some View {
        ContentUnavailableView {
            Label("Весь диск", systemImage: "internaldrive")
        } description: {
            Text("CleMac посчитает, чем занято место, и подскажет, что можно удалить. Сканирование ничего не меняет. macOS может спросить доступ к папкам.")
        } actions: {
            Button("Сканировать диск") { disk.scan() }.buttonStyle(.borderedProminent)
            Button("Настроить полный доступ к диску…", action: openPrivacySettings)
        }
    }

    private var scanningView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Проверено файлов: \(disk.files.formatted()), \(formatBytes(disk.bytes))").monospacedDigit()
            Text("Если счётчик стоит, ответьте на запрос доступа от macOS: без ответа сканирование ждёт.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Отменить", action: disk.cancel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func results(_ summary: DiskSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Занято \(formatBytes(disk.used)), свободно \(formatBytes(disk.available))").font(.headline)
                Spacer()
                Button("Сканировать заново") { disk.scan() }.disabled(disk.cleaning)
            }
            VerdictBar(totals: summary.totals)
            HStack(spacing: 14) {
                ForEach(Verdict.allCases, id: \.self) { verdict in
                    HStack(spacing: 5) {
                        Circle().fill(verdict.color).frame(width: 8, height: 8)
                        Text(verdict == .mixed ? "Мелочь" : verdict.rawValue)
                        Text(formatBytes(summary.totals[verdict] ?? 0)).foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
            }
            if let root = disk.root, disk.used - root.size > 1_000_000_000 {
                HStack {
                    Text("Ещё \(formatBytes(disk.used - root.size)) не разобрано: сама macOS, снимки диска и закрытые папки (\(disk.denied)).")
                    Button("Дать полный доступ…", action: openPrivacySettings).buttonStyle(.link)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Показать", selection: $filter) {
                Text("По папкам").tag(Verdict?.none)
                ForEach([Verdict.deletable, .review, .viaApp, .forbidden], id: \.self) { Text($0.rawValue).tag(Verdict?.some($0)) }
            }
            .pickerStyle(.segmented).labelsHidden()
        }
        .padding(14)
        Divider()
        if let filter { list(summary.items[filter] ?? [], fullPath: true) } else if let current = disk.current {
            breadcrumbs(current)
            list(current.children, fullPath: false, small: current.smallItems)
        }
        footer
    }

    private func breadcrumbs(_ node: DiskNode) -> some View {
        var chain = [node]
        while let parent = chain[0].parent { chain.insert(parent, at: 0) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(chain) { item in
                    if item !== chain[0] { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                    Button(item.name) { disk.current = item }.buttonStyle(.plain)
                        .foregroundStyle(item === node ? .primary : .secondary)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    private func list(_ nodes: [DiskNode], fullPath: Bool, small: Int64 = 0) -> some View {
        let largest = max(nodes.first?.size ?? 1, 1)
        return List {
            ForEach(nodes) { node in row(node, share: Double(node.size) / Double(largest), fullPath: fullPath) }
            if small > 0 {
                HStack {
                    Text("Остальное, каждый объект меньше 5 МБ").foregroundStyle(.secondary)
                    Spacer()
                    Text(formatBytes(small)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if nodes.isEmpty && small == 0 { Text("Здесь пусто").foregroundStyle(.secondary) }
        }
    }

    private func row(_ node: DiskNode, share: Double, fullPath: Bool) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { disk.selected.contains(node.path) },
                set: { if $0 { disk.selected.insert(node.path) } else { disk.selected.remove(node.path) } }))
                .labelsHidden().disabled(!node.advice.canTrash).opacity(node.advice.canTrash ? 1 : 0.25)
            Image(systemName: node.isDirectory ? "folder.fill" : "doc").foregroundStyle(node.advice.verdict.color).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(fullPath ? (node.path as NSString).abbreviatingWithTildeInPath : node.name)
                    .lineLimit(1).truncationMode(.middle)
                Text(node.advice.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Badge(text: node.advice.verdict.rawValue, color: node.advice.verdict.color)
            VStack(alignment: .trailing, spacing: 3) {
                Text(formatBytes(node.size)).monospacedDigit()
                Capsule().fill(node.advice.verdict.color.opacity(0.6)).frame(width: max(2, 70 * share), height: 3)
            }
            .frame(width: 80, alignment: .trailing)
            Button { filter = nil; disk.current = node } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless).help("Открыть папку")
                .opacity(node.children.isEmpty ? 0 : 1).disabled(node.children.isEmpty)
        }
        .padding(.vertical, 2)
        .contextMenu { Button("Показать в Finder") { reveal([URL(fileURLWithPath: node.path)]) } }
    }

    private var footer: some View {
        let nodes = disk.selection
        let size = nodes.reduce(0) { $0 + $1.size }
        let names = nodes.prefix(6).map { "• \(($0.path as NSString).abbreviatingWithTildeInPath), \(formatBytes($0.size))" }
        let more = nodes.count > 6 ? "\nи ещё \(nodes.count - 6)" : ""
        return HStack {
            if disk.cleaning { ProgressView().controlSize(.small) }
            Spacer()
            Text(nodes.isEmpty ? "Ничего не выбрано" : "Выбрано: \(nodes.count), \(formatBytes(size))").foregroundStyle(.secondary)
            if !nodes.isEmpty { Button("Снять выбор") { disk.selected = [] } }
            Button("Переместить в Корзину…") { asking = true }
                .buttonStyle(.borderedProminent).disabled(nodes.isEmpty || disk.cleaning)
        }
        .padding(12).background(.bar)
        .confirmationDialog("Переместить в Корзину \(formatBytes(size))?", isPresented: $asking) {
            Button("Переместить в Корзину", role: .destructive, action: disk.clean)
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(names.joined(separator: "\n") + more + "\n\nФайлы из iCloud исчезнут и на других устройствах.")
        }
    }

    private func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}

struct VerdictBar: View {
    let totals: [Verdict: Int64]
    var body: some View {
        let sum = max(1, totals.values.reduce(0, +))
        GeometryReader { geo in
            HStack(spacing: 1) {
                ForEach(Verdict.allCases, id: \.self) { verdict in
                    verdict.color.frame(width: max(0, (geo.size.width - 4) * Double(totals[verdict] ?? 0) / Double(sum)))
                }
            }
        }
        .frame(height: 12).clipShape(Capsule())
    }
}
