import Testing
import Foundation
@testable import CcCleanFS

@Suite("ProjectJunkScanner")
struct ProjectJunkScannerTests {

    private func makeTempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pjunk-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("node_modules 有 package.json 佐证才命中")
    func nodeModulesEvidence() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let project = root.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
        let modules = project.appendingPathComponent("node_modules", isDirectory: true)
        try FileManager.default.createDirectory(
            at: modules.appendingPathComponent("lib", isDirectory: true), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 2048).write(to: modules.appendingPathComponent("lib/a.js"))

        let scanner = ProjectJunkScanner()
        let items = await scanner.scan(roots: [root.path])

        #expect(items.contains { $0.kind == "node_modules" && $0.path == modules.path })
        #expect(items.first(where: { $0.path == modules.path })?.bytes ?? 0 > 0)
    }

    @Test("缺少工程佐证不命中（宁漏不误删）")
    func missingEvidence() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let loose = root.appendingPathComponent("loose", isDirectory: true)
        try FileManager.default.createDirectory(
            at: loose.appendingPathComponent("node_modules", isDirectory: true), withIntermediateDirectories: true)

        let scanner = ProjectJunkScanner()
        let items = await scanner.scan(roots: [root.path])
        #expect(items.isEmpty)
    }

    @Test("Rust target 由 Cargo.toml 佐证命中")
    func rustTarget() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let rust = root.appendingPathComponent("rust-app", isDirectory: true)
        try FileManager.default.createDirectory(at: rust, withIntermediateDirectories: true)
        try Data("[package]".utf8).write(to: rust.appendingPathComponent("Cargo.toml"))
        let target = rust.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(
            at: target.appendingPathComponent("debug", isDirectory: true), withIntermediateDirectories: true)
        try Data(repeating: 0x00, count: 4096).write(to: target.appendingPathComponent("debug/app"))

        let scanner = ProjectJunkScanner()
        let items = await scanner.scan(roots: [root.path])
        #expect(items.contains { $0.kind == "target" && $0.path == target.path })
    }
}