import SwiftUI
import CcCleanCore
import CcCleanFS
import CcCleanOps

/// 开发环境页（M 组，基线 7.5）：M2 开发缓存 / M3 JDK 切换 / M5 PATH 冲突。
@Observable
@MainActor
final class DevToolsViewModel {
    private let jdkService = JDKService(logger: Logger(category: .general))
    private let pathDetector = PathConflictDetector()
    /// 懒加载：首次 refresh 时构造，确保 devenv 规则已 await 加载完成。
    private var devEnvService: DevEnvService?

    private(set) var jdks: [JDKEntry] = []
    private(set) var currentJavaHome: String?
    private(set) var pathConflicts: [PATHConflict] = []
    private(set) var cacheItems: [DevCacheItem] = []
    private(set) var message: String?

    var selectedCaches: Set<String> = []

    func refresh(store: DatabaseStore) async {
        jdks = await jdkService.list()
        currentJavaHome = await jdkService.currentJavaHome()
        let exports = await pathDetector.parseProfiles(home: NSHomeDirectory())
        pathConflicts = pathDetector.detect(exports: exports)
        if devEnvService == nil {
            devEnvService = await DevEnvService.makeDefault(logger: Logger(category: .general))
        }
        cacheItems = await devEnvService?.inventory() ?? []
        selectedCaches = []
    }

    /// M3：切换 JAVA_HOME（托管区块写入 ~/.zshrc，走 journal 可撤销）。
    func switchJdk(_ entry: JDKEntry, store: DatabaseStore) async {
        let profile = NSHomeDirectory() + "/.zshrc"
        let ok = await jdkService.switchTo(entry, profilePath: profile)
        message = ok ? "已切换 JAVA_HOME → \(entry.version)（重启终端生效）"
                     : "切换失败（homePath 不存在或写入失败）"
        if ok {
            jdks = await jdkService.list()
            currentJavaHome = await jdkService.currentJavaHome()
        }
    }

    /// M2：清理勾选缓存（trash 可撤销）。
    func cleanSelected(store: DatabaseStore) async {
        guard let devEnvService else { return }
        let selected = cacheItems.filter { selectedCaches.contains($0.id) }
        let journal = OperationJournalHolder.shared(store: store)
        let result = await devEnvService.clean(selected, journal: journal)
        message = "缓存清理：成功 \(result.succeeded.count) 项，失败 \(result.failed.count) 项"
        await refresh(store: store)
    }
}

/// 项目构建垃圾（node_modules/.next/dist/target/build/Pods/venv）视图模型。
@Observable
@MainActor
final class ProjectJunkViewModel {
    private let scanner = ProjectJunkScanner()

    private(set) var items: [ProjectJunkItem] = []
    private(set) var isScanning = false
    private(set) var isCleaning = false
    private(set) var message: String?
    var selected: Set<String> = []

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        items = await scanner.scan()
        selected = []
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }
        message = items.isEmpty
            ? "未发现带工程佐证的可清理目录"
            : "发现 \(items.count) 项 · \(CCleanTheme.formatBytes(total))"
    }

    func toggle(_ item: ProjectJunkItem) {
        if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
    }

    func clean(store: DatabaseStore) async {
        let targets = items.filter { selected.contains($0.id) }
        guard !targets.isEmpty, !isCleaning else { return }
        isCleaning = true
        defer { isCleaning = false }

        let journal = OperationJournalHolder.shared(store: store)
        let paths = targets.map(\.path)
        let id = await journal.begin("项目构建垃圾清理（\(paths.count) 项）")
        try? await journal.append(.trash(paths: paths), to: id)
        let result = await journal.commit(id)
        let succeeded = result.results.first?.succeeded ?? []
        let failed = result.results.first?.failed.count ?? 0

        items.removeAll { succeeded.contains($0.path) }
        selected = []
        message = "清理：成功 \(succeeded.count) 项，失败 \(failed) 项（可撤销）"
    }
}

/// 项目构建垃圾 Section（并入开发环境页，避免首页入口继续膨胀）。
struct ProjectJunkSection: View {
    @State private var model = ProjectJunkViewModel()

    var body: some View {
        Section("项目构建垃圾") {
            if let message = model.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            if model.items.isEmpty {
                Text("扫描 ~/Developer、~/Projects 等目录下可重建的 node_modules/target/build 等（需工程文件佐证）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.items) { item in
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(
                        get: { model.selected.contains(item.id) },
                        set: { _ in model.toggle(item) }))
                    .labelsHidden()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.kind).font(.headline)
                        Text("\(item.path) · \(CCleanTheme.formatBytes(item.bytes))")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            HStack {
                Button("扫描项目垃圾") { Task { await model.scan() } }
                    .disabled(model.isScanning)
                Spacer()
                Button("清理勾选（可撤销）") {
                    Task { await model.clean(store: DatabaseStoreHolder.shared) }
                }
                .disabled(model.selected.isEmpty || model.isCleaning)
            }
            if model.isScanning || model.isCleaning {
                ProgressView().controlSize(.small)
            }
        }
    }
}

/// 磁盘大户（iOS 模拟器设备 / Docker 镜像）视图模型。
@Observable
@MainActor
final class DiskHogsViewModel {
    private let scanner = DiskHogsScanner()

    private(set) var items: [DiskHogItem] = []
    private(set) var isScanning = false
    private(set) var isCleaning = false
    private(set) var message: String?
    var selected: Set<String> = []

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        items = await scanner.scan()
        selected = []
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }
        message = items.isEmpty
            ? "未发现模拟器设备或 Docker 镜像"
            : "发现 \(items.count) 项 · \(CCleanTheme.formatBytes(total))"
    }

    func toggle(_ item: DiskHogItem) {
        if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
    }

    func clean(store: DatabaseStore) async {
        let targets = items.filter { selected.contains($0.id) }
        guard !targets.isEmpty, !isCleaning else { return }
        isCleaning = true
        defer { isCleaning = false }

        let journal = OperationJournalHolder.shared(store: store)
        let paths = targets.map(\.path)
        let id = await journal.begin("磁盘大户清理（\(paths.count) 项）")
        try? await journal.append(.trash(paths: paths), to: id)
        let result = await journal.commit(id)
        let succeeded = result.results.first?.succeeded ?? []
        let failed = result.results.first?.failed.count ?? 0

        items.removeAll { succeeded.contains($0.path) }
        selected = []
        message = "清理：成功 \(succeeded.count) 项，失败 \(failed) 项（可撤销）"
    }
}

/// 磁盘大户 Section（并入开发环境页）。
struct DiskHogsSection: View {
    @State private var model = DiskHogsViewModel()

    var body: some View {
        Section("磁盘大户（模拟器 / Docker）") {
            if let message = model.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            if model.items.isEmpty {
                Text("扫描 iOS 模拟器设备目录与 Docker 磁盘镜像")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.items) { item in
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(
                        get: { model.selected.contains(item.id) },
                        set: { _ in model.toggle(item) }))
                    .labelsHidden()
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.kind.label).font(.headline)
                            Text(item.name).font(.caption).foregroundStyle(.secondary)
                        }
                        Text("\(CCleanTheme.formatBytes(item.bytes)) · \(item.note)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            HStack {
                Button("扫描磁盘大户") { Task { await model.scan() } }
                    .disabled(model.isScanning)
                Spacer()
                Button("清理勾选（可撤销）") {
                    Task { await model.clean(store: DatabaseStoreHolder.shared) }
                }
                .disabled(model.selected.isEmpty || model.isCleaning)
            }
            if model.isScanning || model.isCleaning {
                ProgressView().controlSize(.small)
            }
        }
    }
}

/// 开发环境页（M2/M3/M5）。
struct DevToolsView: View {
    @State private var model = DevToolsViewModel()
    @State private var isRefreshing = false

    var body: some View {
        List {
            if let message = model.message {
                Text(message).font(.footnote).foregroundStyle(.orange)
            }

            Section("JDK（M3）") {
                if model.jdks.isEmpty {
                    Text("未发现 JDK（三处枚举均无）").foregroundStyle(.secondary)
                }
                ForEach(model.jdks) { jdk in
                    HStack {
                        VStack(alignment: .leading) {
                            Text("\(jdk.vendor) \(jdk.version)").font(.headline)
                            Text("\(jdk.source) · \(jdk.homePath)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if jdk.isCurrent {
                            Text("当前").font(.caption).foregroundStyle(.green)
                        } else {
                            Button("切换") {
                                Task { await model.switchJdk(jdk, store: DatabaseStoreHolder.shared) }
                            }
                        }
                    }
                }
                if let home = model.currentJavaHome {
                    Text("生效 JAVA_HOME：\(home)").font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("PATH 冲突（M5）") {
                if model.pathConflicts.isEmpty {
                    Text("无冲突").foregroundStyle(.secondary)
                }
                ForEach(Array(model.pathConflicts.enumerated()), id: \.offset) { _, conflict in
                    VStack(alignment: .leading) {
                        Text("\(conflict.kind.rawValue)：\(conflict.directory)").font(.headline)
                        Text("发现来源：\(conflict.source)\(conflict.shadowedBy.map { " · 被 \($0) 覆盖" } ?? "")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section("开发缓存（M2）") {
                if model.cacheItems.isEmpty {
                    Text("无缓存项").foregroundStyle(.secondary)
                }
                ForEach(model.cacheItems) { item in
                    HStack {
                        Toggle("", isOn: Binding(
                            get: { model.selectedCaches.contains(item.id) },
                            set: { on in
                                if on { model.selectedCaches.insert(item.id) }
                                else { model.selectedCaches.remove(item.id) }
                            }))
                        .labelsHidden()
                        VStack(alignment: .leading) {
                            Text(item.title).font(.headline)
                            Text("\(item.path) · \(CCleanTheme.formatBytes(item.bytes))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Button("清理勾选（可撤销）") {
                    Task { await model.cleanSelected(store: DatabaseStoreHolder.shared) }
                }
                .disabled(model.selectedCaches.isEmpty)
            }

            ProjectJunkSection()
            DiskHogsSection()
        }
        .overlay(LoadingOverlay(
            isLoading: isRefreshing,
            title: "正在加载开发环境…",
            systemImage: "hammer.fill",
            accent: .devTools))
        .navigationTitle("开发环境")
        .task {
            isRefreshing = true
            await model.refresh(store: DatabaseStoreHolder.shared)
            isRefreshing = false
        }
    }
}