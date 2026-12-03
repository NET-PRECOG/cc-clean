import Foundation

/// 文件日志落盘（调试卡死/异常用）：
/// - 位置：`~/Library/Logs/CClean/cclean-YYYY-MM-dd.log`（按天一个文件）
/// - 保留：默认 7 天，可在设置页调整（1...90），启动与调整时清理过期文件
/// - 线程：串行队列异步写，不阻塞调用方；仅在 App 上下文（bundle id com.cclean.app）落盘，避免测试/CLI 污染
public final class FileLogSink: @unchecked Sendable {

    public static let shared = FileLogSink()

    private let queue = DispatchQueue(label: "com.cclean.filelog", qos: .utility)
    private let directory: URL
    private let lock = NSLock()
    private var retentionDays: Int
    private let dayFormatter: DateFormatter
    private let timeFormatter: DateFormatter

    private init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        directory = home.appendingPathComponent("Library/Logs/CClean", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let stored = UserDefaults.standard.integer(forKey: "cclean.logRetentionDays")
        retentionDays = stored > 0 ? min(max(stored, 1), 90) : 7

        dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"

        timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.dateFormat = "HH:mm:ss"

        prune()
    }

    public var logDirectory: URL { directory }

    public var currentRetentionDays: Int {
        lock.lock(); defer { lock.unlock() }
        return retentionDays
    }

    /// 仅 App 上下文落盘。
    private var isAppContext: Bool {
        Bundle.main.bundleIdentifier == "com.cclean.app"
    }

    public func append(_ entry: LogEntry) {
        guard isAppContext else { return }
        queue.async { [weak self] in
            guard let self else { return }
            let day = self.dayFormatter.string(from: entry.timestamp)
            let time = self.timeFormatter.string(from: entry.timestamp)
            let line = "\(day) \(time) [\(entry.level.uppercased())] [\(entry.category)] \(entry.message)"
            let file = self.directory.appendingPathComponent("cclean-\(day).log")
            guard let data = (line + "\n").data(using: .utf8) else { return }

            if let handle = try? FileHandle(forWritingTo: file) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: file)
            }
        }
    }

    public func setRetention(days: Int) {
        let clamped = min(max(days, 1), 90)
        lock.lock()
        retentionDays = clamped
        lock.unlock()
        UserDefaults.standard.set(clamped, forKey: "cclean.logRetentionDays")
        prune()
    }

    /// 清理超过保留天数的日志文件。
    public func prune() {
        queue.async { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(
                at: self.directory,
                includingPropertiesForKeys: [.contentModificationDateKey]
            ) else { return }

            let cutoff = Date().addingTimeInterval(-Double(self.currentRetentionDays) * 86400)
            for file in files
            where file.lastPathComponent.hasPrefix("cclean-") && file.pathExtension == "log" {
                let modified = (try? file.resourceValues(
                    forKeys: [.contentModificationDateKey]
                ).contentModificationDate) ?? Date()
                if modified < cutoff {
                    try? fm.removeItem(at: file)
                }
            }
        }
    }
}