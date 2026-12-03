import Testing
import Foundation
import CcCleanCore
@testable import CcCleanOps

@Suite("PackageOperationService")
struct PackageOperationServiceTests {

    struct FakeInventoryProvider: PackageInventoryProviding {
        let result: PackageInventory
        func inventory(kinds: [PackageManagerKind]?) async -> PackageInventory { result }
    }

    private func service(with packages: [GlobalPackage]) -> PackageOperationService {
        let provider = FakeInventoryProvider(
            result: PackageInventory(statuses: [], packages: packages))
        return PackageOperationService(
            inventoryProvider: provider,
            logger: Logger(category: .general, buffer: LogBuffer(capacity: 10)))
    }

    @Test("Homebrew 包操作命令")
    func homebrewPlan() {
        #expect(PackageOperationService.plan(
            for: .install, kind: .homebrew, package: "wget").arguments == ["install", "wget"])
        #expect(PackageOperationService.plan(
            for: .update, kind: .homebrew, package: "wget").arguments == ["upgrade", "wget"])
        #expect(PackageOperationService.plan(
            for: .uninstall, kind: .homebrew, package: "wget").arguments == ["uninstall", "wget"])
    }

    @Test("npm 全部更新命令")
    func npmUpdateAll() {
        let plan = PackageOperationService.plan(for: .updateAll, kind: .npm, package: nil)
        #expect(plan.arguments == ["update", "-g"])
        #expect(!plan.requiresRoot)
    }

    @Test("mas / MacPorts 安装需要提权（生成终端命令）")
    func privilegedManagers() {
        let mas = PackageOperationService.plan(for: .install, kind: .mas, package: "123")
        #expect(mas.requiresRoot)
        let ports = PackageOperationService.plan(for: .uninstall, kind: .macports, package: "wget")
        #expect(ports.requiresRoot)
    }

    @Test("不支持的一键更新/卸载返回明确原因")
    func unsupported() {
        #expect(PackageOperationService.plan(
            for: .updateAll, kind: .cargo, package: nil).unsupportedReason != nil)
        #expect(PackageOperationService.plan(
            for: .uninstall, kind: .go, package: "x").unsupportedReason != nil)
    }

    @Test("卸载管理器守卫：仍有包时阻断")
    func guardBlocksWhenPackagesRemain() async {
        let packages = [
            GlobalPackage(manager: "uv", name: "ruff", version: "0.5.0"),
            GlobalPackage(manager: "uv", name: "uv", version: "0.5.0"),
        ]
        let result = await service(with: packages).uninstallManager(.uv)
        #expect(!result.succeeded)
        #expect(result.error?.category == .guardBlocked)
        #expect(result.message.contains("仍有 2 个包"))
        #expect(result.terminalCommand == nil)
    }

    @Test("卸载管理器守卫：包为空时给出官方卸载 + 清缓存命令")
    func guardAllowsWhenEmpty() async {
        let result = await service(with: []).uninstallManager(.uv)
        #expect(!result.succeeded)   // 走终端引导（A 方案）
        #expect(result.terminalCommand?.contains("rm -f ~/.local/bin/uv") == true)
        #expect(result.terminalCommand?.contains("uv cache clean") == true)
    }

    @Test("各管理器缓存清理命令")
    func cacheCleanup() {
        #expect(PackageOperationService.cacheCleanupCommands(kind: .uv).contains("uv cache clean"))
        #expect(PackageOperationService.cacheCleanupCommands(kind: .conda).contains("conda clean --all -y"))
        #expect(PackageOperationService.cacheCleanupCommands(kind: .npm).contains("npm cache clean --force"))
    }
}