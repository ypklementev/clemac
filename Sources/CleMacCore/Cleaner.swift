import Foundation

public struct CleanReport: Sendable {
    public struct Failure: Sendable { public let url: URL; public let message: String }
    public var trashed: [URL] = []
    public var failures: [Failure] = []
    public init() {}
}

public struct Cleaner {
    let pathGuard: PathGuard
    let userGuard: UserFileGuard
    let trash: (URL) throws -> Void

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                trash: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.pathGuard = PathGuard(home: home)
        self.userGuard = UserFileGuard(home: home.path)
        self.trash = trash
    }

    /// Только в Корзину. Безвозвратного удаления в приложении нет.
    /// `userFiles` дополнительно разрешает личные файлы, которые человек выбрал на карте диска.
    public func moveToTrash(_ urls: [URL], userFiles: Bool = false) -> CleanReport {
        var report = CleanReport()
        for url in urls {
            do {
                do { try pathGuard.validate(url) } catch {
                    guard userFiles else { throw error }
                    try userGuard.validate(url.path)
                }
                try trash(url)
                report.trashed.append(url)
            } catch {
                report.failures.append(.init(url: url, message: error.localizedDescription))
            }
        }
        return report
    }
}
