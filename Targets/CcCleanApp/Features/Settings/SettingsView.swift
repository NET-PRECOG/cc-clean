import SwiftUI
import AppKit
import CcCleanCore
import CcCleanFS
import CcCleanOps
import CcCleanMetrics
import CcCleanPrivileged

/// 设置页骨架（基线 6.4 要点 6：能力总览卡——6 项，状态灯 + 一键引导，
/// 让用户在出问题前就知道缺什么）。
struct SettingsView: View {

    @Environment(CapabilityViewModel.self) private var capability

    var body: some View {
        Form {
            Section("权限能力") {
                ForEach(Capability.allCases, id: \.self) { capability in
                    CapabilityRow(capability: capability)
                }
            }
            HelperInstallSection()
            Section("关于") {
                LabeledContent("版本", value: "0.1.0 (S0)")
                LabeledContent("数据目录", value: Paths.appSupport.path)
                if let probedAt = capability.lastProbedAt {
                    LabeledContent("上次探测", value: probedAt.formatted(date: .abbreviated, time: .standard))
                }
                Button("重新探测") {
                    Task { await capability.refresh(force: true) }
                }
            }
            AutomaticCleanSection()
            LogSection()
            Section("诊断") {
                Button("导出诊断包") {
                    Task { await exportDiagnostics() }
                }
                Text("诊断包含日志、版本与能力状态，路径已脱敏；发送前内容可见。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("设置")
        .frame(width: 520)
        .glassContainerBackground()   // CleanUp 同款：窗口容器底清空（macOS 15+）
        // CleanUp 同款玻璃窗口：隐藏 Form 系统底色，露出毛玻璃；窗口透明 + 强制暗色
        .scrollContentBackground(.hidden)
        .background(GlassWindowBackground())
        .modifier(GlassWindowSetup())
        .preferredColorScheme(.dark)
        .task { await capability.refresh() }
    }

    private func exportDiagnostics() async {
        let exporter = DiagnosticExporter()
        let context = DiagnosticContext(
            appVersion: "0.1.0",
            moduleVersions: [
                "core": CcCleanCoreInfo.version,
                "fs": CcCleanFSInfo.version,
                "ops": CcCleanOpsInfo.version,
                "metrics": CcCleanMetricsInfo.version,
                "privileged": CcCleanPrivilegedInfo.version,
            ],
            capabilityStates: Dictionary(
                uniqueKeysWithValues: Capability.allCases.map {
                    ($0.rawValue, String(describing: capability.status(for: $0)))
                }
            ),
            ruleVersion: "bundled-2026-11-26"
        )
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "cclean-diagnostics.json"
        if panel.runModal() == .OK, let url = panel.url {
            try? exporter.export(to: url, context: context, minLevel: .info)
        }
    }
}

/// 定时自动清理开关（G6 接线；默认关闭，高危项永不自动清理）。
struct AutomaticCleanSection: View {
    @State private var cleaner: AutomaticCleaner?
    @State private var enabled = false
    @State private var lastRun: String?

    var body: some View {
        Section("自动清理") {
            Toggle("每日自动清理低风险垃圾", isOn: Binding(
                get: { enabled },
                set: { newValue in
                    enabled = newValue
                    Task { await apply(newValue) }
                }))
            Text("默认关闭。仅清理低风险且默认勾选的规则项；高危项永不自动清理；连续失败 2 次自动暂停。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let lastRun {
                Text(lastRun).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task { await prepare() }
    }

    private func prepare() async {
        guard cleaner == nil else { return }
        let instance = await AutomaticCleanHolder.shared(store: DatabaseStoreHolder.shared)
        cleaner = instance
        enabled = await instance.isEnabled
    }

    private func apply(_ on: Bool) async {
        guard let cleaner else { return }
        if on {
            await cleaner.enable()
        } else {
            await cleaner.disable()
        }
    }
}

/// 单项能力行：状态灯 + 名称 + 降级说明 + 引导按钮。
/// 辅助程序安装/卸载（SMAppService.daemon；需 App 与 Helper 同一有效 Team 签名）。
/// 文件日志设置：保留天数 + 打开日志目录（调试卡死/异常）。
struct LogSection: View {
    @State private var days = FileLogSink.shared.currentRetentionDays
    private let options = [3, 7, 14, 30]

    var body: some View {
        Section("日志") {
            Picker("保留天数", selection: $days) {
                ForEach(options, id: \.self) { value in
                    Text("\(value) 天").tag(value)
                }
            }
            .onChange(of: days) { _, newValue in
                FileLogSink.shared.setRetention(days: newValue)
            }
            Text(FileLogSink.shared.logDirectory.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Button("打开日志目录") {
                NSWorkspace.shared.open(FileLogSink.shared.logDirectory)
            }
            Text("日志已脱敏（家目录/用户名替换为 <user>）；卡死或异常时把当日日志发我。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct HelperInstallSection: View {
    @State private var statusText = HelperInstaller.statusText()
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        Section("辅助程序（特权操作）") {
            HStack {
                Text(statusText)
                Spacer()
                if HelperInstaller.isEnabled {
                    Button("卸载") { Task { await uninstall() } }
                        .disabled(busy)
                } else {
                    Button("安装") { Task { await install() } }
                        .disabled(busy)
                }
            }
            Text("用于 TCC 逐服务重置、系统级卸载与高级维护。安装后需在「系统设置 › 通用 › 登录项与扩展」批准。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let message {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
            if busy {
                ProgressView().controlSize(.small)
            }
        }
        .task { refreshStatus() }
    }

    private func refreshStatus() {
        statusText = HelperInstaller.statusText()
    }

    private func install() async {
        busy = true
        defer { busy = false }
        do {
            try HelperInstaller.register()
            message = "已提交注册；若状态为「待批准」，请到系统设置批准"
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
        refreshStatus()
    }

    private func uninstall() async {
        busy = true
        defer { busy = false }
        do {
            try await HelperInstaller.unregister()
            message = "已卸载辅助程序"
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
        refreshStatus()
    }
}

struct CapabilityRow: View {

    let capability: Capability
    @Environment(CapabilityViewModel.self) private var capabilityModel

    private var title: String {
        switch capability {
        case .fullDiskAccess: return "全盘访问"
        case .privilegedHelper: return "辅助程序（特权操作）"
        case .automation: return "自动化（Apple Events）"
        case .accessibility: return "辅助功能"
        case .notification: return "通知"
        case .networkExtension: return "网络扩展"
        }
    }

    private var lightColor: Color {
        switch capabilityModel.status(for: capability) {
        case .granted: return .green
        case .denied: return .red
        case .notDetermined: return .yellow
        case .unsupported: return .gray
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(lightColor)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                Text(capabilityModel.degradationText(for: capability))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if CapabilityGate.guideURL(for: capability) != nil {
                Button("去授权") {
                    Task { await capabilityModel.request(capability) }
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }
}