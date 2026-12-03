import SwiftUI
import CcCleanCore
import CcCleanOps

/// 系统维护页（参考 MacSai Maintenance）：安全任务可执行，root 任务仅展示。
@Observable
@MainActor
final class MaintenanceViewModel {
    private let service = MaintenanceService(logger: Logger(category: .general))

    private(set) var outcomes: [MaintenanceOutcome] = []
    private(set) var running: Set<String> = []
    private(set) var message: String?

    func run(_ task: MaintenanceTask) async {
        guard !running.contains(task.id) else { return }
        running.insert(task.id)
        defer { running.remove(task.id) }

        let outcome = await service.run(task)
        outcomes.removeAll { $0.task.id == task.id }
        outcomes.append(outcome)
        message = "\(task.title)：\(outcome.message)"
    }

    func runSafeTasks() async {
        for task in MaintenanceService.tasks where task.severity == .safe {
            await run(task)
        }
    }

    func outcome(for task: MaintenanceTask) -> MaintenanceOutcome? {
        outcomes.first { $0.task.id == task.id }
    }
}

/// 系统维护页。
struct MaintenanceView: View {
    @State private var model = MaintenanceViewModel()

    var body: some View {
        List {
            if let message = model.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("安全任务（无需提权）") {
                ForEach(MaintenanceService.tasks.filter { $0.severity == .safe }) { task in
                    taskRow(task)
                }
                Button("运行全部安全任务") {
                    Task { await model.runSafeTasks() }
                }
            }

            Section("高级任务（需要辅助程序，当前仅展示）") {
                ForEach(MaintenanceService.tasks.filter { $0.severity == .advanced }) { task in
                    taskRow(task)
                }
            }
        }
        .navigationTitle("系统维护")
    }

    private func taskRow(_ task: MaintenanceTask) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title).font(.headline)
                Text(task.detail).font(.caption).foregroundStyle(.secondary)
                if let outcome = model.outcome(for: task) {
                    Text(outcome.succeeded ? "已完成" : outcome.message)
                        .font(.caption2)
                        .foregroundStyle(outcome.succeeded ? .green : .orange)
                        .lineLimit(2)
                }
            }
            Spacer()
            if model.running.contains(task.id) {
                ProgressView().controlSize(.small)
            } else {
                Button("运行") {
                    Task { await model.run(task) }
                }
                .controlSize(.small)
                .disabled(task.requiresRoot)
            }
        }
        .padding(.vertical, 2)
    }
}