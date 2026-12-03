import SwiftUI
import CcCleanCore
import CcCleanFS

private struct FeatureCard: Identifiable {
    var id: String { title }
    let title: String
    let icon: String
    let accent: CCleanTheme.Accent
    let destination: AnyView
}

/// 主界面：左侧分组菜单 + 右侧选中功能页（单窗口左右分栏）。
struct HomeView: View {

    @Environment(CapabilityViewModel.self) private var capability

    /// 当前选中（"概览" = 初始摘要页，避免启动即触发扫描）。
    @State private var selected = "概览"
    @State private var diskUsedText = "—"
    /// 实际渲染的功能页（切换防抖后更新；同一时刻只渲染一个页面，避免多页叠加卡死）。
    @State private var rendered = "概览"
    @State private var switchTask: Task<Void, Never>?

    private var groups: [(title: String, items: [FeatureCard])] { [
        ("清理", [
            FeatureCard(title: "一键清理", icon: "sparkle.magnifyingglass", accent: .scan, destination: AnyView(SmartScanView())),
            FeatureCard(title: "应用卸载", icon: "trash.fill", accent: .app, destination: AnyView(UninstallView())),
            FeatureCard(title: "更新中心", icon: "arrow.triangle.2.circlepath", accent: .packages, destination: AnyView(UpdateCenterView())),
            FeatureCard(title: "系统维护", icon: "wrench.and.screwdriver.fill", accent: .maintenance, destination: AnyView(MaintenanceView())),
        ]),
        ("空间", [
            FeatureCard(title: "磁盘空间", icon: "externaldrive.fill", accent: .disk, destination: AnyView(SpaceView())),
            FeatureCard(title: "大文件", icon: "doc.text.fill", accent: .largeFile, destination: AnyView(LargeFilesView())),
            FeatureCard(title: "重复文件", icon: "doc.on.doc.fill", accent: .duplicate, destination: AnyView(DuplicateFilesView())),
            FeatureCard(title: "文件粉碎", icon: "trash.slash.fill", accent: .shredder, destination: AnyView(ShredderView())),
        ]),
        ("工具", [
            FeatureCard(title: "启动与扩展", icon: "paperplane.fill", accent: .loginItem, destination: AnyView(StartupItemsView())),
            FeatureCard(title: "包管理器", icon: "shippingbox.fill", accent: .packages, destination: AnyView(MultiPackageManagerView())),
            FeatureCard(title: "开发环境", icon: "hammer.fill", accent: .devTools, destination: AnyView(DevToolsView())),
        ]),
        ("系统", [
            FeatureCard(title: "隐私与安全", icon: "hand.raised.fill", accent: .privacy, destination: AnyView(SecurityView())),
            FeatureCard(title: "设置", icon: "gearshape.fill", accent: .inventory, destination: AnyView(SettingsView())),
        ]),
    ] }

    private var allCards: [FeatureCard] { groups.flatMap(\.items) }

    var body: some View {
        HStack(spacing: 12) {
            sidebar
                .frame(width: 204)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
                )
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scrollContentBackground(.hidden)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .padding(12)
        .frame(minWidth: 900, minHeight: 620)
        .background(GlassWindowBackground().ignoresSafeArea())
        .modifier(GlassWindowSetup())
        .preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: .openSmartScan)) { _ in
            selected = "一键清理"
        }
        .task {
            await refreshDisk()
            await prewarmApps()
        }
    }

    // MARK: - 左侧菜单

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("CcClean").font(.system(size: 18, weight: .bold))
                Text("本地处理 · 无云 · 无遥测")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 32)
            .padding(.bottom, 10)

            if capability.missingCount > 0 {
                Button {
                    Task { await capability.requestFirstMissing() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.yellow)
                        Text("缺 \(capability.missingCount) 项权限")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }

            Divider().opacity(0.2).padding(.vertical, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    SidebarItem(
                        icon: "square.grid.2x2.fill", title: "概览",
                        accent: .inventory, selected: selected == "概览"
                    ) { selected = "概览" }

                    ForEach(groups, id: \.title) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.title)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary.opacity(0.7))
                                .padding(.horizontal, 10)
                                .padding(.bottom, 2)
                            ForEach(group.items) { card in
                                SidebarItem(
                                    icon: card.icon, title: card.title, accent: card.accent,
                                    selected: selected == card.id
                                ) { selected = card.id }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
        }

    }

    // MARK: - 右侧内容

    /// 单页条件渲染：只渲染当前停留页；切换防抖避免快速连点时依次创建并扫描所有中间页。
    private var content: some View {
        Group {
            if rendered == "概览" {
                overviewPane
            } else if let card = allCards.first(where: { $0.id == rendered }) {
                card.destination
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                overviewPane
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: selected) { _, newValue in
            switchTask?.cancel()
            switchTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                rendered = newValue
            }
        }
    }

    private var overviewPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("概览").font(.system(size: 24, weight: .bold))
                Text("从左侧选择功能开始使用")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                overviewCard(
                    icon: "internaldrive.fill", title: "磁盘已用",
                    value: diskUsedText, accent: .disk)
                overviewCard(
                    icon: "checkmark.shield.fill", title: "权限状态",
                    value: capability.missingCount == 0 ? "就绪" : "缺 \(capability.missingCount) 项",
                    accent: .privacy)
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func overviewCard(
        icon: String, title: String, value: String, accent: CCleanTheme.Accent
    ) -> some View {
        HStack(spacing: 12) {
            AccentBadge(systemImage: icon, accent: accent, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(GlassPanelBackground())
    }

    /// 启动后台预热应用台账（快速元数据扫描 0.03s 级），仅缓存为空时执行。
    private func prewarmApps() async {
        let repo = AppInventoryRepository(
            store: DatabaseStoreHolder.shared,
            scanner: AppScanner(logger: Logger(category: .scan)))
        if await repo.loadCached().isEmpty {
            _ = await repo.refresh()
        }
    }

    private func refreshDisk() async {
        do {
            let values = try URL(fileURLWithPath: "/")
                .resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
            let total = Int64(values.volumeTotalCapacity ?? 0)
            let free = Int64(values.volumeAvailableCapacity ?? 0)
            guard total > 0 else { return }
            let used = max(total - free, 0)
            let fraction = Int(used * 100 / total)
            let usedText = CCleanTheme.formatBytes(used, style: .decimal)
            let totalText = CCleanTheme.formatBytes(total, style: .decimal)
            diskUsedText = "\(fraction)% · \(usedText) / \(totalText)"
        } catch {
            // 保持占位（不伪造）
        }
    }
}

/// 侧边栏菜单项（选中高亮 + hover 微亮）。
private struct SidebarItem: View {
    let icon: String
    let title: String
    let accent: CCleanTheme.Accent
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(selected ? Color.white : accent.top)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        selected
                            ? Color.white.opacity(0.14)
                            : Color.white.opacity(hovering ? 0.06 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}