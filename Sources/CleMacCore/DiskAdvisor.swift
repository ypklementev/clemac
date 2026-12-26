import Foundation

public enum Verdict: String, CaseIterable, Sendable {
    case deletable = "Можно удалить"
    case review = "Решать вам"
    case viaApp = "Через программу"
    case forbidden = "Не трогать"
    case mixed = "Внутри разное"
}

public struct Advice: Sendable, Equatable {
    public let verdict: Verdict
    public let reason: String
    /// Разрешает ли CleMac сам переместить объект в Корзину.
    public let canTrash: Bool
    init(_ verdict: Verdict, _ reason: String, canTrash: Bool = false) {
        self.verdict = verdict
        self.reason = reason
        self.canTrash = canTrash
    }
}

/// Решает по пути, можно ли удалять объект. Незнакомое считается неприкосновенным.
public struct DiskAdvisor: Sendable {
    let home: String
    let leftovers: [String: Confidence]
    let pathGuard: PathGuard

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, leftovers: [LeftoverGroup] = []) {
        self.home = home.path
        self.pathGuard = PathGuard(home: home)
        var map: [String: Confidence] = [:]
        for group in leftovers { for file in group.files { map[file.path] = group.confidence } }
        self.leftovers = map
    }

    public func annotate(_ node: DiskNode) {
        node.advice = advice(for: node.path, isDirectory: node.isDirectory)
        node.children.forEach(annotate)
    }

    public func advice(for path: String, isDirectory: Bool = true) -> Advice {
        if path == home { return Advice(.mixed, "Ваша домашняя папка") }
        if path.hasPrefix(home + "/") {
            return homeAdvice(String(path.dropFirst(home.count + 1)), path, isDirectory)
        }
        return systemAdvice(path)
    }

    // MARK: Вне домашней папки

    private func systemAdvice(_ path: String) -> Advice {
        func within(_ dir: String) -> Bool { path == dir || path.hasPrefix(dir + "/") }
        if ["/", "/Users", "/Library", "/Applications", "/private", "/private/var", "/opt", "/usr", "/usr/local"].contains(path) {
            return Advice(.mixed, "Откройте, чтобы увидеть подробности")
        }
        if within("/Applications") { return Advice(.viaApp, "Программа. Удаляйте через Finder или её деинсталлятор, потом проверьте «Остатки»") }
        if within("/opt/homebrew") { return Advice(.viaApp, "Homebrew. Используйте brew cleanup и brew uninstall") }
        if within("/Library/Developer") { return Advice(.viaApp, "Инструменты разработчика Apple") }
        if within("/Library/Audio") || within("/Library/Application Support") {
            return Advice(.viaApp, "Общие данные программ и плагинов. Удаляйте через программу, которой они принадлежат")
        }
        if within("/Library/Java") { return Advice(.viaApp, "Установленные версии Java. Нужны программам на Java") }
        if within("/usr/local") { return Advice(.viaApp, "Программы, установленные вручную или инсталляторами") }
        if within("/private/var/vm") { return Advice(.forbidden, "Swap и образ сна. Уменьшается после перезагрузки") }
        if within("/private/var/folders") || within("/private/tmp") {
            return Advice(.forbidden, "Временные файлы. macOS чистит их сама, часть исчезает после перезагрузки")
        }
        if within("/Users/Shared") { return Advice(.viaApp, "Общие файлы программ и пользователей") }
        if within("/Users") { return Advice(.forbidden, "Папка другого пользователя") }
        return Advice(.forbidden, "Системные файлы macOS")
    }

    // MARK: Домашняя папка

    private static let userFolders: Set<String> = [
        "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications",
    ]
    private static let appData: Set<String> = [
        "Application Support", "Containers", "Group Containers", "Application Scripts", "HTTPStorages", "WebKit",
        "Preferences", "Saved Application State", "LaunchAgents",
    ]

    private func homeAdvice(_ relative: String, _ path: String, _ isDirectory: Bool) -> Advice {
        let parts = relative.split(separator: "/").map(String.init)
        let top = parts[0]
        if top == "Library" { return libraryAdvice(parts, path) }
        if top == ".Trash" { return Advice(.viaApp, "Корзина. Очистите её в Finder") }
        if top.hasPrefix(".") { return dotAdvice(parts, path) }
        if parts.count == 1, Self.userFolders.contains(top) { return Advice(.mixed, "Ваши файлы") }
        if top == "Applications" { return Advice(.viaApp, "Программа. Удаляйте через Finder") }

        if parts.contains(".git") { return Advice(.forbidden, "История Git. Без неё пропадут коммиты") }
        if let index = parts.firstIndex(where: { Self.isMediaLibrary($0) }) {
            return Advice(.viaApp, "Медиатека \(parts[index]). Удаляйте содержимое в самой программе")
        }
        if let generated = generatedAdvice(parts) { return generated }
        let isTrashable = (try? UserFileGuard(home: home).validate(path)) != nil
        if top == "Downloads" { return Advice(.review, "Загрузки. Посмотрите, нужны ли ещё", canTrash: isTrashable) }
        return Advice(.review, isDirectory ? "Ваши файлы" : "Ваш файл", canTrash: isTrashable)
    }

    static func isMediaLibrary(_ name: String) -> Bool {
        ["photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle"]
            .contains((name as NSString).pathExtension.lowercased())
    }

    /// Папки проекта, которые инструменты создают заново. Имени мало, нужен признак проекта рядом.
    private func generatedAdvice(_ parts: [String]) -> Advice? {
        for (index, name) in parts.enumerated() where index > 0 {
            let project = home + "/" + parts[..<index].joined(separator: "/")
            func has(_ file: String) -> Bool { FileManager.default.fileExists(atPath: project + "/" + file) }
            let reason: String
            switch name {
            case "node_modules" where has("package.json"): reason = "Зависимости проекта. Вернутся после npm install"
            case "Library" where has("Assets") && has("ProjectSettings"): reason = "Кеш проекта Unity. Соберётся при следующем открытии, это долго"
            case "target" where has("Cargo.toml"): reason = "Сборка Rust. Создаётся заново"
            case ".build" where has("Package.swift"): reason = "Сборка Swift. Создаётся заново"
            case ".next" where has("package.json"): reason = "Сборка Next.js. Создаётся заново"
            case "Pods" where has("Podfile"): reason = "Зависимости CocoaPods. Вернутся после pod install"
            case ".venv" where has(".venv/pyvenv.cfg"), "venv" where has("venv/pyvenv.cfg"):
                let trashable = index == parts.count - 1
                return Advice(.review, "Окружение Python. Можно пересоздать, если список пакетов сохранён", canTrash: trashable)
            default: continue
            }
            if index == parts.count - 1 {
                let ok = (try? UserFileGuard(home: home).validate(project + "/" + name)) != nil
                return Advice(.deletable, reason, canTrash: ok)
            }
            return Advice(.deletable, "Часть папки \(name). Удаляйте её целиком")
        }
        return nil
    }

    private func dotAdvice(_ parts: [String], _ path: String) -> Advice {
        let url = URL(fileURLWithPath: path)
        let ok = (try? pathGuard.validate(url)) != nil
        switch parts[0] {
        case ".cache":
            if parts.count == 1 { return Advice(.mixed, "Кеши инструментов") }
            if CacheScanner.redownload.contains(parts[1].lowercased()) {
                return Advice(.deletable, ok ? "Кеш. Скачается заново при необходимости" : "Часть кеша \(parts[1]). Удаляйте его целиком", canTrash: ok)
            }
            return Advice(.review, "Возможно, кеш, но внутри могут быть и рабочие файлы инструмента", canTrash: ok)
        case ".npm", ".gradle", ".cargo":
            if ok { return Advice(.deletable, "Кеш пакетов. Скачается заново", canTrash: true) }
            let relative = parts.joined(separator: "/")
            if PathGuard.allowedExact.contains(where: { relative.hasPrefix($0 + "/") }) {
                return Advice(.deletable, "Часть кеша пакетов. Удаляйте его целиком")
            }
            return Advice(PathGuard.allowedExact.contains { $0.hasPrefix(relative + "/") } ? .mixed : .viaApp, "Служебная папка \(parts[0])")
        case ".vscode": return Advice(.viaApp, "Расширения VS Code. Удаляйте ненужные в самом редакторе")
        case ".docker": return Advice(.viaApp, "Данные Docker. Используйте docker system prune")
        case ".ollama", ".lmstudio": return Advice(.viaApp, "Локальные модели. Удаляйте через программу")
        case ".ssh", ".gnupg", ".aws", ".kube": return Advice(.forbidden, "Ключи доступа")
        default: return Advice(.viaApp, "Служебная папка инструмента \(parts[0]). Удаляйте, только если он больше не нужен")
        }
    }

    private func libraryAdvice(_ parts: [String], _ path: String) -> Advice {
        guard parts.count > 1 else { return Advice(.mixed, "Данные программ и системы") }
        let area = parts[1]
        let ok = (try? pathGuard.validate(URL(fileURLWithPath: path))) != nil
        if area == "Caches" || area == "Logs" {
            if parts.count == 2 { return Advice(.mixed, area == "Caches" ? "Кеши программ" : "Логи") }
            if SystemNames.isSystem(parts[2]) { return Advice(.forbidden, "Кеш macOS, система следит за ним сама") }
            if !ok { return Advice(.deletable, "Часть кеша \(parts[2]). Удаляйте его целиком") }
            let again = CacheScanner.redownload.contains(parts[2].lowercased())
            return Advice(.deletable, again ? "Кеш. Скачается заново при необходимости" : "Кеш или логи. Создаются заново", canTrash: true)
        }
        if area == "Developer" {
            if path == home + "/Library/Developer/Xcode/DerivedData" { return Advice(.deletable, "Сборки Xcode. Создаются заново", canTrash: ok) }
            return Advice(.viaApp, "Данные Xcode и симуляторов. Удаляйте через Xcode")
        }
        if area == "Mobile Documents" || area == "CloudStorage" {
            return Advice(.viaApp, "Облачный диск. Удаление сотрёт файлы на всех устройствах, лучше выгрузите их через Finder")
        }
        if Self.appData.contains(area) {
            if parts.count == 2 { return Advice(.mixed, "Данные программ") }
            let item = home + "/" + parts[..<3].joined(separator: "/")
            if let confidence = leftovers[item] {
                let text = confidence == .high ? "Похоже, остаток удалённой программы" : "Возможно, остаток удалённой программы. Проверьте содержимое"
                return Advice(.review, text, canTrash: ok && item == path)
            }
            if SystemNames.isSystem(parts[2]) { return Advice(.forbidden, "Данные macOS") }
            return Advice(.viaApp, "Рабочие данные программы. Чистите в её настройках")
        }
        if area == "Arduino15" { return Advice(.viaApp, "Платы и компиляторы Arduino. Удаляйте ненужные в менеджере плат Arduino IDE") }
        if ["Unity", "Android", "Python", "Java", "pnpm", "Microsoft"].contains(area) {
            return Advice(.viaApp, "Данные программы \(area). Удаляйте через неё")
        }
        return Advice(.forbidden, "Служебная папка: здесь почта, сообщения, ключи и настройки")
    }
}

/// Проверка для личных файлов: только внутри видимых папок пользователя и не сами эти папки.
public struct UserFileGuard: Sendable {
    let home: String
    public init(home: String = NSHomeDirectory()) { self.home = home }

    private static let standard: Set<String> = [
        "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications", "Library",
    ]

    public func validate(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let base = home.split(separator: "/").map(String.init)
        guard !parts.contains(".."), !parts.contains("."), parts.count > base.count, Array(parts.prefix(base.count)) == base else {
            throw PathGuard.Rejection.outsideAllowed
        }
        let inner = Array(parts.dropFirst(base.count))
        guard !inner[0].hasPrefix("."), inner[0] != "Library", inner[0] != "Applications",
              inner.count > 1 || !Self.standard.contains(inner[0]),
              !inner.contains(".git"), !inner.contains(where: DiskAdvisor.isMediaLibrary) else {
            throw PathGuard.Rejection.outsideAllowed
        }
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
        let realHome = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
        let expected = ([realHome] + inner.dropLast()).joined(separator: "/")
        guard parent.resolvingSymlinksInPath().path == expected else { throw PathGuard.Rejection.symlinkedParent }
    }
}

public struct DiskSummary: Sendable {
    public private(set) var totals: [Verdict: Int64] = [:]
    /// Самые верхние объекты с каждым вердиктом.
    public private(set) var items: [Verdict: [DiskNode]] = [:]

    public init(_ root: DiskNode) {
        visit(root, inside: nil)
        for key in items.keys { items[key]?.sort { $0.size > $1.size } }
    }

    /// `inside` — вердикт папки, которая уже попала в список. Возвращает размер вложенного «можно удалить».
    @discardableResult private mutating func visit(_ node: DiskNode, inside: Verdict?) -> Int64 {
        let verdict = node.advice.verdict
        if verdict == .deletable {
            items[.deletable, default: []].append(node)
            totals[.deletable, default: 0] += node.size
            return node.size
        }
        // Внутри проекта могут лежать node_modules и подобное, их считаем отдельно.
        let descend = verdict == .mixed || verdict == .review
        var nested: Int64 = 0
        if descend {
            for child in node.children { nested += visit(child, inside: verdict == .mixed ? nil : verdict) }
        }
        if verdict == .mixed {
            totals[.mixed, default: 0] += node.smallItems
        } else if inside == nil {
            items[verdict, default: []].append(node)
            totals[verdict, default: 0] += node.size - nested
        }
        return nested
    }
}
