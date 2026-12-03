import Testing
import Foundation
@testable import CcCleanFS

@Suite("WifiNetworkScanner")
struct WifiNetworkScannerTests {

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("wifi-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    @Test("从 KnownNetworks 提取 SSID（去重、排序）")
    func scanKnownNetworks() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let prefs = home.appendingPathComponent("Library/Preferences", isDirectory: true)
        try FileManager.default.createDirectory(at: prefs, withIntermediateDirectories: true)
        let known: [String: Any] = [
            "KnownNetworks": ["HomeWiFi": ["SecurityType": "WPA2"], "Office": [String: Any]()],
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: known, format: .xml, options: 0)
        try data.write(to: prefs.appendingPathComponent("com.apple.airport.preferences.plist"))

        let scanner = WifiNetworkScanner(home: home.path)
        let networks = await scanner.scan()

        #expect(networks.map(\.ssid) == ["HomeWiFi", "Office"])
    }

    @Test("无 KnownNetworks 不猜测")
    func noKnownNetworks() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let scanner = WifiNetworkScanner(home: home.path)
        let networks = await scanner.scan()
        #expect(networks.isEmpty)
    }
}