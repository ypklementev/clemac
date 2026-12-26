import Foundation
import Testing
@testable import CleMacCore

private func makeHome(_ dirs: [String]) throws -> URL {
    // realpath, а не resolvingSymlinksInPath: тот оставляет /var вместо /private/var.
    let temp = String(cString: realpath(FileManager.default.temporaryDirectory.path, nil))
    let url = URL(fileURLWithPath: temp).appendingPathComponent("clemac-" + UUID().uuidString)
    for dir in dirs { try FileManager.default.createDirectory(at: url.appendingPathComponent(dir), withIntermediateDirectories: true) }
    return url
}

@Test func advisorVerdicts() throws {
    let home = try makeHome(["Library/Caches/com.foo.bar", "Documents/web/node_modules/x", "Documents/other/node_modules",
                             "Documents/game/Library", "Documents/game/Assets", "Documents/game/ProjectSettings"])
    defer { try? FileManager.default.removeItem(at: home) }
    try Data().write(to: home.appendingPathComponent("Documents/web/package.json"))
    let a = DiskAdvisor(home: home)
    func check(_ path: String, _ verdict: Verdict, _ trash: Bool) {
        let r = a.advice(for: path.hasPrefix("/") ? path : home.path + "/" + path)
        #expect(r.verdict == verdict && r.canTrash == trash, "\(path): \(r)")
    }
    check("Library/Caches/com.foo.bar", .deletable, true)
    check("Library/Caches/com.foo.bar/deep", .deletable, false)
    check("Library/Caches/com.apple.Safari", .forbidden, false)
    check("Library/Keychains", .forbidden, false)
    check("Library/Application Support/Some", .viaApp, false)
    check("Library/Mobile Documents/x", .viaApp, false)
    check("Documents", .mixed, false)
    check("Documents/web", .review, true)
    check("Documents/web/node_modules", .deletable, true)
    check("Documents/web/node_modules/x", .deletable, false)
    check("Documents/other/node_modules", .review, true)
    check("Documents/game/Library", .deletable, true)
    check("Documents/web/.git", .forbidden, false)
    check("Pictures/Photos Library.photoslibrary", .viaApp, false)
    check(".ssh", .forbidden, false)
    check(".unknown", .viaApp, false)
    check("/System/x", .forbidden, false)
    check("/usr/local/x", .viaApp, false)
    check("/usr/bin", .forbidden, false)
    check("Library/Arduino15", .viaApp, false)
    check("Library/Application Support/discord", .viaApp, false)
    check("Library/Messages", .forbidden, false)
    check("/private/var/vm", .forbidden, false)
    check("/Applications/Foo.app", .viaApp, false)
    check(home.path + "-other/x", .forbidden, false)
}

@Test func userGuardProtectsFolders() throws {
    let home = try makeHome(["Documents/a", "Downloads", "Library"])
    defer { try? FileManager.default.removeItem(at: home) }
    let g = UserFileGuard(home: home.path)
    try g.validate(home.path + "/Documents/a")
    for bad in ["", "/Documents", "/Library", "/Library/x", "/.ssh", "/.zshrc", "/Documents/../Library", "/Documents/a/.git",
                "/Pictures/P.photoslibrary/x", "/Applications/A.app"] {
        #expect(throws: PathGuard.Rejection.self, "\(bad)") { try g.validate(home.path + bad) }
    }
    #expect(throws: PathGuard.Rejection.self) { try g.validate("/etc/hosts") }
    try FileManager.default.createSymbolicLink(atPath: home.path + "/Documents/link", withDestinationPath: home.path + "/Library")
    #expect(throws: PathGuard.Rejection.symlinkedParent) { try g.validate(home.path + "/Documents/link/x") }
}

@Test func mapSizesAndDetach() throws {
    let home = try makeHome(["a/deep", "b"])
    defer { try? FileManager.default.removeItem(at: home) }
    let big = Data(repeating: 7, count: 200_000)
    try big.write(to: home.appendingPathComponent("a/deep/big"))
    try big.write(to: home.appendingPathComponent("b/one"))
    try FileManager.default.linkItem(at: home.appendingPathComponent("b/one"), to: home.appendingPathComponent("b/two"))
    try Data(repeating: 1, count: 5_000).write(to: home.appendingPathComponent("b/small"))
    let scanner = DiskMapScanner(physicalRoot: home.path, visibleRoot: home.path, threshold: 100_000, expand: [home.path])
    let root = try #require(scanner.scan(progress: ScanProgress()))
    let b = try #require(root.find(home.path + "/b"))
    #expect(b.children.count == 1)
    #expect(b.smallItems > 0 && b.smallItems < 20_000)
    #expect(root.size >= 405_000 && root.size < 450_000)
    let deep = try #require(root.find(home.path + "/a/deep/big"))
    let before = root.size
    deep.detach()
    #expect(root.size == before - deep.size)
    #expect(root.find(home.path + "/a/deep/big") == nil)
    let cancelled = ScanProgress()
    cancelled.cancel()
    #expect(scanner.scan(progress: cancelled) == nil)
}

@Test func summaryDoesNotDoubleCount() {
    let root = DiskNode(path: "/", isDirectory: true, size: 100)
    let project = DiskNode(path: "/p", isDirectory: true, size: 90)
    let modules = DiskNode(path: "/p/node_modules", isDirectory: true, size: 60)
    project.advice = Advice(.review, "")
    modules.advice = Advice(.deletable, "")
    project.children = [modules]; project.finish()
    root.children = [project]; root.finish()
    let s = DiskSummary(root)
    #expect(s.totals[.deletable] == 60 && s.totals[.review] == 30 && s.totals[.mixed] == 10)
}
