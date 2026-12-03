import Testing
import Foundation
import CcCleanCore
@testable import CcCleanFS

@Suite("UnusedApps")
struct UnusedAppScannerTests {

    private func app(
        _ id: String, lastUsed: Date?, size: Int64 = 100,
        isRunning: Bool = false, isProtected: Bool = false
    ) -> AppRecord {
        AppRecord(
            bundleId: id, bundlePath: "/Applications/\(id).app", displayName: id,
            sizeBytes: size, lastUsedDate: lastUsed,
            isProtected: isProtected, isRunning: isRunning)
    }

    @Test("按月份筛选，排除运行中与受保护应用")
    func filterByMonths() {
        let now = Date()
        let old = Calendar.current.date(byAdding: .month, value: -5, to: now)!
        let recent = Calendar.current.date(byAdding: .month, value: -1, to: now)!

        let apps = [
            app("old", lastUsed: old, size: 300),
            app("recent", lastUsed: recent, size: 200),
            app("running", lastUsed: old, isRunning: true),
            app("protected", lastUsed: old, isProtected: true),
        ]
        let result = UnusedAppScanner.filter(apps, olderThanMonths: 3, now: now)

        #expect(result.apps.map(\.bundleId) == ["old"])
        #expect(result.runningExcluded == 1)
        #expect(result.unknownUsage == 0)
    }

    @Test("无使用数据不猜测，只计数不列出")
    func unknownUsageNotListed() {
        let now = Date()
        let apps = [app("unknown", lastUsed: nil), app("known", lastUsed: now.addingTimeInterval(-400 * 86400))]
        let result = UnusedAppScanner.filter(apps, olderThanMonths: 6, now: now)
        #expect(result.apps.map(\.bundleId) == ["known"])
        #expect(result.unknownUsage == 1)
    }

    @Test("结果按体积降序")
    func sortedBySize() {
        let now = Date()
        let old = Calendar.current.date(byAdding: .month, value: -12, to: now)!
        let apps = [app("small", lastUsed: old, size: 10), app("large", lastUsed: old, size: 900)]
        let result = UnusedAppScanner.filter(apps, olderThanMonths: 6, now: now)
        #expect(result.apps.map(\.bundleId) == ["large", "small"])
    }

    @Test("mdls 时间解析：有效值、null、空")
    func parseLastUsed() {
        #expect(LastUsedDateResolver.parse("2024-05-01 12:00:00 +0000") != nil)
        #expect(LastUsedDateResolver.parse("(null)") == nil)
        #expect(LastUsedDateResolver.parse("   ") == nil)
    }
}