import Cocoa
import ServiceManagement

/// Owns every feature module and wires the event tap to them.
final class Hub {
    static let shared = Hub()

    let display = DisplayManager()
    let scroll = ScrollManager()
    let battery = BatteryManager()
    let sleep = SleepManager()
    let oled = OLEDGuard()
    let input = InputTap.shared
    let stats = SystemStats()
    let audio: AudioManager
    let appAudio: AppAudioManager
    let automation: AutomationManager

    private init() {
        audio = AudioManager(display: display)
        appAudio = AppAudioManager(audio: audio)
        automation = AutomationManager(display: display, audio: audio, scroll: scroll, battery: battery)
    }

    func start() {
        LegacyLicenseCleanup.run()

        input.onScroll = { [scroll] in scroll.handle($0) }
        input.onMediaKey = { [weak self] key, down, flags in self?.handleMediaKey(key, down: down, flags: flags) ?? false }
        input.start()

        display.onDisplaysChanged = { [weak self] list in
            self?.automation.displaysChanged(list)
            self?.audio.refresh()
        }
        automation.displaysChanged(display.displays)
    }

    // MARK: Media keys

    private func handleMediaKey(_ key: InputTap.MediaKey, down: Bool, flags: NSEvent.ModifierFlags) -> Bool {
        // Option+Shift gives quarter steps, like macOS.
        let fine = flags.contains(.option) && flags.contains(.shift)
        let step = fine ? 100.0 / 64 : 100.0 / 16

        switch key {
        case .soundUp, .soundDown, .mute:
            guard audio.mediaKeysEnabled, audio.volumeSource == .software || audio.volumeSource == .ddc else { return false }
            guard down else { return true }
            switch key {
            case .mute:
                audio.setMuted(!audio.muted)
            default:
                audio.stepVolume(up: key == .soundUp, fine: fine)
                playVolumeFeedback(flags: flags)
            }
            HUD.shared.show(
                symbol: Self.volumeSymbol(audio.muted ? 0 : audio.volume),
                title: audio.defaultOutput?.name ?? String(localized: "Ses"),
                level: audio.muted ? 0 : audio.volume
            )
            return true

        case .brightnessUp, .brightnessDown:
            guard !display.externals.isEmpty else { return false }
            // Lid closed: macOS has no panel to dim, so the keys always drive the monitor.
            // Lid open: macOS keeps them, unless the option is on and the pointer is on the monitor.
            let target = display.displayUnderMouse()
            if display.displays.contains(where: \.isBuiltin) {
                guard display.brightnessKeysEnabled, target?.isBuiltin == false else { return false }
            }
            if let target, !target.isBuiltin, target.id != display.selectedID {
                display.selectedID = target.id
            }
            guard down else { return true }
            display.setActiveBrightness(display.activeBrightness + (key == .brightnessUp ? step : -step))
            let name = display.selected?.name ?? String(localized: "Parlaklık")
            HUD.shared.show(
                symbol: display.effectiveTarget == .monitor ? "sun.max.fill" : "sun.max",
                title: display.effectiveTarget == .monitor ? name : "\(name) · macOS",
                level: display.activeBrightness
            )
            return true
        }
    }

    // MARK: Volume feedback ("tick")

    private var feedbackProcess: Process?

    /// Plays macOS' volume tick when "Play feedback when volume is changed" is on (Shift inverts it, like macOS).
    /// Played by a separate process so it passes through the master software volume and is heard at the new level.
    private func playVolumeFeedback(flags: NSEvent.ModifierFlags) {
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain) ?? [:]
        let enabled = (global["com.apple.sound.beep.feedback"] as? Int ?? 0) == 1
        guard enabled != flags.contains(.shift), !audio.muted else { return }
        feedbackProcess?.terminate()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        p.arguments = ["/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff"]
        try? p.run()
        feedbackProcess = p
    }

    static func volumeSymbol(_ v: Double) -> String {
        switch v {
        case ..<0.5: return "speaker.slash.fill"
        case ..<34: return "speaker.wave.1.fill"
        case ..<67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    // MARK: Login item

    /// The status query is a slow XPC call and views read this on every init, so it's read once.
    private var loginItemEnabled: Bool?

    var launchAtLogin: Bool {
        get {
            if let loginItemEnabled { return loginItemEnabled }
            let enabled = SMAppService.mainApp.status == .enabled
            loginItemEnabled = enabled
            return enabled
        }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("KVMHub login item: \(error)")
            }
            loginItemEnabled = SMAppService.mainApp.status == .enabled
        }
    }
}
