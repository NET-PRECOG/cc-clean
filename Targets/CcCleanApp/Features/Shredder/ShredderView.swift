import SwiftUI
import AppKit
import CcCleanCore
import CcCleanOps

/// 文件粉碎页：覆写擦除普通文件（不可撤销）。
@Observable
@MainActor
final class ShredderViewModel {

    private let service = ShredderService(logger: Logger(category: .general))

    private(set) var targets: [ShredderService.Target] = []
    private(set) var isRunning = false
    private(set) var message: String?
    var mode: ShredderService.Mode = .standard

    func addFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "选择"
        guard panel.runModal() == .OK else { return }
        let paths = panel.urls.map(\.path)
        Task {
            let inspected = await service.inspect(paths)
            let existing = Set(targets.map(\.path))
            targets.append(contentsOf: inspected.filter { !existing.contains($0.path) })
        }
    }

    func remove(_ target: ShredderService.Target) {
        targets.removeAll { $0.id == target.id }
    }

    func shred(store: DatabaseStore) async {
        guard !targets.isEmpty, !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        let journal = OperationJournalHolder.shared(store: store)
        let result = await service.shred(targets, mode: mode, journal: journal)
        message = "粉碎完成：成功 \(result.succeeded.count) 项，失败 \(result.failed.count) 项"
        targets = await service.inspect(targets.map(\.path))   // 失败项保留，成功项已消失
    }
}

/// 文件粉碎页（覆盖删除不可撤销；SSD 物理擦除不保证）。
struct ShredderView: View {

    @State private var model = ShredderViewModel()

    var body: some View {
        List {
            if let message = model.message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }

            Section("文件（仅普通文件，目录请用清理/卸载）") {
                if model.targets.isEmpty {
                    Text("尚未选择文件").foregroundStyle(.secondary)
                }
                ForEach(model.targets) { target in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(target.name).font(.headline)
                            Text(target.path)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(CCleanTheme.formatBytes(target.bytes))
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        Button("移除") { model.remove(target) }
                            .controlSize(.small)
                    }
                }
                Button("选择文件…") { model.addFiles() }
            }

            Section("粉碎模式") {
                Picker("模式", selection: Binding(
                    get: { model.mode }, set: { model.mode = $0 })) {
                    ForEach(ShredderService.Mode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Text("覆写擦除不可撤销。SSD/APFS 的写时复制与磨损均衡不保证物理擦除，敏感数据请结合「全盘加密」。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Section {
                Button("粉碎选中文件（不可撤销）") {
                    Task { await model.shred(store: DatabaseStoreHolder.shared) }
                }
                .foregroundStyle(.red)
                .disabled(model.targets.isEmpty || model.isRunning)
            }
        }
        .navigationTitle("文件粉碎")
    }
}