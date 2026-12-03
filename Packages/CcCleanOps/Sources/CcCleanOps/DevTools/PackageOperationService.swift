import Foundation
import CcCleanCore
import CcCleanFS

/// 包/管理器操作类型。
public enum PackageOperation: String, Sendable, Equatable {
    case install, update, uninstall, updateAll
    case managerUpdate, managerInstall, managerUninstall
}

/// 操作结果（统一模型；需要提权时携带可复制终端命令）。
public struct PackageOperationResult: Sendable, Equatable {
    public let operation: PackageOperation
    public let manager: PackageManagerKind
    public let packageName: String?
    public let succeeded: Bool
    public let exitCode: Int32?
    public let message: String
    public let error: PackageError?
    /// 守红线：需 sudo/官方脚本时不在 App 内执行，返回可复制命令。
    public let terminalCommand: String?
    public let duration: TimeInterval

    public init(
        operation: PackageOperation, manager: PackageManagerKind, packageName: String?,
        succeeded: Bool, exitCode: Int32?, message: String, error: PackageError?,
        terminalCommand: String?, duration: TimeInterval
    ) {
        self.operation = operation
        self.manager = manager
        self.packageName = packageName
        self.succeeded = succeeded
        self.exitCode = exitCode
        self.message = message
        self.error = error
        self.terminalCommand = terminalCommand
        self.duration = duration
    }
}

/// 命令计划（可测）。
public struct PackageCommandPlan: Sendable, Equatable {
    public let arguments: [String]
    public let requiresRoot: Bool
    public let terminalCommand: String?
    public let unsupportedReason: String?

    public init(
        arguments: [String], requiresRoot: Bool = false,
        terminalCommand: String? = nil, unsupportedReason: String? = nil
    ) {
        self.arguments = arguments
        self.requiresRoot = requiresRoot
        self.terminalCommand = terminalCommand
        self.unsupportedReason = unsupportedReason
    }
}

public protocol PackageInventoryProviding: Sendable {
    func inventory(kinds: [PackageManagerKind]?) async -> PackageInventory
}

extension PackageManagerService: PackageInventoryProviding {}

/// 包/管理器操作服务：命令只经 ProcessRunner；需要 sudo 的一律返回终端命令（A 方案）。
public actor PackageOperationService {

    private let runner: PackageManagerRunning
    private let locator: PackageManagerLocator
    private let inventoryProvider: PackageInventoryProviding
    private let logger: Logger

    public init(
        runner: PackageManagerRunning = SystemPackageManagerRunner(),
        locator: PackageManagerLocator = PackageManagerLocator(),
        inventoryProvider: PackageInventoryProviding,
        logger: Logger
    ) {
        self.runner = runner
        self.locator = locator
        self.inventoryProvider = inventoryProvider
        self.logger = logger
    }

    // MARK: - 包操作

    public func install(_ kind: PackageManagerKind, package: String) async -> PackageOperationResult {
        await perform(.install, kind: kind, package: package, timeout: .seconds(300))
    }

    public func update(_ kind: PackageManagerKind, package: String?) async -> PackageOperationResult {
        let operation: PackageOperation = package == nil ? .updateAll : .update
        return await perform(operation, kind: kind, package: package, timeout: .seconds(300))
    }

    public func uninstall(_ kind: PackageManagerKind, package: String) async -> PackageOperationResult {
        await perform(.uninstall, kind: kind, package: package, timeout: .seconds(300))
    }

    // MARK: - 管理器操作

    public func updateManager(_ kind: PackageManagerKind) async -> PackageOperationResult {
        await perform(.managerUpdate, kind: kind, package: nil, timeout: .seconds(300))
    }

    public func installManager(_ kind: PackageManagerKind) async -> PackageOperationResult {
        let plan = Self.plan(for: .managerInstall, kind: kind, package: nil)
        return guidanceResult(.managerInstall, kind: kind, plan: plan)
    }

    /// 卸载管理器前强制守卫：其管理的包必须为空，否则阻断。
    public func uninstallManager(_ kind: PackageManagerKind) async -> PackageOperationResult {
        let inventory = await inventoryProvider.inventory(kinds: [kind])
        let remaining = inventory.packages.filter { $0.manager == kind.rawValue }
        guard remaining.isEmpty else {
            let names = remaining.prefix(5).map(\.name).joined(separator: "、")
            return PackageOperationResult(
                operation: .managerUninstall, manager: kind, packageName: nil,
                succeeded: false, exitCode: nil,
                message: "仍有 \(remaining.count) 个包未卸载（\(names)…），请先全部卸载后再卸载管理器",
                error: PackageError(category: .guardBlocked, message: "前置未满足：仍有 \(remaining.count) 个包"),
                terminalCommand: nil, duration: 0)
        }
        let plan = Self.plan(for: .managerUninstall, kind: kind, package: nil)
        return guidanceResult(.managerUninstall, kind: kind, plan: plan, includeCacheCleanup: true)
    }

    // MARK: - 执行

    private func perform(
        _ operation: PackageOperation, kind: PackageManagerKind,
        package: String?, timeout: Duration
    ) async -> PackageOperationResult {
        let plan = Self.plan(for: operation, kind: kind, package: package)
        if let unsupported = plan.unsupportedReason {
            return PackageOperationResult(
                operation: operation, manager: kind, packageName: package,
                succeeded: false, exitCode: nil, message: unsupported,
                error: PackageError(category: .unknown, message: unsupported),
                terminalCommand: nil, duration: 0)
        }
        if plan.requiresRoot || plan.terminalCommand != nil {
            return guidanceResult(operation, kind: kind, plan: plan)
        }
        guard let executable = locator.locate(kind) else {
            return PackageOperationResult(
                operation: operation, manager: kind, packageName: package,
                succeeded: false, exitCode: nil, message: "未检测到 \(kind.displayName)",
                error: PackageError(category: .notInstalled, message: "未检测到 \(kind.displayName)"),
                terminalCommand: nil, duration: 0)
        }

        let start = Date()
        do {
            let result = try await runner.run(
                executable: executable, args: plan.arguments, timeout: timeout)
            let duration = Date().timeIntervalSince(start)
            let ok = result.succeeded
            let message = ok
                ? Self.successMessage(operation, kind, package)
                : String(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
            logger.info("package op \(operation.rawValue) \(kind.rawValue) ok=\(ok)")
            return PackageOperationResult(
                operation: operation, manager: kind, packageName: package,
                succeeded: ok, exitCode: result.exitCode, message: String(message),
                error: ok ? nil : PackageManagerService.error(from: result, kind: kind),
                terminalCommand: nil, duration: duration)
        } catch {
            return PackageOperationResult(
                operation: operation, manager: kind, packageName: package,
                succeeded: false, exitCode: nil,
                message: (error as NSError).localizedDescription,
                error: PackageError(category: .commandFailed,
                                    message: (error as NSError).localizedDescription),
                terminalCommand: nil, duration: Date().timeIntervalSince(start))
        }
    }

    private func guidanceResult(
        _ operation: PackageOperation, kind: PackageManagerKind,
        plan: PackageCommandPlan, includeCacheCleanup: Bool = false
    ) -> PackageOperationResult {
        let resolvedCommand = plan.terminalCommand
            ?? (plan.requiresRoot
                ? "sudo \(kind.executableNames.first ?? "") \(plan.arguments.joined(separator: " "))"
                : nil)
        guard let command = resolvedCommand else {
            let reason = plan.unsupportedReason ?? "该操作需要在终端执行"
            return PackageOperationResult(
                operation: operation, manager: kind, packageName: nil,
                succeeded: false, exitCode: nil, message: reason,
                error: PackageError(category: .requiresTerminal, message: reason),
                terminalCommand: nil, duration: 0)
        }
        var full = command
        if includeCacheCleanup {
            let cleanup = Self.cacheCleanupCommands(kind: kind)
            if !cleanup.isEmpty { full += "\n" + cleanup.joined(separator: "\n") }
        }
        return PackageOperationResult(
            operation: operation, manager: kind, packageName: nil,
            succeeded: false, exitCode: nil,
            message: "需要管理员权限/官方脚本，请在终端执行下列命令（复制后运行）",
            error: PackageError(category: .requiresTerminal, message: "需要终端执行",
                                suggestedCommand: full),
            terminalCommand: full, duration: 0)
    }

    private static func successMessage(
        _ operation: PackageOperation, _ kind: PackageManagerKind, _ package: String?
    ) -> String {
        switch operation {
        case .install: return "已安装 \(package ?? "")"
        case .update: return "已更新 \(package ?? "")"
        case .uninstall: return "已卸载 \(package ?? "")"
        case .updateAll: return "已更新全部包"
        case .managerUpdate: return "已更新 \(kind.displayName)"
        case .managerInstall: return "已安装 \(kind.displayName)"
        case .managerUninstall: return "已卸载 \(kind.displayName)"
        }
    }

    // MARK: - 命令计划（可测）

    public static func plan(
        for operation: PackageOperation, kind: PackageManagerKind, package: String?
    ) -> PackageCommandPlan {
        let name = package ?? ""
        switch operation {
        case .install:
            if kind == .go {
                return .init(arguments: [], unsupportedReason: "Go 请使用 go install <module>@<version>")
            }
            return PackageCommandPlan(arguments: installArgs(kind, name),
                                      requiresRoot: installUpdateRequiresRoot(kind))
        case .update:
            return PackageCommandPlan(arguments: updateArgs(kind, name),
                                      requiresRoot: installUpdateRequiresRoot(kind))
        case .uninstall:
            if kind == .go {
                return .init(arguments: [], unsupportedReason: "Go 无统一卸载命令，请手动删除 GOBIN 中的可执行文件")
            }
            return PackageCommandPlan(arguments: uninstallArgs(kind, name),
                                      requiresRoot: uninstallRequiresRoot(kind))
        case .updateAll:
            if kind == .cargo || kind == .go || kind == .pip {
                return .init(arguments: [],
                             unsupportedReason: "\(kind.displayName) 不支持一键全部更新，请逐项更新")
            }
            return PackageCommandPlan(arguments: updateAllArgs(kind),
                                      requiresRoot: kind == .macports || kind == .mas)
        case .managerUpdate:
            return managerUpdatePlan(kind)
        case .managerInstall:
            return managerInstallPlan(kind)
        case .managerUninstall:
            return managerUninstallPlan(kind)
        }
    }

    private static func installArgs(_ kind: PackageManagerKind, _ name: String) -> [String] {
        switch kind {
        case .homebrew: return ["install", name]
        case .npm: return ["install", "-g", name]
        case .pnpm: return ["add", "-g", name]
        case .yarn: return ["global", "add", name]
        case .bun: return ["add", "-g", name]
        case .pip: return ["install", name]
        case .uv: return ["tool", "install", name]
        case .conda: return ["install", "-y", name]
        case .cargo: return ["install", name]
        case .gem: return ["install", name]
        case .mas: return ["install", name]
        case .go: return ["install", name]
        case .macports: return ["install", name]
        case .nix: return ["profile", "install", "nixpkgs#\(name)"]
        }
    }

    private static func updateArgs(_ kind: PackageManagerKind, _ name: String) -> [String] {
        switch kind {
        case .homebrew: return ["upgrade", name]
        case .npm: return ["update", "-g", name]
        case .pnpm: return ["update", "-g", name]
        case .yarn: return ["global", "upgrade", name]
        case .bun: return ["update", "-g", name]
        case .pip: return ["install", "--upgrade", name]
        case .uv: return ["tool", "upgrade", name]
        case .conda: return ["update", "-y", name]
        case .cargo: return ["install", "--force", name]
        case .gem: return ["update", name]
        case .mas: return ["upgrade"]
        case .go: return ["install", name]
        case .macports: return ["upgrade", name]
        case .nix: return ["profile", "upgrade", name]
        }
    }

    private static func uninstallArgs(_ kind: PackageManagerKind, _ name: String) -> [String] {
        switch kind {
        case .homebrew: return ["uninstall", name]
        case .npm: return ["uninstall", "-g", name]
        case .pnpm: return ["remove", "-g", name]
        case .yarn: return ["global", "remove", name]
        case .bun: return ["remove", "-g", name]
        case .pip: return ["uninstall", "-y", name]
        case .uv: return ["tool", "uninstall", name]
        case .conda: return ["remove", "-y", name]
        case .cargo: return ["uninstall", name]
        case .gem: return ["uninstall", "-x", name]
        case .mas: return ["uninstall", name]
        case .go: return ["version"]
        case .macports: return ["uninstall", name]
        case .nix: return ["profile", "remove", name]
        }
    }

    private static func installUpdateRequiresRoot(_ kind: PackageManagerKind) -> Bool {
        kind == .macports || kind == .mas
    }

    private static func uninstallRequiresRoot(_ kind: PackageManagerKind) -> Bool {
        kind == .macports || kind == .mas
    }

    private static func updateAllArgs(_ kind: PackageManagerKind) -> [String] {
        switch kind {
        case .homebrew: return ["upgrade"]
        case .npm: return ["update", "-g"]
        case .pnpm: return ["update", "-g"]
        case .yarn: return ["global", "upgrade", "--latest"]
        case .bun: return ["update", "-g"]
        case .pip:
            return ["install", "--upgrade", "pip"]
        case .uv: return ["tool", "upgrade", "--all"]
        case .conda: return ["update", "-y", "--all"]
        case .cargo: return []
        case .gem: return ["update"]
        case .mas: return ["upgrade"]
        case .go: return []
        case .macports: return ["upgrade", "outdated"]
        case .nix: return ["profile", "upgrade"]
        }
    }

    private static func managerUpdatePlan(_ kind: PackageManagerKind) -> PackageCommandPlan {
        switch kind {
        case .homebrew: return .init(arguments: ["update"])
        case .npm: return .init(arguments: ["install", "-g", "npm@latest"])
        case .pnpm: return .init(arguments: ["self-update"])
        case .yarn: return .init(arguments: [], terminalCommand: "corepack prepare yarn@stable --activate")
        case .bun: return .init(arguments: ["upgrade"])
        case .pip: return .init(arguments: ["install", "--upgrade", "pip"])
        case .uv: return .init(arguments: ["self", "update"])
        case .conda: return .init(arguments: ["update", "-y", "conda"])
        case .gem: return .init(arguments: ["update", "--system"])
        case .cargo:
            return .init(arguments: [], terminalCommand: "rustup update")
        case .mas:
            return .init(arguments: [], terminalCommand: "brew upgrade mas")
        case .go:
            return .init(arguments: [], terminalCommand: "brew upgrade go")
        case .macports:
            return .init(arguments: [], requiresRoot: true, terminalCommand: "sudo port selfupdate")
        case .nix:
            return .init(arguments: [], terminalCommand: "nix upgrade-nix")
        }
    }

    private static func managerInstallPlan(_ kind: PackageManagerKind) -> PackageCommandPlan {
        switch kind {
        case .homebrew:
            return .init(arguments: [], terminalCommand: #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#)
        case .npm:
            return .init(arguments: [], terminalCommand: "请通过官方 Node 安装器或 nvm 安装 Node.js（随后自带 npm）")
        case .pnpm:
            return .init(arguments: [], terminalCommand: "curl -fsSL https://get.pnpm.io/install.sh | sh -")
        case .yarn:
            return .init(arguments: [], terminalCommand: "corepack enable && corepack prepare yarn@stable --activate")
        case .bun:
            return .init(arguments: [], terminalCommand: "curl -fsSL https://bun.sh/install | bash")
        case .pip:
            return .init(arguments: [], terminalCommand: "python3 -m ensurepip --upgrade")
        case .uv:
            return .init(arguments: [], terminalCommand: "curl -LsSf https://astral.sh/uv/install.sh | sh")
        case .conda:
            return .init(arguments: [],
                         terminalCommand: "下载并运行官方 Miniconda (macOS arm64) 安装器")
        case .cargo:
            return .init(arguments: [], terminalCommand: "curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh")
        case .gem:
            return .init(arguments: [], terminalCommand: "brew install ruby")
        case .mas:
            return .init(arguments: [], terminalCommand: "brew install mas")
        case .go:
            return .init(arguments: [], terminalCommand: "brew install go 或使用官方安装器")
        case .macports:
            return .init(arguments: [], terminalCommand: "使用官方 MacPorts pkg 安装器（需 sudo）")
        case .nix:
            return .init(arguments: [], terminalCommand: "curl -L https://nixos.org/nix/install | sh")
        }
    }

    private static func managerUninstallPlan(_ kind: PackageManagerKind) -> PackageCommandPlan {
        switch kind {
        case .homebrew:
            return .init(arguments: [], terminalCommand: #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/uninstall.sh)""#)
        case .npm:
            return .init(arguments: [], terminalCommand: "请通过 nvm 卸载对应 Node 版本（或官方 Node 卸载方式）")
        case .pnpm:
            return .init(arguments: [], terminalCommand: #"rm -rf "${PNPM_HOME:-$HOME/Library/pnpm}""#)
        case .yarn:
            return .init(arguments: [], terminalCommand: "corepack disable yarn")
        case .bun:
            return .init(arguments: [], terminalCommand: "rm -rf ~/.bun")
        case .pip:
            return .init(arguments: [], terminalCommand: "请随对应 Python 环境一起卸载（不单独移除 pip）")
        case .uv:
            return .init(arguments: [], terminalCommand: "rm -f ~/.local/bin/uv ~/.local/bin/uvx")
        case .conda:
            return .init(arguments: [],
                         terminalCommand: "运行官方 Miniconda 卸载器：bash ~/miniconda3/uninstall.sh")
        case .cargo:
            return .init(arguments: [], terminalCommand: "rustup self uninstall")
        case .gem:
            return .init(arguments: [], terminalCommand: "sudo gem uninstall -x -a")
        case .mas:
            return .init(arguments: [], terminalCommand: "brew uninstall mas")
        case .go:
            return .init(arguments: [], requiresRoot: true,
                         terminalCommand: "sudo rm -rf /usr/local/go")
        case .macports:
            return .init(arguments: [], requiresRoot: true,
                         terminalCommand: "sudo /opt/local/bin/port -f uninstall installed")
        case .nix:
            return .init(arguments: [], terminalCommand: "使用官方 Nix 卸载脚本")
        }
    }

    /// 卸载管理器后的缓存/数据目录清理命令（A 方案：随终端命令一起给出）。
    public static func cacheCleanupCommands(kind: PackageManagerKind) -> [String] {
        switch kind {
        case .homebrew: return ["brew cleanup --prune=all", "rm -rf ~/Library/Caches/Homebrew"]
        case .npm: return ["npm cache clean --force", "rm -rf ~/.npm/_cacache"]
        case .pnpm: return ["pnpm store prune", "rm -rf ~/Library/pnpm/store"]
        case .yarn: return ["yarn cache clean"]
        case .bun: return ["rm -rf ~/.bun/install/cache"]
        case .pip: return ["rm -rf ~/Library/Caches/pip"]
        case .uv: return ["uv cache clean", "rm -rf ~/.cache/uv"]
        case .conda: return ["conda clean --all -y"]
        case .cargo: return ["rm -rf ~/.cargo/registry ~/.cargo/git"]
        case .gem: return ["gem cleanup"]
        case .mas: return ["brew cleanup --prune=all"]
        case .go, .macports, .nix: return []
        }
    }
}