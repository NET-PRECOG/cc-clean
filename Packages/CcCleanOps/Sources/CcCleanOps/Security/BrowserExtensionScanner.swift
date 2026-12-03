import Foundation
import CcCleanCore

/// 浏览器扩展条目。
public struct BrowserExtension: Sendable, Equatable, Identifiable {
    public var id: String { "\(browser.rawValue)|\(path)" }
    public let browser: BrowserKind
    public let profileName: String
    public let extensionID: String
    public let name: String
    public let version: String
    public let path: String
    public let removable: Bool
    public let reason: String

    public init(
        browser: BrowserKind, profileName: String, extensionID: String,
        name: String, version: String, path: String, removable: Bool, reason: String
    ) {
        self.browser = browser
        self.profileName = profileName
        self.extensionID = extensionID
        self.name = name
        self.version = version
        self.path = path
        self.removable = removable
        self.reason = reason
    }
}

/// 浏览器扩展管理（Chrome/Edge/Brave/Firefox）：
/// 用户安装项可 trash；External Extensions（策略/外部安装）只读，不提供移除。
public actor BrowserExtensionScanner {

    private let home: String
    private let logger: Logger

    public init(home: String = NSHomeDirectory(), logger: Logger) {
        self.home = home
        self.logger = logger
    }

    public func scan() async -> [BrowserExtension] {
        var result: [BrowserExtension] = []
        for (browser, relative) in BrowserPrivacyService.chromiumBrowsers {
            result.append(contentsOf: chromiumExtensions(browser: browser, root: "\(home)/\(relative)"))
        }
        result.append(contentsOf: firefoxExtensions(
            root: "\(home)/Library/Application Support/Firefox/Profiles"))
        return result
    }

    /// 只移除用户安装扩展；策略/外部安装项不会进入事务。
    public func remove(
        _ extensions: [BrowserExtension], journal: OperationJournal
    ) async -> (succeeded: [String], failed: [String: String]) {
        let paths = extensions.filter { $0.removable }.map(\.path)
        guard !paths.isEmpty else { return ([], [:]) }
        let id = await journal.begin("移除浏览器扩展（\(paths.count) 项）")
        try? await journal.append(.trash(paths: paths), to: id)
        let result = await journal.commit(id)
        let succeeded = result.results.first?.succeeded ?? []
        let failed = result.results.first?.failed ?? [:]
        logger.info("browser extensions: ok=\(succeeded.count) failed=\(failed.count)")
        return (succeeded, failed)
    }

    // MARK: - Chromium

    private func chromiumExtensions(browser: BrowserKind, root: String) -> [BrowserExtension] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        let policyIDs = Self.policyExtensionIDs(root: root)
        var result: [BrowserExtension] = []

        for profileName in entries.sorted() {
            let profileDir = (root as NSString).appendingPathComponent(profileName)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: profileDir, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  fm.fileExists(atPath: (profileDir as NSString).appendingPathComponent("Preferences")) else {
                continue
            }
            let extensionsRoot = (profileDir as NSString).appendingPathComponent("Extensions")
            guard let extensionIDs = try? fm.contentsOfDirectory(atPath: extensionsRoot) else { continue }

            for extensionID in extensionIDs.sorted() {
                let extensionDir = (extensionsRoot as NSString).appendingPathComponent(extensionID)
                guard let info = Self.manifestInfo(extensionDir: extensionDir) else { continue }
                let isPolicy = policyIDs.contains(extensionID)
                result.append(BrowserExtension(
                    browser: browser, profileName: profileName, extensionID: extensionID,
                    name: info.name, version: info.version, path: extensionDir,
                    removable: !isPolicy,
                    reason: isPolicy
                        ? "策略/外部安装，只读（不提供移除）"
                        : "用户安装（移除后浏览器可能从商店重新安装）"))
            }
        }
        return result
    }

    static func policyExtensionIDs(root: String) -> Set<String> {
        let directory = (root as NSString).appendingPathComponent("External Extensions")
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        return Set(files.filter { $0.hasSuffix(".json") }
            .map { ($0 as NSString).deletingPathExtension })
    }

    /// 读取最新版本目录的 manifest（名称支持 __MSG_ 本地化）。
    static func manifestInfo(extensionDir: String) -> (name: String, version: String)? {
        let fm = FileManager.default
        guard let versions = try? fm.contentsOfDirectory(atPath: extensionDir) else { return nil }
        for versionDir in versions.sorted().reversed() {
            let manifest = (extensionDir as NSString)
                .appendingPathComponent(versionDir)
                .appending("/manifest.json")
            guard let data = fm.contents(atPath: manifest),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let rawName = json["name"] as? String ?? ""
            let version = json["version"] as? String ?? versionDir
            let resolved = resolveName(rawName, extensionDir: extensionDir, versionDir: versionDir)
            let fallback = (extensionDir as NSString).lastPathComponent
            return (resolved.isEmpty ? fallback : resolved, version)
        }
        return nil
    }

    static func resolveName(_ raw: String, extensionDir: String, versionDir: String) -> String {
        guard raw.hasPrefix("__MSG_"), raw.hasSuffix("__") else { return raw }
        let key = String(raw.dropFirst("__MSG_".count).dropLast(2))
        let localesRoot = (extensionDir as NSString).appendingPathComponent(versionDir)
            .appending("/_locales")
        for language in ["zh_CN", "en", "en_US"] {
            let file = localesRoot.appending("/\(language)/messages.json")
            guard let data = FileManager.default.contents(atPath: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let entry = json[key] as? [String: Any],
                  let message = entry["message"] as? String else { continue }
            return message
        }
        return key
    }

    // MARK: - Firefox

    private func firefoxExtensions(root: String) -> [BrowserExtension] {
        let fm = FileManager.default
        guard let profiles = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        var result: [BrowserExtension] = []

        for profileName in profiles.sorted() {
            let profileDir = (root as NSString).appendingPathComponent(profileName)
            let extensionsRoot = (profileDir as NSString).appendingPathComponent("extensions")
            guard let items = try? fm.contentsOfDirectory(atPath: extensionsRoot) else { continue }
            for item in items.sorted() {
                let path = (extensionsRoot as NSString).appendingPathComponent(item)
                let extensionID = (item as NSString).deletingPathExtension
                result.append(BrowserExtension(
                    browser: .firefox, profileName: profileName, extensionID: extensionID,
                    name: extensionID, version: "—", path: path, removable: true,
                    reason: "用户安装（移除后需重启 Firefox 生效）"))
            }
        }
        return result
    }
}