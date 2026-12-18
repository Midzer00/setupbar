import Combine
import CoreAudio
import Foundation

struct AudioDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let transport: UInt32

    var isDisplay: Bool {
        transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort
    }
    var isBuiltin: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
    var symbol: String {
        if isDisplay { return "display" }
        if isBuiltin { return "laptopcomputer" }
        if isBluetooth { return "headphones" }
        if transport == kAudioDeviceTransportTypeAirPlay { return "airplayaudio" }
        return "hifispeaker"
    }
    var inputSymbol: String {
        if isBuiltin { return "laptopcomputer" }
        if isBluetooth { return "headphones" }
        if transport == kAudioDeviceTransportTypeContinuityCaptureWired
            || transport == kAudioDeviceTransportTypeContinuityCaptureWireless { return "iphone" }
        return "mic"
    }
}

/// Output/input device switching and master volume. When the output (HDMI/DisplayPort) has no
/// hardware volume, macOS-side software volume is used, or optionally the monitor's DDC volume.
final class AudioManager: ObservableObject {
    enum VolumeSource { case system, software, ddc, none }

    static let stepChoices: [Double] = [2, 5, 6.25, 10]

    @Published private(set) var outputs: [AudioDevice] = []
    @Published private(set) var inputs: [AudioDevice] = []
    @Published private(set) var defaultOutputID: AudioDeviceID = 0
    @Published private(set) var defaultInputID: AudioDeviceID = 0
    /// Volume and mute change many times a second while a slider is dragged. They live in their own
    /// object so only the views that show them re-render, not every device list and menu.
    let level = AudioLevel()
    private(set) var volume: Double { // 0...100
        get { level.volume }
        set { if level.volume != newValue { level.volume = newValue } }
    }
    private(set) var muted: Bool {
        get { level.muted }
        set { if level.muted != newValue { level.muted = newValue } }
    }
    @Published private(set) var volumeSource: VolumeSource = .none
    /// nil when the input device has no adjustable gain.
    @Published private(set) var inputVolume: Double?
    @Published var mediaKeysEnabled: Bool { didSet { Prefs.set(mediaKeysEnabled, "audio.mediaKeys") } }
    /// Percent per volume key press / knob detent; values snap to multiples of it.
    @Published var volumeStep: Double { didSet { Prefs.set(volumeStep, "audio.step") } }
    /// For HDMI/DP outputs: true = macOS software volume, false = monitor volume over DDC.
    @Published var useSoftwareVolume: Bool {
        didSet { Prefs.set(useSoftwareVolume, "audio.softwareVolume"); if !useSoftwareVolume { stopSoftware() }; refreshVolume() }
    }
    @Published private(set) var softwareError: String?
    /// Monitor outputs switched off in the output list, by device UID: whenever macOS puts the sound
    /// there (it does when a monitor is plugged in), it goes back to the last output that isn't off.
    @Published private(set) var blockedOutputs: Set<String> {
        didSet { Prefs.setCodable(Array(blockedOutputs), "audio.blockedOutputs") }
    }
    /// Set by the OLED cover after a stretch of silence: the tap is dropped so macOS's recording
    /// indicator leaves the menu bar. The cover sets the monitor's own volume to stand in meanwhile.
    var tapsSuspended = false {
        didSet { if tapsSuspended != oldValue { refreshVolume() } }
    }

    var defaultOutput: AudioDevice? { outputs.first { $0.id == defaultOutputID } }
    var defaultInput: AudioDevice? { inputs.first { $0.id == defaultInputID } }

    /// Gain the master software volume applies (1 when the device handles volume itself).
    var masterGain: Float {
        guard volumeSource == .software else { return 1 }
        return softMuted ? 0 : Self.curve(softLevel)
    }

    /// Per-app engines capture these processes, so the master tap must leave them alone.
    var excludedProcesses: () -> [AudioObjectID] = { [] }
    /// Fired when the default output or master gain changes, so per-app routing can follow.
    var onRoutingChanged: (() -> Void)?

    private let display: DisplayManager
    private var watchedOutput: AudioDeviceID = 0
    private var watchedInput: AudioDeviceID = 0
    private var ddcVolumeBeforeMute: Double?
    private var softLevel: Double
    private var softMuted = false
    private var softEngine: AnyObject?
    /// Where the sound goes back to when it lands on a blocked output.
    private var lastAllowedOutput: String?
    private var movingOffBlocked = false
    private var cancellables = Set<AnyCancellable>()
    private lazy var outputListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        DispatchQueue.main.async { self?.refreshVolume() }
    }
    private lazy var inputListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        DispatchQueue.main.async { self?.refreshInputVolume() }
    }

    init(display: DisplayManager) {
        self.display = display
        mediaKeysEnabled = Prefs.bool("audio.mediaKeys", default: true)
        volumeStep = Prefs.double("audio.step", default: 5)
        softLevel = Prefs.double("audio.softLevel", default: 100)
        blockedOutputs = Set(Prefs.codable("audio.blockedOutputs", as: [String].self) ?? [])
        if #available(macOS 14.2, *) {
            useSoftwareVolume = Prefs.bool("audio.softwareVolume", default: true)
        } else {
            useSoftwareVolume = false
        }

        for sel in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice] {
            CA.listen(CA.system, sel) { [weak self] _, _ in self?.scheduleRefresh() }
        }
        // DDC values arrive asynchronously; @Published fires on willSet, so hop a runloop before reading.
        display.$ddcAvailable.combineLatest(display.$volume)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshVolume() }
            .store(in: &cancellables)
        // A monitor's picture going off (charge only) takes its speakers with it.
        display.$detached.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.moveOffBlockedOutput() }
            .store(in: &cancellables)
        refresh()
    }

    /// Device notifications come in bursts (our own tap aggregates appear and vanish too): coalesce them.
    private var refreshWork: DispatchWorkItem?
    private func scheduleRefresh() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func refresh() {
        let ids = CA.objectList(CA.system, kAudioHardwarePropertyDevices)
        update(\.outputs, ids.compactMap { Self.makeDevice($0, scope: kAudioDevicePropertyScopeOutput) })
        update(\.inputs, ids.compactMap { Self.makeDevice($0, scope: kAudioDevicePropertyScopeInput) })
        let oldOutput = defaultOutputID
        update(\.defaultOutputID, Showcase.presentedOutput(outputs)
            ?? CA.get(CA.system, kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0)) ?? 0)
        update(\.defaultInputID, Showcase.presentedInput(inputs)
            ?? CA.get(CA.system, kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0)) ?? 0)
        watchedOutput = rewatch(watchedOutput, defaultOutputID, scope: kAudioDevicePropertyScopeOutput, outputListener)
        watchedInput = rewatch(watchedInput, defaultInputID, scope: kAudioDevicePropertyScopeInput, inputListener)
        refreshVolume()
        refreshInputVolume()
        if oldOutput != defaultOutputID { onRoutingChanged?() }
        moveOffBlockedOutput()
    }

    // MARK: Blocked outputs

    func isBlocked(_ device: AudioDevice) -> Bool { blockedOutputs.contains(device.uid) }

    /// Turns a monitor's sound off (the system output never stays on it) or back on.
    func setBlocked(_ blocked: Bool, _ device: AudioDevice) {
        if blocked { blockedOutputs.insert(device.uid) } else { blockedOutputs.remove(device.uid) }
        moveOffBlockedOutput()
    }

    /// Monitor outputs whose picture is switched off (charge only): the sound stays off them too.
    /// HDMI/DP audio is named after the monitor; one matching no monitor that's still showing a
    /// picture belongs to a switched-off one.
    private var pictureOffOutputs: Set<String> {
        guard !display.detached.isEmpty else { return [] }
        let off = Set(display.detached.values.map(\.name))
        let on = Set(display.externals.map(\.name))
        return Set(outputs.filter { $0.isDisplay && (off.contains($0.name) || !on.contains($0.name)) }.map(\.uid))
    }

    private func moveOffBlockedOutput() {
        guard !Showcase.isEnabled, !movingOffBlocked, let current = defaultOutput else { return }
        let blocked = blockedOutputs.union(pictureOffOutputs)
        guard blocked.contains(current.uid) else {
            lastAllowedOutput = current.uid
            return
        }
        let allowed = outputs.filter { !blocked.contains($0.uid) }
        guard let target = allowed.first(where: { $0.uid == lastAllowedOutput }) ?? allowed.first(where: \.isBuiltin) ?? allowed.first
        else { return }
        // setDefaultOutput refreshes, which comes back here; once is enough if macOS refuses.
        movingOffBlocked = true
        defer { movingOffBlocked = false }
        setDefaultOutput(target)
    }

    func setDefaultOutput(_ device: AudioDevice) {
        for sel in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] {
            CA.set(CA.system, sel, device.id)
        }
        refresh()
    }

    @discardableResult
    func setDefaultOutput(uid: String) -> Bool {
        guard let dev = outputs.first(where: { $0.uid == uid }) else { return false }
        if dev.id != defaultOutputID { setDefaultOutput(dev) }
        return true
    }

    @discardableResult
    func setDefaultInput(uid: String) -> Bool {
        guard let dev = inputs.first(where: { $0.uid == uid }) else { return false }
        if dev.id != defaultInputID { setDefaultInput(dev) }
        return true
    }

    func setDefaultInput(_ device: AudioDevice) {
        CA.set(CA.system, kAudioHardwarePropertyDefaultInputDevice, device.id)
        refresh()
    }

    // MARK: Output volume

    func refreshVolume() {
        let id = defaultOutputID
        let scope = kAudioDevicePropertyScopeOutput
        if CA.hasVolume(id, scope: scope) {
            update(\.volumeSource, .system)
            volume = Double(CA.readVolume(id, scope: scope)) * 100
            muted = (CA.get(id, kAudioDevicePropertyMute, UInt32(0), scope: scope) ?? 0) != 0
            stopSoftware()
        } else if useSoftwareVolume, id != 0, let dev = defaultOutput {
            update(\.volumeSource, .software)
            volume = softLevel
            muted = softMuted
            // Re-route if the output changed; idle at 100% so nothing sits in the audio path needlessly.
            if softwareRunningUID != nil, softwareRunningUID != dev.uid { stopSoftware() }
            applySoftwareGain()
        } else if defaultOutput?.isDisplay == true, display.ddcAvailable {
            stopSoftware()
            update(\.volumeSource, .ddc)
            volume = display.volume
            muted = ddcVolumeBeforeMute != nil
        } else {
            stopSoftware()
            update(\.volumeSource, .none)
        }
    }

    func setVolume(_ value: Double) {
        let v = value.clamped(0, 100)
        volume = v
        switch volumeSource {
        case .system:
            CA.writeVolume(defaultOutputID, Float32(v / 100), scope: kAudioDevicePropertyScopeOutput)
            if muted, v > 0 { setMuted(false) }
        case .software:
            softLevel = v
            Prefs.set(v, "audio.softLevel")
            if v > 0 { softMuted = false; muted = false }
            applySoftwareGain()
        case .ddc:
            ddcVolumeBeforeMute = nil
            muted = false
            display.setVolume(v)
        case .none:
            break
        }
    }

    /// One key press / knob detent. Snaps to the step grid so values stay 0, 5, 10, …
    func stepVolume(up: Bool, fine: Bool) {
        let step = fine ? volumeStep / 4 : volumeStep
        if muted { setMuted(false) }
        let index = (volume / step).rounded() + (up ? 1 : -1)
        setVolume(index * step)
    }

    func setMuted(_ mute: Bool) {
        switch volumeSource {
        case .system:
            CA.set(defaultOutputID, kAudioDevicePropertyMute, UInt32(mute ? 1 : 0), scope: kAudioDevicePropertyScopeOutput)
            muted = mute
        case .ddc:
            // DDC mute (0x8D) is unreliable across monitors, so mute by remembering the level.
            if mute {
                ddcVolumeBeforeMute = display.volume
                display.setVolume(0)
            } else {
                display.setVolume(ddcVolumeBeforeMute ?? 30)
                ddcVolumeBeforeMute = nil
            }
            muted = mute
            volume = display.volume
        case .software:
            softMuted = mute
            muted = mute
            applySoftwareGain()
        case .none:
            break
        }
    }

    // MARK: Input

    func refreshInputVolume() {
        let scope = kAudioDevicePropertyScopeInput
        inputVolume = CA.hasVolume(defaultInputID, scope: scope)
            ? Double(CA.readVolume(defaultInputID, scope: scope)) * 100 : nil
    }

    func setInputVolume(_ value: Double) {
        let v = value.clamped(0, 100)
        CA.writeVolume(defaultInputID, Float32(v / 100), scope: kAudioDevicePropertyScopeInput)
        inputVolume = v
    }

    // MARK: Software master volume

    /// Squared curve feels closer to macOS' own volume steps than linear.
    static func curve(_ percent: Double) -> Float { Float(pow(percent.clamped(0, 100) / 100, 2)) }

    /// Silence on the master tap, nil when it isn't running.
    var masterSecondsSinceSound: Double? {
        guard #available(macOS 14.2, *), let engine = softEngine as? SoftwareVolume, engine.isRunning else { return nil }
        return engine.secondsSinceSound
    }

    private var softwareRunningUID: String? {
        if #available(macOS 14.2, *), let engine = softEngine as? SoftwareVolume, engine.isRunning { return engine.outputUID }
        return nil
    }

    private func applySoftwareGain() {
        defer { onRoutingChanged?() }
        guard #available(macOS 14.2, *), let uid = defaultOutput?.uid else { return }
        let gain = masterGain
        if tapsSuspended {
            stopSoftware()
            return
        }
        let engine = (softEngine as? SoftwareVolume) ?? SoftwareVolume()
        softEngine = engine
        engine.gain = gain
        if gain >= 1 {
            // At 100% the tap isn't needed, but tearing it down blocks for ~0.4 s: wait until the
            // level has settled there (not mid-drag), then stop it off the main thread.
            if engine.isRunning { scheduleIdleStop() }
            return
        }
        idleStop?.cancel()
        guard !engine.isRunning else { return }
        startMaster(engine, uid: uid)
    }

    private var idleStop: DispatchWorkItem?
    private func scheduleIdleStop() {
        idleStop?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.masterGain >= 1 else { return }
            self.stopSoftware()
        }
        idleStop = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    /// Per-app taps changed: the master tap's exclusion list must follow.
    func reconfigureMaster() {
        guard #available(macOS 14.2, *), let engine = softEngine as? SoftwareVolume, engine.isRunning,
              let uid = engine.outputUID, Set(engine.processes) != Set(excludedProcesses())
        else { return }
        startMaster(engine, uid: uid)
    }

    @available(macOS 14.2, *)
    private func startMaster(_ engine: SoftwareVolume, uid: String) {
        do {
            try engine.start(outputUID: uid, excluding: excludedProcesses())
            softwareError = nil
        } catch {
            softwareError = String(localized: "Yazılımsal ses başlatılamadı (\(String(describing: error))). Sistem Ayarları > Gizlilik > Ses Kaydı iznini kontrol edin.")
            NSLog("KVMHub software volume: \(error)")
        }
    }

    /// Hands the engine to a background queue to tear down; a fresh one is made if needed again.
    private func stopSoftware() {
        idleStop?.cancel()
        guard #available(macOS 14.2, *), let engine = softEngine as? SoftwareVolume else { return }
        softEngine = nil
        guard engine.isRunning else { return }
        DispatchQueue.global(qos: .userInitiated).async { engine.stop() }
    }

    // MARK: Helpers

    /// Assigning a @Published property notifies observers even when the value is the same.
    private func update<T: Equatable>(_ key: ReferenceWritableKeyPath<AudioManager, T>, _ value: T) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    private func rewatch(_ old: AudioDeviceID, _ new: AudioDeviceID, scope: AudioObjectPropertyScope,
                         _ listener: @escaping AudioObjectPropertyListenerBlock) -> AudioDeviceID {
        guard old != new else { return old }
        for sel in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
            var a = CA.address(sel, scope: scope)
            if old != 0 { AudioObjectRemovePropertyListenerBlock(old, &a, .main, listener) }
            if new != 0 { AudioObjectAddPropertyListenerBlock(new, &a, .main, listener) }
        }
        return new
    }

    private static func makeDevice(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> AudioDevice? {
        guard !CA.objectList(id, kAudioDevicePropertyStreams, scope: scope).isEmpty,
              let uid = CA.string(id, kAudioDevicePropertyDeviceUID),
              let name = CA.string(id, kAudioObjectPropertyName)
        else { return nil }
        // Skip hidden aggregate/virtual helper devices that don't want to be shown.
        if (CA.get(id, kAudioDevicePropertyIsHidden, UInt32(0)) ?? 0) != 0 { return nil }
        // Our own private tap aggregates are visible to us; never list them.
        if uid.hasPrefix("com.midzero.kvmhub.") { return nil }
        let transport = CA.get(id, kAudioDevicePropertyTransportType, UInt32(0)) ?? 0
        return AudioDevice(id: id, uid: uid, name: Showcase.presentedName(name), transport: transport)
    }
}

/// Output volume and mute, observed separately from `AudioManager`.
final class AudioLevel: ObservableObject {
    @Published fileprivate(set) var volume: Double = 0
    @Published fileprivate(set) var muted = false
}
