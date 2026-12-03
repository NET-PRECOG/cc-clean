import Foundation
import CcCleanCore

/// 未使用应用筛选（复用 app_record.lastUsedDate）。
/// 边界：受保护应用忽略；运行中应用不列出；无使用数据的应用不猜测（单独计数）。
public enum UnusedAppScanner {

    public struct Result: Sendable, Equatable {
        public let apps: [AppRecord]
        public let runningExcluded: Int
        public let unknownUsage: Int

        public init(apps: [AppRecord], runningExcluded: Int, unknownUsage: Int) {
            self.apps = apps
            self.runningExcluded = runningExcluded
            self.unknownUsage = unknownUsage
        }
    }

    public static func filter(
        _ apps: [AppRecord], olderThanMonths months: Int, now: Date = Date()
    ) -> Result {
        let effectiveMonths = max(months, 1)
        let cutoff = Calendar.current.date(byAdding: .month, value: -effectiveMonths, to: now)
            ?? now.addingTimeInterval(-Double(effectiveMonths) * 30 * 86400)

        var runningExcluded = 0
        var unknownUsage = 0
        var matched: [AppRecord] = []

        for app in apps {
            if app.isProtected { continue }
            if app.isRunning {
                runningExcluded += 1
                continue
            }
            guard let lastUsed = app.lastUsedDate else {
                unknownUsage += 1
                continue
            }
            if lastUsed < cutoff { matched.append(app) }
        }

        matched.sort { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) }
        return Result(apps: matched, runningExcluded: runningExcluded, unknownUsage: unknownUsage)
    }
}