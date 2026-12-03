import Foundation
import CcCleanCore

/// 文件粉碎服务：规划目标并交给 OperationJournal 的 `.shred` 执行（写盘唯一出口不扩散）。
public actor ShredderService {

    public struct Target: Sendable, Equatable, Identifiable {
        public var id: String { path }
        public let path: String
        public let name: String
        public let bytes: Int64

        public init(path: String, name: String, bytes: Int64) {
            self.path = path
            self.name = name
            self.bytes = bytes
        }
    }

    public enum Mode: String, Sendable, Equatable, CaseIterable {
        case standard
        case secure
        case paranoia

        public var passes: Int {
            switch self {
            case .standard: return 1
            case .secure: return 3
            case .paranoia: return 7
            }
        }

        public var label: String {
            switch self {
            case .standard: return "标准（1 次覆写）"
            case .secure: return "安全（3 次覆写）"
            case .paranoia: return "高强度（7 次覆写）"
            }
        }
    }

    private let logger: Logger

    public init(logger: Logger) {
        self.logger = logger
    }

    /// 过滤出普通文件（目录不做粉碎，避免误伤整棵目录树）。
    public func inspect(_ paths: [String]) -> [Target] {
        let fm = FileManager.default
        return paths.compactMap { path in
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { return nil }
            let bytes = ((try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
            return Target(path: path, name: (path as NSString).lastPathComponent, bytes: bytes)
        }
    }

    /// 执行粉碎（覆写后永久删除；不可撤销）。
    public func shred(
        _ targets: [Target], mode: Mode, journal: OperationJournal
    ) async -> (succeeded: [String], failed: [String: String]) {
        let paths = targets.map(\.path)
        guard !paths.isEmpty else { return ([], [:]) }
        let id = await journal.begin("文件粉碎（\(paths.count) 项，\(mode.label)）")
        try? await journal.append(.shred(paths: paths, passes: mode.passes), to: id)
        let result = await journal.commit(id)
        let succeeded = result.results.first?.succeeded ?? []
        let failed = result.results.first?.failed ?? [:]
        logger.info("shred: ok=\(succeeded.count) failed=\(failed.count) mode=\(mode.rawValue)")
        return (succeeded, failed)
    }
}