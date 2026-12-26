import AppKit
import Foundation

/// Всё, что считается установленным: приложения, их вложенные компоненты и утилиты Homebrew.
public struct InstalledApps: Sendable {
    public private(set) var bundleIDs: Set<String> = []
    public private(set) var names: Set<String> = []
    public private(set) var appCount = 0

    public init(bundleIDs: Set<String> = [], names: Set<String> = []) {
        self.bundleIDs = Set(bundleIDs.map { $0.lowercased() })
        self.names = Set(names.map(Self.normalize))
        self.appCount = names.count
    }

    public static func normalize(_ value: String) -> String {
        String(value.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }

    public static func discover(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> InstalledApps {
        var result = InstalledApps()
        var apps = Set<String>()
        for root in ["/Applications", "/System/Applications", home.path + "/Applications"] {
            collectApps(in: URL(fileURLWithPath: root), depth: 3, into: &apps)
        }
        apps.formUnion(spotlightApps().filter { !$0.contains("/.Trash/") })
        for path in apps { result.add(app: URL(fileURLWithPath: path)) }
        // Аудиоплагины и панели настроек живут отдельно от приложений.
        for base in ["/Library", home.path + "/Library"] {
            for sub in ["Audio/Plug-Ins/VST", "Audio/Plug-Ins/VST3", "Audio/Plug-Ins/Components",
                        "Audio/Plug-Ins/CLAP", "Audio/Plug-Ins/HAL", "PreferencePanes", "QuickLook",
                        "Input Methods", "Screen Savers", "Application Support/Avid/Audio/Plug-Ins"] {
                let dir = URL(fileURLWithPath: base + "/" + sub)
                for item in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                    result.add(app: item)
                }
            }
        }
        for running in NSWorkspace.shared.runningApplications {
            if let id = running.bundleIdentifier { result.bundleIDs.insert(id.lowercased()) }
            if let name = running.localizedName { result.names.insert(normalize(name)) }
        }
        for dir in ["/opt/homebrew/Cellar", "/opt/homebrew/Caskroom", "/usr/local/Cellar", "/usr/local/Caskroom"] {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
            result.names.formUnion(entries.map(normalize))
        }
        result.appCount = apps.count
        return result
    }

    private mutating func add(app: URL) {
        names.insert(Self.normalize(app.deletingPathExtension().lastPathComponent))
        if let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) {
            if let id = info["CFBundleIdentifier"] as? String { bundleIDs.insert(id.lowercased()) }
            for key in ["CFBundleName", "CFBundleDisplayName"] {
                if let name = info[key] as? String { names.insert(Self.normalize(name)) }
            }
        }
        // Расширения и помощники хранят данные под собственными ID.
        for sub in ["PlugIns", "Extensions", "XPCServices", "Library/LoginItems", "Helpers", "Frameworks"] {
            let dir = app.appendingPathComponent("Contents/" + sub)
            for item in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                if let info = NSDictionary(contentsOf: item.appendingPathComponent("Contents/Info.plist")),
                   let id = info["CFBundleIdentifier"] as? String { bundleIDs.insert(id.lowercased()) }
            }
        }
    }

    private static func collectApps(in dir: URL, depth: Int, into apps: inout Set<String>) {
        guard depth > 0 else { return }
        for item in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            if item.pathExtension == "app" {
                apps.insert(item.path)
            } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                collectApps(in: item, depth: depth - 1, into: &apps)
            }
        }
    }

    private static func spotlightApps() -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["kMDItemContentType == 'com.apple.application-bundle'"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }
}
