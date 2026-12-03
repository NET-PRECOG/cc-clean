import Testing
import Foundation
import CcCleanCore
@testable import CcCleanOps

@Suite("MaintenanceService")
struct MaintenanceServiceTests {

    @Test("任务清单覆盖安全与高级两档")
    func taskCatalog() {
        let tasks = MaintenanceService.tasks
        #expect(tasks.contains { $0.severity == .safe && !$0.requiresRoot })
        #expect(tasks.contains { $0.severity == .advanced && $0.requiresRoot })
    }

    @Test("需要 root 的任务拒绝执行（不走 sudo/提权旁路）")
    func rootTaskRejected() async {
        let service = MaintenanceService(
            logger: Logger(category: .general, buffer: LogBuffer(capacity: 10)))
        guard let task = MaintenanceService.tasks.first(where: { $0.requiresRoot }) else {
            Issue.record("缺少 root 任务样本")
            return
        }
        let outcome = await service.run(task)
        #expect(!outcome.succeeded)
        #expect(outcome.message.contains("辅助程序"))
    }

    @Test("命令不存在 → 明确失败而非静默")
    func missingExecutable() async {
        let service = MaintenanceService(
            logger: Logger(category: .general, buffer: LogBuffer(capacity: 10)))
        let task = MaintenanceTask(
            id: "missing", title: "缺失命令", detail: "测试", severity: .safe,
            requiresRoot: false, executablePath: "/nonexistent/cclean-tool", arguments: [])
        let outcome = await service.run(task)
        #expect(!outcome.succeeded)
        #expect(outcome.message.contains("命令不存在"))
    }
}