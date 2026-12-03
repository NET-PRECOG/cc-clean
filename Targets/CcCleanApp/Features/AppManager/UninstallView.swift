import SwiftUI
import AppKit
import CcCleanCore
import CcCleanFS
import CcCleanOps

/// 卸载流程 ViewModel（基线 11.3 ① 的 1~8 步）。
@Observable
@MainActor
final class UninstallPlanViewModel {

    private let store: DatabaseStore
    private let launchdStore: LaunchdStore
    private var engine: UninstallEngine?
    private var journal: OperationJournal?
    /// L4 关联状态数据源（launchd 登记项），供残留扫描归属匹配。
    private var launchdEntries: [LaunchdEntry] = []

    private(set) var apps: [AppRecord] = []
    private(set) var plan: UninstallPlan?
    private(set) var preflight: UninstallEngine.PreflightResult?
    private(set) var report: UninstallReport?
    private(set) var message: String?
    private(set) var isScanning = false
    private(set) var isExecuting = false
    private(set) var resolvingLastUsed = false
    private let lastUsedResolver = LastUsedDateResolver()
    private var hasResolvedLastUsed = false

    /// 勾选项（C4 逐项勾选；默认集 = exact 勾/probable 视风险/possible 与 high 不勾）
    var selected: Set<String> = []

    init(store: DatabaseStore = DatabaseStoreHolder.shared) {
        self.store = store
        self.launchdStore = LaunchdStore(store: store, logger: Logger(category: .uninstall))
        setup()
    }

    private func setup() {
        let residueScanner = ResidueScanner(
            templates: ResidueScanner.loadTemplates(
                from: Paths.sharedResources.appendingPathComponent("residue-paths.json")
            ),
            logger: Logger(category: .uninstall)
        )
        engine = UninstallEngine(
            residueScanner: residueScanner,
            receiptScanner: ReceiptScanner(logger: Logger(category: .uninstall)),
            store: store,
            logger: Logger(category: .uninstall)
        )
        journal = OperationJournalHolder.shared(store: store)
    }

    func loadApps() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        let repo = AppInventoryRepository(
            store: store, scanner: AppScanner(logger: Logger(category: .uninstall))
        )
        let cachedApps = await repo.loadCached()
        // 缓存为空（首次运行/数据库重建）时现场扫描（快速元数据阶段），避免“读不到本地应用”。
        apps = cachedApps.isEmpty ? await repo.refresh() : cachedApps
        // L4 数据源：优先读已落库登记项；首次为空时按应用台账现场扫描并落库。
        let cached = await launchdStore.entries()
        launchdEntries = cached.isEmpty
            ? await launchdStore.refresh(home: NSHomeDirectory(), knownBundles: apps)
            : cached
    }

    /// 按需补全最后使用时间（Spotlight），只查一次，不阻塞首屏。
    func resolveLastUsedIfNeeded() async {
        guard !resolvingLastUsed, !hasResolvedLastUsed else { return }
        guard apps.contains(where: { $0.lastUsedDate == nil }) else {
            hasResolvedLastUsed = true
            return
        }
        resolvingLastUsed = true
        defer { resolvingLastUsed = false }
        apps = await lastUsedResolver.resolve(apps)
        hasResolvedLastUsed = true
    }

    /// 系统应用判定（路径 / 保护标记 / Apple 标识）。系统应用只读，不进入卸载计划。
    static func isSystem(_ app: AppRecord) -> Bool {
        app.isProtected
            || app.bundlePath.hasPrefix("/System/")
            || app.bundleId.hasPrefix("com.apple.")
    }

    /// 步骤 1~3：预检 + 扫描残留 + 生成计划（不写盘）。
    func buildPlan(for app: AppRecord) async {
        guard !Self.isSystem(app) else { return }
        guard let engine, !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        report = nil
        message = nil
        preflight = await engine.preflight(target: app, allApps: apps)
        guard preflight?.allowed == true else {
            plan = nil
            message = "无法卸载：应用正在运行或受系统保护"
            return
        }
        let built = await engine.buildPlan(target: app, allApps: apps, launchdEntries: launchdEntries)
        plan = built
        // 用户选择不含系统级残留：默认勾选排除 L3（需 Helper 且不可撤销）。
        selected = Set(built.defaultSelected.filter { $0.layer != .l3System }.map(\.path))
    }

    /// 风险汇总（底部实时更新，基线 C4）。
    var riskSummary: (total: Int, bytes: Int64, highRisk: Int, systemLevel: Int) {
        let items = (plan?.items ?? []).filter { selected.contains($0.path) }
        return plan?.riskSummary(selected: items) ?? (0, 0, 0, 0)
    }

    var containsHighRisk: Bool {
        riskSummary.highRisk > 0
    }

    var selectedItems: [ResidueItem] {
        (plan?.items ?? []).filter { selected.contains($0.path) }
    }

    /// 步骤 5~7：确认 → 执行 → 报告。
    func execute() async {
        guard let engine, let plan, let journal, !isExecuting else { return }
        isExecuting = true
        defer { isExecuting = false }
        report = await engine.execute(plan: plan, selected: selectedItems, journal: journal)
    }

    /// 步骤 8：撤销（仅用户级项，基线 7.3 算法 10）。
    func undoLast() async {
        guard let journal, let report else { return }
        // 撤销必须用 commit 生成的事务 ID（journalResult.journalID）；
        // report.planID 是 uninstall_history 主键，与 operation_journal 无关，误用会导致撤销失效。
        _ = await journal.undo(report.journalResult.journalID)
        await engine?.markUndone(planID: report.planID)
    }

    func toggle(_ item: ResidueItem) {
        if selected.contains(item.path) {
            selected.remove(item.path)
        } else {
            selected.insert(item.path)
        }
    }
}

/// 卸载页：左侧图标 + 名称/版本；右侧最后打开日期 + 卸载按钮；系统应用在下方只读罗列。
/// 点击卸载同页弹出确认弹窗（分类勾选：本体/缓存/配置/偏好/日志/崩溃/会话/容器/启动项）。
struct UninstallView: View {

    @State private var model = UninstallPlanViewModel()
    @State private var unusedMonths = 0
    @State private var showConfirm = false

    private var userApps: [AppRecord] {
        model.apps.filter { !UninstallPlanViewModel.isSystem($0) }
    }

    private var systemApps: [AppRecord] {
        model.apps.filter { UninstallPlanViewModel.isSystem($0) }
    }

    private var unusedResult: UnusedAppScanner.Result? {
        guard unusedMonths > 0 else { return nil }
        return UnusedAppScanner.filter(userApps, olderThanMonths: unusedMonths)
    }

    private var displayUserApps: [AppRecord] {
        unusedResult?.apps ?? userApps
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    dateMenu
                    if model.resolvingLastUsed {
                        ProgressView().controlSize(.small)
                    }
                    Spacer()
                    Text("可卸载 \(displayUserApps.count) · 系统 \(systemApps.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await model.loadApps() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isScanning)
                }
            }
            if let message = model.message {
                Section {
                    Text(message).font(.caption).foregroundStyle(.orange)
                }
            }
            Section("可卸载") {
                if model.isScanning && model.apps.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在扫描应用…").foregroundStyle(.secondary)
                    }
                }
                ForEach(displayUserApps, id: \.bundleId) { app in
                    appRow(app, canUninstall: true)
                }
            }
            if !systemApps.isEmpty {
                Section("系统应用（不可卸载）") {
                    ForEach(systemApps, id: \.bundleId) { app in
                        appRow(app, canUninstall: false)
                    }
                }
            }
        }
        .listStyle(.inset)
        .navigationTitle("卸载")
        .task { await model.loadApps() }
        .sheet(isPresented: $showConfirm) {
            ConfirmUninstallSheet(model: model) { showConfirm = false }
        }
    }

    // MARK: - 日期下拉

    private var dateMenu: some View {
        Menu {
            Button("全部时间") { selectMonths(0) }
            Button("3 个月未使用") { selectMonths(3) }
            Button("6 个月未使用") { selectMonths(6) }
            Button("12 个月未使用") { selectMonths(12) }
        } label: {
            HStack(spacing: 4) {
                Text(dateLabel)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 12))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var dateLabel: String {
        switch unusedMonths {
        case 3: return "3 个月未使用"
        case 6: return "6 个月未使用"
        case 12: return "12 个月未使用"
        default: return "全部时间"
        }
    }

    private func selectMonths(_ months: Int) {
        unusedMonths = months
        if months > 0 {
            Task { await model.resolveLastUsedIfNeeded() }
        }
    }

    // MARK: - 行

    private func appRow(_ app: AppRecord, canUninstall: Bool) -> some View {
        HStack(spacing: 12) {
            AppIconView(path: app.bundlePath)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.displayName).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text("v\(app.shortVersion ?? "—")")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                Text(lastUsedText(app)).font(.caption2).foregroundStyle(.secondary)
                if canUninstall {
                    Button("卸载") { confirm(app) }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                } else {
                    Text("系统").font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func lastUsedText(_ app: AppRecord) -> String {
        if let date = app.lastUsedDate {
            return "最后打开 \(date.formatted(date: .abbreviated, time: .omitted))"
        }
        return "未记录打开"
    }

    private func confirm(_ app: AppRecord) {
        Task {
            await model.buildPlan(for: app)
            if model.plan != nil { showConfirm = true }
        }
    }
}

/// 应用图标（NSWorkspace 按需读取，避免列表卡顿）。
struct AppIconView: View {
    let path: String
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable()
            } else {
                RoundedRectangle(cornerRadius: 7).fill(.quaternary)
            }
        }
        .frame(width: 36, height: 36)
        .task { image = NSWorkspace.shared.icon(forFile: path) }
    }
}

/// 卸载确认弹窗：分类逐项勾选 + 底部红色确认（单击）。
struct ConfirmUninstallSheet: View {

    let model: UninstallPlanViewModel
    let onClose: () -> Void

    @State private var executing = false
    @State private var showResult = false

    private var visibleItems: [ResidueItem] {
        (model.plan?.items ?? []).filter { $0.layer != .l3System }
    }

    var body: some View {
        VStack(spacing: 0) {
            if showResult, let report = model.report {
                HStack {
                    Text("卸载结果").font(.headline)
                    Spacer()
                    Button("完成") { onClose() }.keyboardShortcut(.defaultAction)
                }
                .padding(14)
                Divider()
                ReportView(report: report, onUndo: { Task { await model.undoLast() } })
            } else if let plan = model.plan {
                header(plan)
                Divider()
                content(plan)
                Divider()
                footer
            } else {
                VStack(spacing: 14) {
                    Text(model.message ?? "无法生成卸载计划").font(.callout)
                    Button("关闭") { onClose() }
                }
                .padding(40)
            }
        }
        .frame(width: 600, height: 660)
    }

    private func header(_ plan: UninstallPlan) -> some View {
        HStack(spacing: 12) {
            AppIconView(path: plan.app.bundlePath)
            VStack(alignment: .leading, spacing: 3) {
                Text("卸载 \(plan.app.displayName)").font(.headline)
                Text("v\(plan.app.shortVersion ?? "—") · 计划 \(visibleItems.count) 项 · \(bytesText(totalBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("取消") { onClose() }
        }
        .padding(14)
    }

    private var totalBytes: Int64 {
        visibleItems.reduce(0) { $0 + $1.bytes }
    }

    private func content(_ plan: UninstallPlan) -> some View {
        List {
            ForEach(grouped()) { group in
                Section(group.title) {
                    ForEach(group.items) { item in
                        itemRow(item)
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    private var footer: some View {
        let summary = model.riskSummary
        return HStack(spacing: 12) {
            Text("已选 \(summary.total) 项 · \(bytesText(summary.bytes))")
                .font(.callout)
            if summary.highRisk > 0 {
                Text("高危 \(summary.highRisk) 项").font(.caption).foregroundStyle(.red)
            }
            Spacer()
            Button(executing ? "正在卸载…" : "确认卸载") {
                executing = true
                Task {
                    await model.execute()
                    executing = false
                    showResult = true
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(model.selectedItems.isEmpty || executing)
        }
        .padding(14)
        .background(.bar)
    }

    private func itemRow(_ item: ResidueItem) -> some View {
        Button { model.toggle(item) } label: {
            HStack(spacing: 10) {
                Image(systemName: model.selected.contains(item.path) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(model.selected.contains(item.path) ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.path)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.reason).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                if item.risk == .high {
                    Text("高危")
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.red.opacity(0.15), in: Capsule())
                }
                if !item.undoable {
                    Text("不可撤销").font(.caption2).foregroundStyle(.red)
                }
                Text(bytesText(item.bytes))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    private func bytesText(_ bytes: Int64) -> String {
        CCleanTheme.formatBytes(bytes)
    }

    // MARK: - 分类

    private enum Category: String, CaseIterable, Identifiable {
        case body, cache, config, preferences, logs, crash, savedState, containers, launchd, other

        var id: String { rawValue }
        var title: String {
            switch self {
            case .body: return "应用本体"
            case .cache: return "缓存"
            case .config: return "配置 / 数据"
            case .preferences: return "偏好设置"
            case .logs: return "应用日志"
            case .crash: return "崩溃报告"
            case .savedState: return "会话状态"
            case .containers: return "容器数据"
            case .launchd: return "启动项 / 登录项"
            case .other: return "其他残留"
            }
        }
    }

    private struct CategoryGroup: Identifiable {
        let id: String
        let title: String
        let items: [ResidueItem]
    }

    private func grouped() -> [CategoryGroup] {
        var map: [Category: [ResidueItem]] = [:]
        for item in visibleItems {
            map[category(for: item), default: []].append(item)
        }
        return Category.allCases.compactMap { category in
            guard let items = map[category], !items.isEmpty else { return nil }
            return CategoryGroup(id: category.rawValue, title: category.title, items: items)
        }
    }

    private func category(for item: ResidueItem) -> Category {
        if item.layer == .l1Body { return .body }
        if item.layer == .l4State { return .launchd }
        let path = item.path
        if path.contains("/Logs/DiagnosticReports/") { return .crash }
        if path.contains("/Caches/") || path.contains("/HTTPStorages/") || path.contains("/WebKit/") {
            return .cache
        }
        if path.contains("/Preferences/") { return .preferences }
        if path.contains("/Saved Application State/") { return .savedState }
        if path.contains("/Containers/") { return .containers }
        if path.contains("/Logs/") { return .logs }
        if path.contains("/Application Support/") || path.contains("/.config/") { return .config }
        return .other
    }
}

/// 高危确认按钮（保留组件；当前弹窗使用单击确认）。
struct HoldToConfirmButton: View {
    let label: String
    let disabled: Bool
    let action: () -> Void

    @State private var progress: CGFloat = 0
    @State private var holding = false

    var body: some View {
        if holding {
            progressView
        } else {
            Button {
                if !disabled { holding = true; animateHold() }
            } label: {
                Text(label)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.red)
            .disabled(disabled)
        }
    }

    private var progressView: some View {
        Button {} label: {
            Text("按住确认…")
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 8).fill(.red.opacity(0.15))
                            RoundedRectangle(cornerRadius: 8)
                                .fill(.red.opacity(0.55))
                                .frame(width: geo.size.width * progress)
                        }
                    }
                )
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .onLongPressGesture(minimumDuration: 1.5) {
            holding = false
            progress = 0
            action()
        } onPressingChanged: { pressing in
            if !pressing && progress < 1 {
                holding = false
                progress = 0
            }
        }
    }

    private func animateHold() {
        progress = 0.15
    }
}

/// 报告页（基线 11.3 ① 第 7~8 步：结果卡片 + 复检状态灯 + 撤销 + 导出）。
struct ReportView: View {
    let report: UninstallReport
    let onUndo: () -> Void

    @State private var exportText: String?

    var body: some View {
        VStack(spacing: 0) {
            List {
                Section("结果") {
                    LabeledContent("成功", value: "\(report.journalResult.succeededCount)")
                    LabeledContent("失败", value: "\(report.journalResult.failedCount)")
                    LabeledContent("模式", value: report.wasDryRun ? "演练" : "执行")
                }
                Section("四项复检") {
                    checkRow("进程清零", report.verification.processesCleared)
                    checkRow("launchd 无条目", report.verification.launchdCleared)
                    checkRow("路径已清除", report.verification.pathsCleared)
                    checkRow("凭据为空", report.verification.credentialsCleared)
                    Text(report.verification.allPassed ? "结论：已清理" : "结论：存在遗留项")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(report.verification.allPassed ? .green : .orange)
                }
                Section {
                    Button("撤销（仅用户级项）") { onUndo() }
                        .disabled(!report.journalResult.undoable)
                    Button("导出 Markdown 报告") { exportMarkdown() }
                }
            }
            .listStyle(.inset)
            if let exportText {
                ScrollView {
                    Text(exportText)
                        .font(.system(.caption2, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 180)
            }
        }
    }

    private func checkRow(_ label: String, _ ok: Bool) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(ok ? .green : .red)
            Text(label)
        }
    }

    private func exportMarkdown() {
        let md = report.exportMarkdown()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("uninstall-\(report.planID.uuidString.prefix(8)).md")
        try? report.exportMarkdown().data(using: .utf8)!.write(to: url, options: .atomic)
        exportText = "已导出：\(url.path)\n\n\(md)"
    }
}