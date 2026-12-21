import AppKit
import BreezeCore
import Combine
import Darwin
import Foundation

/// System counters only. App sampling runs on demand or while its live list is visible.
@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var sample: SystemSample
    private(set) var cpuHistory: [Double] = []
    private(set) var memoryHistory: [Double] = []
    private(set) var diskHistory: [Double] = []
    private var updates: Task<Void, Never>?
    private var lastCPU: SystemSample.Counters?
    private(set) var history = LoadHistory()
    private(set) var cpuReady = false
    private(set) var cpu: Double = 0
    private var pressureEvents: DispatchSourceMemoryPressure?
    @Published private var eventPressure: MemoryPressure?
    @Published private(set) var baseline: Baseline?

    struct Baseline {
        let date: Date
        let cpu: Double
        let memory: Int64
        let free: Int64
    }

    var recentCPU: Double? {
        guard cpuReady, cpuHistory.count >= 3 else { return nil }
        return cpuHistory.suffix(3).reduce(0, +) / 3
    }

    func captureBaseline() {
        guard let recentCPU, memoryReady, diskTotal > 0 else { return }
        baseline = Baseline(date: Date(), cpu: recentCPU, memory: memoryUsed, free: diskFree)
    }

    func clearBaseline() { baseline = nil }

    var memoryUsed: Int64 { sample.used }
    var memoryTotal: Int64 { sample.physical }
    var memoryReady: Bool { sample.hasVM && memoryTotal > 0 }
    var memoryPercent: Double { memoryReady ? Double(memoryUsed) / Double(memoryTotal) * 100 : 0 }
    var diskFree: Int64 { sample.disk.available }
    var diskTotal: Int64 { sample.disk.total }
    var diskPercent: Double { diskTotal > 0 ? Double(diskTotal - diskFree) / Double(diskTotal) * 100 : 0 }
    var pressure: MemoryPressure? { sample.pressure ?? eventPressure }

    var alertSymbol: String? {
        switch history.active {
        case .heat: "thermometer.high"
        case .pressure, .swap: "memorychip.fill"
        case .cpu: "cpu.fill"
        case nil: nil
        }
    }

    var advice: String {
        if sample.heat == .critical || sample.heat == .serious { return "设备温度较高，建议暂停高负载任务" }
        if pressure == .critical || pressure == .warning { return "内存压力偏高，建议退出闲置应用" }
        if diskTotal > 0 && diskFree < min(diskTotal / 10, 20_000_000_000) { return "磁盘空间吃紧，建议检查大文件" }
        if history.active == .swap { return "内存交换活跃，可检查闲置应用和网页" }
        if history.active == .cpu {
            return "CPU 持续繁忙，查看高占用应用"
        }
        if !memoryReady || !cpuReady { return "正在采集系统负载" }
        if pressure == nil && memoryPercent > 90 { return "内存占用较高，可检测近期交换活动" }
        if cpu > 80 { return "CPU 正在忙碌，留意后续变化" }
        return "当前负载平稳，无需手动优化"
    }

    init() {
        let first = SystemSample.read()
        sample = first
        lastCPU = first.counters
        if first.pressure == nil {
            let events = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
            events.setEventHandler { [weak self] in
                guard let self, let event = self.pressureEvents?.data else { return }
                if event.contains(.critical) { self.eventPressure = .critical }
                else if event.contains(.warning) { self.eventPressure = .warning }
                else if event.contains(.normal) { self.eventPressure = .normal }
            }
            pressureEvents = events
            events.resume()
        }
        updates = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: tick == 0 ? 600_000_000 : 3_000_000_000) }
                catch { return }
                guard let disk = self?.sample.disk else { return }
                tick += 1
                let reuse = tick % 4 == 0 || disk.total == 0 || self?.baseline != nil ? nil : disk
                let reading = await Task.detached(priority: .utility) {
                    SystemSample.read(reuse)
                }.value
                self?.ingest(reading)
            }
        }
    }

    deinit {
        updates?.cancel()
        pressureEvents?.cancel()
    }

    private func ingest(_ next: SystemSample) {
        let measurement = next.counters?.load(after: lastCPU)
        lastCPU = next.counters
        cpuReady = measurement != nil
        cpu = measurement ?? 0
        history.record(at: Date(), cpu: measurement, pressure: next.pressure ?? eventPressure,
                       hot: next.heat == .serious || next.heat == .critical, swap: next.swapCounters)
        sample = next
        if cpuReady { append(cpu, to: &cpuHistory) }
        if memoryReady { append(memoryPercent, to: &memoryHistory) }
        if diskTotal > 0 { append(diskPercent, to: &diskHistory) }
    }

    private func append(_ value: Double, to trace: inout [Double]) {
        trace.append(value)
        if trace.count > 40 { trace.removeFirst() }
    }
}

typealias MemoryPressure = SpeedDiagnosis.Pressure

struct SystemSample: Sendable {
    struct Counters: Sendable {
        let user, system, idle, nice: UInt32

        func load(after old: Counters?) -> Double? {
            guard let old else { return nil }
            // Each Mach counter wraps independently at UInt32.max.
            let busy = UInt64(user &- old.user) + UInt64(system &- old.system) + UInt64(nice &- old.nice)
            let total = busy + UInt64(idle &- old.idle)
            return total > 0 ? 100 * Double(busy) / Double(total) : nil
        }
    }

    struct Disk: Sendable {
        var total: Int64 = 0
        var available: Int64 = 0

        static func read() -> Disk {
            let volume = FileManager.default.homeDirectoryForCurrentUser
            guard let values = try? volume.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
                  let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity,
                  total > 0, free >= 0 else { return Disk() }
            return Disk(total: Int64(total), available: Int64(min(free, total)))
        }
    }

    let counters: Counters?
    let hasVM: Bool
    let used: Int64
    let physical: Int64
    let compressed: Int64
    let pressure: MemoryPressure?
    let swap: Int64?
    let swapCounters: SpeedDiagnosis.Traffic?
    let disk: Disk
    let heat: ProcessInfo.ThermalState

    static func read(_ cached: Disk? = nil) -> SystemSample {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var info = host_cpu_load_info_data_t()
        var length = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let cpuResult = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(length)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &length)
            }
        }
        let (user, system, idle, nice) = info.cpu_ticks
        let counters = cpuResult == KERN_SUCCESS ? Counters(user: user, system: system, idle: idle, nice: nice) : nil

        var vm = vm_statistics64_data_t()
        length = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(length)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &length)
            }
        }
        let physical = Int64(ProcessInfo.processInfo.physicalMemory)
        let pages = Int64(vm.internal_page_count) + Int64(vm.wire_count) +
                    Int64(vm.compressor_page_count) - Int64(vm.purgeable_count)
        let pageSize = Int64(getpagesize())
        let used = min(physical, max(0, pages * pageSize))
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        let hasLevel = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0
        let pressure: MemoryPressure?
        switch hasLevel ? level : 0 {
        case 1: pressure = .normal
        case 2: pressure = .warning
        case 4: pressure = .critical
        default: pressure = nil
        }
        var swap = xsw_usage()
        size = MemoryLayout.size(ofValue: swap)
        let hasSwap = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0
        return SystemSample(counters: counters, hasVM: result == KERN_SUCCESS, used: used, physical: physical,
                            compressed: Int64(vm.compressor_page_count) * pageSize, pressure: pressure,
                            swap: hasSwap ? Int64(swap.xsu_used) : nil,
                            swapCounters: result == KERN_SUCCESS ? .init(
                                incoming: vm.swapins * UInt64(pageSize), outgoing: vm.swapouts * UInt64(pageSize)) : nil,
                            disk: cached ?? Disk.read(),
                            heat: ProcessInfo.processInfo.thermalState)
    }
}
