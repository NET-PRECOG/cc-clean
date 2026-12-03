import SwiftUI

/// 视觉主题（参考 CleanUp 设计语言：3D 玻璃拟态 + 每功能一色相渐变 + squircle 徽章 +
/// 顶部磁盘总览 + 功能卡片网格首页）。
/// 插画不复制原应用资源，以渐变 squircle 徽章 + 白色 SF Symbol 浮雕实现同风格。
enum CCleanTheme {

    /// 功能色相（亮部 → 暗部同 hue 双段渐变，亮部 ~80% lightness、暗部 ~35%）。
    struct Accent {
        let top: Color
        let bottom: Color

        var gradient: LinearGradient {
            LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    // 功能色映射（对齐 CleanUp：粉=扫描、绿=磁盘、蓝=应用、品红=隐私、橙=大文件…）
    // 色相常量挂 Accent 类型上（卡片字面量可用 `.app` 简写）；尺寸常量挂 CCleanTheme 上
    /// 徽章尺寸 / 圆角 / 网格间距（对齐视觉分析规格：圆角 20、间距 16、页边距 24）。
    static let badgeSize: CGFloat = 60
    static let badgeCornerRadius: CGFloat = 18
    static let cardCornerRadius: CGFloat = 20

    /// 字节格式化（0 显示 "0 KB"——ByteCountFormatter 会输出英文 "Zero KB"）。
    /// countStyle 按场景选择：文件体积 .file / 磁盘容量 .decimal / 内存网速 .memory。
    static func formatBytes(
        _ bytes: Int64, style: ByteCountFormatter.CountStyle = .file
    ) -> String {
        guard bytes > 0 else { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: style)
    }
}

extension CCleanTheme.Accent {
    static let scan       = Self(top: Color(hex: "F472B6"), bottom: Color(hex: "DB2777"))  // 智能扫描·粉
    static let disk       = Self(top: Color(hex: "4ADE80"), bottom: Color(hex: "15803D"))  // 磁盘·绿
    static let app        = Self(top: Color(hex: "60A5FA"), bottom: Color(hex: "1D4ED8"))  // 应用/卸载·蓝
    static let privacy    = Self(top: Color(hex: "F472B6"), bottom: Color(hex: "A21CAF"))  // 隐私·品红
    static let loginItem  = Self(top: Color(hex: "EC4899"), bottom: Color(hex: "9D174D"))  // 登录项·玫粉

    static let devTools   = Self(top: Color(hex: "FB923C"), bottom: Color(hex: "C2410C"))  // 开发·橙
    static let packages   = Self(top: Color(hex: "818CF8"), bottom: Color(hex: "3730A3"))  // 多包·靛
    static let fileTree   = Self(top: Color(hex: "34D399"), bottom: Color(hex: "065F46"))  // 文件树·青绿
    static let inventory  = Self(top: Color(hex: "64748B"), bottom: Color(hex: "1E293B"))  // 清单·石板灰蓝
    static let largeFile  = Self(top: Color(hex: "FBBF24"), bottom: Color(hex: "B45309"))  // 大文件·琥珀
    static let duplicate  = Self(top: Color(hex: "2DD4BF"), bottom: Color(hex: "0F766E"))  // 重复文件·青绿
    static let maintenance = Self(top: Color(hex: "38BDF8"), bottom: Color(hex: "0369A1"))  // 系统维护·天蓝
    static let shredder   = Self(top: Color(hex: "F87171"), bottom: Color(hex: "991B1B"))  // 文件粉碎·红
}

/// Color hex 初始化（设计规格色值）。
extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        let sanitized = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        Scanner(string: sanitized).scanHexInt64(&value)
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}

/// 渐变 squircle 徽章（3D 玻璃拟态风格：同 hue 双段渐变 + 白色 SF Symbol 浮雕 + 顶部高光）。
struct AccentBadge: View {
    let systemImage: String
    let accent: CCleanTheme.Accent
    var size: CGFloat = CCleanTheme.badgeSize

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(accent.gradient)
            // 顶部高光（顶部 45° 主光的 Fresnel 亮边模拟）
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(
                    LinearGradient(colors: [.white.opacity(0.35), .clear],
                                   startPoint: .top, endPoint: .center)
                )
            Image(systemName: systemImage)
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(.white.opacity(0.95))
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        }
        .frame(width: size, height: size)
        .shadow(color: accent.bottom.opacity(0.35), radius: 10, y: 4)
    }
}

/// 功能列表行（首页玻璃卡片模式：玻璃卡片底 + 徽章 + 标题/描述 + 右侧箭头；
/// hover 特效：上浮 + 阴影加深 + 高光描边提亮 + 箭头右移，spring 回弹）。
struct FeatureRowView: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let accent: CCleanTheme.Accent
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            AccentBadge(systemImage: systemImage, accent: accent, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hovering ? Color.secondary.opacity(1) : Color.secondary.opacity(0.4))
                .offset(x: hovering ? 3 : 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            // 卡片底与外层列表框/窗口框同款玻璃（NSVisualEffectView .sidebar withinWindow）
            GlassPanelBackground()
                .shadow(
                    color: .black.opacity(hovering ? 0.16 : 0.06),
                    radius: hovering ? 12 : 4,
                    y: hovering ? 5 : 2)
                .overlay(
                    // hover 高光描边（顶部偏亮的渐变描边，随 hover 提亮）
                    RoundedRectangle(cornerRadius: CCleanTheme.cardCornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(hovering ? 0.55 : 0.12),
                                         .white.opacity(hovering ? 0.15 : 0.04)],
                                startPoint: .top, endPoint: .bottom),
                            lineWidth: 1)
                )
        )
        .scaleEffect(hovering ? 1.015 : 1)
        .offset(y: hovering ? -2 : 0)
        .animation(.spring(response: 0.28, dampingFraction: 0.75), value: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
/// 功能页统一页头：caption 小标题 + title2 加粗主值 + 尾部动作区（扫描时间/按钮等）。
/// 各功能页 header 的公共骨架，消除逐页重复的布局样板。
struct PageHeader<Trailing: View>: View {
    let caption: String
    let title: String
    /// 最近扫描时间（nil 不显示；格式「扫描 日期 时间」）。
    var lastScanAt: Date? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if !caption.isEmpty {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
                Text(title).font(.title2.bold())
            }
            Spacer()
            if let lastScanAt {
                Text("扫描 \(lastScanAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            trailing()
        }
        .padding(12)
        .background(.bar)
    }
}

/// 统一加载遮罩：扫描/加载中显示动画层（渐变徽章旋转 + 标题 + 可选进度副标题），
/// 完毕自动消失展示内容页面。各功能页以 `.overlay(LoadingOverlay(...))` 或分支模式接入。
struct LoadingOverlay: View {
    let isLoading: Bool
    var title: String = "正在加载…"
    /// 进度副标题（如「已扫描 N 项 · 路径」）。
    var detail: String? = nil
    /// 徽章图标（默认扫描镜，可换 folder/trash 等贴语义）。
    var systemImage: String = "sparkle.magnifyingglass"
    var accent: CCleanTheme.Accent = .scan
    @State private var spinning = false

    var body: some View {
        ZStack {
            if isLoading {
                RoundedRectangle(cornerRadius: CCleanTheme.cardCornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                VStack(spacing: 18) {
                    AccentBadge(systemImage: systemImage, accent: accent, size: 64)
                        .rotationEffect(.degrees(spinning ? 360 : 0))
                        .animation(
                            .linear(duration: 1.8).repeatForever(autoreverses: false),
                            value: spinning
                        )
                        .onAppear { spinning = true }
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                    if let detail {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    ProgressView()
                        .controlSize(.regular)
                }
                .padding(40)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isLoading)
        .allowsHitTesting(isLoading)   // 加载中拦截交互，完毕放行
    }
}
