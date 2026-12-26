import Darwin
import Foundation

/// Папка или крупный файл на карте диска. После сканирования меняется только на главном потоке.
public final class DiskNode: Identifiable, @unchecked Sendable {
    public let path: String
    public let isDirectory: Bool
    public internal(set) var size: Int64
    public internal(set) var children: [DiskNode] = []
    public internal(set) var advice = Advice(.mixed, "")
    public private(set) weak var parent: DiskNode?

    public var id: String { path }
    public var name: String { path == "/" ? "Диск" : (path as NSString).lastPathComponent }
    /// Объекты мельче порога, которые не хранятся по отдельности.
    public var smallItems: Int64 { max(0, size - children.reduce(0) { $0 + $1.size }) }

    init(path: String, isDirectory: Bool, size: Int64 = 0) {
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
    }

    func finish() {
        children.sort { $0.size > $1.size }
        for child in children { child.parent = self }
    }

    /// Убирает удалённый объект и уменьшает размеры всех папок над ним.
    public func detach() {
        parent?.children.removeAll { $0 === self }
        var up = parent
        while let node = up { node.size -= size; up = node.parent }
        parent = nil
    }

    public func find(_ target: String) -> DiskNode? {
        if path == target { return self }
        let prefix = path == "/" ? "/" : path + "/"
        guard target.hasPrefix(prefix) else { return nil }
        for child in children { if let hit = child.find(target) { return hit } }
        return nil
    }
}

public final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _files = 0, _bytes: Int64 = 0, _denied = 0, _cancelled = false
    private var links = Set<UInt64>()
    public init() {}
    public var files: Int { lock.withLock { _files } }
    public var bytes: Int64 { lock.withLock { _bytes } }
    /// Папки, которые macOS не дала прочитать.
    public var denied: Int { lock.withLock { _denied } }
    public var cancelled: Bool { lock.withLock { _cancelled } }
    public func cancel() { lock.withLock { _cancelled = true } }
    func add(files: Int, bytes: Int64) { lock.withLock { _files += files; _bytes += bytes } }
    func deny() { lock.withLock { _denied += 1 } }
    func firstLink(_ inode: UInt64) -> Bool { lock.withLock { links.insert(inode).inserted } }
}

public struct DiskMapScanner: Sendable {
    public static let dataVolume = "/System/Volumes/Data"
    /// Физический корень и видимый путь: том данных показываем как обычный «/».
    let physicalRoot: String
    let visibleRoot: String
    let threshold: Int64
    let expand: Set<String>

    public init(home: String = NSHomeDirectory(), threshold: Int64 = 5_000_000) {
        self.init(physicalRoot: Self.dataVolume, visibleRoot: "/", threshold: threshold, expand: [
            "/", "/Users", "/Library", "/private", "/private/var", "/opt", "/opt/homebrew", "/Applications",
            home, home + "/Library", home + "/Library/Application Support", home + "/Library/Caches",
            home + "/Library/Containers", home + "/Library/Group Containers", home + "/Documents",
        ])
    }

    init(physicalRoot: String, visibleRoot: String, threshold: Int64, expand: Set<String>) {
        self.physicalRoot = physicalRoot
        self.visibleRoot = visibleRoot
        self.threshold = threshold
        self.expand = expand
    }

    private func physical(_ visible: String) -> String {
        if visible == visibleRoot { return physicalRoot }
        return visibleRoot == "/" ? physicalRoot + visible : visible
    }
    private func join(_ dir: String, _ name: String) -> String { dir == "/" ? "/" + name : dir + "/" + name }

    /// nil, если сканирование отменили.
    public func scan(progress: ScanProgress) -> DiskNode? {
        let root = DiskNode(path: visibleRoot, isDirectory: true)
        var info = stat()
        guard lstat(physicalRoot, &info) == 0 else { return nil }
        let device = info.st_dev

        // Крупные папки раскрываем сразу, их содержимое считаем параллельно.
        var branches: [DiskNode] = []
        var units: [DiskNode] = []
        func open(_ node: DiskNode) {
            branches.append(node)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: physical(node.path)) else {
                progress.deny()
                return
            }
            for name in names {
                let path = join(node.path, name)
                var st = stat()
                guard lstat(physical(path), &st) == 0, st.st_dev == device else { continue }
                let isDirectory = st.st_mode & S_IFMT == S_IFDIR
                let child = DiskNode(path: path, isDirectory: isDirectory)
                node.children.append(child)
                if !isDirectory {
                    child.size = Int64(st.st_blocks) * 512
                    progress.add(files: 1, bytes: child.size)
                } else if expand.contains(path) { open(child) } else { units.append(child) }
            }
        }
        Self.avoidCloudDownloads { open(root) }

        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .utility
        for unit in units {
            queue.addOperation { Self.avoidCloudDownloads { self.walk(unit, progress) } }
        }
        queue.waitUntilAllOperationsAreFinished()
        guard !progress.cancelled else { return nil }

        // Ветки добавлялись сверху вниз, поэтому итоги считаем с конца.
        for node in branches.reversed() {
            node.size = node.children.reduce(0) { $0 + $1.size }
            node.children.removeAll { $0.size < threshold }
            node.finish()
        }
        return root
    }

    private func walk(_ unit: DiskNode, _ progress: ScanProgress) {
        guard !progress.cancelled, let cPath = strdup(physical(unit.path)) else { return }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(stream) }

        // Узлы создаём, только если папка оказалась крупной: файлов на диске миллионы.
        struct Frame { var size: Int64 = 0; var kept: [DiskNode] = [] }
        var stack: [Frame] = []
        var files = 0, bytes: Int64 = 0
        func visible(_ entry: UnsafeMutablePointer<FTSENT>) -> String {
            let path = String(cString: entry.pointee.fts_path)
            return visibleRoot == "/" ? String(path.dropFirst(physicalRoot.count)) : path
        }
        while let entry = fts_read(stream) {
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                stack.append(Frame())
            case FTS_DNR, FTS_DP:
                if Int32(entry.pointee.fts_info) == FTS_DNR { progress.deny() }
                guard let frame = stack.popLast() else { continue }
                if stack.isEmpty {
                    unit.size = frame.size
                    unit.children = frame.kept
                    unit.finish()
                } else {
                    stack[stack.count - 1].size += frame.size
                    if frame.size >= threshold {
                        let node = DiskNode(path: visible(entry), isDirectory: true, size: frame.size)
                        node.children = frame.kept
                        node.finish()
                        stack[stack.count - 1].kept.append(node)
                    }
                }
            case FTS_NS, FTS_ERR, FTS_DC:
                continue
            default:
                guard let st = entry.pointee.fts_statp, !stack.isEmpty else { continue }
                if st.pointee.st_nlink > 1, !progress.firstLink(UInt64(st.pointee.st_ino)) { continue }
                let size = Int64(st.pointee.st_blocks) * 512
                stack[stack.count - 1].size += size
                if size >= threshold {
                    stack[stack.count - 1].kept.append(DiskNode(path: visible(entry), isDirectory: false, size: size))
                }
                files += 1
                bytes += size
                if files >= 2000 {
                    progress.add(files: files, bytes: bytes)
                    files = 0
                    bytes = 0
                    if progress.cancelled { return }
                }
            }
        }
        progress.add(files: files, bytes: bytes)
    }

    /// Обход не должен скачивать файлы, которые лежат только в iCloud.
    private static func avoidCloudDownloads(_ body: () -> Void) {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, scope = IOPOL_SCOPE_THREAD
        let old = getiopolicy_np(type, scope)
        _ = setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        body()
        if old >= 0 { _ = setiopolicy_np(type, scope, old) }
    }
}
