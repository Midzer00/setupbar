import CoreGraphics
import Foundation

/// A named set of settings applied when its monitor shows up (i.e. the KVM switched to this Mac).
/// Every setting is optional: nil means "leave as is".
struct KVMProfile: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var enabled = true

    /// Monitor that triggers the profile (vendor:model:serial) and its display name.
    var displayKey: String
    var displayName: String

    // Audio
    var audioUID: String?
    var audioName: String?
    var inputUID: String?
    var inputName: String?
    var volume: Double?

    // Display
    var brightness: Double?        // monitor hardware brightness (DDC)
    var dimming: Double?           // macOS-side dimming
    var modeID: String?
    var modeLabel: String?
    var inputSource: UInt16?       // switch the monitor to this input on connect

    // Mouse
    var smoothScroll: Bool?
    var reverseScroll: Bool?

    // Battery
    var chargeLimit: Int?

    // On disconnect
    var restoreBuiltinAudio = true

    init(name: String, displayKey: String, displayName: String) {
        self.name = name
        self.displayKey = displayKey
        self.displayName = displayName
    }

    /// Name to show: the monitor's name when the profile name was left empty.
    var title: String {
        name.trimmingCharacters(in: .whitespaces).isEmpty ? displayName : name
    }

    // Older single-profile format (no id/name) decodes into this one.
    enum CodingKeys: String, CodingKey {
        case id, name, enabled, displayKey, displayName, audioUID, audioName, inputUID, inputName, volume
        case brightness, dimming, modeID, modeLabel, inputSource, smoothScroll, reverseScroll, chargeLimit
        case restoreBuiltinAudio
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        displayKey = try c.decode(String.self, forKey: .displayKey)
        displayName = try c.decode(String.self, forKey: .displayName)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? displayName
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        audioUID = try c.decodeIfPresent(String.self, forKey: .audioUID)
        audioName = try c.decodeIfPresent(String.self, forKey: .audioName)
        inputUID = try c.decodeIfPresent(String.self, forKey: .inputUID)
        inputName = try c.decodeIfPresent(String.self, forKey: .inputName)
        volume = try c.decodeIfPresent(Double.self, forKey: .volume)
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness)
        dimming = try c.decodeIfPresent(Double.self, forKey: .dimming)
        modeID = try c.decodeIfPresent(String.self, forKey: .modeID)
        modeLabel = try c.decodeIfPresent(String.self, forKey: .modeLabel)
        inputSource = try c.decodeIfPresent(UInt16.self, forKey: .inputSource)
        smoothScroll = try c.decodeIfPresent(Bool.self, forKey: .smoothScroll)
        reverseScroll = try c.decodeIfPresent(Bool.self, forKey: .reverseScroll)
        chargeLimit = try c.decodeIfPresent(Int.self, forKey: .chargeLimit)
        restoreBuiltinAudio = try c.decodeIfPresent(Bool.self, forKey: .restoreBuiltinAudio) ?? true
    }
}

final class AutomationManager: ObservableObject {
    @Published var enabled: Bool { didSet { Prefs.set(enabled, "kvm.enabled") } }
    @Published private(set) var profiles: [KVMProfile] { didSet { Prefs.setCodable(profiles, "kvm.profiles") } }
    @Published private(set) var lastEvent: String?

    private let display: DisplayManager
    private let audio: AudioManager
    private let scroll: ScrollManager
    private let battery: BatteryManager
    private var connected: Set<String>?
    private var audioRetry: Timer?

    init(display: DisplayManager, audio: AudioManager, scroll: ScrollManager, battery: BatteryManager) {
        self.display = display
        self.audio = audio
        self.scroll = scroll
        self.battery = battery
        enabled = Prefs.bool("kvm.enabled", default: true)
        if let saved = Prefs.codable("kvm.profiles", as: [KVMProfile].self) {
            profiles = saved
        } else if let legacy = Prefs.codable("kvm.profile", as: KVMProfile.self) {
            profiles = [legacy]
        } else {
            profiles = []
        }
    }

    // MARK: State

    func isConnected(_ profile: KVMProfile) -> Bool {
        display.displays.contains { $0.key == profile.displayKey }
    }

    /// The profile in charge right now: the first enabled one whose monitor is connected.
    var activeProfile: KVMProfile? {
        profiles.first { $0.enabled && isConnected($0) }
    }

    // MARK: Editing

    /// New profile for the current external monitor, prefilled from the current state.
    @discardableResult
    func addProfile() -> KVMProfile? {
        guard let d = display.selected, !d.isBuiltin else { return nil }
        let count = profiles.filter { $0.displayKey == d.key }.count
        var p = KVMProfile(name: count == 0 ? d.name : "\(d.name) \(count + 1)", displayKey: d.key, displayName: d.name)
        fill(&p)
        profiles.append(p)
        log(String(localized: "“\(p.title)” profili oluşturuldu"))
        return p
    }

    func update(_ profile: KVMProfile) {
        guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[i] = profile
    }

    func duplicate(_ profile: KVMProfile) -> KVMProfile {
        var copy = profile
        copy.id = UUID()
        copy.name = profile.name + String(localized: " kopya")
        copy.enabled = false
        profiles.append(copy)
        return copy
    }

    func delete(_ profile: KVMProfile) {
        profiles.removeAll { $0.id == profile.id }
    }

    /// Overwrite the profile's values with the current state (keeps name, monitor and on/off).
    func captureCurrent(into profile: KVMProfile) {
        var p = profile
        fill(&p)
        update(p)
        log(String(localized: "“\(p.title)” mevcut ayarlarla güncellendi"))
    }

    private func fill(_ p: inout KVMProfile) {
        let out = audio.defaultOutput
        let mic = audio.defaultInput
        let mode = display.modes.first { $0.id == display.currentModeID }
        p.audioUID = out?.uid
        p.audioName = out?.name
        p.inputUID = mic?.uid
        p.inputName = mic?.name
        p.volume = audio.volumeSource == .none ? nil : audio.volume.rounded()
        p.brightness = display.ddcAvailable ? display.brightness.rounded() : nil
        p.dimming = display.softwareBrightness < 100 ? display.softwareBrightness.rounded() : nil
        p.modeID = mode?.id
        p.modeLabel = mode?.label
        p.smoothScroll = scroll.smoothEnabled
        p.reverseScroll = scroll.reverseEnabled
        p.chargeLimit = battery.limitSupported ? battery.limit : nil
    }

    // MARK: Triggering

    func displaysChanged(_ list: [DisplayInfo]) {
        let now = Set(list.map(\.key))
        let before = connected
        connected = now
        Diagnostics.log("profiles: displays now \(now.sorted()), before \(before.map { $0.sorted() }.map { "\($0)" } ?? "nil")")
        guard enabled, !Showcase.isEnabled else { return }

        for key in Set(profiles.map(\.displayKey)) {
            // First observation counts as a connect so settings apply at login too.
            let wasConnected = before?.contains(key) ?? false
            let isConnected = now.contains(key)
            guard let profile = profiles.first(where: { $0.enabled && $0.displayKey == key }) else { continue }
            if isConnected && !wasConnected {
                // Give the monitor's audio device and DDC a moment to come up; past the display
                // manager's settle delay, so nothing talks to a monitor whose link is still forming.
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, let current = self.profiles.first(where: { $0.id == profile.id }) else { return }
                    self.apply(current)
                }
            } else if !isConnected && wasConnected && profile.restoreBuiltinAudio {
                if let builtin = audio.outputs.first(where: \.isBuiltin) { audio.setDefaultOutput(builtin) }
                log(String(localized: "\(profile.displayName) ayrıldı, ses dahili hoparlöre alındı"))
            }
        }
    }

    func apply(_ profile: KVMProfile) {
        Diagnostics.log("profile apply \"\(profile.title)\" mode=\(profile.modeID ?? "-") currentMode=\(display.currentModeID ?? "nil") dimming=\(profile.dimming.map { "\($0)" } ?? "-")")
        guard let target = display.displays.first(where: { $0.key == profile.displayKey }) else {
            log(String(localized: "“\(profile.title)”: \(profile.displayName) bağlı değil"))
            return
        }
        display.selectedID = target.id

        if let modeID = profile.modeID, display.currentModeID != modeID {
            // A mirror copy shows another display's picture at that display's resolution, so the
            // monitor's own mode can't be set; it applies again once the desktop is extended.
            if CGDisplayMirrorsDisplay(target.id) != kCGNullDirectDisplay {
                Diagnostics.log("profile: #\(target.id) mirrors another display, resolution skipped")
            } else {
                display.loadModes()
                display.setMode(id: modeID, on: target.id)
            }
        }
        if let b = profile.brightness {
            // DDC may still be waking up; write twice to be safe.
            display.setBrightness(b, onlySelected: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.display.setBrightness(b, onlySelected: true) }
        }
        if let d = profile.dimming { display.setSoftwareBrightness(d, onlySelected: true) }
        if let source = profile.inputSource, display.currentInput != source { display.setInput(source) }
        if let smooth = profile.smoothScroll { scroll.smoothEnabled = smooth }
        if let reverse = profile.reverseScroll { scroll.reverseEnabled = reverse }
        if let limit = profile.chargeLimit, battery.limitSupported, battery.limit != limit { battery.setLimit(limit) }
        if let uid = profile.inputUID { audio.setDefaultInput(uid: uid) }
        if let uid = profile.audioUID {
            // A monitor whose sound is switched off in the output list stays off, profile or not.
            if !audio.blockedOutputs.contains(uid) { switchAudio(uid: uid, volume: profile.volume, attempts: 8) }
        } else if let v = profile.volume {
            audio.setVolume(v)
        }
        log(String(localized: "“\(profile.title)” uygulandı"))
    }

    /// HDMI/DP audio devices appear a few seconds after the picture does, so retry.
    private func switchAudio(uid: String, volume: Double?, attempts: Int) {
        audioRetry?.invalidate()
        audio.refresh()
        if audio.setDefaultOutput(uid: uid) {
            if let volume { audio.setVolume(volume) }
            return
        }
        guard attempts > 1 else { return }
        audioRetry = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            self?.switchAudio(uid: uid, volume: volume, attempts: attempts - 1)
        }
    }

    private func log(_ text: String) {
        let f = DateFormatter()
        f.timeStyle = .short
        lastEvent = "\(f.string(from: Date())) · \(text)"
    }
}
