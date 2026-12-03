import Foundation

/// 命令执行规格。executablePath 必须为绝对路径（安全要求：不做 PATH 查找）。
public struct ProcessSpec: Sendable {

    public let executablePath: String
    public let arguments: [String]
    /// nil = 继承当前进程环境；非 nil = 全量替换（brew 等需固定环境时由调用方构造）。
    public let environment: [String: String]?
    /// 单路输出（stdout/stderr 各自）累计上限，超出后标记 truncated 并丢弃后续（保持排空管道）。
    public var outputLimit: Int
    /// 单次执行超时；到时先 SIGTERM，500ms 后仍存活则 SIGKILL。
    public var timeout: Duration

    public init(
        executablePath: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        outputLimit: Int = 1_000_000,
        timeout: Duration = .seconds(30)
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.environment = environment
        self.outputLimit = outputLimit
        self.timeout = timeout
    }
}

/// 命令执行结果。非零退出码不抛错，由调用方按业务语义处理（基线 6.3 风格：失败用返回值表达）。
public struct ProcessResult: Sendable, Equatable {

    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let truncated: Bool
    public let timedOut: Bool
    public let cancelled: Bool
    /// 是否由本 Runner 发起过 terminate/kill（超时或取消）。
    public let terminatedByRunner: Bool

    public var succeeded: Bool { exitCode == 0 }

    public init(
        exitCode: Int32,
        stdout: String,
        stderr: String,
        truncated: Bool = false,
        timedOut: Bool = false,
        cancelled: Bool = false,
        terminatedByRunner: Bool = false
    ) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.truncated = truncated
        self.timedOut = timedOut
        self.cancelled = cancelled
        self.terminatedByRunner = terminatedByRunner
    }
}

public enum ProcessRunnerError: Error, Equatable {
    case executableNotFound(path: String)
    case launchFailed(path: String, underlying: String)
}

/// L1 唯一命令出口（基线 5.1 约束 2 / 5.2）。
/// 代码库中 `Process(` 只允许出现在本文件（scripts/check-redlines.sh 强制）。
public struct ProcessRunner: Sendable {

    public init() {}

    /// 执行命令。启动失败抛错；进程级失败（非零退出/超时/取消）全部通过返回值表达。
    public func run(_ spec: ProcessSpec) async throws -> ProcessResult {
        let running = RunningProcess(spec: spec)
        try running.start()

        // 与超时 watchdog 竞速；先完成者决定流程。
        enum Race: Sendable { case exited, timedOut }

        let outcome: Race = await withTaskGroup(of: Race.self) { group in
            group.addTask { await running.waitAndFinish(); return .exited }
            group.addTask {
                do { try await Task.sleep(for: spec.timeout) } catch { /* 被取消，立即结束 */ }
                return .timedOut
            }
            let first = (await group.next()) ?? .exited
            if first == .timedOut {
                running.terminate(reason: .timeout)
                await running.waitAndFinish()
            }
            group.cancelAll()
            return first
        }

        var cancelled = false
        if Task.isCancelled {
            cancelled = true
            running.terminate(reason: .cancelled)
            await running.waitAndFinish()
        } else {
            // 处理 race 期间到达的外部取消
            await withTaskCancellationHandler {
                _ = running
            } onCancel: {
                running.terminate(reason: .cancelled)
            }
            if running.consumeCancelledFlag() {
                cancelled = true
                await running.waitAndFinish()
            }
        }

        let (stdout, stderr, truncated, timedOut, terminated) = running.collectResult()
        _ = outcome
        return ProcessResult(
            exitCode: running.exitCode,
            stdout: stdout,
            stderr: stderr,
            truncated: truncated,
            timedOut: timedOut,
            cancelled: cancelled,
            terminatedByRunner: terminated
        )
    }
}

/// 终止原因标记（决定结果中的 timedOut / cancelled）。
private final class TerminationFlags: @unchecked Sendable {
    enum Reason { case timeout, cancelled }
    private let lock = NSLock()
    private var _timedOut = false
    private var _cancelled = false

    func mark(_ reason: Reason) {
        lock.lock(); defer { lock.unlock() }
        switch reason {
        case .timeout: _timedOut = true
        case .cancelled: _cancelled = true
        }
    }

    var timedOut: Bool { lock.lock(); defer { lock.unlock() }; return _timedOut }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
}

/// 输出累计盒：线程安全，超限后丢弃后续并标记 truncated（保持管道排空，避免死锁）。
private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit: Int
    private var _truncated = false

    init(limit: Int) {
        self.limit = max(limit, 0)
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        if data.count >= limit {
            _truncated = true
            return
        }
        if data.count + chunk.count > limit {
            data.append(chunk.prefix(limit - data.count))
            _truncated = true
        } else {
            data.append(chunk)
        }
    }

    var truncated: Bool { lock.lock(); defer { lock.unlock() }; return _truncated }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

/// 单次运行中的进程封装。Process 非 Sendable，所有访问经内部锁串行化，
/// 跨并发域只传递本类型（@unchecked Sendable）。
///
/// 关键：**不使用 `waitUntilExit` + 无界 `readDataToEndOfFile`**。
/// 当被终止进程的子进程仍持有 stdout/stderr 管道时，读 EOF 会永久阻塞，
/// 这是「包管理器超时后卡死」的根因。改为 terminationHandler 放行 + 有界残余读取。
private final class RunningProcess: @unchecked Sendable {

    enum TerminateReason { case timeout, cancelled }

    private let process = Process()
    private let outPipe = Pipe()
    private let errPipe = Pipe()
    private let outBox: OutputBox
    private let errBox: OutputBox
    private let flags = TerminationFlags()

    private let stateLock = NSLock()
    private var finished = false
    private var exitSignaled = false
    private var exitWaiters: [CheckedContinuation<Void, Never>] = []

    init(spec: ProcessSpec) {
        outBox = OutputBox(limit: spec.outputLimit)
        errBox = OutputBox(limit: spec.outputLimit)
        process.executableURL = URL(fileURLWithPath: spec.executablePath)
        process.arguments = spec.arguments
        if let env = spec.environment {
            process.environment = env
        }
        process.standardOutput = outPipe
        process.standardError = errPipe
    }

    func start() throws {
        // 先挂终止回调，避免进程快速退出时漏掉信号。
        process.terminationHandler = { [weak self] _ in
            self?.signalExit()
        }
        do {
            try process.run()
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            throw ProcessRunnerError.executableNotFound(path: process.executableURL?.path ?? "?")
        } catch {
            throw ProcessRunnerError.launchFailed(
                path: process.executableURL?.path ?? "?",
                underlying: String(describing: error)
            )
        }
        outPipe.fileHandleForReading.readabilityHandler = { [outBox] handle in
            outBox.append(handle.availableData)
        }
        errPipe.fileHandleForReading.readabilityHandler = { [errBox] handle in
            errBox.append(handle.availableData)
        }
    }

    /// 优雅终止：SIGTERM → 500ms → SIGKILL。
    /// 终止后无论 terminationHandler 是否回调，都放行等待者，避免永久卡死。
    func terminate(reason: TerminateReason) {
        flags.mark(reason == .timeout ? .timeout : .cancelled)
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            if self.process.isRunning {
                kill(pid, SIGKILL)
            }
            self.signalExit()
        }
    }

    /// 等待退出（由 terminationHandler 或终止兜底放行），随后收尾。
    func waitAndFinish() async {
        await waitExit()
        finalize()
    }

    private func waitExit() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            stateLock.lock()
            if exitSignaled {
                stateLock.unlock()
                cont.resume()
                return
            }
            exitWaiters.append(cont)
            stateLock.unlock()
        }
    }

    private func signalExit() {
        stateLock.lock()
        if exitSignaled {
            stateLock.unlock()
            return
        }
        exitSignaled = true
        let waiters = exitWaiters
        exitWaiters.removeAll()
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume()
        }
    }

    /// 收尾（幂等）：摘除 handler，并在有界时间内读取残余输出。
    private func finalize() {
        stateLock.lock()
        if finished {
            stateLock.unlock()
            return
        }
        finished = true
        stateLock.unlock()

        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil

        drain(outPipe.fileHandleForReading, into: outBox)
        drain(errPipe.fileHandleForReading, into: errBox)
    }

    /// 有界读取残余：0.5s 内未读到 EOF 就放弃，避免被仍持有管道的子进程拖死。
    private func drain(_ handle: FileHandle, into box: OutputBox) {
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            box.append(handle.readDataToEndOfFile())
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 0.5)
    }

    var exitCode: Int32 {
        if process.isRunning { return -1 }
        return process.terminationStatus
    }

    /// 取消竞态窗口检测：返回取消标记。
    func consumeCancelledFlag() -> Bool {
        flags.cancelled
    }

    func collectResult() -> (stdout: String, stderr: String, truncated: Bool, timedOut: Bool, terminated: Bool) {
        (
            outBox.text,
            errBox.text,
            outBox.truncated || errBox.truncated,
            flags.timedOut,
            flags.timedOut || flags.cancelled
        )
    }
}