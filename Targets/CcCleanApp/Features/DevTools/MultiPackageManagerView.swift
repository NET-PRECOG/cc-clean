import SwiftUI
import AppKit
import CcCleanCore
import CcCleanOps

/// 多包管理器页（D11 扩展）：状态/错误 + 全局包 + 包与管理器操作。
@Observable
@MainActor
final class MultiPackageManagerViewModel {

    private let inventoryService = PackageManagerService(logger: Logger(category: .general))
    private let operationService: PackageOperationService

    private(set) var statuses: [PackageManagerStatus] = []
    private(set) var packages: [GlobalPackage] = []
    private(set) var isRefreshing = false
    private(set) var isOperating = false
    private(set) var message: String?
    private(set) var lastScanAt: Date?
    private(set) var operationResult: PackageOperationResult?

    var searchText = ""
    var installKind: PackageManagerKind = .homebrew
    var installName = ""

    init() {
        operationService = PackageOperationService(
            inventoryProvider: inventoryService,
            logger: Logger(category: .general))
    }

    var grouped: [(manager: String, items: [GlobalPackage])] {
        let filtered = searchText.isEmpty ? packages : packages.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
                || $0.manager.localizedCaseInsensitiveContains(searchText)
        }
        let dict = Dictionary(grouping: filtered, by: \.manager)
        return dict.map { (manager: $0.key, items: $0.value.sorted { $0.name < $1.name }) }
            .sorted { $0.manager < $1.manager }
    }

    var installedManagers: [PackageManagerStatus] {
        statuses.filter(\.isInstalled)
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let inventory = await inventoryService.inventory()
        statuses = inventory.statuses
        packages = inventory.packages
        lastScanAt = Date()
        if installKind.isUnknownInstalled(in: statuses) {
            installKind = statuses.first(where: \.isInstalled)?.kind ?? .homebrew
        }
        let installed = inventory.statuses.filter(\.isInstalled).count
        message = installed == 0
            ? "未检测到任何包管理器"
            : (packages.isEmpty ? "已检测到 \(installed) 个管理器，但未读取到全局包" : nil)
    }

    // MARK: - 操作

    func install(_ kind: PackageManagerKind, package: String) async {
        await run { await self.operationService.install(kind, package: package) }
    }

    func update(_ kind: PackageManagerKind, package: String?) async {
        await run { await self.operationService.update(kind, package: package) }
    }

    func uninstall(_ kind: PackageManagerKind, package: String) async {
        await run { await self.operationService.uninstall(kind, package: package) }
    }

    func updateManager(_ kind: PackageManagerKind) async {
        await run { await self.operationService.updateManager(kind) }
    }

    func installManager(_ kind: PackageManagerKind) async {
        await run { await self.operationService.installManager(kind) }
    }

    func uninstallManager(_ kind: PackageManagerKind) async {
        await run { await self.operationService.uninstallManager(kind) }
    }

    func clearResult() {
        operationResult = nil
    }

    private func run(_ operation: @escaping () async -> PackageOperationResult) async {
        guard !isOperating else { return }
        isOperating = true
        defer { isOperating = false }
        operationResult = await operation()
        await refresh()
    }
}

private struct PendingAction: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let perform: @MainActor () async -> Void
}

struct MultiPackageManagerView: View {
    @State private var model = MultiPackageManagerViewModel()
    @State private var pending: PendingAction?

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(caption: "", title: "包管理器", lastScanAt: model.lastScanAt) {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(model.isRefreshing || model.isOperating)
            }

            List {
                installSection
                if let result = model.operationResult {
                    resultSection(result)
                }
                if let message = model.message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }

                Section("包管理器（\(model.installedManagers.count) 个已检测）") {
                    ForEach(model.statuses) { status in
                        managerRow(status)
                    }
                }

                ForEach(model.grouped, id: \.manager) { group in
                    if let kind = PackageManagerKind(rawValue: group.manager) {
                        Section {
                            ForEach(Array(group.items.enumerated()), id: \.offset) { _, pkg in
                                packageRow(kind: kind, pkg: pkg)
                            }
                        } header: {
                            HStack {
                                Text("\(group.manager)（\(group.items.count)）")
                                Spacer()
                                Button("全部更新") {
                                    requestUpdateAll(kind)
                                }
                                .controlSize(.mini)
                                .disabled(model.isOperating)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .overlay {
                if model.isOperating {
                    ProgressView("正在执行…")
                        .padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .searchable(text: $model.searchText, prompt: "搜索包名或管理器")
        .confirmationDialog(
            pending?.title ?? "",
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { action in
            Button("确认执行", role: .destructive) {
                let work = action.perform
                pending = nil
                Task { await work() }
            }
            Button("取消", role: .cancel) { pending = nil }
        } message: { action in
            Text(action.message)
        }
        .task { await model.refresh() }
    }

    // MARK: - 安装新包

    private var installSection: some View {
        Section("安装新包") {
            HStack(spacing: 8) {
                if model.installedManagers.isEmpty {
                    Text("没有可用的包管理器").font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker("", selection: $model.installKind) {
                        ForEach(model.installedManagers) { status in
                            Text(status.kind.displayName).tag(status.kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)
                }
                TextField("包名（如 wget / requests）", text: $model.installName)
                    .textFieldStyle(.roundedBorder)
                Button("安装") { requestInstall() }
                    .disabled(model.installName.trimmingCharacters(in: .whitespaces).isEmpty
                              || model.installedManagers.isEmpty || model.isOperating)
            }
        }
    }

    private func resultSection(_ result: PackageOperationResult) -> some View {
        Section("操作结果") {
            Text(result.message)
                .font(.callout)
                .foregroundStyle(result.succeeded ? Color.green : Color.orange)
            if let command = result.terminalCommand {
                Text(command)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
                Button("复制命令") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
            }
            Button("关闭") { model.clearResult() }
        }
    }

    // MARK: - 行

    private func managerRow(_ status: PackageManagerStatus) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(status.isInstalled ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 8, height: 8)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(status.kind.displayName).font(.callout.weight(.medium))
                    Text(priorityLabel(status.kind.priority))
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                if let version = status.version {
                    Text(version).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                if let error = status.error {
                    Text(errorText(error)).font(.caption2).foregroundStyle(.orange).lineLimit(2)
                }
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 5) {
                if status.isInstalled {
                    Text("\(status.packageCount) 包").font(.caption2).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Button("更新") { requestManagerUpdate(status.kind) }
                            .controlSize(.mini)
                        Button("卸载") { requestManagerUninstall(status.kind) }
                            .controlSize(.mini)
                            .foregroundStyle(.red)
                    }
                    .disabled(model.isOperating)
                } else {
                    Button("安装") { requestManagerInstall(status.kind) }
                        .controlSize(.mini)
                        .disabled(model.isOperating)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func packageRow(kind: PackageManagerKind, pkg: GlobalPackage) -> some View {
        HStack(spacing: 8) {
            Text(pkg.name).font(.callout)
            Spacer()
            Text(pkg.version ?? "--").font(.caption).foregroundStyle(.secondary)
            Button("更新") { requestUpdate(kind, pkg.name) }
                .controlSize(.mini)
                .disabled(model.isOperating)
            Button("卸载") { requestUninstall(kind, pkg.name) }
                .controlSize(.mini)
                .foregroundStyle(.red)
                .disabled(model.isOperating)
        }
        .padding(.vertical, 1)
    }

    // MARK: - 二次确认

    private func requestInstall() {
        let name = model.installName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let kind = model.installKind
        pending = PendingAction(
            title: "安装 \(name)",
            message: "将使用 \(kind.displayName) 安装 \(name)。确认后执行。"
        ) {
            await model.install(kind, package: name)
            model.installName = ""
        }
    }

    private func requestUpdate(_ kind: PackageManagerKind, _ name: String) {
        pending = PendingAction(
            title: "更新 \(name)",
            message: "将更新 \(kind.displayName) 包 \(name)。"
        ) { await model.update(kind, package: name) }
    }

    private func requestUninstall(_ kind: PackageManagerKind, _ name: String) {
        pending = PendingAction(
            title: "卸载 \(name)",
            message: "将卸载 \(kind.displayName) 包 \(name)。此操作不可撤销。"
        ) { await model.uninstall(kind, package: name) }
    }

    private func requestUpdateAll(_ kind: PackageManagerKind) {
        pending = PendingAction(
            title: "更新全部 \(kind.displayName) 包",
            message: "将尝试更新该管理器下的全部全局包；部分管理器不支持一键更新，会给出提示。"
        ) { await model.update(kind, package: nil) }
    }

    private func requestManagerUpdate(_ kind: PackageManagerKind) {
        pending = PendingAction(
            title: "更新 \(kind.displayName)",
            message: "将更新包管理器自身。"
        ) { await model.updateManager(kind) }
    }

    private func requestManagerUninstall(_ kind: PackageManagerKind) {
        pending = PendingAction(
            title: "卸载 \(kind.displayName)",
            message: "前置要求：其管理的包必须已全部卸载，否则会被阻断。卸载将给出官方卸载与清理缓存命令。"
        ) { await model.uninstallManager(kind) }
    }

    private func requestManagerInstall(_ kind: PackageManagerKind) {
        pending = PendingAction(
            title: "安装 \(kind.displayName)",
            message: "需要官方安装脚本/终端权限；确认后生成可复制的命令。"
        ) { await model.installManager(kind) }
    }

    // MARK: - 文案

    private func priorityLabel(_ priority: Int) -> String {
        switch priority {
        case 0: return "P0"
        case 1: return "P1"
        default: return "P2"
        }
    }

    private func errorText(_ error: PackageError) -> String {
        if let digest = error.stderrDigest, !digest.isEmpty {
            return "\(error.message)：\(digest)"
        }
        return error.message
    }
}

private extension PackageManagerKind {
    func isUnknownInstalled(in statuses: [PackageManagerStatus]) -> Bool {
        !statuses.contains { $0.kind == self && $0.isInstalled }
    }
}