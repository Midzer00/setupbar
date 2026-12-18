import Cocoa
import CHardware
import IOKit

struct DisplayInfo: Identifiable, Hashable {
    let id: CGDirectDisplayID
    let name: String
    let isBuiltin: Bool
    /// Stable identity across reconnects (vendor:model:serial).
    let key: String
    /// Index into the external DCPAVServiceProxy list; nil for built-in panels.
    let ddcIndex: Int?
}

struct DisplayModeOption: Identifiable, Hashable {
    let id: String
    let width: Int
    let height: Int
    let pixelWidth: Int
    let refresh: Int

    var hiDPI: Bool { pixelWidth > width }
    var label: String {
        "\(width) × \(height)" + (hiDPI ? " HiDPI" : "") + (refresh > 0 ? " · \(refresh) Hz" : "")
    }
}

/// External monitor control: DDC/CI brightness, contrast, volume, input source, plus resolution switching.
final class DisplayManager: ObservableObject {
    enum VCP: UInt8 {
        case brightness = 0x10, contrast = 0x12, input = 0x60, volume = 0x62
    }

    /// Inputs to offer when the monitor doesn't report its own list.
    static let inputSources: [(name: String, code: UInt16)] = [0x0F, 0x10, 0x11, 0x12, 0x1A, 0x1B].map { (portName($0), $0) }

    /// MCCS input codes (VCP 0x60). Vendors differ on USB-C; 0x19/0x1A/0x1B are all seen.
    static func portName(_ code: UInt16) -> String {
        switch code {
        case 0x01: "VGA"
        case 0x03: "DVI"
        case 0x0F: "DisplayPort 1"
        case 0x10: "DisplayPort 2"
        case 0x11: "HDMI 1"
        case 0x12: "HDMI 2"
        case 0x13: "HDMI 3"
        case 0x19, 0x1A, 0x1B: "USB-C"
        default: String(localized: "Giriş 0x\(String(code, radix: 16, uppercase: true))")
        }
    }

    /// What the user calls the device on an input ("Oyun PC'si"), its icon, and whether to list it.
    struct InputDevice: Codable, Equatable {
        var name = ""
        var symbol = ""
        var hidden = false
    }

    /// One input of the selected monitor, ready to show.
    struct InputChoice: Identifiable, Equatable {
        let code: UInt16
        let port: String
        let device: InputDevice
        /// The input this Mac is on (the monitor's current input as seen from here).
        let isThisMac: Bool
        var id: UInt16 { code }

        var title: String {
            if !device.name.isEmpty { return device.name }
            return isThisMac ? DisplayManager.thisMacName : port
        }
        var symbol: String {
            if !device.symbol.isEmpty { return device.symbol }
            return isThisMac ? "laptopcomputer" : "cable.connector"
        }
        /// "Oyun PC'si · HDMI 1", or just the port when there's no device name.
        var menuTitle: String { title == port ? port : "\(title) · \(port)" }
    }

    /// Marketing screenshots show a generic name instead of the owner's computer name.
    static let thisMacName: String = Showcase.isEnabled ? "MacBook Pro" : (Host.current().localizedName ?? String(localized: "Bu Mac"))

    @Published private(set) var displays: [DisplayInfo] = []
    @Published var selectedID: CGDirectDisplayID = 0 {
        didSet { if oldValue != selectedID { selectionChanged() } }
    }
    @Published private(set) var ddcAvailable = false
    @Published private(set) var brightness: Double = 50
    @Published private(set) var contrast: Double = 50
    @Published private(set) var volume: Double = 50
    /// The monitor answers the DDC volume control (0x62).
    private(set) var ddcVolumeAvailable = false
    @Published private(set) var currentInput: UInt16?
    /// The input this Mac is on, per monitor: what the monitor reports while it shows this Mac.
    /// Kept after switching away, so "this Mac" stays on the right input.
    @Published private(set) var macInputs: [String: UInt16] = [:]
    /// Inputs each monitor reports in its capabilities, by DisplayInfo.key (read once, kept).
    @Published private(set) var reportedInputs: [String: [UInt16]] {
        didSet { Prefs.setCodable(reportedInputs, "display.reportedInputs") }
    }
    /// Device names per monitor key, then input code (hex string, for Codable).
    @Published private(set) var inputDevices: [String: [String: InputDevice]] {
        didSet { Prefs.setCodable(inputDevices, "display.inputDevices") }
    }
    /// Built-in panel brightness (0...100); nil when the lid is closed or it can't be controlled.
    @Published private(set) var builtinBrightness: Double?
    @Published private(set) var modes: [DisplayModeOption] = []
    @Published private(set) var currentModeID: String?

    /// What the main brightness slider and keys change on the external monitor.
    enum BrightnessTarget: String { case monitor, macOS }
    @Published var brightnessTarget: BrightnessTarget {
        didSet { Prefs.set(brightnessTarget.rawValue, "display.brightnessTarget") }
    }
    /// macOS-side dimming (gamma) of the selected external monitor, independent of its hardware
    /// brightness. Each monitor keeps its own level.
    @Published private(set) var softwareBrightness: Double
    /// Dimming per monitor (DisplayInfo.key); monitors without an entry use `defaultDimming`.
    private var dimming: [String: Double] { didSet { Prefs.setCodable(dimming, "display.dimming") } }
    private let defaultDimming: Double
    /// With two or more external monitors: the brightness slider and keys change all of them.
    @Published var linkAll: Bool { didSet { Prefs.set(linkAll, "display.linkAll") } }
    /// linkAll only matters when there is more than one external monitor.
    var controlsAll: Bool { linkAll && externals.count > 1 }
    @Published var brightnessKeysEnabled: Bool { didSet { Prefs.set(brightnessKeysEnabled, "display.brightnessKeys") } }
    @Published var showAllModes: Bool { didSet { Prefs.set(showAllModes, "display.allModes"); loadModes() } }
    /// Charge-only monitors, by DisplayInfo.key: picture switched off, so macOS treats them as
    /// unplugged and the cable only charges. They stay off when plugged in again.
    @Published private(set) var detached: [String: DetachedMonitor] {
        didSet { Prefs.setCodable(detached, "display.detached") }
    }

    struct DetachedMonitor: Codable, Equatable {
        var id: CGDirectDisplayID
        var name: String
    }

    /// Called after the set of connected displays changes (debounced).
    var onDisplaysChanged: (([DisplayInfo]) -> Void)?

    private let ddcQueue = DispatchQueue(label: "kvmhub.ddc")
    private var service: CFTypeRef?
    /// DDC services of every external monitor, for "change all" (only touched on ddcQueue).
    private var allServices: [CFTypeRef] = []
    private var pending: [UInt8: (value: UInt16, toAll: Bool)] = [:]
    private var flushing = false
    private let lock = NSLock()
    private var modeObjects: [String: CGDisplayMode] = [:]
    private var reconfigWork: DispatchWorkItem?

    // MARK: Connection churn
    //
    // Some USB-C to HDMI adapters drop the link when anything talks to the monitor while it is
    // still coming up (DDC, mode changes, switching its picture off). The monitor then reconnects,
    // SetupBar reacts again, and it never settles: no picture, windows rescaling on the MacBook.
    // So DDC waits until a new monitor has settled, and a monitor that keeps reconnecting is left
    // completely alone for a while.

    /// External monitors seen in the previous refresh.
    private var lastExternalKeys: Set<String> = []
    /// When each monitor (by key) last appeared.
    private var appearances: [String: [Date]] = [:]
    /// Monitors left alone until the given time.
    private var quietUntil: [String: Date] = [:]
    private var settleWork: DispatchWorkItem?
    /// Seconds a newly connected monitor gets before SetupBar talks to it.
    private static let settleDelay: TimeInterval = 4
    private static let churnWindow: TimeInterval = 30
    private static let churnLimit = 3
    private static let quietPeriod: TimeInterval = 300

    /// True while SetupBar leaves this monitor alone (it kept reconnecting).
    func isQuiet(_ key: String) -> Bool { (quietUntil[key] ?? .distantPast) > Date() }

    /// Records which monitors just appeared; returns the keys that are new this time.
    private func trackAppearances(_ keys: Set<String>) -> Set<String> {
        let now = Date()
        let appeared = keys.subtracting(lastExternalKeys)
        lastExternalKeys = keys
        for key in appeared {
            let recent = (appearances[key] ?? []).filter { now.timeIntervalSince($0) < Self.churnWindow } + [now]
            appearances[key] = recent
            if recent.count >= Self.churnLimit, !isQuiet(key) {
                quietUntil[key] = now.addingTimeInterval(Self.quietPeriod)
                NSLog("SetupBar: monitor %@ reconnected %d times in %.0fs; leaving it alone for %.0f min",
                      key, recent.count, Self.churnWindow, Self.quietPeriod / 60)
                // Pick it up again once the quiet period is over.
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.quietPeriod + 1) { [weak self] in
                    self?.scheduleRefresh()
                }
            }
        }
        return appeared
    }

    var selected: DisplayInfo? { displays.first { $0.id == selectedID } }
    var builtin: DisplayInfo? { displays.first(where: \.isBuiltin) }
    var externals: [DisplayInfo] { displays.filter { !$0.isBuiltin } }

    init() {
        // Off by default: the brightness keys keep controlling the MacBook panel.
        brightnessKeysEnabled = Prefs.bool("display.brightnessKeys", default: false)
        brightnessTarget = BrightnessTarget(rawValue: Prefs.string("display.brightnessTarget") ?? "") ?? .monitor
        // The old single level becomes the starting point for every monitor.
        defaultDimming = Prefs.double("display.softwareBrightness", default: 100)
        dimming = Prefs.codable("display.dimming", as: [String: Double].self) ?? [:]
        softwareBrightness = defaultDimming
        linkAll = Prefs.bool("display.linkAll", default: false)
        reportedInputs = Prefs.codable("display.reportedInputs", as: [String: [UInt16]].self) ?? [:]
        inputDevices = Prefs.codable("display.inputDevices", as: [String: [String: InputDevice]].self) ?? [:]
        showAllModes = Prefs.bool("display.allModes", default: false)
        detached = Prefs.codable("display.detached", as: [String: DetachedMonitor].self) ?? [:]
        Diagnostics.start()
        CGDisplayRegisterReconfigurationCallback(displayReconfigCallback, Unmanaged.passUnretained(self).toOpaque())
        refreshDisplays()
    }

    // MARK: Display list

    fileprivate func scheduleRefresh() {
        reconfigWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshDisplays() }
        reconfigWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    func refreshDisplays() {
        let ids = Self.onlineIDs()
        let appeared = trackAppearances(Set(ids.filter { CGDisplayIsBuiltin($0) == 0 }.map(Self.key(for:))))
        // A charge-only monitor that shows up again (plugged back in, or SetupBar just started) is
        // switched off at once, unless it's the only display left (lid closed).
        let keep = ids.filter { CGDisplayIsBuiltin($0) != 0 || detached[Self.key(for: $0)] == nil || isQuiet(Self.key(for: $0)) }
        let off = keep.isEmpty ? [] : ids.filter { !keep.contains($0) && detach($0) }
        Diagnostics.log("refreshDisplays ids=\(ids) appeared=\(appeared.sorted()) detachedNow=\(off) quiet=\(quietUntil.filter { $0.value > Date() }.keys.sorted())")

        var list: [DisplayInfo] = []
        var externalIndex = 0
        let ddcCount = Int(ddc_service_count())
        // Mirror copies stay in the list: the monitor is still there for DDC and KVM profiles, it
        // only shows another display's picture.
        for id in ids where !off.contains(id) {
            let builtin = CGDisplayIsBuiltin(id) != 0
            var ddcIndex: Int?
            if !builtin {
                if externalIndex < ddcCount { ddcIndex = externalIndex }
                externalIndex += 1
            }
            list.append(DisplayInfo(
                id: id,
                name: Self.name(for: id) ?? Self.registryName(for: id)
                    ?? (builtin ? String(localized: "Dahili Ekran") : String(localized: "Ekran \(id)")),
                isBuiltin: builtin,
                key: Self.key(for: id),
                ddcIndex: ddcIndex
            ))
        }
        displays = list
        readBuiltinBrightness()
        // Reconfiguration resets gamma tables.
        applySoftwareBrightness()

        if selected == nil || selected?.isBuiltin == true {
            selectedID = externals.first?.id ?? list.first?.id ?? 0
        }
        // Service objects go stale after reconnects, so always re-resolve; but give a monitor that
        // just appeared time to bring its link up before any DDC traffic.
        settleWork?.cancel()
        if appeared.isEmpty {
            selectionChanged()
            resolveAllServices()
        } else {
            loadModes()
            let work = DispatchWorkItem { [weak self] in
                self?.selectionChanged()
                self?.resolveAllServices()
            }
            settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
        }
        // Profiles don't see a monitor that keeps reconnecting; it counts as connected (and its
        // profile applies) once it is stable again.
        onDisplaysChanged?(list.filter { $0.isBuiltin || !isQuiet($0.key) })
    }

    private static func onlineIDs() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    private static func key(for id: CGDirectDisplayID) -> String {
        "\(CGDisplayVendorNumber(id)):\(CGDisplayModelNumber(id)):\(CGDisplaySerialNumber(id))"
    }

    private static func name(for id: CGDirectDisplayID) -> String? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }?.localizedName
    }

    /// The monitor's EDID name from its framebuffer, for displays without an NSScreen (mirror copies).
    private static func registryName(for id: CGDirectDisplayID) -> String? {
        let match = IOServiceMatching("IOService") as NSMutableDictionary
        match["IOPropertyExistsMatch"] = "DisplayAttributes"
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var found: String?
        while found == nil, case let entry = IOIteratorNext(it), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let attrs = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any],
                  let product = attrs["ProductAttributes"] as? [String: Any],
                  (product["LegacyManufacturerID"] as? NSNumber)?.uint32Value == CGDisplayVendorNumber(id),
                  (product["ProductID"] as? NSNumber)?.uint32Value == CGDisplayModelNumber(id)
            else { continue }
            found = product["ProductName"] as? String
        }
        return found
    }

    private func identity(of d: DisplayInfo) -> (UInt32, UInt32, UInt32, Int32, Int32) {
        let occurrence = externals.prefix { $0.id != d.id }.filter { $0.key == d.key }.count
        return (CGDisplayVendorNumber(d.id), CGDisplayModelNumber(d.id), CGDisplaySerialNumber(d.id),
                Int32(occurrence), Int32(d.ddcIndex ?? -1))
    }

    private func resolveAllServices() {
        let ids = externals.filter { !isQuiet($0.key) }.map(identity(of:))
        ddcQueue.async { [weak self] in
            self?.allServices = ids.compactMap { ddc_service_for_display($0.0, $0.1, $0.2, $0.3, $0.4)?.takeRetainedValue() }
        }
    }

    private func selectionChanged() {
        softwareBrightness = dimLevel(for: selected)
        // Match the DDC channel to this monitor by its EDID identity, not by position: with two
        // externals the n-th display and the n-th DDC channel aren't necessarily the same monitor.
        let target = selected.flatMap { $0.isBuiltin || isQuiet($0.key) ? nil : identity(of: $0) }
        ddcQueue.async { [weak self] in
            guard let self else { return }
            self.service = target.flatMap { ddc_service_for_display($0.0, $0.1, $0.2, $0.3, $0.4)?.takeRetainedValue() }
            self.readAll()
        }
        loadModes()
    }

    // MARK: DDC

    /// Re-reads every value from the monitor and the built-in panel.
    func reload() {
        readBuiltinBrightness()
        ddcQueue.async { [weak self] in self?.readAll() }
    }

    // MARK: Active brightness (slider + keys)

    /// Software dimming works everywhere; DDC only when the monitor supports it.
    var effectiveTarget: BrightnessTarget { ddcAvailable ? brightnessTarget : .macOS }

    var activeBrightness: Double {
        effectiveTarget == .monitor ? brightness : softwareBrightness
    }

    func setActiveBrightness(_ value: Double) {
        if effectiveTarget == .monitor { setBrightness(value) } else { setSoftwareBrightness(value) }
    }

    // MARK: Software dimming

    /// Never fully black, so the screen can't be dimmed into an unusable state.
    static let minimumSoftwareBrightness = 10.0

    func dimLevel(for display: DisplayInfo?) -> Double {
        guard let display, !display.isBuiltin else { return 100 }
        return dimming[display.key] ?? defaultDimming
    }

    /// Dims the selected monitor, or every external one when they're linked (`onlySelected` skips
    /// that, for KVM profiles, which belong to one monitor).
    func setSoftwareBrightness(_ value: Double, onlySelected: Bool = false) {
        let v = value.clamped(Self.minimumSoftwareBrightness, 100)
        softwareBrightness = v
        var levels = dimming
        let all = controlsAll && !onlySelected
        for d in (all ? externals : selected.map { [$0] } ?? []) where !d.isBuiltin { levels[d.key] = v }
        dimming = levels
        applySoftwareBrightness()
    }

    /// Displays whose gamma table we changed. Restoring ColorSync settings reloads every display's
    /// color profile (a visible blink on some panels), so it's only done to undo our own dimming.
    private var dimmedIDs: Set<CGDirectDisplayID> = []

    private func applySoftwareBrightness() {
        let levels = externals.filter { !isQuiet($0.key) }.map { ($0.id, dimLevel(for: $0)) }
        // A monitor going back to 100% needs its profile restored, which resets all of them.
        if levels.contains(where: { dimmedIDs.contains($0.0) && $0.1 >= 100 }) {
            restoreSoftwareBrightness()
        }
        for (id, level) in levels where level < 100 {
            Diagnostics.log("gamma dim #\(id) to \(Int(level))%")
            let f = Float(level / 100)
            CGSetDisplayTransferByFormula(id, 0, f, 1, 0, f, 1, 0, f, 1)
            dimmedIDs.insert(id)
        }
    }

    /// Undo dimming when the app quits; gamma tables otherwise persist until the next reconfiguration.
    func restoreSoftwareBrightness() {
        guard !dimmedIDs.isEmpty else { return }
        Diagnostics.log("gamma restore (was dimmed: \(dimmedIDs.sorted()))")
        CGDisplayRestoreColorSyncSettings()
        dimmedIDs.removeAll()
    }

    // MARK: Built-in panel

    func readBuiltinBrightness() {
        var value: Float = 0
        if let id = builtin?.id, builtin_get_brightness(id, &value) {
            builtinBrightness = Double(value) * 100
        } else {
            builtinBrightness = nil
        }
    }

    func setBuiltinBrightness(_ value: Double) {
        guard let id = builtin?.id else { return }
        let v = value.clamped(0, 100)
        if builtin_set_brightness(id, Float(v / 100)) { builtinBrightness = v }
    }

    private func readAll() {
        guard let service else {
            DispatchQueue.main.async { self.ddcAvailable = false; self.ddcVolumeAvailable = false }
            return
        }
        func read(_ vcp: VCP) -> Double? {
            var cur: UInt16 = 0, max: UInt16 = 0
            guard ddc_read(service, vcp.rawValue, &cur, &max) else { return nil }
            return max > 0 ? Double(cur) * 100 / Double(max) : Double(cur)
        }
        let b = read(.brightness)
        let c = read(.contrast)
        let v = read(.volume)
        var inputCur: UInt16 = 0, inputMax: UInt16 = 0
        let input = ddc_read(service, VCP.input.rawValue, &inputCur, &inputMax) ? inputCur & 0xFF : nil
        let key = selected?.key
        DispatchQueue.main.async {
            if let key, b != nil, self.reportedInputs[key] == nil { self.readInputList(key: key) }
            self.ddcAvailable = b != nil
            if let b { self.brightness = b }
            if let c { self.contrast = c }
            if let v { self.volume = v }
            self.ddcVolumeAvailable = v != nil
            self.currentInput = input
            if let key, let input { self.macInputs[key] = input }
        }
    }

    // MARK: Inputs

    /// Inputs of the selected monitor: the ones it reports (or a common set), plus the current one.
    var inputChoices: [InputChoice] { inputChoices(forMonitor: selected?.key, current: currentInput) }

    func inputChoices(forMonitor key: String?, current: UInt16?) -> [InputChoice] {
        var codes = key.flatMap { reportedInputs[$0] } ?? Self.inputSources.map(\.code)
        let mac = key.flatMap { macInputs[$0] } ?? current
        for code in [mac, current].compactMap({ $0 }) where !codes.contains(code) { codes.insert(code, at: 0) }
        let devices = key.flatMap { inputDevices[$0] } ?? [:]
        return codes.map { code in
            InputChoice(code: code, port: Self.portName(code),
                        device: devices[String(code, radix: 16)] ?? InputDevice(), isThisMac: code == mac)
        }
    }

    func setInputDevice(_ device: InputDevice, for code: UInt16) {
        guard let key = selected?.key else { return }
        var all = inputDevices
        all[key, default: [:]][String(code, radix: 16)] = device
        inputDevices = all
    }

    /// The monitor's input list from its MCCS capabilities string ("… 60(0F 11 12 1A) …").
    private func readInputList(key: String) {
        ddcQueue.async { [weak self] in
            guard let self, let service = self.service else { return }
            var buffer = [CChar](repeating: 0, count: 4096)
            guard ddc_capabilities(service, &buffer, Int32(buffer.count)) > 0 else { return }
            let caps = String(cString: buffer)
            guard let match = caps.firstMatch(of: #/(?:^|[ (])60\(([0-9A-Fa-f ]+)\)/#) else { return }
            let codes = match.1.split(separator: " ").compactMap { UInt16($0, radix: 16) }
            guard !codes.isEmpty else { return }
            DispatchQueue.main.async { self.reportedInputs[key] = codes }
        }
    }

    func setBrightness(_ value: Double, onlySelected: Bool = false) {
        brightness = value.clamped(0, 100)
        enqueue(VCP.brightness.rawValue, UInt16(brightness.rounded()), toAll: controlsAll && !onlySelected)
    }

    func setContrast(_ value: Double) {
        contrast = value.clamped(0, 100)
        write(.contrast, contrast)
    }

    func setVolume(_ value: Double) {
        volume = value.clamped(0, 100)
        write(.volume, volume)
    }

    /// Switches the monitor to another input (e.g. the other computer on the KVM).
    func setInput(_ code: UInt16) {
        currentInput = code
        enqueue(VCP.input.rawValue, code)
    }

    private func write(_ vcp: VCP, _ percent: Double) {
        enqueue(vcp.rawValue, UInt16(percent.rounded()))
    }

    /// Coalesces rapid slider updates so only the latest value per control hits the bus.
    private func enqueue(_ vcp: UInt8, _ value: UInt16, toAll: Bool = false) {
        lock.lock()
        pending[vcp] = (value, toAll)
        let start = !flushing
        flushing = true
        lock.unlock()
        guard start else { return }
        ddcQueue.async { [weak self] in self?.flush() }
    }

    private func flush() {
        while true {
            lock.lock()
            guard let (vcp, entry) = pending.popFirst() else {
                flushing = false
                lock.unlock()
                return
            }
            lock.unlock()
            if entry.toAll, !allServices.isEmpty {
                for s in allServices { _ = ddc_write(s, vcp, entry.value) }
            } else if let service {
                _ = ddc_write(service, vcp, entry.value)
            }
        }
    }

    // MARK: Resolution

    /// The resolution belongs to the picture: for a mirror copy, that's the display it copies.
    private func pictureSource(of id: CGDirectDisplayID) -> CGDirectDisplayID {
        let master = CGDisplayMirrorsDisplay(id)
        return master == kCGNullDirectDisplay ? id : master
    }

    func loadModes() {
        guard selectedID != 0 else { modes = []; return }
        let built = buildModes(for: pictureSource(of: selectedID))
        modeObjects = built.objects
        modes = built.options
        currentModeID = built.current
    }

    /// Desktop modes for a display, de-duplicated and (unless "show all") narrowed to HiDPI modes
    /// plus the native resolution at the current refresh rate.
    private func buildModes(for displayID: CGDirectDisplayID)
        -> (options: [DisplayModeOption], objects: [String: CGDisplayMode], current: String?) {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
        let all = (CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode]) ?? []
        let current = CGDisplayCopyDisplayMode(displayID)

        var seen = Set<String>()
        var options: [DisplayModeOption] = []
        var objects: [String: CGDisplayMode] = [:]
        for m in all where m.isUsableForDesktopGUI() {
            let opt = Self.option(for: m)
            guard seen.insert(opt.id).inserted else { continue }
            options.append(opt)
            objects[opt.id] = m
        }
        let currentOpt = current.map(Self.option(for:))
        if !showAllModes {
            let maxPixels = options.map(\.pixelWidth).max() ?? 0
            let refresh = currentOpt?.refresh
            options = options.filter { o in
                (o.hiDPI || o.width == maxPixels) && (refresh == nil || o.refresh == refresh) || o.id == currentOpt?.id
            }
        }
        options.sort { ($0.width, $0.hiDPI ? 1 : 0, $0.refresh) > ($1.width, $1.hiDPI ? 1 : 0, $1.refresh) }
        return (options, objects, currentOpt?.id)
    }

    /// Every mode of a display (all refresh rates), for the arrangement card's per-display settings.
    func modeOptions(for displayID: CGDirectDisplayID) -> (options: [DisplayModeOption], current: String?) {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
        let all = (CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode]) ?? []
        var seen = Set<String>()
        let current = CGDisplayCopyDisplayMode(displayID).map { Self.option(for: $0).id }
        let maxPixels = all.map(\.pixelWidth).max() ?? 0
        let options = all.filter { $0.isUsableForDesktopGUI() }.map(Self.option(for:))
            .filter { seen.insert($0.id).inserted }
            .filter { showAllModes || $0.hiDPI || $0.pixelWidth == maxPixels || $0.id == current }
            .sorted { ($0.width, $0.hiDPI ? 1 : 0, $0.refresh) > ($1.width, $1.hiDPI ? 1 : 0, $1.refresh) }
        return (options, current)
    }

    @discardableResult
    func applyMode(_ optionID: String, to displayID: CGDirectDisplayID) -> Bool {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
        let all = (CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode]) ?? []
        guard let mode = all.first(where: { Self.option(for: $0).id == optionID }) else { return false }
        return configure("applyMode \(optionID) on #\(displayID)") { CGConfigureDisplayWithDisplayMode($0, displayID, mode, nil) }
    }

    // MARK: Arrangement

    struct ScreenFrame: Identifiable, Equatable {
        let id: CGDirectDisplayID
        let name: String
        /// Global desktop coordinates (points, top-left origin; the main display sits at 0,0).
        let frame: CGRect
        let isMain: Bool
        let isBuiltin: Bool
    }

    /// Displays that show their own desktop (mirror copies are left out).
    func screenFrames() -> [ScreenFrame] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return ids.prefix(Int(count)).filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }.map { id in
            let builtin = CGDisplayIsBuiltin(id) != 0
            return ScreenFrame(
                id: id,
                name: displays.first { $0.id == id }?.name ?? Self.name(for: id)
                    ?? (builtin ? String(localized: "Dahili Ekran") : String(localized: "Ekran \(id)")),
                frame: CGDisplayBounds(id), isMain: CGDisplayIsMain(id) != 0, isBuiltin: builtin
            )
        }
    }

    var isMirroring: Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &count)
        return ids.prefix(Int(count)).contains { CGDisplayMirrorsDisplay($0) != kCGNullDirectDisplay }
    }

    var canMirror: Bool { screenFrames().count > 1 || isMirroring }

    /// Moves a display to `proposed` (global origin), snapped flush against the nearest edge of
    /// another display, the way System Settings does.
    func moveDisplay(_ id: CGDirectDisplayID, to proposed: CGPoint) {
        let screens = screenFrames()
        guard let moving = screens.first(where: { $0.id == id }) else { return }
        let w = moving.frame.width, h = moving.frame.height
        var best: (point: CGPoint, distance: CGFloat)?
        for o in screens where o.id != id {
            let f = o.frame
            // Keep at least a sliver of shared edge so the displays stay connected.
            let y = min(max(proposed.y, f.minY - h + 40), f.maxY - 40)
            let x = min(max(proposed.x, f.minX - w + 40), f.maxX - 40)
            for p in [CGPoint(x: f.minX - w, y: y), CGPoint(x: f.maxX, y: y),
                      CGPoint(x: x, y: f.minY - h), CGPoint(x: x, y: f.maxY)] {
                let d = hypot(p.x - proposed.x, p.y - proposed.y)
                if best == nil || d < best!.distance { best = (p, d) }
            }
        }
        guard let target = best?.point else { return }
        configure("moveDisplay #\(id) to \(Int(target.x)),\(Int(target.y))") { config in
            if moving.isMain {
                // The main display stays at 0,0: move everything else the other way.
                for o in screens where o.id != id {
                    CGConfigureDisplayOrigin(config, o.id, Int32((o.frame.minX - target.x).rounded()),
                                             Int32((o.frame.minY - target.y).rounded()))
                }
            } else {
                CGConfigureDisplayOrigin(config, id, Int32(target.x.rounded()), Int32(target.y.rounded()))
            }
        }
    }

    /// Makes `id` the main display (menu bar and Dock): the main display is the one at 0,0.
    func makeMain(_ id: CGDirectDisplayID) {
        let screens = screenFrames()
        guard let new = screens.first(where: { $0.id == id }), !new.isMain else { return }
        configure("makeMain #\(id)") { config in
            for s in screens {
                CGConfigureDisplayOrigin(config, s.id, Int32(s.frame.minX - new.frame.minX), Int32(s.frame.minY - new.frame.minY))
            }
        }
    }

    /// While mirroring: the display the picture is optimized for, the one the others copy (its
    /// resolution is the picture's). nil when the desktop is extended.
    var mirrorMaster: CGDirectDisplayID? {
        let ids = Self.onlineIDs()
        guard ids.contains(where: { CGDisplayMirrorsDisplay($0) != kCGNullDirectDisplay }) else { return nil }
        return ids.first { CGDisplayIsInMirrorSet($0) != 0 && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
    }

    /// Mirrors every display onto `master` (the display the picture is optimized for; by default the
    /// current one, else the main display), or extends the desktop again.
    func setMirroring(_ on: Bool, optimizedFor master: CGDirectDisplayID? = nil) {
        let ids = Self.onlineIDs()
        let master = master ?? mirrorMaster ?? CGMainDisplayID()
        configure("setMirroring \(on) master=#\(master)") { config in
            if on { CGConfigureDisplayMirrorOfDisplay(config, master, kCGNullDirectDisplay) }
            for id in ids where id != master {
                CGConfigureDisplayMirrorOfDisplay(config, id, on ? master : kCGNullDirectDisplay)
            }
        }
    }

    // MARK: Charge only

    private typealias ConfigureEnabled = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError
    /// Private CoreGraphics call behind "disconnect display" in display utilities; nil if a macOS
    /// release drops it (the switches then stay hidden).
    private static let configureEnabled: ConfigureEnabled? = dlsym(dlopen(nil, RTLD_NOW), "CGSConfigureDisplayEnabled")
        .map { unsafeBitCast($0, to: ConfigureEnabled.self) }

    var canDetach: Bool { Self.configureEnabled != nil }

    struct PictureMonitor: Identifiable {
        let key: String
        let name: String
        let on: Bool
        var id: String { key }
    }

    /// External monitors for the picture switches: the connected ones, then the charge-only ones.
    var pictureMonitors: [PictureMonitor] {
        var seen = Set<String>()
        return externals.filter { seen.insert($0.key).inserted }.map { PictureMonitor(key: $0.key, name: $0.name, on: true) }
            + detached.sorted { $0.value.name < $1.value.name }.filter { seen.insert($0.key).inserted }
                .map { PictureMonitor(key: $0.key, name: $0.value.name, on: false) }
    }

    /// Some other display has to stay on: with the lid closed the monitor is the only one.
    func canDetach(key: String) -> Bool {
        canDetach && displays.contains { $0.key != key }
    }

    /// Switches a monitor's picture off (charge only) or back on.
    func setPicture(_ on: Bool, key: String) {
        if on {
            guard let monitor = detached.removeValue(forKey: key) else { return }
            Self.setEnabled(monitor.id, true)
        } else {
            guard canDetach(key: key) else { return }
            let monitors = externals.filter { $0.key == key }
            guard let first = monitors.first else { return }
            detached[key] = DetachedMonitor(id: first.id, name: first.name)
            refreshDisplays()
        }
    }

    /// Brings every charge-only monitor's picture back (quitting) and keeps
    /// the setting, so they go off again next time.
    func restorePictures() {
        for monitor in detached.values { Self.setEnabled(monitor.id, true) }
    }

    /// Takes a charge-only monitor's picture away; true when it's off.
    private func detach(_ id: CGDirectDisplayID) -> Bool {
        let key = Self.key(for: id)
        guard Self.setEnabled(id, false) else { return false }
        // Display IDs can change between connections; re-enabling needs the latest one.
        if let monitor = detached[key], monitor.id != id { detached[key]?.id = id }
        return true
    }

    @discardableResult
    private static func setEnabled(_ id: CGDirectDisplayID, _ on: Bool) -> Bool {
        guard let configureEnabled else { return false }
        Diagnostics.log("SetupBar changes displays: setEnabled #\(id) \(on)")
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return false }
        guard configureEnabled(config, id, on) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        // macOS keeps this switch after SetupBar quits (even with .forAppOnly), so quitting turns the
        // pictures back on itself (restorePictures).
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }

    @discardableResult
    private func configure(_ what: String, _ body: (CGDisplayConfigRef?) -> Void) -> Bool {
        Diagnostics.log("SetupBar changes displays: \(what)")
        Diagnostics.snapshot("before \(what)")
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else {
            Diagnostics.log("  begin failed: \(what)")
            return false
        }
        body(config)
        let result = CGCompleteDisplayConfiguration(config, .permanently)
        Diagnostics.log("  result \(result.rawValue): \(what)")
        return result == .success
    }

    private static func option(for m: CGDisplayMode) -> DisplayModeOption {
        let hz = Int(m.refreshRate.rounded())
        return DisplayModeOption(
            id: "\(m.width)x\(m.height)@\(m.pixelWidth)/\(hz)",
            width: m.width, height: m.height, pixelWidth: m.pixelWidth, refresh: hz
        )
    }

    @discardableResult
    func setMode(id: String, on displayID: CGDirectDisplayID? = nil) -> Bool {
        let target = displayID ?? selectedID
        if target != selectedID { selectedID = target }
        guard let mode = modeObjects[id] else {
            Diagnostics.log("setMode \(id) on #\(target): mode not found")
            return false
        }
        Diagnostics.log("SetupBar changes displays: setMode \(id) on #\(target) (picture source #\(pictureSource(of: target)), current \(currentModeID ?? "nil"))")
        Diagnostics.snapshot("before setMode")
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return false }
        CGConfigureDisplayWithDisplayMode(config, pictureSource(of: target), mode, nil)
        let ok = CGCompleteDisplayConfiguration(config, .permanently) == .success
        Diagnostics.log("  setMode result ok=\(ok)")
        if ok { currentModeID = id }
        return ok
    }

    /// The display the mouse pointer is on.
    func displayUnderMouse() -> DisplayInfo? {
        let loc = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(loc, $0.frame, false) }),
              let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return nil }
        return displays.first { $0.id == num.uint32Value }
    }
}

private func displayReconfigCallback(
    display: CGDirectDisplayID, flags: CGDisplayChangeSummaryFlags, userInfo: UnsafeMutableRawPointer?
) {
    Diagnostics.log("macOS reconfig #\(display) [\(Diagnostics.describe(flags))]")
    guard let userInfo, !flags.contains(.beginConfigurationFlag) else { return }
    let manager = Unmanaged<DisplayManager>.fromOpaque(userInfo).takeUnretainedValue()
    DispatchQueue.main.async { manager.scheduleRefresh() }
}

extension Double {
    func clamped(_ lo: Double, _ hi: Double) -> Double { Swift.min(Swift.max(self, lo), hi) }
}
