import AppKit
import IOKit
import IOKit.ps
import CHardware
import KVMHubShared

/// Battery status plus the macOS native maximum charge limit.
/// macOS 26+ removed the SMC charge-inhibit keys third-party limiters relied on, so the system's own
/// PowerUI limit is used instead — it needs no root helper and survives sleep.
/// Discharge and calibration do need the SMC, which goes through the root helper.
final class BatteryManager: ObservableObject {
    /// Calibration: full charge, deep discharge, full charge, hold, back to the limit.
    struct Calibration: Codable, Equatable {
        enum Step: String, Codable { case chargeFull, discharge, rechargeFull, hold }
        var step: Step
        var savedLimit: Int
        var holdUntil: Date?
    }
    /// Live electrical readings from AppleSmartBattery (watts are positive into the battery / system).
    struct Telemetry: Equatable {
        var amperage: Double = 0          // A, + charging / - discharging
        var voltage: Double = 0           // V
        var batteryPower: Double = 0      // W, + charging / - discharging
        var systemLoad: Double = 0        // W used by the Mac
        var adapterPower: Double = 0      // W drawn from the adapter
        var adapterRated: Int?            // W
        var adapterVoltage: Double?       // V
        var adapterCurrent: Double?       // A
        var adapterName: String?
        var designCapacity: Int?          // mAh
        var fullCapacity: Int?            // mAh
        var remainingCapacity: Int?       // mAh

        /// True charge level from mAh; macOS holds its displayed % at 100 for a while after a full charge.
        var rawPercent: Double? {
            guard let r = remainingCapacity, let f = fullCapacity, f > 0 else { return nil }
            return min(100, Double(r) / Double(f) * 100)
        }
    }

    struct Sample: Codable, Identifiable {
        var date: Date
        var percent: Int
        var temperature: Double?
        var systemLoad: Double
        var id: Date { date }
    }

    static let calibrationFloor = 15
    static let historyLength: TimeInterval = 24 * 3600
    static let sampleInterval: TimeInterval = 60
    static let calibrationHold: TimeInterval = 3600

    @Published private(set) var hasBattery = false
    @Published private(set) var percent = 0
    @Published private(set) var isCharging = false
    @Published private(set) var onAC = false
    @Published private(set) var minutesRemaining: Int?
    @Published private(set) var cycleCount: Int?
    @Published private(set) var healthPercent: Int?
    @Published private(set) var temperature: Double?
    /// Watts and amps change on every refresh. They live in their own object so only the views
    /// that show them re-render, not everything that observes the battery.
    let live = BatteryLive()
    var telemetry: Telemetry { live.telemetry }
    @Published private(set) var history: [Sample] = []

    @Published private(set) var limitSupported = false
    @Published private(set) var limit = 100
    @Published private(set) var availableLimits: [Int] = []

    @Published private(set) var helperInstalled = false
    @Published private(set) var helperOutdated = false
    @Published private(set) var helperError: String?
    @Published private(set) var dischargeTarget = 0
    @Published private(set) var calibration: Calibration? { didSet { Prefs.setCodable(calibration, "battery.calibration") } }
    @Published private(set) var actionError: String?
    /// Limit to restore after a one-off charge to 100% ("Tam doldur"); nil when not topping up.
    @Published private(set) var topUpRestoreLimit: Int? { didSet { Prefs.set(topUpRestoreLimit, "battery.topUp") } }
    /// The one-off charge reached 100%; the limit comes back when the adapter is unplugged.
    @Published private(set) var topUpFull = false { didSet { Prefs.set(topUpFull, "battery.topUpFull") } }

    var isToppingUp: Bool { topUpRestoreLimit != nil }

    var isDischarging: Bool { dischargeTarget > 0 }
    private let helper = HelperClient.shared

    private var runLoopSource: CFRunLoopSource?
    private var timer: Timer?
    private var sampleTimer: Timer?
    private let smc = smc_open()
    private static let historyURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KVMHub", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("battery-history.json")
    }()

    /// Plain-language explanation of what the battery is doing.
    var explanation: String {
        guard hasBattery else { return String(localized: "Bu Mac'te pil yok.") }
        if let c = calibration {
            switch c.step {
            case .chargeFull, .rechargeFull:
                return onAC ? String(localized: "Kalibrasyon için pil %100'e şarj ediliyor. Adaptörü çıkarmayın.")
                            : String(localized: "Kalibrasyon bekliyor: devam etmesi için adaptörü takın.")
            case .discharge:
                return String(localized: "Kalibrasyon için adaptör devre dışı; Mac pilden çalışıyor ve pil %\(Self.calibrationFloor)'e kadar boşalacak.")
            case .hold:
                return String(localized: "Pil %100'de bir süre bekletiliyor; ardından şarj sınırı %\(c.savedLimit)'e geri dönülecek.")
            }
        }
        if isToppingUp {
            let restore = topUpRestoreLimit ?? limit
            return topUpFull
                ? String(localized: "Pil dolu. Adaptörü çıkardığınızda şarj sınırı %\(restore)'e geri döner; takılıyken dönseydi macOS pili hemen %\(restore)'e boşaltırdı.")
                : String(localized: "Pil bir seferliğine %100'e dolduruluyor. Adaptörü çıkardığınızda şarj sınırı %\(restore)'e geri döner.")
        }
        if isDischarging {
            var text = String(localized: "Adaptör takılı ama devre dışı; Mac pilden çalışıyor. Pil %\(dischargeTarget)'e inince adaptör kendiliğinden açılır. Kapak kapalıyken uyumaması için uyku bu sürede kapalı; kabloyu çekerseniz deşarj durur ve uyku geri gelir.")
            if let raw = telemetry.rawPercent, Double(percent) - raw >= 1 {
                let real = String(format: "%.1f", locale: .ui, raw)
                text += String(localized: " macOS göstergeyi tam şarjdan sonra bir süre %\(percent)'de tutar; pilin gerçek doluluğu şu an %\(real).")
            }
            return text
        }
        if isCharging {
            return limit < 100 ? String(localized: "Pil şarj oluyor ve %\(limit)'de duracak.") : String(localized: "Pil %100'e kadar şarj oluyor.")
        }
        if onAC {
            if limit < 100, percent > limit {
                return String(localized: "Pil sınırın üzerinde. macOS şarjı durdurdu; pil %\(limit)'e yavaşça inecek, Mac adaptörden de beslenecek.")
            }
            if limit < 100, percent >= limit - 1 {
                return String(localized: "Pil %\(limit) sınırında tutuluyor. Mac doğrudan adaptörden çalışıyor, pil dinleniyor.")
            }
            return String(localized: "Adaptör takılı, şarj şu an yapılmıyor (macOS sıcaklık ya da optimize şarj nedeniyle bekletiyor olabilir).")
        }
        if let m = minutesRemaining {
            return String(localized: "Mac pilden çalışıyor. Bu kullanımla yaklaşık \(m / 60) sa \(m % 60) dk kaldı.")
        }
        return String(localized: "Mac pilden çalışıyor.")
    }

    var statusText: String {
        guard hasBattery else { return String(localized: "Pil yok") }
        if isDischarging { return String(localized: "%\(dischargeTarget)'e kadar deşarj ediliyor") }
        if isCharging { return String(localized: "Şarj oluyor") }
        if onAC { return percent >= limit - 1 && limit < 100 ? String(localized: "Sınırda, adaptörden çalışıyor") : String(localized: "Adaptöre bağlı, şarj olmuyor") }
        return String(localized: "Pilden çalışıyor")
    }

    var calibrationText: String? {
        guard let c = calibration else { return nil }
        switch c.step {
        case .chargeFull: return onAC ? String(localized: "Kalibrasyon 1/4: %100'e şarj ediliyor") : String(localized: "Kalibrasyon 1/4: adaptörü takın")
        case .discharge: return String(localized: "Kalibrasyon 2/4: %\(Self.calibrationFloor)'e deşarj ediliyor")
        case .rechargeFull: return onAC ? String(localized: "Kalibrasyon 3/4: %100'e şarj ediliyor") : String(localized: "Kalibrasyon 3/4: adaptörü takın")
        case .hold:
            let mins = max(0, Int((c.holdUntil ?? Date()).timeIntervalSinceNow / 60))
            return String(localized: "Kalibrasyon 4/4: %100'de bekleniyor (\(mins) dk)")
        }
    }

    init() {
        calibration = Prefs.codable("battery.calibration", as: Calibration.self)
        topUpRestoreLimit = UserDefaults.standard.object(forKey: "battery.topUp") as? Int
        topUpFull = Prefs.bool("battery.topUpFull", default: false)
        if let data = try? Data(contentsOf: Self.historyURL),
           let saved = try? JSONDecoder().decode([Sample].self, from: data) {
            history = saved.filter { $0.date > Date().addingTimeInterval(-Self.historyLength) }
        }
        refresh()
        recordSample()
        sampleTimer = Timer.scheduledTimer(withTimeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
            self?.recordSample()
        }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<BatteryManager>.fromOpaque(ctx).takeUnretainedValue().refresh()
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            runLoopSource = src
        }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        readPowerSource()
        readSmartBattery()
        update(\.limitSupported, mcl_supported())
        if limitSupported {
            var buf = [Int32](repeating: 0, count: 16)
            let n = Int(mcl_available(&buf, 16))
            update(\.availableLimits, buf.prefix(n).map(Int.init).sorted())
            let current = Int(mcl_get_limit())
            if current > 0 { update(\.limit, current) }
        }
        refreshHelper()
    }

    /// Assigning a @Published property notifies observers even when the value is the same;
    /// periodic refreshes go through this so unchanged readings don't re-render anything.
    private func update<T: Equatable>(_ key: ReferenceWritableKeyPath<BatteryManager, T>, _ value: T) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    // MARK: Discharge

    private func refreshHelper() {
        update(\.helperInstalled, helper.isInstalled)
        helper.status { [weak self] status in
            guard let self else { return }
            self.update(\.helperOutdated, status.map { $0.version < HelperConstants.version } ?? false)
            self.update(\.helperError, status?.error)
            self.update(\.dischargeTarget, status?.dischargeTarget ?? 0)
            self.advanceCalibration()
            self.advanceTopUp()
        }
    }

    func startDischarge(to target: Int) {
        actionError = nil
        helper.startDischarge(to: target) { [weak self] ok, error in
            if !ok { self?.actionError = error }
            self?.refresh()
        }
    }

    func stopDischarge() {
        helper.stopDischarge { [weak self] _ in self?.refresh() }
    }

    func installHelper() {
        do {
            try helper.install()
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refresh() }
    }

    func uninstallHelper() {
        stopCalibration()
        do { try helper.uninstall() } catch { actionError = error.localizedDescription }
        refresh()
    }

    // MARK: Top up

    /// Charge to 100% once, then return to the current limit.
    func startTopUp() {
        guard limit < 100, !isToppingUp else { return }
        actionError = nil
        let restore = limit
        guard setLimit(100) else {
            actionError = String(localized: "Şarj sınırı değiştirilemedi. Sistem Ayarları > Pil'den sınırı geçici olarak %100 yapabilirsiniz.")
            return
        }
        if isDischarging { stopDischarge() }
        topUpFull = false
        topUpRestoreLimit = restore
    }

    func stopTopUp() {
        guard let restore = topUpRestoreLimit else { return }
        topUpRestoreLimit = nil
        topUpFull = false
        setLimit(restore)
    }

    /// Waits for 100%, then for the adapter to come out. Restoring the limit while it's plugged in
    /// would make macOS run the battery straight back down to the limit, losing the full charge.
    private func advanceTopUp() {
        guard isToppingUp else { return }
        if percent >= 100, !topUpFull { topUpFull = true }
        if topUpFull, !onAC { stopTopUp() }
    }

    // MARK: Calibration

    func startCalibration() {
        actionError = nil
        calibration = Calibration(step: .chargeFull, savedLimit: topUpRestoreLimit ?? limit, holdUntil: nil)
        topUpRestoreLimit = nil
        topUpFull = false
        setLimit(100)
        advanceCalibration()
    }

    func stopCalibration() {
        guard let c = calibration else { return }
        calibration = nil
        if isDischarging { stopDischarge() }
        setLimit(c.savedLimit)
    }

    /// Driven by battery refreshes; state is persisted so it resumes after the app restarts.
    private func advanceCalibration() {
        guard var c = calibration else { return }
        switch c.step {
        case .chargeFull:
            if limit != 100 { setLimit(100) }
            if percent >= 100 {
                c.step = .discharge
                calibration = c
                startDischarge(to: Self.calibrationFloor)
            }
        case .discharge:
            if percent <= Self.calibrationFloor + 1 {
                c.step = .rechargeFull
                calibration = c
            } else if !isDischarging, helperInstalled {
                // Discharge was interrupted (sleep, unplug); ask again.
                startDischarge(to: Self.calibrationFloor)
            }
        case .rechargeFull:
            if limit != 100 { setLimit(100) }
            if percent >= 100 {
                c.step = .hold
                c.holdUntil = Date().addingTimeInterval(Self.calibrationHold)
                calibration = c
            }
        case .hold:
            if Date() >= c.holdUntil ?? Date() {
                calibration = nil
                setLimit(c.savedLimit)
            }
        }
    }

    @discardableResult
    func setLimit(_ value: Int) -> Bool {
        guard mcl_set_limit(Int32(value)) else { return false }
        limit = value
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refresh() }
        return true
    }

    static func openSystemBatterySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: History

    private func recordSample() {
        readSmartBattery()
        guard hasBattery else { return }
        history.append(Sample(date: Date(), percent: percent, temperature: temperature, systemLoad: telemetry.systemLoad))
        let cutoff = Date().addingTimeInterval(-Self.historyLength)
        if let first = history.firstIndex(where: { $0.date > cutoff }), first > 0 { history.removeFirst(first) }
        if history.count % 10 == 0, let data = try? JSONEncoder().encode(history) {
            try? data.write(to: Self.historyURL, options: .atomic)
        }
    }

    /// Faster refresh of the live readings while a window showing them is open.
    func refreshTelemetry() {
        readPowerSource()
        readSmartBattery()
    }

    private func readPowerSource() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }
            update(\.hasBattery, true)
            update(\.percent, d[kIOPSCurrentCapacityKey] as? Int ?? 0)
            update(\.isCharging, d[kIOPSIsChargingKey] as? Bool ?? false)
            update(\.onAC, d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
            let minutes = (isCharging ? d[kIOPSTimeToFullChargeKey] : d[kIOPSTimeToEmptyKey]) as? Int ?? -1
            update(\.minutesRemaining, minutes > 0 ? minutes : nil)
        }
    }

    private func readSmartBattery() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let d = props?.takeRetainedValue() as? [String: Any]
        else { return }
        update(\.cycleCount, d["CycleCount"] as? Int)
        let battery = d["BatteryData"] as? [String: Any]
        func int(_ key: String) -> Int? { d[key] as? Int ?? battery?[key] as? Int }
        let design = int("DesignCapacity")
        let nominal = int("NominalChargeCapacity") ?? int("AppleRawMaxCapacity")
        if let design, let nominal, design > 0 {
            update(\.healthPercent, min(100, Int((Double(nominal) / Double(design) * 100).rounded())))
        }

        // macOS 26+ dropped "Temperature" from the registry; the SMC battery sensor still has it.
        if let t = d["Temperature"] as? Int {
            update(\.temperature, Double(t) / 100)
        } else {
            var raw: Float = 0
            if withUnsafeMutableBytes(of: &raw, { smc_read(smc, "TB0T", $0.baseAddress!.assumingMemoryBound(to: UInt8.self), 4) }) == 4,
               raw > 0, raw < 100 {
                update(\.temperature, Double(raw))
            }
        }

        let power = d["PowerTelemetryData"] as? [String: Any] ?? [:]
        let adapter = d["AdapterDetails"] as? [String: Any] ?? [:]
        var t = Telemetry()
        t.amperage = Double(d["Amperage"] as? Int ?? 0) / 1000
        t.voltage = Double(d["Voltage"] as? Int ?? 0) / 1000
        t.batteryPower = (power["BatteryPower"] as? Int).map { Double($0) / 1000 } ?? t.amperage * t.voltage
        t.systemLoad = Double(power["SystemLoad"] as? Int ?? 0) / 1000
        t.adapterPower = onAC ? Double(power["SystemPowerIn"] as? Int ?? 0) / 1000 : 0
        if onAC {
            t.adapterRated = adapter["Watts"] as? Int
            t.adapterVoltage = (adapter["AdapterVoltage"] as? Int).map { Double($0) / 1000 }
            t.adapterCurrent = (adapter["Current"] as? Int).map { Double($0) / 1000 }
            t.adapterName = adapter["Description"] as? String
        }
        t.designCapacity = design
        t.fullCapacity = int("FullChargeCapacity") ?? nominal
        t.remainingCapacity = int("RemainingCapacity") ?? int("AppleRawCurrentCapacity")
        // Avoid invalidating every observer when nothing moved.
        if t != live.telemetry { live.telemetry = t }
    }
}

/// Live electrical readings, observed separately from `BatteryManager`.
final class BatteryLive: ObservableObject {
    @Published fileprivate(set) var telemetry = BatteryManager.Telemetry()
}
