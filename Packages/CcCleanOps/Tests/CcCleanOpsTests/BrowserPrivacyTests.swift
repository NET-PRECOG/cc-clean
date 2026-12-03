import Testing
import Foundation
import CcCleanCore
@testable import CcCleanOps

@Suite("BrowserPrivacy")
struct BrowserPrivacyTests {

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("browser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func write(_ url: URL, bytes: Int = 16) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
    }

    @Test("Chrome：History/Cookie/Cache 可清理，书签只读")
    func chromeTargets() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let profile = home.appendingPathComponent(
            "Library/Application Support/Google/Chrome/Default", isDirectory: true)
        try write(profile.appendingPathComponent("History"))
        try write(profile.appendingPathComponent("Cookies"))
        try write(profile.appendingPathComponent("Bookmarks"))
        try write(profile.appendingPathComponent("Cache/data_0"), bytes: 128)

        let service = BrowserPrivacyService(
            home: home.path, logger: Logger(category: .general, buffer: LogBuffer(capacity: 10)))
        let profiles = await service.discover()

        #expect(profiles.contains { $0.browser == .chrome && $0.profileName == "Default" })
        let targets = profiles.first { $0.browser == .chrome }?.targets ?? []
        #expect(targets.contains { $0.kind == .history && $0.cleanable })
        #expect(targets.contains { $0.kind == .cookies && $0.cleanable })
        #expect(targets.contains { $0.kind == .cache && $0.cleanable })
        #expect(targets.contains { $0.kind == .bookmarks && !$0.cleanable })
    }

    @Test("Firefox：places.sqlite 不可清理，cookies/cache 可清理")
    func firefoxTargets() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let profile = home.appendingPathComponent(
            "Library/Application Support/Firefox/Profiles/abc.default", isDirectory: true)
        try write(profile.appendingPathComponent("places.sqlite"))
        try write(profile.appendingPathComponent("cookies.sqlite"))
        try write(profile.appendingPathComponent("cache2/entry"), bytes: 64)

        let service = BrowserPrivacyService(
            home: home.path, logger: Logger(category: .general, buffer: LogBuffer(capacity: 10)))
        let profiles = await service.discover()
        let targets = profiles.first { $0.browser == .firefox }?.targets ?? []

        #expect(targets.contains { $0.kind == .history && !$0.cleanable })
        #expect(targets.contains { $0.kind == .cookies && $0.cleanable })
        #expect(targets.contains { $0.kind == .cache && $0.cleanable })
    }

    @Test("清理只删除可清理项，书签保留")
    func cleanKeepsBookmarks() async throws {
        let home = try makeHome()
        let dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("browser-db-\(UUID().uuidString).sqlite")
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: dbURL)
        }

        let profile = home.appendingPathComponent(
            "Library/Application Support/Google/Chrome/Default", isDirectory: true)
        let history = profile.appendingPathComponent("History")
        let bookmarks = profile.appendingPathComponent("Bookmarks")
        try write(history)
        try write(bookmarks)

        let store = try DatabaseStore.open(
            at: dbURL, logger: Logger(category: .uninstall, buffer: LogBuffer(capacity: 10)))
        let journal = OperationJournal(
            store: store, logger: Logger(category: .uninstall, buffer: LogBuffer(capacity: 20)))
        let service = BrowserPrivacyService(
            home: home.path, logger: Logger(category: .general, buffer: LogBuffer(capacity: 10)))

        let profiles = await service.discover()
        let targets = profiles.first?.targets ?? []
        let result = await service.clean(targets, journal: journal)

        #expect(result.failed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: history.path))
        #expect(FileManager.default.fileExists(atPath: bookmarks.path))
    }
}