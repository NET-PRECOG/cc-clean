import Foundation

/// 项目构建垃圾条目（可重建的构建产物目录）。
public struct ProjectJunkItem: Sendable, Equatable, Identifiable {
    public var id: String { path }
    public let path: String
    public let kind: String
    public let projectRoot: String
    public let bytes: Int64

    public init(path: String, kind: String, projectRoot: String, bytes: Int64) {
        self.path = path
        self.kind = kind
        self.projectRoot = projectRoot
        self.bytes = bytes
    }
}

/// 项目构建垃圾扫描（参考 MacSai Project Junk）：
/// 只认有工程文件佐证的目录，宁可漏报不误删；扫描只读，清理交给 OperationJournal。
public actor ProjectJunkScanner {

    public init() {}

    /// 默认扫描根（用户常见代码目录，存在才扫描）。
    public static var defaultRoots: [String] {
        let home = NSHomeDirectory()
        return [
            "\(home)/Developer", "\(home)/Projects", "\(home)/Work",
            "\(home)/Code", "\(home)/GitHub", "\(home)/Documents/GitHub",
        ]
    }

    public func scan(
        roots: [String]? = nil, maxDepth: Int = 6, maxItems: Int = 500
    ) async -> [ProjectJunkItem] {
        Self.scanSync(roots: roots ?? Self.defaultRoots, maxDepth: maxDepth, maxItems: maxItems)
    }

    /// 目录枚举器不可在 async 上下文迭代，遍历收敛在同步静态函数内。
    static func scanSync(
        roots searchRoots: [String], maxDepth: Int, maxItems: Int
    ) -> [ProjectJunkItem] {
        let fm = FileManager.default
        var items: [ProjectJunkItem] = []

        for root in searchRoots where fm.fileExists(atPath: root) {
            guard let enumerator = fm.enumerator(atPath: root) else { continue }
            for case let relative as String in enumerator {
                let full = (root as NSString).appendingPathComponent(relative)
                let depth = relative.components(separatedBy: "/").count
                if depth > maxDepth {
                    enumerator.skipDescendants()
                    continue
                }
                let name = (relative as NSString).lastPathComponent
                if name == ".git" || name == ".build" || name == "DerivedData" {
                    enumerator.skipDescendants()
                    continue
                }
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: full, isDirectory: &isDirectory),
                      isDirectory.boolValue,
                      let kind = Self.junkKind(for: name),
                      Self.hasProjectEvidence(kind: kind, directory: full) else { continue }

                items.append(ProjectJunkItem(
                    path: full, kind: kind,
                    projectRoot: (full as NSString).deletingLastPathComponent,
                    bytes: Self.directorySize(full)))
                enumerator.skipDescendants()
                if items.count >= maxItems { return items.sorted { $0.bytes > $1.bytes } }
            }
        }
        return items.sorted { $0.bytes > $1.bytes }
    }

    static func junkKind(for name: String) -> String? {
        switch name {
        case "node_modules", ".next", "dist", "target", "build", "Pods", ".venv", "venv":
            return name == ".venv" ? "venv" : name
        default:
            return nil
        }
    }

    /// 工程文件佐证：只认明确的工程类型标记，缺失即不纳入。
    static func hasProjectEvidence(kind: String, directory: String) -> Bool {
        let fm = FileManager.default
        let projectRoot = (directory as NSString).deletingLastPathComponent
        let parent = (projectRoot as NSString).deletingLastPathComponent
        let files = (try? fm.contentsOfDirectory(atPath: projectRoot)) ?? []
        let parentFiles = (try? fm.contentsOfDirectory(atPath: parent)) ?? []
        let combined = files + parentFiles

        func has(_ names: [String]) -> Bool { names.contains { combined.contains($0) } }

        switch kind {
        case "node_modules", ".next":
            return has(["package.json", "yarn.lock", "package-lock.json", "pnpm-lock.yaml"])
                || combined.contains { $0.hasPrefix("next.config.") }
        case "dist":
            return has(["package.json", "vite.config.ts", "vite.config.js", "webpack.config.js"])
        case "target":
            return has(["Cargo.toml", "pom.xml"])
        case "build":
            return has(["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"])
        case "Pods":
            return has(["Podfile"])
        case "venv":
            return has(["pyproject.toml", "requirements.txt", "setup.py", "setup.cfg"])
        default:
            return false
        }
    }

    /// 目录体积（递归累加普通文件，只读）。
    static func directorySize(_ path: String) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }
}