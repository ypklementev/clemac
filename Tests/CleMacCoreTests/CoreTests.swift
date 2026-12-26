import Foundation
import Testing
@testable import CleMacCore

private func tempHome() throws -> URL {
    let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("clemac-" + UUID().uuidString)
    for dir in ["Library/Caches", "Library/Containers", "Library/Application Support", "Documents"] {
        try FileManager.default.createDirectory(at: url.appendingPathComponent(dir), withIntermediateDirectories: true)
    }
    return url
}

@Test func guardAllowsOnlyDirectChildren() throws {
    let home = try tempHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let g = PathGuard(home: home)
    try g.validate(home.appendingPathComponent("Library/Caches/com.foo.bar"))
    for bad in ["", "Library", "Library/Caches", "Documents", "Documents/x", ".ssh", ".npm",
                "Library/Keychains/x", "Library/Caches/a/b", "Library/Caches/../Keychains"] {
        #expect(throws: PathGuard.Rejection.self, "\(bad)") { try g.validate(home.appendingPathComponent(bad)) }
    }
    #expect(throws: PathGuard.Rejection.self) { try g.validate(URL(fileURLWithPath: "/System/Library/Caches/x")) }
}

@Test func guardRejectsSystemItems() throws {
    let home = try tempHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let g = PathGuard(home: home)
    for name in ["com.apple.Safari", "group.com.apple.notes", "243LU875E5.groups.com.apple.podcasts", "contactsd", "tipsd", "AddressBook", "is.workflow.my.app", "group.is.workflow.shortcuts"] {
        #expect(throws: PathGuard.Rejection.system, "\(name)") {
            try g.validate(home.appendingPathComponent("Library/Application Support/" + name))
        }
    }
    let container = home.appendingPathComponent("Library/Containers/" + UUID().uuidString)
    try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    let meta = try PropertyListSerialization.data(fromPropertyList: ["MCMMetadataIdentifier": "com.apple.Notes"], format: .xml, options: 0)
    try meta.write(to: container.appendingPathComponent(".com.apple.containermanagerd.metadata.plist"))
    #expect(throws: PathGuard.Rejection.system) { try g.validate(container) }
}

@Test func guardRejectsSymlinkedParent() throws {
    let home = try tempHome()
    defer { try? FileManager.default.removeItem(at: home) }
    try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("Library/Logs"),
                                               withDestinationURL: home.appendingPathComponent("Documents"))
    #expect(throws: PathGuard.Rejection.symlinkedParent) {
        try PathGuard(home: home).validate(home.appendingPathComponent("Library/Logs/x"))
    }
}

@Test func cleanerNeverTouchesRejectedPaths() throws {
    let home = try tempHome()
    defer { try? FileManager.default.removeItem(at: home) }
    var touched: [String] = []
    let report = Cleaner(home: home, trash: { touched.append($0.lastPathComponent) }).moveToTrash([
        home.appendingPathComponent("Library/Caches/ok"), home.appendingPathComponent("Documents"),
    ])
    #expect(touched == ["ok"])
    #expect(report.trashed.count == 1 && report.failures.count == 1)
}

@Test func parsesBundleIDs() {
    #expect(LeftoverClassifier.bundleID(from: "4FG648TM2A.group.com.aone.keka") == "com.aone.keka")
    #expect(LeftoverClassifier.bundleID(from: "group.2TF4LC694H.com.brdsdk.shared") == "com.brdsdk.shared")
    #expect(LeftoverClassifier.bundleID(from: "com.foo.bar.plist") == "com.foo.bar")
    #expect(LeftoverClassifier.bundleID(from: "22MMUN2RN5.lv") == nil)
    #expect(LeftoverClassifier.bundleID(from: "app.plist") == nil)
}

@Test func classifiesLeftovers() {
    let c = LeftoverClassifier(installed: InstalledApps(
        bundleIDs: ["com.docker.docker", "com.microsoft.VSCode", "com.nektony.App-Cleaner-SIII", "org.localsend.localsendApp"],
        names: ["Docker", "Visual Studio Code", "Blender"]))
    #expect(c.classify(bundleID: "com.microsoft.VSCode.ShipIt") == .owned)
    #expect(c.classify(bundleID: "com.nektony.App-Cleaner-SIII-UIHelper") == .owned)
    #expect(c.classify(bundleID: "com.electron.dockerdesktop") == .owned)
    #expect(c.classify(bundleID: "com.apple.dt.Xcode") == .owned)
    func confidence(_ v: LeftoverClassifier.Verdict) -> Confidence? {
        if case let .leftover(x, _) = v { return x } else { return nil }
    }
    #expect(confidence(c.classify(bundleID: "com.microsoft.Outlook")) == .low)
    #expect(confidence(c.classify(bundleID: "com.drbuho.BuhoCleaner")) == .high)
    #expect(c.classify(folder: "Blender") == .owned)
    #expect(confidence(c.classify(folder: "minecraft")) == .low)
}

@Test func leftoverScanRefusesEmptyInventory() throws {
    #expect(throws: LeftoverScanner.ScanError.self) { try LeftoverScanner(home: tempHome()).scan(installed: InstalledApps()) }
}

@Test func groupsHelpersUnderOuterApp() {
    let o = ProcessMemory.owner(ofExecutable: "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Helper.app/Contents/MacOS/Helper")
    #expect(o.id == "/Applications/Google Chrome.app" && o.name == "Google Chrome" && o.isApp)
    #expect(ProcessMemory.owner(ofExecutable: "/Users/x/.local/share/claude/versions/2.1.358").name == "claude")
    #expect(!ProcessMemory.owner(ofExecutable: "/usr/bin/zsh").isApp)
}

@Test func detectsGrowthOnlyAfterEnoughTime() {
    var t = GrowthTracker()
    let start = Date(timeIntervalSince1970: 0)
    func app(_ mb: Int64) -> AppMemory { AppMemory(id: "a", name: "a", isApp: true, bytes: mb * 1_000_000, processes: 1) }
    for i in 0..<10 { t.record([app(300)], at: start.addingTimeInterval(Double(i) * 60)) }
    t.record([app(900)], at: start.addingTimeInterval(20 * 60))
    #expect(t.growth(of: app(900)) == nil)
    t.record([app(900)], at: start.addingTimeInterval(31 * 60))
    #expect(t.growth(of: app(900)) == 3)
    #expect(t.growth(of: app(350)) == nil)
}
