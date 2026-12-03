import Foundation
import CcCleanCore

/// 浏览器类型。
public enum BrowserKind: String, Sendable, Equatable {
    case chrome, edge, brave, firefox

    public var displayName: String {
        switch self {
        case .chrome: return "Chrome"
        case .edge: return "Edge"
        case .brave: return "Brave"
        case .firefox: return "Firefox"
        }
    }
}

/// 单个可清理目标（Cache / Cookie / History / 书签只读）。
public struct BrowserTarget: Sendable, Equatable, Identifiable {

    public enum Kind: String, Sendable, Equatable {
        case history, cookies, cache, bookmarks

        public var label: String {
            switch self {
            case .history: return "浏览历史"
            case .cookies: return "Cookie"
            case .cache: return "缓存"
            case .bookmarks: return "书签（不清理）"
            }
        }
    }

    public var id: String { path }
    public let kind: Kind
    public let path: String
    public let bytes: Int64
    public let cleanable: Bool
    public let reason: String

    public init(kind: Kind, path: String, bytes: Int64, cleanable: Bool, reason: String) {
        self.kind = kind
        self.path = path
        self.bytes = bytes
        self.cleanable = cleanable
        self.reason = reason
    }
}

/// 浏览器配置文件及其目标集合。
public struct BrowserProfile: Sendable, Equatable, Identifiable {
    public var id: String { "\(browser.rawValue)|\(profilePath)" }
    public let browser: BrowserKind
    public let profileName: String
    public let profilePath: String
    public let targets: [BrowserTarget]

    public init(browser: BrowserKind, profileName: String, profilePath: String, targets: [BrowserTarget]) {
        self.browser = browser
        self.profileName = profileName
        self.profilePath = profilePath
        self.targets = targets
    }
}

/// 浏览器隐私清理（Chrome/Edge/Brave/Firefox）：
/// Cache 与 Cookie 分离；Chrome 系书签为独立文件不触碰；
/// Firefox `places.sqlite` 同时保存历史与书签，标记为不可清理，避免误删书签。
public actor BrowserPrivacyService {

    private let home: String
    private let logger: Logger

    public init(home: String = NSHomeDirectory(), logger: Logger) {
        self.home = home
        self.logger = logger
    }

    static var chromiumBrowsers: [(BrowserKind, String)] {
        [
            (.chrome, "Library/Application Support/Google/Chrome"),
            (.edge, "Library/Application Support/Microsoft Edge"),
            (.brave, "Library/Application Support/BraveSoftware/Brave-Browser"),
        ]
    }

    public func discover() async -> [BrowserProfile] {
        var profiles: [BrowserProfile] = []
        for (browser, relative) in Self.chromiumBrowsers {
            profiles.append(contentsOf: chromiumProfiles(
                browser: browser, root: "\(home)/\(relative)"))
        }
        profiles.append(contentsOf: firefoxProfiles(
            root: "\(home)/Library/Application Support/Firefox/Profiles"))
        return profiles
    }

    /// 只清可清理项；不可清理项（书签/Firefox places）不会进入事务。
    public func clean(
        _ targets: [BrowserTarget], journal: OperationJournal
    ) async -> (succeeded: [String], failed: [String: String]) {
        let paths = targets.filter { $0.cleanable && !$0.path.isEmpty }.map(\.path)
        guard !paths.isEmpty else { return ([], [:]) }
        let id = await journal.begin("浏览器隐私清理（\(paths.count) 项）")
        try? await journal.append(.trash(paths: paths), to: id)
        let result = await journal.commit(id)
        let succeeded = result.results.first?.succeeded ?? []
        let failed = result.results.first?.failed ?? [:]
        logger.info("browser privacy: ok=\(succeeded.count) failed=\(failed.count)")
        return (succeeded, failed)
    }

    // MARK: - Chromium

    private func chromiumProfiles(browser: BrowserKind, root: String) -> [BrowserProfile] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        var profiles: [BrowserProfile] = []

        for name in entries.sorted() {
            let dir = (root as NSString).appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }
            let history = (dir as NSString).appendingPathComponent("History")
            let preferences = (dir as NSString).appendingPathComponent("Preferences")
            guard fm.fileExists(atPath: history) || fm.fileExists(atPath: preferences) else { continue }
            profiles.append(chromiumProfile(browser: browser, name: name, dir: dir))
        }
        return profiles
    }

    private func chromiumProfile(browser: BrowserKind, name: String, dir: String) -> BrowserProfile {
        let fm = FileManager.default
        var targets: [BrowserTarget] = []

        func append(_ kind: BrowserTarget.Kind, _ path: String, _ cleanable: Bool, _ reason: String) {
            guard fm.fileExists(atPath: path) else { return }
            targets.append(BrowserTarget(
                kind: kind, path: path, bytes: Self.size(of: path),
                cleanable: cleanable, reason: reason))
        }

        append(.history, (dir as NSString).appendingPathComponent("History"),
               true, "浏览历史 SQLite（书签不受影响）")
        append(.cookies, (dir as NSString).appendingPathComponent("Cookies"),
               true, "Cookie 数据库")
        append(.cookies, (dir as NSString).appendingPathComponent("Network/Cookies"),
               true, "Cookie 数据库（新版路径）")
        for cacheName in ["Cache", "Code Cache", "GPUCache", "Service Worker/CacheStorage"] {
            append(.cache, (dir as NSString).appendingPathComponent(cacheName),
                   true, "浏览器缓存")
        }
        append(.bookmarks, (dir as NSString).appendingPathComponent("Bookmarks"),
               false, "书签文件（永不清理，仅展示）")

        return BrowserProfile(
            browser: browser, profileName: name, profilePath: dir, targets: targets)
    }

    // MARK: - Firefox

    private func firefoxProfiles(root: String) -> [BrowserProfile] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        var profiles: [BrowserProfile] = []

        for name in entries.sorted() {
            let dir = (root as NSString).appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }
            let prefs = (dir as NSString).appendingPathComponent("prefs.js")
            let places = (dir as NSString).appendingPathComponent("places.sqlite")
            guard fm.fileExists(atPath: prefs) || fm.fileExists(atPath: places) else { continue }

            var targets: [BrowserTarget] = []
            func append(_ kind: BrowserTarget.Kind, _ path: String, _ cleanable: Bool, _ reason: String) {
                guard fm.fileExists(atPath: path) else { return }
                targets.append(BrowserTarget(
                    kind: kind, path: path, bytes: Self.size(of: path),
                    cleanable: cleanable, reason: reason))
            }
            append(.cookies, (dir as NSString).appendingPathComponent("cookies.sqlite"),
                   true, "Cookie 数据库")
            append(.cache, (dir as NSString).appendingPathComponent("cache2"),
                   true, "浏览器缓存")
            append(.history, places,
                   false, "places.sqlite 同时保存历史与书签，工具不删除；请在 Firefox 内清理历史")

            profiles.append(BrowserProfile(
                browser: .firefox, profileName: name, profilePath: dir, targets: targets))
        }
        return profiles
    }

    // MARK: - 体积

    static func size(of path: String) -> Int64 {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            return ((try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard let enumerator = fm.enumerator(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }
}