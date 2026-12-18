import CHardware
import Foundation
import IOKit

/// CPU, GPU, memory and chip temperature for the panel's system row. Sampled every 2 s, and only
/// while a view shows them, so nothing runs in the background.
final class SystemStats: ObservableObject {
    enum Metric: String, CaseIterable, Identifiable {
        case cpu, gpu, memory, temperature, fans
        var id: String { rawValue }

        var title: String {
            switch self {
            case .cpu: "CPU"
            case .gpu: "GPU"
            case .memory: String(localized: "Bellek")
            case .temperature: String(localized: "Sıcaklık")
            case .fans: String(localized: "Fan")
            }
        }
    }

    /// Percent, 0...100; nil until the first sample (or when the Mac doesn't report it).
    @Published private(set) var cpu: Double?
    @Published private(set) var gpu: Double?
    /// Bytes in use, counted like Activity Monitor's "Memory Used" (app + wired + compressed).
    @Published private(set) var memoryUsed: Double?
    let memoryTotal = Double(ProcessInfo.processInfo.physicalMemory)
    /// "Apple M1 Pro".
    static let chipName: String = {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var name = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0)
        return String(cString: name)
    }()
    /// °C, the average of the chip's die sensors.
    @Published private(set) var temperature: Double?
    /// The last five minutes of samples taken while something showed them (gaps while nothing did).
    @Published private(set) var history: [Sample] = []

    struct Sample: TimedSample {
        let date: Date
        let cpu: Double?
        let gpu: Double?
        let memory: Double?  // bytes
        let temperature: Double?
        let fan: Double?  // rpm, average of the fans
    }

    @Published var enabled: Bool { didSet { Prefs.set(enabled, "stats.enabled") } }
    /// Which values the row shows, in `Metric.allCases` order.
    @Published var shown: Set<Metric> { didSet { Prefs.set(shown.map(\.rawValue), "stats.metrics") } }

    var temperatureAvailable: Bool { Self.thermal.available }
    var fansAvailable: Bool { Self.fanReader.count > 0 }
    /// The fastest fan's top speed, rpm.
    var fanTopSpeed: Double { Self.fanReader.maximum.max() ?? 0 }
    /// RPM per fan; empty on Macs without fans.
    @Published private(set) var fans: [Double] = []
    /// How close the busiest fan is to its top speed, 0...1.
    var fanLoad: Double? {
        let max = Self.fanReader.maximum
        guard !fans.isEmpty, fans.count == max.count else { return nil }
        return zip(fans, max).map { $1 > 0 ? $0 / $1 : 0 }.max()
    }

    func isAvailable(_ metric: Metric) -> Bool {
        switch metric {
        case .temperature: temperatureAvailable
        case .fans: fansAvailable
        default: true
        }
    }

    var visibleMetrics: [Metric] {
        Metric.allCases.filter { shown.contains($0) && isAvailable($0) }
    }

    private let queue = DispatchQueue(label: "kvmhub.stats")
    private var timer: DispatchSourceTimer?
    private var viewers = 0
    private var lastTicks: (busy: UInt64, total: UInt64)?

    init() {
        enabled = Prefs.bool("stats.enabled", default: true)
        shown = Set((Prefs.strings("stats.metrics") ?? Metric.allCases.map(\.rawValue)).compactMap(Metric.init(rawValue:)))
    }

    func toggle(_ metric: Metric) {
        if shown.contains(metric) { shown.remove(metric) } else { shown.insert(metric) }
    }

    /// Views call this from onAppear/onDisappear.
    func setVisible(_ visible: Bool) {
        viewers = max(0, viewers + (visible ? 1 : -1))
        if viewers > 0, timer == nil {
            let t = DispatchSource.makeTimerSource(queue: queue)
            // CPU load is a difference between two readings: the first one comes quickly.
            t.schedule(deadline: .now(), repeating: 2, leeway: .milliseconds(200))
            t.setEventHandler { [weak self] in self?.sample() }
            t.resume()
            timer = t
            queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.sample() }
        } else if viewers == 0 {
            timer?.cancel()
            timer = nil
        }
    }

    // MARK: Sampling (on `queue`)

    private func sample() {
        let cpu = cpuLoad()
        let gpu = Self.gpuLoad()
        let memory = Self.memoryInUse()
        let temperature = Self.thermal.average()
        let fans = Self.fanReader.speeds()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let cpu, self.cpu != cpu { self.cpu = cpu }
            if self.gpu != gpu { self.gpu = gpu }
            if self.memoryUsed != memory { self.memoryUsed = memory }
            if self.temperature != temperature { self.temperature = temperature }
            if self.fans != fans { self.fans = fans }
            self.history.append(Sample(date: Date(), cpu: cpu, gpu: gpu, memory: memory, temperature: temperature,
                                       fan: fans.isEmpty ? nil : fans.reduce(0, +) / Double(fans.count)))
            if self.history.count > 150 { self.history.removeFirst(self.history.count - 150) }
        }
    }

    private func cpuLoad() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)  // user, system, nice
        let total = busy + UInt64(t.2)                       // + idle
        defer { lastTicks = (busy, total) }
        guard let last = lastTicks, total > last.total else { return nil }
        return Double(busy - last.busy) / Double(total - last.total) * 100
    }

    private static func memoryInUse() -> Double? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let app = UInt64(stats.internal_page_count) - UInt64(min(stats.purgeable_count, stats.internal_page_count))
        let pages = app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        return Double(pages) * Double(vm_kernel_page_size)
    }

    /// The GPU driver's own utilization figure (what Activity Monitor's GPU History shows).
    private static func gpuLoad() -> Double? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var load: Double?
        while case let service = IOIteratorNext(it), service != 0 {
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any],
                  let value = (stats["Device Utilization %"] as? NSNumber)?.doubleValue
            else { continue }
            load = max(load ?? 0, value)
        }
        return load
    }

    // MARK: Temperature

    /// Apple silicon reports its sensors only through the private HID event system (what
    /// `powermetrics` and menu bar monitors read). Without it, the temperature is simply hidden.
    private static let thermal = Thermal()

    private final class Thermal {
        private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
        private typealias SetMatching = @convention(c) (AnyObject, CFDictionary) -> Int32
        private typealias CopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
        private typealias CopyProperty = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
        private typealias CopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
        private typealias GetFloat = @convention(c) (AnyObject, Int32) -> Double

        private static let temperatureEvent: Int64 = 15  // kIOHIDEventTypeTemperature
        private let copyEvent: CopyEvent?
        private let getFloat: GetFloat?
        /// Kept alive: the sensor services stop answering once their client is released.
        private let client: AnyObject?
        /// The die sensors ("PMU tdie…"), else any PMU sensor on chips that name them differently.
        private let sensors: [AnyObject]

        var available: Bool { !sensors.isEmpty }

        init() {
            let lib = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
            func fn<T>(_ name: String, _: T.Type) -> T? { dlsym(lib, name).map { unsafeBitCast($0, to: T.self) } }
            copyEvent = fn("IOHIDServiceClientCopyEvent", CopyEvent.self)
            getFloat = fn("IOHIDEventGetFloatValue", GetFloat.self)
            guard let create = fn("IOHIDEventSystemClientCreate", Create.self),
                  let setMatching = fn("IOHIDEventSystemClientSetMatching", SetMatching.self),
                  let copyServices = fn("IOHIDEventSystemClientCopyServices", CopyServices.self),
                  let copyProperty = fn("IOHIDServiceClientCopyProperty", CopyProperty.self),
                  let client = create(kCFAllocatorDefault)?.takeRetainedValue()
            else { client = nil; sensors = []; return }
            self.client = client
            // Usage page 0xff00, usage 5: Apple's temperature sensors.
            _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
            let all = (copyServices(client)?.takeRetainedValue() as? [AnyObject] ?? []).map { service in
                (service, copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String ?? "")
            }
            let die = all.filter { $0.1.hasPrefix("PMU tdie") }
            sensors = (die.isEmpty ? all.filter { $0.1.hasPrefix("PMU t") } : die).map(\.0)
        }

        func average() -> Double? {
            guard let copyEvent, let getFloat else { return nil }
            let values = sensors.compactMap { sensor -> Double? in
                guard let event = copyEvent(sensor, Self.temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
                let v = getFloat(event, Int32(Self.temperatureEvent << 16))
                return v > 0 && v < 150 ? v : nil
            }
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
    }

    // MARK: Fans

    /// Fan speeds from the SMC (reading needs no root). Apple silicon stores them as 32-bit floats.
    private static let fanReader = Fans()

    private final class Fans {
        private let smc = smc_open()
        let count: Int
        let maximum: [Double]

        init() {
            let conn = smc
            var n: UInt8 = 0
            count = conn != 0 && smc_read(conn, "FNum", &n, 1) == 1 ? Int(n) : 0
            maximum = (0..<count).map { Self.float(conn, "F\($0)Mx") ?? 0 }
        }

        func speeds() -> [Double] {
            let values = (0..<count).compactMap { Self.float(smc, "F\($0)Ac") }
            return values.count == count ? values.map { max(0, $0) } : []
        }

        private static func float(_ conn: io_connect_t, _ key: String) -> Double? {
            var raw: Float32 = 0
            let n = withUnsafeMutableBytes(of: &raw) { smc_read(conn, key, $0.baseAddress!.assumingMemoryBound(to: UInt8.self), 4) }
            return n == 4 ? Double(raw) : nil
        }
    }
}
