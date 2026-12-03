import Foundation
import CcCleanCore

/// 系统维护任务（命令只经 ProcessRunner 唯一出口；root 任务当前仅展示不执行）。
public struct MaintenanceTask: Sendable, Identifiable, Equatable {

    public enum Severity: String, Sendable, Equatable {
        case safe       // 无需提权
        case advanced   // 需要辅助程序
    }

    public let id: String
    public let title: String
    public let detail: String
    public let severity: Severity
    public let requiresRoot: Bool
    public let executablePath: String
    public let arguments: [String]

    public init(
        id: String, title: String, detail: String, severity: Severity,
        requiresRoot: Bool, executablePath: String, arguments: [String]
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.severity = severity
        self.requiresRoot = requiresRoot
        self.executablePath = executablePath
        self.arguments = arguments
    }
}

/// 维护任务执行结果。
public struct MaintenanceOutcome: Sendable, Equatable {
    public let task: MaintenanceTask
    public let succeeded: Bool
    public let message: String

    public init(task: MaintenanceTask, succeeded: Bool, message: String) {
        self.task = task
        self.succeeded = succeeded
        self.message = message
    }
}

/// 系统维护服务（参考 MacSai Maintenance）：
/// 只执行无需提权的任务；root 任务明确拒绝并提示需要辅助程序，绝不使用系统提权工具或提权旁路。
public actor MaintenanceService {

    /// 内置任务清单（只读任务同样标注 severity，便于 UI 分组展示）。
    public static let tasks: [MaintenanceTask] = [
        MaintenanceTask(
            id: "rebuild-launch-services", title: "重建 LaunchServices 数据库",
            detail: "修复「打开方式」错乱、应用重复注册等问题",
            severity: .safe, requiresRoot: false,
            executablePath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
            arguments: ["-kill", "-r", "-domain", "local", "-domain", "system", "-domain", "user"]),
        MaintenanceTask(
            id: "reset-quicklook", title: "重置 Quick Look 缩略图",
            detail: "清空缩略图生成器缓存，修复预览不刷新",
            severity: .safe, requiresRoot: false,
            executablePath: "/usr/bin/qlmanage", arguments: ["-r"]),
        MaintenanceTask(
            id: "verify-startup-disk", title: "验证启动磁盘",
            detail: "只读校验根卷文件系统（不执行修复）",
            severity: .safe, requiresRoot: false,
            executablePath: "/usr/sbin/diskutil", arguments: ["verifyVolume", "/"]),
        MaintenanceTask(
            id: "list-time-machine-snapshots", title: "列出 Time Machine 本地快照",
            detail: "只读查看本地快照，不删除",
            severity: .safe, requiresRoot: false,
            executablePath: "/usr/bin/tmutil", arguments: ["listlocalsnapshots", "/"]),
        MaintenanceTask(
            id: "flush-dns", title: "刷新 DNS 缓存",
            detail: "清空 DNS 解析缓存（需要辅助程序）",
            severity: .advanced, requiresRoot: true,
            executablePath: "/usr/bin/dscacheutil", arguments: ["-flushcache"]),
        MaintenanceTask(
            id: "reindex-spotlight", title: "重建 Spotlight 索引",
            detail: "重建根卷索引（需要辅助程序）",
            severity: .advanced, requiresRoot: true,
            executablePath: "/usr/bin/mdutil", arguments: ["-E", "/"]),
        MaintenanceTask(
            id: "run-periodic", title: "运行系统维护脚本",
            detail: "执行 daily 维护脚本（需要辅助程序）",
            severity: .advanced, requiresRoot: true,
            executablePath: "/usr/sbin/periodic", arguments: ["daily"]),
    ]

    private let runner: ProcessRunner
    private let logger: Logger

    public init(logger: Logger, runner: ProcessRunner = ProcessRunner()) {
        self.runner = runner
        self.logger = logger
    }

    /// 执行单个任务。root 任务直接拒绝，不构造任何提权路径。
    public func run(_ task: MaintenanceTask) async -> MaintenanceOutcome {
        guard !task.requiresRoot else {
            return MaintenanceOutcome(
                task: task, succeeded: false,
                message: "需要辅助程序（当前版本仅展示，未执行）")
        }
        guard FileManager.default.isExecutableFile(atPath: task.executablePath) else {
            return MaintenanceOutcome(
                task: task, succeeded: false,
                message: "命令不存在：\(task.executablePath)")
        }
        do {
            let result = try await runner.run(.init(
                executablePath: task.executablePath,
                arguments: task.arguments,
                timeout: .seconds(120)))
            let message: String
            if result.succeeded {
                let output = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                message = output.isEmpty ? "完成" : String(output.prefix(500))
            } else {
                let error = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                message = error.isEmpty ? "退出码 \(result.exitCode)" : String(error.prefix(300))
            }
            logger.info("maintenance \(task.id): exit=\(result.exitCode)")
            return MaintenanceOutcome(
                task: task, succeeded: result.succeeded, message: message)
        } catch {
            logger.error("maintenance \(task.id) failed: \(String(describing: error))")
            return MaintenanceOutcome(
                task: task, succeeded: false, message: String(describing: error))
        }
    }

    /// 顺序执行全部安全任务（单项失败不中断）。
    public func runSafeTasks() async -> [MaintenanceOutcome] {
        var outcomes: [MaintenanceOutcome] = []
        for task in Self.tasks where task.severity == .safe {
            outcomes.append(await run(task))
        }
        return outcomes
    }
}