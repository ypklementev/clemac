import Foundation

/// Последний рубеж перед удалением: пропускает только прямых потомков известных папок
/// и несколько точных путей. Всё остальное отклоняется, что бы ни решили сканеры.
public struct PathGuard: Sendable {
    public let home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    static let allowedParents: Set<String> = [
        "Library/Caches", "Library/Logs", "Library/Application Support",
        "Library/Containers", "Library/Group Containers", "Library/Application Scripts",
        "Library/Preferences", "Library/Saved Application State", "Library/HTTPStorages",
        "Library/WebKit", "Library/LaunchAgents", ".cache",
    ]

    static let allowedExact: Set<String> = [
        ".npm/_cacache", ".npm/_logs", ".gradle/caches", ".cargo/registry/cache",
        "Library/Developer/Xcode/DerivedData",
    ]

    public enum Rejection: LocalizedError, Equatable {
        case outsideAllowed, system, symlinkedParent
        public var errorDescription: String? {
            switch self {
            case .outsideAllowed: return "путь вне разрешённых папок"
            case .system: return "системный объект macOS"
            case .symlinkedParent: return "папка подменена символической ссылкой"
            }
        }
    }

    public func validate(_ url: URL) throws {
        // Любой ".." отклоняем до нормализации.
        guard !url.pathComponents.contains("..") else { throw Rejection.outsideAllowed }
        let path = url.standardizedFileURL.path
        let base = home.standardizedFileURL.path + "/"
        guard path.hasPrefix(base) else { throw Rejection.outsideAllowed }
        let relative = String(path.dropFirst(base.count))
        let parent = (relative as NSString).deletingLastPathComponent
        guard Self.allowedExact.contains(relative) || Self.allowedParents.contains(parent) else {
            throw Rejection.outsideAllowed
        }
        let realParent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        let expected = home.resolvingSymlinksInPath().appendingPathComponent(parent).path
        guard realParent == expected else { throw Rejection.symlinkedParent }

        let name = url.lastPathComponent
        if SystemNames.isSystem(name) { throw Rejection.system }
        if parent == "Library/Containers", let id = ContainerMetadata.identifier(of: url),
           SystemNames.isSystem(id) {
            throw Rejection.system
        }
    }
}

public enum ContainerMetadata {
    /// Папки контейнеров часто названы UUID, настоящий bundle ID лежит в служебном plist.
    public static func identifier(of container: URL) -> String? {
        let plist = container.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        guard let data = try? Data(contentsOf: plist),
              let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = object as? [String: Any] else { return nil }
        return dict["MCMMetadataIdentifier"] as? String
    }
}

public enum SystemNames {
    /// Компоненты macOS, в именах которых нет com.apple.
    static let exact: Set<String> = Set([
        "AddressBook", "Animoji", "App Store", "appplaceholdersyncd", "appSubscriptions",
        "CallHistoryDB", "CallHistoryTransactions", "CloudDocs", "CloudKit", "ControlCenter",
        "CrashReporter", "default.store", "default.store-shm", "default.store-wal",
        "DifferentialPrivacy", "DiskImages", "Dock", "FaceTime", "FamilyCircle", "FileProvider",
        "GameKit", "GeoServices", "iCloud", "icloudmailagent", "Knowledge", "MobileSync",
        "PassKit", "SESStorage", "Spotlight", "SyncServices", "Apple", "ByHost", "Databases",
        "WebPush", "Assistant", "Baseband", "DeviceLink", "DiagnosticReports",
        "DiagnosticReportsForNewHardware", "iPhone Updater Logs", "SiriTTSService", "Sync",
        "PrivacyPreservingMeasurement", "AppAnalytics", "CoreSimulator", "Caches", "Preferences",
        "TrustedPeersHelper", "Quick Look", "Mail", "Photos", "Automator", "loginwindow",
        "JetPackCache", "Metadata", "SiriTTS", "StatusKit", "Family", "networkserviceproxy",
        "GenerativeExperiences", "videosubscriptionsd", "syncdefaultsd", "PhotosSearch.aapbz",
        "transparencyd", "Accessibility", "ActionKit", "Safari", "Ubiquity",
    ].map { $0.lowercased() })

    public static func isSystem(_ rawName: String) -> Bool {
        let name = rawName.lowercased()
        if name.hasPrefix(".") { return true }
        if name == "com.apple" || name.contains("com.apple.") { return true }
        if name.hasPrefix("systemgroup.") || name.hasPrefix("org.cups.") { return true }
        // Быстрые команды Apple сохранили ID купленного Workflow.
        if name.contains("is.workflow.") { return true }
        if exact.contains(name) { return true }
        if name == "discord" { return false }
        // Демоны macOS: contactsd, stickersd, homeenergyd...
        return name.count >= 4 && name.hasSuffix("d")
            && name.allSatisfy { $0.isASCII && $0.isLowercase }
    }
}
