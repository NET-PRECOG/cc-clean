import SwiftUI
import CcCleanCore
import CcCleanFS

/// Treemap 节点（保留真实路径，支持下钻）。
struct TreemapNode: Identifiable, Equatable {
    let id: String
    let name: String
    let path: String
    let bytes: Int64
    let isDirectory: Bool
}

/// 磁盘空间 ViewModel（F1 Treemap 空间构成 + Space Lens 下钻）。
@Observable
@MainActor
final class SpaceViewModel {

    private var index: FSIndex?

    private(set) var isIndexing = false
    private(set) var indexingProgress: (scanned: Int, path: String)?
    private(set) var nodes: [TreemapNode] = []
    private(set) var currentPath = ""
    private(set) var breadcrumb: [(name: String, path: String)] = []
    private(set) var totalUsedBytes: Int64 = 0
    private(set) var lastScanAt: Date?

    /// 索引根（用户主目录；全盘扫描需全盘访问权限，基线 6.4）
    private var scanRoot: String { NSHomeDirectory() }

    var currentDisplayName: String {
        currentPath == scanRoot ? "主目录" : (currentPath as NSString).lastPathComponent
    }

    // MARK: - 扫描

    func refresh() async {
        guard !isIndexing else { return }
        isIndexing = true
        defer { isIndexing = false }

        if index == nil {
            index = FSIndexFactory.make()
        }
        guard let index else { return }

        // 增量索引（性能基线：首次 < 90s / 增量 < 8s，基线 6.1）
        _ = await index.index(roots: [scanRoot], policy: IndexPolicy()) { scanned, path in
            Task { @MainActor in
                self.indexingProgress = (scanned, path)
            }
        }
        totalUsedBytes = await index.allocatedSize(of: scanRoot)

        currentPath = scanRoot
        breadcrumb = []
        await loadChildren(scanRoot)

        lastScanAt = Date()
        indexingProgress = nil
    }

    // MARK: - 下钻（Space Lens）

    /// 进入子目录：只重算当前层聚合，不重新全盘索引。
    func drillDown(_ node: TreemapNode) async {
        guard node.isDirectory, !node.path.isEmpty, node.path != currentPath else { return }
        breadcrumb.append((name: currentDisplayName, path: currentPath))
        currentPath = node.path
        await loadChildren(node.path)
    }

    /// 面包屑返回祖先目录。
    func navigate(to path: String) async {
        guard path != currentPath,
              let index = breadcrumb.firstIndex(where: { $0.path == path }) else { return }
        breadcrumb = Array(breadcrumb.prefix(index))
        currentPath = path
        await loadChildren(path)
    }

    /// 当前层聚合：depth=1，超过 12 项合并「其他」（其他不可下钻）。
    private func loadChildren(_ path: String) async {
        guard let index else { return }
        let aggregated = await index.aggregate(under: path, depth: 1)
        var items = aggregated.filter { $0.key != path }.map { key, bytes -> TreemapNode in
            let url = URL(fileURLWithPath: key)
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return TreemapNode(
                id: key, name: (key as NSString).lastPathComponent,
                path: key, bytes: bytes, isDirectory: isDirectory)
        }.sorted { $0.bytes > $1.bytes }

        if items.count > 12 {
            let others = items.dropFirst(12).reduce(Int64(0)) { $0 + $1.bytes }
            items = Array(items.prefix(12)) + [
                TreemapNode(id: "__other__", name: "其他", path: "", bytes: others, isDirectory: false),
            ]
        }
        nodes = items
    }
}

// MARK: - F1 Treemap 布局（slice-and-dice 简化：水平/垂直交替按比例分割）

struct TreemapRect: Identifiable {
    let id: String
    let name: String
    let bytes: Int64
    let rect: CGRect
}

enum TreemapLayout {
    /// 交替分割布局（数据端简化实现；F1 验收：下钻 5 层不卡由按需下钻承担）。
    static func layout(
        entries: [(name: String, bytes: Int64)], in rect: CGRect
    ) -> [TreemapRect] {
        let total = entries.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > 0, !entries.isEmpty else { return [] }

        var results: [TreemapRect] = []
        var remaining = rect
        var remainingBytes = total
        var horizontal = rect.width >= rect.height

        for (i, entry) in entries.enumerated() {
            let isLast = i == entries.count - 1
            let fraction = isLast
                ? 1.0
                : CGFloat(entry.bytes) / CGFloat(remainingBytes)
            let slice: CGRect
            if horizontal {
                let w = remaining.width * fraction
                slice = CGRect(x: remaining.minX, y: remaining.minY, width: w, height: remaining.height)
                remaining = CGRect(
                    x: remaining.minX + w, y: remaining.minY,
                    width: remaining.width - w, height: remaining.height)
            } else {
                let h = remaining.height * fraction
                slice = CGRect(x: remaining.minX, y: remaining.minY, width: remaining.width, height: h)
                remaining = CGRect(
                    x: remaining.minX, y: remaining.minY + h,
                    width: remaining.width, height: remaining.height - h)
            }
            results.append(TreemapRect(
                id: entry.name, name: entry.name, bytes: entry.bytes, rect: slice))
            remainingBytes -= entry.bytes
            horizontal.toggle()
        }
        return results
    }
}

/// 磁盘空间页（空间构成 Treemap + Space Lens 下钻）。
struct SpaceView: View {
    @State private var model = SpaceViewModel()

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.isIndexing {
                LoadingOverlay(
                    isLoading: true,
                    title: "正在扫描磁盘…",
                    detail: model.indexingProgress.map { "已扫描 \($0.scanned) 项 · \($0.path)" },
                    systemImage: "externaldrive.fill",
                    accent: .disk
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                treemapTab
            }
        }
        .navigationTitle("磁盘空间")
        .task { await model.refresh() }
    }

    private var header: some View {
        PageHeader(
            caption: "已用空间",
            title: CCleanTheme.formatBytes(model.totalUsedBytes),
            lastScanAt: model.lastScanAt
        ) {
            Button("刷新") { Task { await model.refresh() } }
        }
    }

    // MARK: - F1 Treemap

    private var treemapTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                breadcrumb

                if model.nodes.isEmpty {
                    Text("暂无数据，请刷新").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    treemapCanvas
                    nodeList
                }
            }
            .padding(12)
        }
    }

    private var breadcrumb: some View {
        HStack(spacing: 6) {
            ForEach(Array(model.breadcrumb.enumerated()), id: \.offset) { _, crumb in
                Button(crumb.name) {
                    Task { await model.navigate(to: crumb.path) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Text("›").foregroundStyle(.tertiary)
            }
            Text(model.currentDisplayName).fontWeight(.semibold)
        }
        .font(.caption)
    }

    private var treemapCanvas: some View {
        GeometryReader { geo in
            let rects = TreemapLayout.layout(
                entries: model.nodes.map { (name: $0.name, bytes: $0.bytes) },
                in: CGRect(origin: .zero, size: geo.size))
            Canvas { context, _ in
                for treemapRect in rects {
                    let node = model.nodes.first { $0.name == treemapRect.name }
                    let base = node?.isDirectory == true ? Color.accentColor : Color.blue
                    let path = Path(treemapRect.rect)
                    context.fill(path, with: .color(base.opacity(0.18)))
                    context.stroke(path, with: .color(.white.opacity(0.8)), lineWidth: 1.5)
                    if treemapRect.rect.width > 60, treemapRect.rect.height > 24 {
                        context.draw(
                            Text(treemapRect.name).font(.caption2),
                            in: treemapRect.rect.insetBy(dx: 4, dy: 4))
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { value in
                guard let hit = rects.first(where: { $0.rect.contains(value.location) }),
                      let node = model.nodes.first(where: {
                          $0.name == hit.name && $0.isDirectory
                      }) else { return }
                Task { await model.drillDown(node) }
            })
        }
        .frame(height: 240)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
    }

    private var nodeList: some View {
        ForEach(model.nodes) { node in
            Button {
                Task { await model.drillDown(node) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: node.isDirectory ? "folder.fill" : "doc.fill")
                        .foregroundStyle(node.isDirectory ? Color.accentColor : Color.secondary)
                    Text(node.name).lineLimit(1)
                    Spacer()
                    Text(CCleanTheme.formatBytes(node.bytes))
                        .monospacedDigit().foregroundStyle(.secondary)
                    if node.isDirectory {
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                }
                .font(.caption)
            }
            .buttonStyle(.plain)
            .disabled(!node.isDirectory)
        }
    }
}