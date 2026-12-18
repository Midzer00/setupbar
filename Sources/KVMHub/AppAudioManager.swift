import AppKit
import CoreAudio

struct AudioApp: Identifiable, Equatable {
    /// Responsible (parent) app pid; helpers like WebKit.GPU are grouped under it.
    let id: pid_t
    let bundleID: String
    let name: String
    let processes: [AudioObjectID]
    let isPlaying: Bool
    /// Looked up once per refresh, not on every render.
    let icon: NSImage?
}

struct AppAudioSetting: Codable, Equatable {
    var volume: Double = 100
    /// nil follows the system default output.
    var outputUID: String?

    var isDefault: Bool { volume >= 100 && outputUID == nil }
}

/// Per-app volume and output routing. Each customised app gets its own process tap,
/// which mutes the app's original audio and plays it to the chosen device with its gain.
final class AppAudioManager: ObservableObject {
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var settings: [String: AppAudioSetting] {
        didSet { Prefs.setCodable(settings, "audio.apps") }
    }
    @Published private(set) var error: String?
    /// Set by the OLED cover while nothing plays; see AudioManager.tapsSuspended.
    var tapsSuspended = false {
        didSet { if tapsSuspended != oldValue { sync() } }
    }

    private let audio: AudioManager
    private var engines: [String: AnyObject] = [:]
    private var timer: Timer?
    private let ownPID = getpid()
    private var iconCache: [String: NSImage] = [:]

    private func cacheIcon(pid: pid_t, bundle: String) -> NSImage? {
        guard let icon = NSRunningApplication(processIdentifier: pid)?.icon else { return nil }
        icon.size = NSSize(width: 20, height: 20)
        iconCache[bundle] = icon
        return icon
    }

    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private let responsiblePID: ResponsibleFn? = dlsym(dlopen(nil, RTLD_NOW), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: ResponsibleFn.self) }

    init(audio: AudioManager) {
        self.audio = audio
        settings = Prefs.codable("audio.apps", as: [String: AppAudioSetting].self) ?? [:]
        audio.excludedProcesses = { [weak self] in self?.tappedProcesses ?? [] }
        audio.onRoutingChanged = { [weak self] in self?.sync() }
        CA.listen(CA.system, kAudioHardwarePropertyProcessObjectList) { [weak self] _, _ in self?.refresh() }
        refresh()
    }

    /// "Is playing" has no global notification, so the list is polled — but only while some
    /// view shows it. Views call this from onAppear/onDisappear.
    private var viewers = 0
    func setVisible(_ visible: Bool) {
        viewers = max(0, viewers + (visible ? 1 : -1))
        if viewers > 0, timer == nil {
            // After the list's first frame: enumerating audio processes shouldn't delay it.
            DispatchQueue.main.async { [weak self] in self?.refresh() }
            timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
        } else if viewers == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    /// Per-process facts that never change for a pid; looking them up hits LaunchServices over XPC.
    private struct Owner { let pid: pid_t; let bundle: String; let name: String }
    private var owners: [pid_t: Owner?] = [:]

    private func owner(of pid: pid_t) -> Owner? {
        if let cached = owners[pid] { return cached }
        let ownerPID = responsiblePID.map { $0(pid) }.flatMap { $0 > 0 ? $0 : nil } ?? pid
        var result: Owner?
        if ownerPID != ownPID,
           let app = NSRunningApplication(processIdentifier: ownerPID),
           app.activationPolicy == .regular,
           let bundle = app.bundleIdentifier {
            result = Owner(pid: ownerPID, bundle: bundle, name: app.localizedName ?? bundle)
        }
        owners[pid] = result
        return result
    }

    /// Shortest silence across the per-app taps, nil when none runs.
    var secondsSinceSound: Double? {
        guard #available(macOS 14.2, *) else { return nil }
        return engines.values.compactMap { ($0 as? SoftwareVolume).flatMap { $0.isRunning ? $0.secondsSinceSound : nil } }.min()
    }

    var tappedProcesses: [AudioObjectID] {
        guard #available(macOS 14.2, *) else { return [] }
        return engines.values.compactMap { ($0 as? SoftwareVolume)?.isRunning == true ? ($0 as? SoftwareVolume)?.processes : nil }.flatMap { $0 }
    }

    func setting(for app: AudioApp) -> AppAudioSetting { settings[app.bundleID] ?? AppAudioSetting() }

    /// Apps adjusted this session stay in the filtered list even after returning to defaults,
    /// so a row never vanishes from under the cursor.
    @Published private(set) var touched: Set<String> = []

    /// Whether the compact (playing/customised) list should show the app.
    func isRelevant(_ app: AudioApp) -> Bool {
        app.isPlaying || settings[app.bundleID] != nil || touched.contains(app.bundleID)
    }

    func setVolume(_ value: Double, for app: AudioApp) {
        var s = setting(for: app)
        s.volume = value.clamped(0, 100)
        store(s, for: app)
    }

    func setOutput(_ uid: String?, for app: AudioApp) {
        var s = setting(for: app)
        s.outputUID = uid
        store(s, for: app)
    }

    func reset(_ app: AudioApp) {
        store(AppAudioSetting(), for: app)
    }

    private func store(_ s: AppAudioSetting, for app: AudioApp) {
        if !touched.contains(app.bundleID) { touched.insert(app.bundleID) }
        settings[app.bundleID] = s.isDefault ? nil : s
        sync()
    }

    // MARK: Process discovery

    func refresh() {
        var groups: [pid_t: (owner: Owner, procs: [AudioObjectID], playing: Bool)] = [:]
        var livePIDs = Set<pid_t>()
        for obj in CA.objectList(CA.system, kAudioHardwarePropertyProcessObjectList) {
            guard let pid = CA.get(obj, kAudioProcessPropertyPID, pid_t(0)), pid > 0 else { continue }
            livePIDs.insert(pid)
            guard let owner = owner(of: pid) else { continue }
            let playing = (CA.get(obj, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0) != 0
            var g = groups[owner.pid] ?? (owner, [], false)
            g.procs.append(obj)
            g.playing = g.playing || playing
            groups[owner.pid] = g
        }
        // Forget exited processes so a reused pid is looked up again.
        owners = owners.filter { livePIDs.contains($0.key) }
        let list = groups.map { pid, g in
            AudioApp(id: pid, bundleID: g.owner.bundle, name: g.owner.name, processes: g.procs.sorted(), isPlaying: g.playing,
                     icon: iconCache[g.owner.bundle] ?? cacheIcon(pid: pid, bundle: g.owner.bundle))
        }
        // Stable alphabetical order: sorting by "playing" or "customised" made rows jump while dragging.
        let sorted = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if sorted != apps { apps = sorted }
        sync()
    }

    // MARK: Engines

    /// Starts, retunes or stops one tap per customised app; cheap when nothing changed.
    private func sync() {
        guard #available(macOS 14.2, *) else { return }
        var wanted: [String: (app: AudioApp, uid: String, gain: Float)] = [:]
        for app in apps {
            guard let s = settings[app.bundleID], !s.isDefault else { continue }
            // A missing override device (unplugged headphones) falls back to the default output.
            let override = s.outputUID.flatMap { uid in audio.outputs.contains { $0.uid == uid } ? uid : nil }
            guard let uid = override ?? audio.defaultOutput?.uid else { continue }
            // Audio going to the default output is also under the master volume.
            let master = uid == audio.defaultOutput?.uid ? audio.masterGain : 1
            let gain = AudioManager.curve(s.volume) * master
            // Suspended taps come back when the app starts playing.
            if tapsSuspended { continue }
            wanted[app.bundleID] = (app, uid, gain)
        }

        var changed = false
        for (bundle, obj) in engines where wanted[bundle] == nil {
            (obj as? SoftwareVolume)?.stop()
            engines[bundle] = nil
            changed = true
        }
        for (bundle, w) in wanted {
            let engine = (engines[bundle] as? SoftwareVolume) ?? SoftwareVolume()
            engines[bundle] = engine
            engine.gain = w.gain
            if engine.isRunning, engine.outputUID == w.uid, engine.processes == w.app.processes { continue }
            do {
                try engine.start(outputUID: w.uid, only: w.app.processes)
                error = nil
            } catch {
                self.error = String(localized: "\(w.app.name) için ses yönlendirilemedi. Ses Kaydı iznini kontrol edin.")
                NSLog("KVMHub per-app \(bundle): \(error)")
            }
            changed = true
        }
        if changed { audio.reconfigureMaster() }
    }
}
