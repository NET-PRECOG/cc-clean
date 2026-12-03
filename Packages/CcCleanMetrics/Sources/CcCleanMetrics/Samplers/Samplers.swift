import Foundation
import Darwin
import CcCleanCore

/// CPU 与内存采样器（host_processor_info / host_statistics64，与活动监视器偏差 < 3% 目标）。
/// 差分状态实例持有（NSLock 保护；MetricsService actor 串行调用，锁为双保险）。
public final class CPUMemorySampler: MetricSampling, @unchecked Sendable {

    private let lock = NSLock()
    private var lastTicks: (cpu: [Int64], user: Int64, system: Int64, idle: Int64, nice: Int64)?

    public init() {}

    public func sample() async -> MetricBatch {
        // 同步方法内持锁（async 上下文禁 NSLock，Swift 6）
        sampleSync()
    }

    func sampleSync() -> MetricBatch {
        lock.lock(); defer { lock.unlock() }
        var samples: [MetricSampleValue] = []

        // CPU（总 + 逐核差分）
        if let cpu = Self.cpuUsage(current: lastTicks) {
            lastTicks = cpu.ticks
            samples.append(MetricSampleValue(kind: .cpuUsage, value: cpu.total))
            if let cores = cpu.perCore {
                let detail = (try? JSONEncoder().encode(cores))
                    .flatMap { String(data: $0, encoding: .utf8) }
                samples.append(MetricSampleValue(kind: .cpuPerCore, value: cpu.total, detail: detail))
            }
        }
        // 内存
        if let mem = Self.memoryStats() {
            samples.append(MetricSampleValue(kind: .memoryUsed, value: mem.usedBytes))
            samples.append(MetricSampleValue(kind: .memoryPressure, value: mem.pressureLevel))
            samples.append(MetricSampleValue(kind: .swapUsed, value: mem.swapBytes))
        }
        return MetricBatch(timestamp: Date(), samples: samples)
    }

    struct CPUResult {
        let total: Double          // 0~100
        let perCore: [Double]?
        let ticks: (cpu: [Int64], user: Int64, system: Int64, idle: Int64, nice: Int64)
    }

    /// host_processor_info 差分（与活动监视器同源）。
    static func cpuUsage(current last: (cpu: [Int64], user: Int64, system: Int64, idle: Int64, nice: Int64)?) -> CPUResult? {
        var processorCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var cpuInfoCount: mach_msg_type_number_t = 0
        guard host_processor_info(
            mach_host_self(), PROCESSOR_CPU_LOAD_INFO,
            &processorCount, &cpuInfo, &cpuInfoCount
        ) == KERN_SUCCESS, let info = cpuInfo else { return nil }
        defer {
            let size = vm_size_t(cpuInfoCount) * vm_size_t(MemoryLayout<integer_t>.size)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        var perCore: [Double] = []
        var ticks: [Int64] = []
        var totalSystem: Int64 = 0, totalUser: Int64 = 0, totalIdle: Int64 = 0, totalNice: Int64 = 0

        for core in 0..<Int(processorCount) {
            let offset = Int(CPU_STATE_MAX) * core
            let user = Int64(info[offset + Int(CPU_STATE_USER)])
            let system = Int64(info[offset + Int(CPU_STATE_SYSTEM)])
            let idle = Int64(info[offset + Int(CPU_STATE_IDLE)])
            let nice = Int64(info[offset + Int(CPU_STATE_NICE)])
            ticks += [user, system, idle, nice]
            totalUser += user; totalSystem += system; totalIdle += idle; totalNice += nice

            if let last, core * 4 + 3 < last.cpu.count {
                let dUser = user - last.cpu[core * 4]
                let dSystem = system - last.cpu[core * 4 + 1]
                let dIdle = idle - last.cpu[core * 4 + 2]
                let dNice = nice - last.cpu[core * 4 + 3]
                let delta = dUser + dSystem + dIdle + dNice
                perCore.append(delta > 0
                    ? min(max(Double(dUser + dSystem + dNice) / Double(delta) * 100, 0), 100)
                    : 0)
            } else {
                perCore.append(0)   // 首次采样无差分基线
            }
        }

        let dTotal = Double(totalUser + totalSystem + totalIdle + totalNice
            - (last.map { $0.user + $0.system + $0.idle + $0.nice } ?? 0))
        var usage: Double
        if let last, dTotal > 0 {
            let dUser = Double(totalUser - last.user)
            let dSystem = Double(totalSystem - last.system)
            let dNice = Double(totalNice - last.nice)
            usage = (dUser + dSystem + dNice) / dTotal * 100
        } else if last == nil {
            usage = Double(totalUser + totalSystem + totalNice)
                / Double(max(totalUser + totalSystem + totalIdle + totalNice, 1)) * 100
        } else {
            usage = 0
        }

        return CPUResult(
            total: min(max(usage, 0), 100),
            perCore: perCore,
            ticks: (cpu: ticks, user: totalUser, system: totalSystem, idle: totalIdle, nice: totalNice)
        )
    }

    // MARK: - 内存

    struct MemoryStats {
        let usedBytes: Double
        let pressureLevel: Double   // 1=normal 2=warning 3=critical
        let swapBytes: Double
    }

    static func memoryStats() -> MemoryStats? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<natural_t>.size)
        let host = mach_host_self()
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            host_statistics64(host, HOST_VM_INFO64,
                UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: integer_t.self), &count)
        }
        mach_port_deallocate(mach_task_self_, host)
        guard kr == KERN_SUCCESS else { return nil }

        // 页大小：vm_statistics64 的页数按内核页计（Apple Silicon = 16384）。
        // getpagesize() 返回 4096 会让已用内存低估 4 倍——必须用 host_page_size。
        var pg: vm_size_t = 0
        host_page_size(host, &pg)
        let pageSize = UInt64(pg)

        // 活动监视器"已用内存"口径 = Apps + Wired + Compressed
        // （internal=App 匿名页，wire=已连线，compressor=内存压缩器占用的物理页）
        let used = (UInt64(stats.internal_page_count) + UInt64(stats.wire_count)
            + UInt64(stats.compressor_page_count)) * pageSize

        // 内存压力：jetsam 真实等级（kern.memorystatus_vm_pressure_level，1=normal 2=warning 3=critical）；
        // sysctl 不可用时退回 free 占比近似
        var pressureLevel: Double = 1
        var level: Int32 = 0
        var levelLen = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &levelLen, nil, 0) == 0, level >= 1 {
            pressureLevel = Double(min(level, 3))
        } else {
            let total = UInt64(stats.internal_page_count + stats.wire_count
                + stats.compressor_page_count + stats.free_count + stats.external_page_count)
            let freeRatio = Double(stats.free_count) / Double(max(total, 1))
            pressureLevel = freeRatio < 0.05 ? 3 : (freeRatio < 0.15 ? 2 : 1)
        }

        return MemoryStats(
            usedBytes: Double(used),
            pressureLevel: pressureLevel,
            swapBytes: swapUsageBytes() ?? 0
        )
    }

    /// E4：swap 实际使用量（sysctl vm.swapusage；解析失败 → nil 优雅降级）。
    static func swapUsageBytes() -> Double? {
        var size = 0
        sysctlbyname("vm.swapusage", nil, &size, nil, 0)
        guard size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("vm.swapusage", &buffer, &size, nil, 0) == 0 else { return nil }
        return parseSwapUsage(buffer.cStringDecoded())
    }

    /// 解析 "Swap usage: total = 2048.0M used = 512.0M free = 1536.0M (encrypted)"。
    static func parseSwapUsage(_ text: String) -> Double? {
        guard let usedRange = text.range(of: "used = ") else { return nil }
        let rest = text[usedRange.upperBound...]
        let token = rest.prefix(while: { !$0.isWhitespace })
        guard let value = Double(token.prefix(while: { $0.isNumber || $0 == "." })),
              value >= 0, !token.isEmpty else { return nil }
        let unit = token.drop(while: { $0.isNumber || $0 == "." }).first
        switch unit {
        case "G": return value * 1024 * 1024 * 1024
        case "K": return value * 1024
        case "T": return value * 1024 * 1024 * 1024 * 1024
        default: return value * 1024 * 1024
        }
    }
}

/// 网络与磁盘采样器（getifaddrs 差分；磁盘 IO 差分依赖 IOKit，POC-T5 后接入）。
public final class NetworkDiskSampler: MetricSampling, @unchecked Sendable {

    /// 每接口 32 位计数器（内核 if_data.ifi_ibytes/ifi_obytes 实际为 32 位；即使
    /// RTM_IFLIST2 的 if_data64 高 32 位在 macOS 26 也恒 0——实测验证）。
    struct IfCounters: Equatable {
        var rx: UInt32
        var tx: UInt32
    }
    struct NetSnapshot: Equatable {
        let interfaces: [String: IfCounters]
        let at: Date
    }
    struct DiskSnapshot: Equatable {
        let readBytes: Int64
        let writeBytes: Int64
        let at: Date
    }

    private let lock = NSLock()
    private var lastNet: NetSnapshot?
    private var lastDisk: DiskSnapshot?

    public init() {}

    public func sample() async -> MetricBatch {
        // 同步方法内持锁（async 上下文禁 NSLock，Swift 6）
        sampleSync()
    }

    func sampleSync() -> MetricBatch {
        lock.lock(); defer { lock.unlock() }
        var samples: [MetricSampleValue] = []

        if let net = Self.networkRates(previous: lastNet) {
            lastNet = net.snapshot
            samples.append(MetricSampleValue(kind: .networkRx, value: net.rx))
            samples.append(MetricSampleValue(kind: .networkTx, value: net.tx))
        }
        if let disk = Self.diskRates(previous: lastDisk) {
            lastDisk = disk.snapshot
            samples.append(MetricSampleValue(kind: .diskRead, value: disk.read))
            samples.append(MetricSampleValue(kind: .diskWrite, value: disk.write))
        }
        return MetricBatch(timestamp: Date(), samples: samples)
    }

    /// 网络速率差分（正确实时上传/下载）：
    /// getifaddrs 读物理接口 `en*`（Wi-Fi/以太网）的 32 位累计计数——内核计数实际为 32 位
    /// （实测：macOS 26 RTM_IFLIST2 的 if_data64 高 32 位恒 0），故做 **per-interface 回绕补偿差分**；
    /// 排除 lo0/awdl0/llw0/utun*/bridge* 等虚拟接口（与 en* 重复计算且接口增删会使合计跳变）。
    static func networkRates(previous: NetSnapshot?) -> (rx: Double, tx: Double, snapshot: NetSnapshot)? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var counters: [String: IfCounters] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let ifa = current.pointee
            if let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_LINK),
               let dataPtr = ifa.ifa_data {
                let name = String(cString: ifa.ifa_name)
                if name.hasPrefix("en") {   // 物理接口（Wi-Fi/以太网）
                    let data = dataPtr.assumingMemoryBound(to: if_data.self)
                    counters[name] = IfCounters(
                        rx: data.pointee.ifi_ibytes,
                        tx: data.pointee.ifi_obytes)
                }
            }
            cursor = ifa.ifa_next
        }
        let snapshot = NetSnapshot(interfaces: counters, at: Date())

        guard let previous else { return (0, 0, snapshot) }
        let elapsed = snapshot.at.timeIntervalSince(previous.at)
        guard elapsed > 0.1 else { return (0, 0, snapshot) }
        var rxBytes = 0.0
        var txBytes = 0.0
        for (name, current) in counters {
            guard let last = previous.interfaces[name] else { continue }   // 新接口无基线
            rxBytes += Double(Self.wrapDelta(current.rx, last.rx))
            txBytes += Double(Self.wrapDelta(current.tx, last.tx))
        }
        return (rxBytes / elapsed, txBytes / elapsed, snapshot)
    }

    /// 32 位计数器差分（跨 4GB 回绕补偿：当前 < 上次视为回绕）。
    static func wrapDelta(_ current: UInt32, _ last: UInt32) -> UInt32 {
        current >= last ? current - last : (UInt32.max - last) + current + 1
    }

    /// 磁盘 IO 差分：依赖 IOKit DLDiskStatistics（POC-T5 真机校准后接入），
    /// 当前返回 nil（E6 未启用时 UI 显示「本机型不支持」而非伪造数据，基线 6.4）。
    static func diskRates(previous: DiskSnapshot?) -> (read: Double, write: Double, snapshot: DiskSnapshot)? {
        nil
    }
}