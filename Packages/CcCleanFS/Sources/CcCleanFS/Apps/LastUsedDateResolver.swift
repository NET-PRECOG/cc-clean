import Foundation
import CcCleanCore

/// 应用最后使用时间解析（Spotlight `kMDItemLastUsedDate`）：
/// 扫描阶段不阻塞首屏，仅在需要「未使用应用」筛选时按需补全。
public actor LastUsedDateResolver {

    private let runner = ProcessRunner()

    public init() {}

    /// 并发查询（默认 8 路），查询失败保持原值（不猜测）。
    public func resolve(_ apps: [AppRecord], concurrency: Int = 8) async -> [AppRecord] {
        guard !apps.isEmpty else { return apps }

        var resolved: [String: Date] = [:]
        let batchSize = max(concurrency, 1)
        var index = 0

        while index < apps.count {
            let end = min(index + batchSize, apps.count)
            let chunk = Array(apps[index..<end])
            await withTaskGroup(of: (String, Date?).self) { group in
                for app in chunk {
                    group.addTask { (app.bundleId, await self.queryLastUsed(app.bundlePath)) }
                }
                for await (bundleId, date) in group {
                    if let date { resolved[bundleId] = date }
                }
            }
            index = end
        }

        return apps.map { app in
            var updated = app
            if let date = resolved[app.bundleId] { updated.lastUsedDate = date }
            return updated
        }
    }

    private func queryLastUsed(_ bundlePath: String) async -> Date? {
        guard let result = try? await runner.run(.init(
            executablePath: "/usr/bin/mdls",
            arguments: ["-name", "kMDItemLastUsedDate", "-raw", bundlePath],
            timeout: .seconds(10))), result.succeeded else { return nil }
        return Self.parse(result.stdout)
    }

    /// 解析 mdls 输出（如 `2024-05-01 12:00:00 +0000`）；`(null)`/空返回 nil。
    static func parse(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "(null)" else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return formatter.date(from: trimmed)
    }
}