import Testing
import Foundation
import CcCleanCore
@testable import CcCleanOps

@Suite("Shredder")
struct ShredderTests {

    func makeJournal() throws -> (OperationJournal, URL) {
        let dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cclean-shred-\(UUID().uuidString).sqlite")
        let store = try DatabaseStore.open(
            at: dbURL, logger: Logger(category: .uninstall, buffer: LogBuffer(capacity: 10)))
        let journal = OperationJournal(
            store: store, logger: Logger(category: .uninstall, buffer: LogBuffer(capacity: 20)))
        return (journal, dbURL)
    }

    @Test("Operation shred 编解码往返保持一致")
    func codableRoundTrip() throws {
        let operation = Operation.shred(paths: ["/tmp/a", "/tmp/b"], passes: 3)
        let data = try JSONEncoder().encode(operation)
        let decoded = try JSONDecoder().decode(Operation.self, from: data)
        #expect(decoded == operation)
        #expect(!operation.undoable)
        #expect(operation.affectedPaths == ["/tmp/a", "/tmp/b"])
    }

    @Test("inspect 仅返回普通文件，过滤目录")
    func inspectFiltersDirectories() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shred-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = directory.appendingPathComponent("a.txt")
        try Data(repeating: 0x41, count: 1024).write(to: file)
        let subdirectory = directory.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)

        let service = ShredderService(
            logger: Logger(category: .general, buffer: LogBuffer(capacity: 10)))
        let targets = await service.inspect([file.path, subdirectory.path])
        #expect(targets.count == 1)
        #expect(targets.first?.path == file.path)
    }

    @Test("journal shred 覆写删除文件且不可撤销")
    func journalShredRemovesAndCannotUndo() async throws {
        let (journal, dbURL) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: dbURL) }

        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("shred-\(UUID().uuidString).bin")
        try Data(repeating: 0x5A, count: 4096).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let id = await journal.begin("测试粉碎")
        try await journal.append(.shred(paths: [file.path], passes: 1), to: id)
        let result = await journal.commit(id)

        #expect(result.succeededCount == 1)
        #expect(result.failedCount == 0)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        let undo = await journal.undo(id)
        #expect(!undo.passed)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("服务层粉碎：成功删除并报告结果")
    func serviceShred() async throws {
        let (journal, dbURL) = try makeJournal()
        defer { try? FileManager.default.removeItem(at: dbURL) }

        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("shred-\(UUID().uuidString).bin")
        try Data(repeating: 0x11, count: 2048).write(to: file)

        let service = ShredderService(
            logger: Logger(category: .general, buffer: LogBuffer(capacity: 10)))
        let targets = await service.inspect([file.path])
        let result = await service.shred(targets, mode: .standard, journal: journal)

        #expect(result.failed.isEmpty)
        #expect(result.succeeded.contains(file.path))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}