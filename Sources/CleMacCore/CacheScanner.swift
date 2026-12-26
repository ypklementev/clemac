import Foundation

public enum CacheRisk: String, Sendable {
    case safe = "Безопасно"
    case redownload = "Придётся скачать заново"
    case review = "Проверьте"
}

public struct CacheItem: Identifiable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let title: String
    public let detail: String
    public let risk: CacheRisk
    public let size: Int64
    /// Приложения, при работе которых кеш трогать нельзя.
    public let owners: [String]
}

public struct CacheScanner: Sendable {
    let home: URL
    let pathGuard: PathGuard

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        self.pathGuard = PathGuard(home: home)
    }

    static let redownload: Set<String> = [
        "ms-playwright", "homebrew", "pip", "arduino", "unityhub", "node-gyp", "typescript",
        "vscode-cpptools", "uv", "huggingface", "puppeteer", "com.spotify.client", "yarn", "pnpm",
        "go-build", "cocoapods", "org.swift.swiftpm", "electron",
    ]
    /// Папка кеша → bundle ID владельца, когда имя папки не похоже на bundle ID.
    static let ownerMap: [String: [String]] = [
        "google": ["com.google.Chrome"], "unity": ["com.unity3d.unityhub", "com.unity3d.UnityEditor5.x"],
        "unityhub": ["com.unity3d.unityhub"], "com.unity3d.unityeditor": ["com.unity3d.UnityEditor5.x"],
        "docker desktop": ["com.docker.docker", "com.electron.dockerdesktop"],
        "docker-secrets-engine": ["com.docker.docker", "com.electron.dockerdesktop"],
        "codex": ["com.openai.codex"], "vscode-cpptools": ["com.microsoft.VSCode"],
        "blender": ["org.blenderfoundation.blender"], "photocraft": ["ai.storyteller.photocraft"],
        "amneziavpn.org": ["com.yourcompany.AmneziaVPN"], "arduino": ["cc.arduino.IDE2"],
        "microsoft": ["com.microsoft.VSCode", "com.microsoft.Word", "com.microsoft.Excel"],
        "cycles": ["org.blenderfoundation.blender"],
    ]

    /// Bundle ID программ, которым принадлежит папка кеша.
    public static func owners(of name: String) -> [String] {
        var owners = ownerMap[name.lowercased()] ?? []
        if name.split(separator: ".").count >= 3 {
            owners.append(name.replacingOccurrences(of: ".ShipIt", with: ""))
        }
        return owners
    }

    public func scan(minimumSize: Int64 = 1_000_000) -> [CacheItem] {
        var items: [CacheItem] = []
        func add(_ url: URL, _ detail: String, _ risk: CacheRisk, title: String? = nil) {
            guard (try? pathGuard.validate(url)) != nil else { return }
            let size = DiskUsage.size(of: url)
            guard size >= minimumSize else { return }
            let name = url.lastPathComponent
            let owners = Self.owners(of: name)
            items.append(CacheItem(url: url, title: title ?? name, detail: detail,
                                   risk: risk, size: size, owners: owners))
        }
        for url in children("Library/Caches") {
            let known = Self.redownload.contains(url.lastPathComponent.lowercased())
            add(url, "Кеш приложения", known ? .redownload : .safe)
        }
        for url in children("Library/Logs") { add(url, "Логи", .safe) }
        // В ~/.cache инструменты иногда держат не только кеш, поэтому неизвестное помечаем.
        for url in children(".cache") {
            let known = Self.redownload.contains(url.lastPathComponent.lowercased())
            add(url, "Кеш инструмента", known ? .redownload : .review)
        }
        add(home.appendingPathComponent(".npm/_cacache"), "Кеш пакетов", .redownload, title: "npm")
        add(home.appendingPathComponent(".npm/_logs"), "Логи", .safe, title: "Логи npm")
        add(home.appendingPathComponent(".gradle/caches"), "Кеш сборки", .redownload, title: "Gradle")
        add(home.appendingPathComponent(".cargo/registry/cache"), "Кеш пакетов", .redownload, title: "Cargo")
        add(home.appendingPathComponent("Library/Developer/Xcode/DerivedData"), "Файлы сборки", .safe,
            title: "Xcode DerivedData")
        return items.sorted { $0.size > $1.size }
    }

    private func children(_ relative: String) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: home.appendingPathComponent(relative), includingPropertiesForKeys: nil)) ?? []
    }
}
