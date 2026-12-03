import SwiftUI
import AppKit
import CcCleanCore
import CcCleanFS
import CcCleanOps

/// 更新中心 ViewModel（接线 B1 版本检测 + B3 分派 + B5 快照）：
/// 检测可更新应用，按来源分派动作（App Store / brew / 内置 updater / 下载页）。
@Observable
@MainActor
final class UpdateCenterViewModel {

    struct UpdateRow: Identifiable {
        var id: String { app.bundleId }
        let app: AppRecord
        let probe: VersionProbe
        let result: VersionCheckResult
    }

    private let store: DatabaseStore
    private let resolver: VersionResolver
    private let dispatcher: UpdateDispatcher
    private let journal: OperationJournal

    private(set) var rows: [UpdateRow] = []
    private(set) var isScanning = false
    private(set) var message: String?
    private(set) var lastScanAt: Date?

    init(store: DatabaseStore = DatabaseStoreHolder.shared) {
        self.store = store
        let excludedURL = Paths.sharedResources.appendingPathComponent("excluded-apps.plist")
        let excluded = FileManager.default.fileExists(atPath: excludedURL.path)
            ? ExcludedApps.load(from: excludedURL) : .empty
        self.resolver = VersionResolver(
            providers: VersionResolver.defaultProviders(),
            excluded: excluded,
            store: store,
            logger: Logger(category: .network))
        self.dispatcher = UpdateDispatcher(snapshots: SnapshotService())
        self.journal = OperationJournalHolder.shared(store: store)
    }

    /// 检测：读应用台账 → 生成 probe → 并发检测 → 仅保留确实可更新项。
    func detect() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        message = nil

        let repo = AppInventoryRepository(
            store: store, scanner: AppScanner(logger: Logger(category: .network)))
        var apps = await repo.loadCached().filter { !$0.isProtected }
        if apps.isEmpty {
            apps = await repo.refresh().filter { !$0.isProtected }
        }

        let probes = apps.map { app in
            VersionProbe(
                bundleId: app.bundleId, bundlePath: app.bundlePath,
                shortVersion: app.shortVersion,
                sparkleFeedURL: Self.sparkleFeedURL(app.bundlePath))
        }
        let results = await resolver.checkAll(probes)
        let byId: [String: VersionCheckResult] = Dictionary(
            results.map { ($0.bundleId, $0) }, uniquingKeysWith: { _, new in new })
        let appById: [String: AppRecord] = Dictionary(
            apps.map { ($0.bundleId, $0) }, uniquingKeysWith: { _, new in new })

        rows = probes.compactMap { probe -> UpdateRow? in
            guard let result = byId[probe.bundleId],
                  let app = appById[probe.bundleId],
                  VersionResolver.isOutdated(probe: probe, result: result) == true else { return nil }
            return UpdateRow(app: app, probe: probe, result: result)
        }.sorted {
            $0.app.displayName.localizedCaseInsensitiveCompare($1.app.displayName) == .orderedAscending
        }

        lastScanAt = Date()
        message = rows.isEmpty ? "已是最新版本" : "发现 \(rows.count) 个可更新应用"
    }

    /// 单项更新：生成分派计划并执行打开类动作（brew 升级待执行器接入）。
    func update(_ row: UpdateRow) async {
        let outcomes = await dispatcher.runQueue(
            [(probe: row.probe, result: row.result)], journal: journal)
        guard let outcome = outcomes.first else { return }
        perform(outcome.action)
        message = outcome.message
        rows.removeAll { $0.id == row.id }
    }

    private func perform(_ action: UpdateDispatchPlan.Action) {
        switch action {
        case .openMacAppStore(let url), .openDownloadPage(let url):
            if let target = URL(string: url) { NSWorkspace.shared.open(target) }
        case .openAppInUpdater(let path):
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        case .brewUpgrade, .unavailable:
            break   // brew 升级待 BrewService 执行器接入；unavailable 无动作
        }
    }

    private static func sparkleFeedURL(_ bundlePath: String) -> String? {
        Bundle(path: bundlePath)?.infoDictionary?["SUFeedURL"] as? String
    }

    func sourceLabel(_ source: VersionSource) -> String {
        switch source {
        case .appStore: return "App Store"
        case .sparkle: return "Sparkle"
        case .homebrewCask: return "Homebrew"
        case .domesticFeed: return "官网"
        case .none: return "未知"
        }
    }
}

/// 更新中心页（B1/B3 接线）。
struct UpdateCenterView: View {

    @State private var model = UpdateCenterViewModel()
    @State private var updating: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(
                caption: "", title: "可更新应用", lastScanAt: model.lastScanAt
            ) {
                Button {
                    Task { await model.detect() }
                } label: {
                    Label("重新检测", systemImage: "arrow.clockwise")
                }
                .disabled(model.isScanning)
            }

            if let message = model.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }

            List(model.rows) { row in
                rowView(row)
            }
            .listStyle(.inset)
        }
        .overlay(LoadingOverlay(
            isLoading: model.isScanning,
            title: "正在检测应用更新…",
            systemImage: "arrow.triangle.2.circlepath",
            accent: .app))

        .task {
            if model.rows.isEmpty { await model.detect() }
        }
    }

    private func rowView(_ row: UpdateCenterViewModel.UpdateRow) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.app.displayName).font(.headline)
                HStack(spacing: 6) {
                    Text("\(row.probe.shortVersion ?? "—") → \(row.result.latest ?? "—")")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(model.sourceLabel(row.result.source))
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                    if row.result.confidence == .probable {
                        Text("可能").font(.caption2).foregroundStyle(.orange)
                    }
                }
            }
            Spacer()
            if updating.contains(row.id) {
                ProgressView().controlSize(.small)
            } else {
                Button("更新") { update(row) }
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private func update(_ row: UpdateCenterViewModel.UpdateRow) {
        updating.insert(row.id)
        Task {
            await model.update(row)
            updating.remove(row.id)
        }
    }
}