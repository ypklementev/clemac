import AppKit
import Foundation

public enum Confidence: Int, Sendable, Comparable {
    case low, high
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public struct LeftoverGroup: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let confidence: Confidence
    public let reason: String
    public let files: [URL]
    public let size: Int64
}

public struct LeftoverClassifier: Sendable {
    public enum Verdict: Equatable, Sendable {
        case owned
        case leftover(Confidence, reason: String)
    }

    let installed: InstalledApps
    public init(installed: InstalledApps) { self.installed = installed }

    /// Общие библиотеки и среды выполнения: их пишут многие программы, владельца не определить.
    static let sharedPrefixes = [
        "com.oracle.", "net.java.", "com.qtproject", "com.trolltech", "com.install4j.", "org.chromium.",
        "com.electron.", "com.tauri.", "io.sentry", "com.bugsnag.", "io.branch", "com.github.",
        "org.python.", "org.swift.", "com.plausiblelabs.", "com.microsoft.office", "com.microsoft.shared",
        "com.microsoft.autoupdate", "com.microsoft.oneauth", "com.microsoft.errorreporting",
    ]
    static let sharedNames: Set<String> = [
        "cef", "chromium", "java", "jreinstaller", "oracle", "python", "pyinstaller", "dotnet",
        "microsoftdevdiv", "csdevkit", "defaultcompany", "google", "microsoft", "mozilla", "adobe",
        "code", "virtualenv", "pip", "uv", "npm", "nodejs", "electron", "clemac",
    ]

    public static func bundleID(from raw: String) -> String? {
        var parts = raw.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        for suffix in ["plist", "savedState", "binarycookies"] where parts.last == suffix { parts.removeLast() }
        // Team ID: 10 заглавных букв и цифр.
        func dropTeam() {
            if let first = parts.first, first.count == 10,
               first.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) { parts.removeFirst() }
        }
        dropTeam()
        if parts.first == "group" || parts.first == "groups" { parts.removeFirst() }
        dropTeam()
        guard parts.count >= 3, let tld = parts.first, (2...4).contains(tld.count),
              tld.allSatisfy(\.isLetter), !parts.contains("") else { return nil }
        return parts.joined(separator: ".")
    }

    public static func groupKey(_ bundleID: String) -> String {
        bundleID.split(separator: ".").prefix(3).joined(separator: ".").lowercased()
    }

    public func classify(bundleID: String) -> Verdict {
        let id = bundleID.lowercased()
        if SystemNames.isSystem(id) || Self.sharedPrefixes.contains(where: id.hasPrefix) { return .owned }
        for owner in installed.bundleIDs
        where id == owner || id.hasPrefix(owner + ".") || id.hasPrefix(owner + "-") || owner.hasPrefix(id + ".") {
            return .owned
        }
        let parts = id.split(separator: ".").map(String.init)
        let vendor = parts.prefix(2).joined(separator: ".") + "."
        if installed.bundleIDs.contains(where: { $0.hasPrefix(vendor) }) {
            return .leftover(.low, reason: "Другие программы этого разработчика установлены")
        }
        for part in parts.dropFirst() where resemblesInstalled(part) {
            return .leftover(.low, reason: "Имя похоже на установленную программу")
        }
        return .leftover(.high, reason: "Программа с таким ID не найдена")
    }

    public func classify(folder name: String) -> Verdict {
        let normalized = InstalledApps.normalize(name)
        if normalized.count < 3 || SystemNames.isSystem(name) || Self.sharedNames.contains(normalized)
            || Self.sharedPrefixes.contains(where: name.lowercased().hasPrefix)
            || resemblesInstalled(name) { return .owned }
        for id in installed.bundleIDs
        where id.split(separator: ".").contains(where: { InstalledApps.normalize(String($0)) == normalized }) {
            return .owned
        }
        return .leftover(.low, reason: "Определено только по имени папки, внутри могут быть нужные данные")
    }

    private func resemblesInstalled(_ value: String) -> Bool {
        let name = InstalledApps.normalize(value)
        guard name.count >= 3 else { return false }
        return installed.names.contains { other in
            other == name || (min(other.count, name.count) >= 5 && (other.contains(name) || name.contains(other)))
        }
    }
}

public struct LeftoverScanner: Sendable {
    public enum ScanError: LocalizedError {
        case inventoryTooSmall
        public var errorDescription: String? {
            "Не удалось получить список установленных программ, поиск остатков отменён."
        }
    }

    let home: URL
    let pathGuard: PathGuard
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        self.pathGuard = PathGuard(home: home)
    }

    static let locations = [
        "Application Support", "Caches", "Containers", "Group Containers", "Application Scripts",
        "Preferences", "Saved Application State", "HTTPStorages", "WebKit", "LaunchAgents", "Logs",
    ]

    public func scan(installed: InstalledApps? = nil) throws -> [LeftoverGroup] {
        let installed = installed ?? .discover(home: home)
        // Без полного списка программ остатком покажется всё подряд.
        guard installed.appCount >= 5 else { throw ScanError.inventoryTooSmall }
        let classifier = LeftoverClassifier(installed: installed)

        struct Draft { var title: String; var confidence: Confidence; var reason: String; var files: [URL] }
        var drafts: [String: Draft] = [:]

        for location in Self.locations {
            let dir = home.appendingPathComponent("Library/" + location)
            for url in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                guard (try? pathGuard.validate(url)) != nil else { continue }
                let name = url.lastPathComponent
                let raw = location == "Containers" ? (ContainerMetadata.identifier(of: url) ?? name) : name
                let key: String, title: String, verdict: LeftoverClassifier.Verdict
                if let id = LeftoverClassifier.bundleID(from: raw) {
                    verdict = Self.registeredWithSystem(id) ? .owned : classifier.classify(bundleID: id)
                    key = LeftoverClassifier.groupKey(id)
                    title = id.split(separator: ".").prefix(3).joined(separator: ".")
                } else if location == "Application Support" {
                    verdict = classifier.classify(folder: name)
                    key = "name:" + name
                    title = name
                } else { continue }
                guard case let .leftover(confidence, reason) = verdict else { continue }
                if var draft = drafts[key] {
                    draft.files.append(url)
                    if confidence < draft.confidence { draft.confidence = confidence; draft.reason = reason }
                    drafts[key] = draft
                } else {
                    drafts[key] = Draft(title: title, confidence: confidence, reason: reason, files: [url])
                }
            }
        }
        return drafts.map { key, d in
            LeftoverGroup(id: key, title: d.title, confidence: d.confidence, reason: d.reason,
                          files: d.files, size: d.files.reduce(0) { $0 + DiskUsage.size(of: $1) })
        }
        .sorted { ($0.confidence, $0.size) > ($1.confidence, $1.size) }
    }

    private static func registeredWithSystem(_ id: String) -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return false }
        return !url.path.contains("/.Trash/") && FileManager.default.fileExists(atPath: url.path)
    }
}
