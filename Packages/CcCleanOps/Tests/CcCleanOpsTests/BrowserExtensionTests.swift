import Testing
import Foundation
import CcCleanCore
@testable import CcCleanOps

@Suite("BrowserExtensions")
struct BrowserExtensionTests {

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func write(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test("Chrome：用户扩展可移除，External Extensions 策略项只读")
    func chromiumPolicy() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let root = home.appendingPathComponent(
            "Library/Application Support/Google/Chrome", isDirectory: true)
        let profile = root.appendingPathComponent("Default", isDirectory: true)
        try write(profile.appendingPathComponent("Preferences"), "{}")

        // 用户扩展
        let user = profile.appendingPathComponent("Extensions/userid/1.0", isDirectory: true)
        try write(user.appendingPathComponent("manifest.json"),
                  #"{"name":"User Ext","version":"1.0"}"#)
        // 策略扩展
        let policy = profile.appendingPathComponent("Extensions/policyid/2.0", isDirectory: true)
        try write(policy.appendingPathComponent("manifest.json"),
                  #"{"name":"Policy Ext","version":"2.0"}"#)
        try write(root.appendingPathComponent("External Extensions/policyid.json"), "{}")

        let scanner = BrowserExtensionScanner(
            home: home.path, logger: Logger(category: .general, buffer: LogBuffer(capacity: 10)))
        let extensions = await scanner.scan()

        #expect(extensions.contains { $0.extensionID == "userid" && $0.removable })
        #expect(extensions.contains { $0.extensionID == "policyid" && !$0.removable })
    }

    @Test("Firefox：xpi 扩展可移除")
    func firefoxExtensions() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let profile = home.appendingPathComponent(
            "Library/Application Support/Firefox/Profiles/abc.default", isDirectory: true)
        try write(profile.appendingPathComponent("extensions/foo@bar.xpi"), "xpi")

        let scanner = BrowserExtensionScanner(
            home: home.path, logger: Logger(category: .general, buffer: LogBuffer(capacity: 10)))
        let extensions = await scanner.scan()
        #expect(extensions.contains { $0.browser == .firefox && $0.removable })
    }

    @Test("移除只删除用户扩展，策略项保留")
    func removeKeepsPolicy() async throws {
        let home = try makeHome()
        let dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ext-db-\(UUID().uuidString).sqlite")
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: dbURL)
        }

        let root = home.appendingPathComponent(
            "Library/Application Support/Google/Chrome", isDirectory: true)
        let profile = root.appendingPathComponent("Default", isDirectory: true)
        try write(profile.appendingPathComponent("Preferences"), "{}")
        let user = profile.appendingPathComponent("Extensions/userid/1.0", isDirectory: true)
        try write(user.appendingPathComponent("manifest.json"), #"{"name":"User","version":"1.0"}"#)
        let policy = profile.appendingPathComponent("Extensions/policyid/2.0", isDirectory: true)
        try write(policy.appendingPathComponent("manifest.json"), #"{"name":"Policy","version":"2.0"}"#)
        try write(root.appendingPathComponent("External Extensions/policyid.json"), "{}")

        let store = try DatabaseStore.open(
            at: dbURL, logger: Logger(category: .uninstall, buffer: LogBuffer(capacity: 10)))
        let journal = OperationJournal(
            store: store, logger: Logger(category: .uninstall, buffer: LogBuffer(capacity: 20)))
        let scanner = BrowserExtensionScanner(
            home: home.path, logger: Logger(category: .general, buffer: LogBuffer(capacity: 10)))

        let extensions = await scanner.scan()
        let result = await scanner.remove(extensions, journal: journal)

        #expect(result.failed.isEmpty)
        #expect(!FileManager.default.fileExists(
            atPath: profile.appendingPathComponent("Extensions/userid").path))
        #expect(FileManager.default.fileExists(
            atPath: profile.appendingPathComponent("Extensions/policyid").path))
    }
}