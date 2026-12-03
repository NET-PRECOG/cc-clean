import Foundation
import CcCleanCore
import CcCleanFS

/// 包管理器种类（macOS arm64）。
public enum PackageManagerKind: String, CaseIterable, Sendable {
    case homebrew, npm, pnpm, yarn, bun, pip, uv, conda, cargo, gem, mas, go, macports, nix

    public var displayName: String {
        switch self {
        case .homebrew: return "Homebrew"
        case .npm: return "npm"
        case .pnpm: return "pnpm"
        case .yarn: return "yarn"
        case .bun: return "Bun"
        case .pip: return "pip"
        case .uv: return "uv"
        case .conda: return "conda"
        case .cargo: return "cargo"
        case .gem: return "RubyGems"
        case .mas: return "mas"
        case .go: return "Go"
        case .macports: return "MacPorts"
        case .nix: return "Nix"
        }
    }

    /// 0 = P0（必做），1 = P1，2 = P2。
    public var priority: Int {
        switch self {
        case .homebrew, .npm, .pnpm, .uv, .conda, .cargo: return 0
        case .pip, .yarn, .bun, .gem, .mas: return 1
        case .go, .macports, .nix: return 2
        }
    }

    public var executableNames: [String] {
        switch self {
        case .homebrew: return ["brew"]
        case .npm: return ["npm"]
        case .pnpm: return ["pnpm"]
        case .yarn: return ["yarn"]
        case .bun: return ["bun"]
        case .pip: return ["pip3", "pip"]
        case .uv: return ["uv"]
        case .conda: return ["conda"]
        case .cargo: return ["cargo"]
        case .gem: return ["gem"]
        case .mas: return ["mas"]
        case .go: return ["go"]
        case .macports: return ["port"]
        case .nix: return ["nix"]
        }
    }

    /// 该管理器的典型安装目录（绝对或 ~ 展开）。
    public var knownDirectories: [String] {
        switch self {
        case .homebrew: return ["/opt/homebrew/bin", "/usr/local/bin"]
        case .npm, .pnpm, .yarn: return ["/opt/homebrew/bin", "/usr/local/bin", "~/.local/share/pnpm"]
        case .bun: return ["~/.bun/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        case .pip, .uv: return ["~/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        case .conda:
            return ["~/miniconda3/bin", "~/anaconda3/bin", "~/miniforge3/bin",
                    "/opt/miniconda3/bin", "/opt/homebrew/anaconda3/bin", "/opt/anaconda3/bin"]
        case .cargo: return ["~/.cargo/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        case .gem: return ["/opt/homebrew/opt/ruby/bin", "/usr/local/opt/ruby/bin", "/usr/bin"]
        case .mas: return ["/opt/homebrew/bin", "/usr/local/bin"]
        case .go: return ["/usr/local/go/bin", "/opt/homebrew/bin"]
        case .macports: return ["/opt/local/bin"]
        case .nix: return ["/nix/var/nix/profiles/default/bin", "~/.nix-profile/bin"]
        }
    }

    public var listArguments: [String] {
        switch self {
        case .homebrew: return ["info", "--json=v2", "--installed"]
        case .npm: return ["ls", "-g", "--json", "--depth=0"]
        case .pnpm: return ["list", "-g", "--json", "--depth=0"]
        case .yarn: return ["global", "list", "--json"]
        case .bun: return ["pm", "ls", "-g"]
        case .pip: return ["list", "--format=json"]
        case .uv: return ["tool", "list"]
        case .conda: return ["list", "--json"]
        case .cargo: return ["install", "--list"]
        case .gem: return ["list", "--local"]
        case .mas: return ["list"]
        case .go: return []            // 无统一全局包列表
        case .macports: return ["-q", "installed"]
        case .nix: return ["profile", "list", "--json"]
        }
    }

    public var versionArguments: [String] {
        self == .go ? ["version"] : ["--version"]
    }
}

/// 结构化错误（B7：不再静默）。
public enum PackageErrorCategory: String, Sendable {
    case notInstalled, permission, network, parse, timeout, commandFailed
    case requiresTerminal, guardBlocked, cancelled, unknown
}

public struct PackageError: Sendable, Equatable {
    public let category: PackageErrorCategory
    public let message: String
    public let exitCode: Int32?
    public let stderrDigest: String?
    public let retryable: Bool
    public let suggestedCommand: String?

    public init(
        category: PackageErrorCategory, message: String, exitCode: Int32? = nil,
        stderrDigest: String? = nil, retryable: Bool = false, suggestedCommand: String? = nil
    ) {
        self.category = category
        self.message = message
        self.exitCode = exitCode
        self.stderrDigest = stderrDigest
        self.retryable = retryable
        self.suggestedCommand = suggestedCommand
    }
}

public struct PackageManagerStatus: Sendable, Equatable, Identifiable {
    public var id: String { kind.rawValue }
    public let kind: PackageManagerKind
    public let executablePath: String?
    public let version: String?
    public let packageCount: Int
    public let error: PackageError?

    public var isInstalled: Bool { executablePath != nil }

    public init(
        kind: PackageManagerKind, executablePath: String?, version: String?,
        packageCount: Int, error: PackageError?
    ) {
        self.kind = kind
        self.executablePath = executablePath
        self.version = version
        self.packageCount = packageCount
        self.error = error
    }
}

public struct PackageInventory: Sendable {
    public let statuses: [PackageManagerStatus]
    public let packages: [GlobalPackage]

    public init(statuses: [PackageManagerStatus], packages: [GlobalPackage]) {
        self.statuses = statuses
        self.packages = packages
    }
}

/// 可执行文件定位：PATH + 常见目录 + 版本管理器目录（修复 GUI PATH 漏检）。
public struct PackageManagerLocator: Sendable {

    public let searchDirectories: [String]

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        extraDirectories: [String] = []
    ) {
        var directories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        directories += Self.commonDirectories(environment: environment)
        directories += extraDirectories

        var seen = Set<String>()
        var unique: [String] = []
        for directory in directories where !directory.isEmpty {
            let expanded = (directory as NSString).expandingTildeInPath
            if seen.insert(expanded).inserted { unique.append(expanded) }
        }
        searchDirectories = unique
    }

    public func locate(_ kind: PackageManagerKind) -> String? {
        let fm = FileManager.default
        let directories = kind.knownDirectories.map { ($0 as NSString).expandingTildeInPath }
            + searchDirectories
        for name in kind.executableNames {
            for directory in directories {
                let path = (directory as NSString).appendingPathComponent(name)
                if fm.isExecutableFile(atPath: path) { return path }
            }
        }
        return nil
    }

    static func commonDirectories(environment: [String: String]) -> [String] {
        let home = environment["HOME"] ?? NSHomeDirectory()
        var directories = [
            "/opt/homebrew/bin", "/opt/homebrew/sbin",
            "/usr/local/bin", "/usr/local/sbin",
            "/opt/local/bin",
            "/nix/var/nix/profiles/default/bin",
        ]
        directories += [
            "\(home)/.local/bin", "\(home)/.cargo/bin", "\(home)/.bun/bin",
            "\(home)/.asdf/shims", "\(home)/.pyenv/shims",
            "\(home)/.local/share/pnpm", "\(home)/.nix-profile/bin", "\(home)/go/bin",
            "\(home)/miniconda3/bin", "\(home)/anaconda3/bin", "\(home)/miniforge3/bin",
        ]
        directories += nvmBinDirectories(home: home)
        return directories
    }

    /// nvm 安装的 node 目录（~/.nvm/versions/node/*/bin）。
    static func nvmBinDirectories(home: String) -> [String] {
        let root = "\(home)/.nvm/versions/node"
        guard let versions = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        return versions.sorted().map { "\(root)/\($0)/bin" }
    }
}

/// 统一包管理器服务：探测 + 清单 + 结构化错误（操作命令在后续阶段接入）。
public actor PackageManagerService {

    private let runner: PackageManagerRunning
    private let locator: PackageManagerLocator
    private let logger: Logger

    public init(
        runner: PackageManagerRunning = SystemPackageManagerRunner(),
        locator: PackageManagerLocator = PackageManagerLocator(),
        logger: Logger
    ) {
        self.runner = runner
        self.locator = locator
        self.logger = logger
    }

    public func inventory(kinds: [PackageManagerKind]? = nil) async -> PackageInventory {
        let targets = kinds ?? PackageManagerKind.allCases
        var statuses: [PackageManagerStatus] = []
        var packages: [GlobalPackage] = []

        for kind in targets {
            if Task.isCancelled { break }
            let executable = locator.locate(kind)
            guard let executable else {
                // 未安装是正常状态，不作为错误（避免橙色噪声）。
                statuses.append(PackageManagerStatus(
                    kind: kind, executablePath: nil, version: nil, packageCount: 0, error: nil))
                continue
            }

            let version = await self.version(of: kind, executable: executable)

            guard !kind.listArguments.isEmpty else {
                statuses.append(PackageManagerStatus(
                    kind: kind, executablePath: executable, version: version,
                    packageCount: 0, error: nil))
                continue
            }

            do {
                let result = try await runner.run(
                    executable: executable, args: kind.listArguments, timeout: .seconds(20))
                var parsed = Self.parse(kind: kind, output: result.stdout)
                // Bun 全局目录未初始化时命令会报「No package.json」，改用目录兜底。
                if kind == .bun && parsed.isEmpty {
                    parsed = Self.scanBunGlobalPackages()
                }
                packages.append(contentsOf: parsed)

                let error: PackageError?
                if result.timedOut {
                    error = PackageError(
                        category: .timeout, message: "\(kind.displayName) 列表超时（20s）",
                        exitCode: nil, retryable: true)
                } else if !result.succeeded {
                    // 未安装全局包属正常空结果，不当作错误弹出。
                    error = Self.isBenignEmptyList(kind: kind, result: result)
                        ? nil : Self.error(from: result, kind: kind)
                } else {
                    error = nil
                }
                statuses.append(PackageManagerStatus(
                    kind: kind, executablePath: executable, version: version,
                    packageCount: parsed.count, error: error))
            } catch {
                logger.error("package inventory \(kind.rawValue) failed: \(String(describing: error))")
                statuses.append(PackageManagerStatus(
                    kind: kind, executablePath: executable, version: version, packageCount: 0,
                    error: PackageError(
                        category: .commandFailed,
                        message: (error as NSError).localizedDescription, retryable: true)))
            }
        }

        let allPackages = packages.sorted { ($0.manager, $0.name) < ($1.manager, $1.name) }
        return PackageInventory(statuses: statuses, packages: allPackages)
    }

    private func version(of kind: PackageManagerKind, executable: String) async -> String? {
        guard let result = try? await runner.run(
            executable: executable, args: kind.versionArguments, timeout: .seconds(5)),
            result.succeeded else { return nil }
        let firstLine = result.stdout
            .components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return firstLine?.trimmingCharacters(in: .whitespaces)
    }

    static func error(from result: ProcessResult, kind: PackageManagerKind) -> PackageError {
        let digest = result.stderr
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(200)
        let category: PackageErrorCategory
        switch result.exitCode {
        case 126, 127: category = .permission
        default: category = .commandFailed
        }
        return PackageError(
            category: category,
            message: "\(kind.displayName) 返回非零退出码 \(result.exitCode)",
            exitCode: result.exitCode,
            stderrDigest: digest.isEmpty ? nil : String(digest),
            retryable: true)
    }

    // MARK: - 解析

    static func parse(kind: PackageManagerKind, output: String) -> [GlobalPackage] {
        switch kind {
        case .homebrew: return parseBrew(output)
        case .npm: return MultiPackageManager.parseNpm(output)
        case .pnpm:
            return MultiPackageManager.parsePnpm(output)
                .map { GlobalPackage(manager: kind.rawValue, name: $0.name, version: $0.version) }
        case .uv: return MultiPackageManager.parseUv(output)
        case .conda: return MultiPackageManager.parseConda(output)
        case .cargo: return MultiPackageManager.parseCargo(output)
        case .pip: return parsePip(output)
        case .yarn: return parseYarn(output)
        case .bun: return parseBun(output)
        case .gem: return parseGem(output)
        case .mas: return parseMas(output)
        case .macports: return parseMacPorts(output)
        case .go, .nix: return []
        }
    }

    static func parseBrew(_ output: String) -> [GlobalPackage] {
        guard let json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any] else {
            return []
        }
        var result: [GlobalPackage] = []
        for item in json["formulae"] as? [[String: Any]] ?? [] {
            guard let name = item["name"] as? String else { continue }
            let version = (item["versions"] as? [String: Any])?["stable"] as? String
            result.append(GlobalPackage(manager: PackageManagerKind.homebrew.rawValue,
                                        name: name, version: version))
        }
        for item in json["casks"] as? [[String: Any]] ?? [] {
            guard let name = (item["token"] as? String) ?? (item["name"] as? String) else { continue }
            result.append(GlobalPackage(manager: PackageManagerKind.homebrew.rawValue,
                                        name: name, version: item["version"] as? String))
        }
        return result
    }

    /// 「未安装全局包」类错误降噪（Bun 未初始化、yarn berry 无 global 等）。
    static func isBenignEmptyList(kind: PackageManagerKind, result: ProcessResult) -> Bool {
        let text = (result.stderr + "\n" + result.stdout).lowercased()
        switch kind {
        case .bun:
            return text.contains("no package.json was found")
        case .yarn:
            return text.contains("command \"global\" not found") || text.contains("not supported")
        case .nix:
            return text.contains("unrecognized") || text.contains("unknown")
        default:
            return false
        }
    }

    /// Bun 全局包目录兜底：~/.bun/install/global/node_modules。
    static func scanBunGlobalPackages(home: String = NSHomeDirectory()) -> [GlobalPackage] {
        let root = "\(home)/.bun/install/global/node_modules"
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        var result: [GlobalPackage] = []
        for entry in entries where !entry.hasPrefix(".") {
            let path = (root as NSString).appendingPathComponent(entry)
            if entry.hasPrefix("@") {
                for sub in (try? fm.contentsOfDirectory(atPath: path)) ?? [] {
                    let name = "\(entry)/\(sub)"
                    let directory = (path as NSString).appendingPathComponent(sub)
                    result.append(GlobalPackage(manager: PackageManagerKind.bun.rawValue,
                                                name: name, version: packageVersion(directory)))
                }
            } else {
                result.append(GlobalPackage(manager: PackageManagerKind.bun.rawValue,
                                            name: entry, version: packageVersion(path)))
            }
        }
        return result.sorted { $0.name < $1.name }
    }

    static func packageVersion(_ directory: String) -> String? {
        let file = (directory as NSString).appendingPathComponent("package.json")
        guard let data = FileManager.default.contents(atPath: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["version"] as? String
    }

    static func parsePip(_ output: String) -> [GlobalPackage] {
        guard let items = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [[String: Any]] else {
            return []
        }
        return items.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            return GlobalPackage(manager: PackageManagerKind.pip.rawValue, name: name,
                                 version: item["version"] as? String)
        }
    }

    /// yarn global list --json：NDJSON，data.trees[].name = "pkg@version"。
    static func parseYarn(_ output: String) -> [GlobalPackage] {
        var result: [GlobalPackage] = []
        for line in output.components(separatedBy: .newlines) {
            guard let data = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = json["data"] as? [String: Any],
                  let trees = payload["trees"] as? [[String: Any]] else { continue }
            for tree in trees {
                guard let raw = tree["name"] as? String else { continue }
                let parts = raw.split(separator: "@", omittingEmptySubsequences: false)
                let name = parts.dropLast().joined(separator: "@")
                let version = parts.last.map(String.init)
                if !name.isEmpty {
                    result.append(GlobalPackage(manager: PackageManagerKind.yarn.rawValue,
                                                name: name, version: version))
                }
            }
        }
        return result
    }

    /// bun pm ls -g：尽力解析 "name@version" 文本行。
    static func parseBun(_ output: String) -> [GlobalPackage] {
        output.components(separatedBy: .newlines).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let at = trimmed.lastIndex(of: "@"), at != trimmed.startIndex else { return nil }
            let name = String(trimmed[..<at])
            let version = String(trimmed[trimmed.index(after: at)...])
            guard !name.isEmpty, version.first?.isNumber == true else { return nil }
            return GlobalPackage(manager: PackageManagerKind.bun.rawValue, name: name, version: version)
        }
    }

    static func parseGem(_ output: String) -> [GlobalPackage] {
        output.components(separatedBy: .newlines).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let open = trimmed.firstIndex(of: "("), let close = trimmed.firstIndex(of: ")") else {
                return nil
            }
            let name = String(trimmed[..<open]).trimmingCharacters(in: .whitespaces)
            var versions = trimmed[trimmed.index(after: open)..<close]
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard !name.isEmpty, !versions.isEmpty else { return nil }
            return GlobalPackage(manager: PackageManagerKind.gem.rawValue, name: name,
                                 version: versions.removeFirst())
        }
    }

    /// mas list：`id name version`（名称可含空格）。
    static func parseMas(_ output: String) -> [GlobalPackage] {
        let pattern = #"^(\d+)\s+(.+?)\s+([\d.]+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return output.components(separatedBy: .newlines).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                  match.numberOfRanges > 3,
                  let nameRange = Range(match.range(at: 2), in: trimmed),
                  let versionRange = Range(match.range(at: 3), in: trimmed) else { return nil }
            return GlobalPackage(manager: PackageManagerKind.mas.rawValue,
                                 name: String(trimmed[nameRange]),
                                 version: String(trimmed[versionRange]))
        }
    }

    /// port installed：`name @version+variants (active)`。
    static func parseMacPorts(_ output: String) -> [GlobalPackage] {
        let pattern = #"^([^\s@]+)\s+@([^\s+]+)(?:\+\S+)?\s+\((\w+)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return output.components(separatedBy: .newlines).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                  match.numberOfRanges > 2,
                  let nameRange = Range(match.range(at: 1), in: trimmed),
                  let versionRange = Range(match.range(at: 2), in: trimmed) else { return nil }
            return GlobalPackage(manager: PackageManagerKind.macports.rawValue,
                                 name: String(trimmed[nameRange]),
                                 version: String(trimmed[versionRange]))
        }
    }
}