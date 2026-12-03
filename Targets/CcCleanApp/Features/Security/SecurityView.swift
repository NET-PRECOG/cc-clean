import SwiftUI
import CcCleanCore
import CcCleanFS
import CcCleanOps
import CcCleanPrivileged

/// 安全与隐私页（I 组，基线 7.7）：I1 恶意软件/可疑签名 / I3 TCC 总览 / I6 代理防火墙 / I7 敏感文件 / I2 隐私痕迹。
@Observable
@MainActor
final class SecurityViewModel {
    private let suite = SecuritySuite(
        appEnvironment: SystemAppEnvironment(), logger: Logger(category: .scan))
    private let scanner = AppScanner(logger: Logger(category: .scan))
    // I7：内置规则驱动（与 JunkPreview 同源）
    private let engine = RuleEngine(protected: .builtin, logger: Logger(category: .scan))
    private let browserPrivacy = BrowserPrivacyService(logger: Logger(category: .scan))
    private let browserExtensionScanner = BrowserExtensionScanner(logger: Logger(category: .scan))
    private let tccHelper = XPCHelperClient()
    private let wifiScanner = WifiNetworkScanner()

    /// 最近一次扫描的应用台账与签名缓存（恶意软件扫描复用，避免重复扫描）。
    private var cachedRecords: [AppRecord] = []
    private var cachedSignatures: [String: (teamId: String?, isAdHoc: Bool)] = [:]

    private(set) var suspiciousApps: [SecuritySuite.SuspiciousApp] = []
    private(set) var tccEntries: [SecuritySuite.TCCEntry]?
    private(set) var networkStatus: SecuritySuite.NetworkSecurityStatus?
    private(set) var sensitiveFindings: [SecurityFinding] = []
    private(set) var privacyTargets: [SecuritySuite.PrivacyTarget] = []
    private(set) var browserProfiles: [BrowserProfile] = []
    private(set) var browserExtensionsList: [BrowserExtension] = []
    private(set) var wifiNetworks: [WifiNetwork] = []
    private(set) var malwareReport: MalwareScanReport?
    private(set) var scanningMalware = false
    private(set) var message: String?

    var selectedPrivacy: Set<String> = []
    var selectedBrowserTargets: Set<String> = []
    var selectedBrowserExtensions: Set<String> = []

    func loadBundledRules() async {
        do {
            try await engine.load(Self.loadBundledRules())
        } catch {
            Logger(category: .scan).error("rules load failed: \(String(describing: error))")
        }
    }

    /// 加载内置规则文件（与 JunkPreviewViewModel 同源模式；校验失败跳过）。
    private static func loadBundledRules() -> [RuleFile] {
        let rulesRoot = Paths.sharedResources.appendingPathComponent("rules", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: rulesRoot, includingPropertiesForKeys: nil
        ) else { return [] }
        var rules: [RuleFile] = []
        for case let url as URL in enumerator where url.pathExtension == "json" {
            guard url.lastPathComponent != "zombie-launchd.json",
                  let data = try? Data(contentsOf: url),
                  let file = try? JSONDecoder().decode(RuleFile.self, from: data) else { continue }
            rules.append(file)
        }
        return rules
    }

    func refresh() async {
        await loadBundledRules()
        var records = await scanner.scan()
        await scanner.resolveSignatures(&records)
        cachedRecords = records
        cachedSignatures = Self.signatureMap(records)
        suspiciousApps = await suite.scanSuspiciousApps(
            records: records, signatures: cachedSignatures)
        tccEntries = await suite.readTCCEntries()
        networkStatus = await suite.networkSecurityStatus()
        sensitiveFindings = await suite.scanSensitiveFiles(ruleEngine: engine)
        privacyTargets = await suite.previewPrivacyTargets()
        browserProfiles = await browserPrivacy.discover()
        browserExtensionsList = await browserExtensionScanner.scan()
        wifiNetworks = await wifiScanner.scan()
    }

    /// I1 恶意软件快速扫描：签名 + 驻留 + XProtect 哈希，只报不删。
    func runMalwareScan() async {
        guard !scanningMalware else { return }
        scanningMalware = true
        defer { scanningMalware = false }

        if cachedRecords.isEmpty {
            var records = await scanner.scan()
            await scanner.resolveSignatures(&records)
            cachedRecords = records
            cachedSignatures = Self.signatureMap(records)
        }
        let launchdEntries = LaunchdParser.scan(
            home: NSHomeDirectory(), knownBundles: cachedRecords)
        malwareReport = await suite.scanMalware(
            records: cachedRecords, signatures: cachedSignatures,
            launchdEntries: launchdEntries)
    }

    /// I2：清理勾选的隐私痕迹（trash 可撤销；只清勾选类别）。
    func cleanSelectedPrivacy(store: DatabaseStore) async {
        let journal = OperationJournalHolder.shared(store: store)
        let result = await suite.cleanPrivacy(
            selectedPaths: Array(selectedPrivacy), journal: journal)
        message = "隐私清理：成功 \(result.succeeded.count) 项，失败 \(result.failed.count) 项"
        selectedPrivacy = []
        privacyTargets = await suite.previewPrivacyTargets()
    }

    /// 浏览器隐私清理：只清 Cache/Cookie/History；书签与 Firefox places 不进入事务。
    func cleanBrowserPrivacy(store: DatabaseStore) async {
        let targets = browserProfiles.flatMap(\.targets)
            .filter { selectedBrowserTargets.contains($0.id) }
        guard targets.contains(where: { $0.cleanable }) else { return }
        let journal = OperationJournalHolder.shared(store: store)
        let result = await browserPrivacy.clean(targets, journal: journal)
        message = "浏览器清理：成功 \(result.succeeded.count) 项，失败 \(result.failed.count) 项（书签未触碰）"
        selectedBrowserTargets = []
        browserProfiles = await browserPrivacy.discover()
    }

    /// 移除勾选的用户扩展（策略/外部安装项只读，不进入事务）。
    func removeSelectedExtensions(store: DatabaseStore) async {
        let targets = browserExtensionsList.filter { selectedBrowserExtensions.contains($0.id) }
        guard targets.contains(where: { $0.removable }) else { return }
        let journal = OperationJournalHolder.shared(store: store)
        let result = await browserExtensionScanner.remove(targets, journal: journal)
        message = "扩展移除：成功 \(result.succeeded.count) 项，失败 \(result.failed.count) 项"
        selectedBrowserExtensions = []
        browserExtensionsList = await browserExtensionScanner.scan()
    }

    /// I3：逐服务重置 TCC 授权（走 Helper XPC；Helper 未安装时明确失败）。
    func resetTCC(_ entry: SecuritySuite.TCCEntry) async {
        let result = await suite.resetTCC(
            bundleID: entry.client, services: [entry.service], helper: tccHelper)
        if result.failed.isEmpty {
            message = "已重置 TCC：\(entry.client) · \(entry.service)"
        } else {
            message = "TCC 重置失败：\(result.failed.values.first ?? "需安装辅助程序")"
        }
        tccEntries = await suite.readTCCEntries()
    }

    private static func signatureMap(
        _ records: [AppRecord]
    ) -> [String: (teamId: String?, isAdHoc: Bool)] {
        var signatures: [String: (teamId: String?, isAdHoc: Bool)] = [:]
        for record in records {
            signatures[record.bundlePath] = switch record.signature {
            case .adHoc: (record.teamIdentifier, true)
            case .unsigned: (record.teamIdentifier, false)
            case .developerID, .developerIDNotarized: (record.teamIdentifier, false)
            default: (nil, false)   // unknown 不判（零误报）
            }
        }
        return signatures
    }
}

/// 安全与隐私页（I1/I2/I3/I6/I7）。
struct SecurityView: View {
    @State private var model = SecurityViewModel()

    var body: some View {
        List {
            if let message = model.message {
                Text(message).font(.footnote).foregroundStyle(.orange)
            }

            Section("代理与防火墙（I6）") {
                if let status = model.networkStatus {
                    LabeledContent("HTTP 代理",
                        value: status.httpProxyEnabled
                            ? "开启（\(status.httpProxyHost ?? "--")）" : "关闭")
                    LabeledContent("SOCKS 代理", value: status.socksProxyEnabled ? "开启" : "关闭")
                    LabeledContent("防火墙",
                        value: status.firewallEnabled.map { $0 ? "开启" : "关闭" } ?? "无法检测")
                    LabeledContent("隐身模式",
                        value: status.firewallStealth.map { $0 ? "开启" : "关闭" } ?? "无法检测")
                } else {
                    Text("网络状态检测中…").foregroundStyle(.secondary)
                }
            }

            Section("恶意软件扫描（I1，只报不删）") {
                if model.scanningMalware {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在扫描下载、桌面与临时目录…").foregroundStyle(.secondary)
                    }
                } else {
                    Button("快速扫描") {
                        Task { await model.runMalwareScan() }
                    }
                }
                if let report = model.malwareReport {
                    Text(report.xprotectAvailable
                        ? "已扫描 \(report.scannedFiles) 个文件 · XProtect 哈希 \(report.hashRuleCount) 条 · 发现 \(report.findings.count) 项"
                        : "XProtect 规则不可用，仅执行签名与驻留检查 · 发现 \(report.findings.count) 项")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if report.findings.isEmpty {
                        Text("未发现威胁").foregroundStyle(.secondary)
                    }
                    ForEach(report.findings) { finding in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(finding.name).font(.headline)
                                Text(finding.kind.label)
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        finding.risk == .high
                                            ? Color.red.opacity(0.15) : Color.orange.opacity(0.15),
                                        in: Capsule())
                            }
                            Text(finding.path)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text(finding.reason).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("可疑签名应用（I1，零高危误报）") {
                if model.suspiciousApps.isEmpty {
                    Text("无可疑应用").foregroundStyle(.secondary)
                }
                ForEach(model.suspiciousApps, id: \.bundlePath) { app in
                    VStack(alignment: .leading) {
                        Text(app.name).font(.headline)
                        Text(app.reasons.joined(separator: "；"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section("TCC 权限总览（I3，只读）") {
                if let entries = model.tccEntries {
                    ForEach(entries) { entry in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.service).font(.caption)
                                Text(entry.client).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("重置") {
                                Task { await model.resetTCC(entry) }
                            }
                            .controlSize(.small)
                            .help("通过辅助程序重置该服务的授权记录（逐服务，非 reset All）")
                        }
                    }
                } else {
                    Text("TCC.db 无法读取（需全盘访问权限）").foregroundStyle(.secondary)
                }
            }

            Section("已保存的 Wi-Fi（只读）") {
                if model.wifiNetworks.isEmpty {
                    Text("未发现已保存网络（系统可能已改用钥匙串管理）")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.wifiNetworks, id: \.id) { network in
                    HStack {
                        Text(network.ssid)
                        Spacer()
                        Text(network.source).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text("删除保存网络请在「系统设置 › Wi-Fi」中操作；本工具不提供特权删除。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("敏感文件（I7，只报路径不展示内容）") {
                if model.sensitiveFindings.isEmpty {
                    Text("未发现敏感文件").foregroundStyle(.secondary)
                }
                ForEach(model.sensitiveFindings) { finding in
                    Text(finding.path).font(.caption)
                }
            }

            Section("浏览器隐私（Chrome / Edge / Firefox，书签不动）") {
                if model.browserProfiles.isEmpty {
                    Text("未发现 Chromium / Firefox 配置").foregroundStyle(.secondary)
                }
                ForEach(model.browserProfiles) { profile in
                    ForEach(profile.targets) { target in
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { model.selectedBrowserTargets.contains(target.id) },
                                set: { on in
                                    if on { model.selectedBrowserTargets.insert(target.id) }
                                    else { model.selectedBrowserTargets.remove(target.id) }
                                }))
                            .labelsHidden()
                            .disabled(!target.cleanable)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("\(profile.browser.displayName) · \(profile.profileName)")
                                        .font(.caption2).foregroundStyle(.secondary)
                                    Text(target.kind.label).font(.headline)
                                }
                                Text("\(target.path) · \(CCleanTheme.formatBytes(target.bytes))")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                if !target.cleanable {
                                    Text(target.reason).font(.caption2).foregroundStyle(.orange)
                                }
                            }
                        }
                    }
                }
                Button("清理勾选（Cache/Cookie 可撤销）") {
                    Task { await model.cleanBrowserPrivacy(store: DatabaseStoreHolder.shared) }
                }
                .disabled(model.selectedBrowserTargets.isEmpty)
            }

            Section("浏览器扩展（用户项可移除，策略只读）") {
                if model.browserExtensionsList.isEmpty {
                    Text("未发现浏览器扩展").foregroundStyle(.secondary)
                }
                ForEach(model.browserExtensionsList, id: \.id) { ext in
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { model.selectedBrowserExtensions.contains(ext.id) },
                            set: { on in
                                if on { model.selectedBrowserExtensions.insert(ext.id) }
                                else { model.selectedBrowserExtensions.remove(ext.id) }
                            }))
                        .labelsHidden()
                        .disabled(!ext.removable)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("\(ext.browser.displayName) · \(ext.profileName)")
                                    .font(.caption2).foregroundStyle(.secondary)
                                Text(ext.name).font(.headline)
                                Text(ext.version).font(.caption2).foregroundStyle(.secondary)
                            }
                            Text(ext.reason)
                                .font(.caption)
                                .foregroundStyle(ext.removable ? Color.secondary : Color.orange)
                        }
                    }
                }
                Button("移除勾选扩展（可撤销）") {
                    Task { await model.removeSelectedExtensions(store: DatabaseStoreHolder.shared) }
                }
                .disabled(model.selectedBrowserExtensions.isEmpty)
            }

            Section("隐私痕迹清理（I2，只清勾选类别）") {
                ForEach(model.privacyTargets) { target in
                    HStack {
                        Toggle("", isOn: Binding(
                            get: { model.selectedPrivacy.contains(target.path) },
                            set: { on in
                                if on { model.selectedPrivacy.insert(target.path) }
                                else { model.selectedPrivacy.remove(target.path) }
                            }))
                        .labelsHidden()
                        VStack(alignment: .leading) {
                            Text(target.name).font(.headline)
                            Text("\(target.path) · \(target.itemCount ?? 0) 项")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Button("清理勾选（可撤销）") {
                    Task { await model.cleanSelectedPrivacy(store: DatabaseStoreHolder.shared) }
                }
                .disabled(model.selectedPrivacy.isEmpty)
            }
        }
        .navigationTitle("隐私与安全")
        .task { await model.refresh() }
    }
}