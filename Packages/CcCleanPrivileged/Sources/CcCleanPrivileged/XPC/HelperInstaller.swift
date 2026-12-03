import Foundation
import ServiceManagement
import CcCleanCore

/// Helper 安装错误（向 UI 提供可读原因）。
public enum HelperInstallError: Error, LocalizedError, Equatable {
    case registerFailed(String)
    case unregisterFailed(String)

    public var errorDescription: String? {
        switch self {
        case .registerFailed(let message): return "辅助程序注册失败：\(message)"
        case .unregisterFailed(let message): return "辅助程序卸载失败：\(message)"
        }
    }
}

/// 辅助程序安装器：基于官方 `SMAppService.daemon`（macOS 13+）注册/卸载 launchd daemon。
/// 前提：App 与 Helper 使用同一 Apple Team 的有效签名，且 daemon plist 位于
/// `Contents/Library/LaunchDaemons/app.cclean.helper.plist`。
public enum HelperInstaller {

    public static var status: SMAppService.Status {
        SMAppService.daemon(plistName: HelperServiceInfo.daemonPlistName).status
    }

    public static var isEnabled: Bool {
        status == .enabled
    }

    /// 注册 daemon（需用户在「系统设置 › 通用 › 登录项与扩展」批准）。
    public static func register() throws {
        do {
            try SMAppService.daemon(plistName: HelperServiceInfo.daemonPlistName).register()
        } catch {
            throw HelperInstallError.registerFailed(error.localizedDescription)
        }
    }

    public static func unregister() async throws {
        do {
            try await SMAppService.daemon(plistName: HelperServiceInfo.daemonPlistName).unregister()
        } catch {
            throw HelperInstallError.unregisterFailed(error.localizedDescription)
        }
    }

    /// 状态文案（设置页展示）。
    public static func statusText() -> String {
        switch status {
        case .enabled: return "已启用"
        case .requiresApproval: return "待批准（系统设置 › 登录项与扩展）"
        case .notRegistered: return "未安装"
        case .notFound: return "未找到（daemon plist 未打包）"
        @unknown default: return "未知状态"
        }
    }
}