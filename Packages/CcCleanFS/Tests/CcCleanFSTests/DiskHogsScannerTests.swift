import Testing
import Foundation
@testable import CcCleanFS

@Suite("DiskHogsScanner")
struct DiskHogsScannerTests {

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("hogs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func write(_ url: URL, bytes: Int = 32) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
    }

    @Test("模拟器设备与 Docker 镜像均被识别")
    func scanDevicesAndDocker() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let device = home.appendingPathComponent(
            "Library/Developer/CoreSimulator/Devices/UDID-1", isDirectory: true)
        let plist: [String: Any] = ["name": "iPhone 15"]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
        try FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)
        try plistData.write(to: device.appendingPathComponent("device.plist"))
        try write(device.appendingPathComponent("data/disk.img"), bytes: 4096)

        let docker = home.appendingPathComponent(
            "Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
        try write(docker, bytes: 8192)

        let scanner = DiskHogsScanner(home: home.path)
        let items = await scanner.scan()

        #expect(items.contains { $0.kind == .simulator && $0.name == "iPhone 15" })
        #expect(items.contains { $0.kind == .docker })
        #expect(items.first?.kind == .docker)   // 按体积降序
        #expect(items.allSatisfy { $0.bytes > 0 })
    }

    @Test("空环境不误报")
    func emptyEnvironment() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let scanner = DiskHogsScanner(home: home.path)
        let items = await scanner.scan()
        #expect(items.isEmpty)
    }
}