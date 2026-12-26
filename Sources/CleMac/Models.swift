import AppKit
import CleMacCore
import SwiftUI

func formatBytes(_ value: Int64, memory: Bool = false) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: memory ? .memory : .file)
}

func isRunning(_ bundleID: String) -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
}

@MainActor
final class CleanModel: ObservableObject {
    @Published var caches: [CacheItem] = []
    @Published var leftovers: [LeftoverGroup] = []
    @Published var selectedCaches: Set<String> = []
    @Published var selectedLeftovers: Set<String> = []
    @Published var runningOwners: Set<String> = []
    @Published var busy = false
    @Published var scanned = false
    @Published var message: String?
    @Published var scanError: String?

    func scan() {
        guard !busy else { return }
        busy = true
        scanError = nil
        Task {
            async let cacheResult = Task.detached { CacheScanner().scan() }.value
            async let leftoverResult = Task.detached { Result { try LeftoverScanner().scan() } }.value
            caches = await cacheResult
            switch await leftoverResult {
            case .success(let groups): leftovers = groups
            case .failure(let error): leftovers = []; scanError = error.localizedDescription
            }
            selectedCaches.formIntersection(caches.map(\.id))
            selectedLeftovers.formIntersection(leftovers.map(\.id))
            refreshRunning()
            busy = false
            scanned = true
        }
    }

    func refreshRunning() {
        runningOwners = Set(caches.flatMap(\.owners).filter(isRunning))
        selectedCaches.subtract(caches.filter(isLocked).map(\.id))
    }

    func isLocked(_ item: CacheItem) -> Bool { item.owners.contains(where: runningOwners.contains) }

    var cacheSelection: [CacheItem] { caches.filter { selectedCaches.contains($0.id) } }
    var leftoverSelection: [LeftoverGroup] { leftovers.filter { selectedLeftovers.contains($0.id) } }

    func cleanCaches() {
        // Программу могли запустить, пока был открыт диалог.
        refreshRunning()
        clean(cacheSelection.map(\.url), expected: cacheSelection.reduce(0) { $0 + $1.size })
    }

    func cleanLeftovers() {
        clean(leftoverSelection.flatMap(\.files), expected: leftoverSelection.reduce(0) { $0 + $1.size })
    }

    private func clean(_ urls: [URL], expected: Int64) {
        guard !urls.isEmpty, !busy else { return }
        busy = true
        Task {
            let report = await Task.detached { Cleaner().moveToTrash(urls) }.value
            var text = "В Корзину перемещено объектов: \(report.trashed.count)."
            if report.failures.isEmpty {
                text += " Примерно \(formatBytes(expected)) освободится после очистки Корзины."
            } else {
                text += "\n\nНе удалось: \(report.failures.count)\n"
                text += report.failures.prefix(5)
                    .map { "• \($0.url.lastPathComponent): \($0.message)" }.joined(separator: "\n")
            }
            message = text
            selectedCaches = []
            selectedLeftovers = []
            busy = false
            scan()
        }
    }
}

@MainActor
final class MemoryModel: ObservableObject {
    @Published var snapshot = MemorySnapshot.current()
    @Published var apps: [AppMemory] = []
    @Published var restarting: Set<String> = []
    @Published var message: String?
    private var tracker = GrowthTracker()
    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = 3
    }

    func refresh() {
        Task {
            let (memory, list) = await Task.detached(priority: .utility) {
                (MemorySnapshot.current(), ProcessMemory.byApp())
            }.value
            snapshot = memory
            apps = list
            tracker.record(list)
        }
    }

    func growth(_ app: AppMemory) -> Double? { tracker.growth(of: app) }

    private func runningApp(_ app: AppMemory) -> NSRunningApplication? {
        guard app.isApp, !app.id.hasPrefix("/System/") else { return nil }
        return NSWorkspace.shared.runningApplications.first {
            $0.bundleURL?.path == app.id && $0.activationPolicy == .regular
                && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
    }

    func canRestart(_ app: AppMemory) -> Bool { runningApp(app) != nil }

    /// Обычный выход, как по ⌘Q: программа успеет спросить о несохранённых данных.
    func restart(_ app: AppMemory) {
        guard let running = runningApp(app), let url = running.bundleURL else { return }
        restarting.insert(app.id)
        Task {
            defer { restarting.remove(app.id); refresh() }
            guard running.terminate() else {
                message = "\(app.name) не принимает запрос на выход."
                return
            }
            for _ in 0..<60 where !running.isTerminated { try? await Task.sleep(for: .milliseconds(500)) }
            guard running.isTerminated else {
                message = "\(app.name) не закрылась за 30 секунд. Возможно, ждёт ответа о сохранении."
                return
            }
            tracker.forget(app.id)
            do {
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
            } catch { message = "\(app.name) закрыта, но не запустилась снова: \(error.localizedDescription)" }
        }
    }
}
