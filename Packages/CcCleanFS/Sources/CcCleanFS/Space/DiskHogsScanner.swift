import Foundation

/// 磁盘大户条目（iOS 模拟器设备 / Docker 镜像）。
public struct DiskHogItem: Sendable, Equatable, Identifiable {

    public enum Kind: String, Sendable, Equatable {
        case simulator, docker

        public var label: String {
            switch self {
            case .simulator: return "iOS 模拟器"
            case .docker: return "Docker"
            }
        }
    }

    public var id: String { path }
    public let kind: Kind
    public let name: String
    public let path: String
    public let bytes: Int64
    public let note: String

    public init(kind: Kind, name: String, path: String, bytes: Int64, note: String) {
        self.kind = kind
        self.name = name
        self.path = path
        self.bytes = bytes
        self.note = note
    }
}

/// 磁盘大户扫描（只读）：模拟器设备目录与 Docker 磁盘镜像。
/// 清理交给 OperationJournal trash（可撤销），扫描本身不写盘。
public actor DiskHogsScanner {

    private let home: String

    public init(home: String = NSHomeDirectory()) {
        self.home = home
    }

    public func scan() async -> [DiskHogItem] {
        Self.scanSync(home: home)
    }

    static func scanSync(home: String) -> [DiskHogItem] {
        var items: [DiskHogItem] = []

        let devicesRoot = "\(home)/Library/Developer/CoreSimulator/Devices"
        if let devices = try? FileManager.default.contentsOfDirectory(atPath: devicesRoot) {
            for udid in devices.sorted() {
                let deviceDir = (devicesRoot as NSString).appendingPathComponent(udid)
                let dataDir = (deviceDir as NSString).appendingPathComponent("data")
                guard FileManager.default.fileExists(atPath: dataDir) else { continue }
                let name = simulatorName(deviceDir: deviceDir) ?? udid
                items.append(DiskHogItem(
                    kind: .simulator, name: name, path: deviceDir,
                    bytes: directorySize(dataDir),
                    note: "iOS 模拟器设备（清理前请先退出 Simulator）"))
            }
        }

        let docker = "\(home)/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"
        if FileManager.default.fileExists(atPath: docker) {
            items.append(DiskHogItem(
                kind: .docker, name: "Docker 磁盘镜像", path: docker,
                bytes: fileSize(docker),
                note: "清理前请先退出 Docker Desktop"))
        }

        return items.sorted { $0.bytes > $1.bytes }
    }

    static func simulatorName(deviceDir: String) -> String? {
        let plist = (deviceDir as NSString).appendingPathComponent("device.plist")
        guard let data = FileManager.default.contents(atPath: plist),
              let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dictionary = object as? [String: Any] else { return nil }
        return dictionary["name"] as? String
    }

    static func fileSize(_ path: String) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func directorySize(_ path: String) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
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