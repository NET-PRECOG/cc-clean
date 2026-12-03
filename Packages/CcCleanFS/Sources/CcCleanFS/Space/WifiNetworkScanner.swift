import Foundation

/// 已保存 Wi-Fi 网络（只读）。
public struct WifiNetwork: Sendable, Equatable, Identifiable {
    public var id: String { ssid }
    public let ssid: String
    public let source: String

    public init(ssid: String, source: String) {
        self.ssid = ssid
        self.source = source
    }
}

/// 已保存 Wi-Fi 扫描（只读）：读取 airport/wifi 偏好中的 KnownNetworks。
/// 删除保存网络需系统特权且易破坏网络配置，本工具只展示并引导至系统设置。
public actor WifiNetworkScanner {

    private let home: String

    public init(home: String = NSHomeDirectory()) {
        self.home = home
    }

    public func scan() async -> [WifiNetwork] {
        Self.scanSync(home: home)
    }

    static func scanSync(home: String) -> [WifiNetwork] {
        let candidates = [
            "\(home)/Library/Preferences/com.apple.airport.preferences.plist",
            "\(home)/Library/Preferences/com.apple.wifi.plist",
        ]
        var seen = Set<String>()
        var result: [WifiNetwork] = []

        for path in candidates {
            guard let data = FileManager.default.contents(atPath: path),
                  let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
                  let dictionary = object as? [String: Any],
                  let known = dictionary["KnownNetworks"] as? [String: Any] else { continue }
            let source = (path as NSString).lastPathComponent
            for ssid in known.keys where !ssid.isEmpty && !seen.contains(ssid) {
                seen.insert(ssid)
                result.append(WifiNetwork(ssid: ssid, source: source))
            }
        }
        return result.sorted {
            $0.ssid.localizedCaseInsensitiveCompare($1.ssid) == .orderedAscending
        }
    }
}