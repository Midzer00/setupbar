import AppKit
import CHardware
import CoreAudio
import IOKit.pwr_mgt

/// OLED protection: covers every screen with true black (OLED pixels off) until the mouse moves or a
/// key is pressed. A black overlay rather than display sleep, so a KVM monitor doesn't drop off the
/// bus and rearrange windows. Can also kick in by itself after a stretch of inactivity, since
/// SetupBar keeps the Mac from sleeping.
final class OLEDGuard: ObservableObject {
    /// Minutes of inactivity before blanking automatically; 0 = only by hand.
    @Published var idleMinutes: Int { didSet { Prefs.set(idleMinutes, "oled.idleMinutes"); scheduleIdleCheck() } }
    @Published private(set) var isActive = false

    static let idleChoices = [0, 2, 5, 10, 20]

    private var windows: [NSWindow] = []
    private var monitors: [Any] = []
    private var idleTimer: Timer?
    private var startedAt = Date.distantPast
    private var startMouse = NSPoint.zero
    private var previousApp: NSRunningApplication?
    private var keyboard: (id: UInt64, level: Float, auto: Bool)?
    private var audioTimer: Timer?
    /// Processes with an open output stream when the taps were dropped; nil while taps run.
    private var suspendedWith: Set<pid_t>?
    /// Monitor volume to put back after standing in for the software volume.
    private var ddcRestore: Double?

    init() {
        idleMinutes = Prefs.int("oled.idleMinutes", default: 0)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            // A monitor came or went (often the KVM switching away): don't leave a stale cover.
            self?.deactivate()
        }
        scheduleIdleCheck()
    }

    // MARK: Blanking

    func activate() {
        guard !isActive else { return }
        Diagnostics.log("OLED guard on")
        isActive = true
        startedAt = Date()
        startMouse = NSEvent.mouseLocation

        // Activated so key presses land on the cover instead of typing into the app underneath;
        // the previous app gets focus back afterwards.
        previousApp = NSWorkspace.shared.frontmostApplication
        NSApp.activate()

        for screen in NSScreen.screens {
            let window = BlackoutWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.backgroundColor = .black
            window.isOpaque = true
            window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            window.isReleasedWhenClosed = false
            window.hasShadow = false
            window.alphaValue = 0
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            windows.append(window)
        }
        windows.first?.makeKey()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.4
            windows.forEach { $0.animator().alphaValue = 1 }
        }
        CursorControl.hide()

        // Any input wakes the screen. Global monitors see input aimed at other apps, local ones
        // input aimed at the cover itself.
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                           .scrollWheel, .keyDown, .flagsChanged, .systemDefined,
                                           .leftMouseDragged, .rightMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0) }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handle(event)
            return nil
        }) {
            monitors.append(local)
        }
        dimLights()
    }

    func deactivate() {
        guard isActive else { return }
        Diagnostics.log("OLED guard off")
        isActive = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        CursorControl.show()
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        restoreLights()
        if let app = previousApp, app != NSRunningApplication.current { app.activate() }
        previousApp = nil
    }

    func toggle() { isActive ? deactivate() : activate() }

    private func handle(_ event: NSEvent) {
        // Ignore the click that started it and the hand drifting off the trackpad.
        guard Date().timeIntervalSince(startedAt) > 0.8 else { return }
        if event.type == .mouseMoved {
            let p = NSEvent.mouseLocation
            guard hypot(p.x - startMouse.x, p.y - startMouse.y) > 6 else { return }
        }
        DispatchQueue.main.async { [weak self] in self?.deactivate() }
    }

    // MARK: Lights

    /// The keyboard backlight and macOS's recording indicator (shown while a volume tap runs)
    /// would stay lit on the black screen.
    private func dimLights() {
        var id: UInt64 = 0
        if kbd_builtin_id(&id) {
            let level = kbd_get_brightness(id)
            let auto = kbd_get_auto(id)
            if auto { _ = kbd_set_auto(id, false) }
            _ = kbd_set_brightness(id, 0)
            keyboard = (id, max(0, level), auto)
        }
        audioTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tickAudio() }
    }

    private func restoreLights() {
        if let k = keyboard {
            _ = kbd_set_brightness(k.id, k.level)
            if k.auto { _ = kbd_set_auto(k.id, true) }
            keyboard = nil
        }
        audioTimer?.invalidate()
        audioTimer = nil
        resumeTaps()
    }

    // MARK: Recording indicator

    /// Volume taps light macOS's purple recording indicator, which stays lit on the black screen.
    /// After 3 s of real silence (measured on the taps: apps like Safari keep an idle output open,
    /// so "is playing" can't be trusted) the taps are dropped and the monitor's own volume stands
    /// in for the software volume, so a sound that starts meanwhile isn't played at full level.
    private func tickAudio() {
        let audio = Hub.shared.audio, display = Hub.shared.display
        if let baseline = suspendedWith {
            // An app that starts playing gets its taps (per-app volume and routing) back.
            if !Self.outputProcesses().isSubset(of: baseline) { resumeTaps() }
            return
        }
        let silence = [audio.masterSecondsSinceSound, Hub.shared.appAudio.secondsSinceSound].compactMap { $0 }.min()
        guard let silence, silence >= 3 else { return }
        if audio.masterGain < 1 {
            guard display.ddcVolumeAvailable else { return }
            ddcRestore = display.volume
            display.setVolume(audio.muted ? 0 : audio.volume)
        }
        suspendedWith = Self.outputProcesses()
        setTapsSuspended(true)
    }

    private func resumeTaps() {
        guard suspendedWith != nil else { return }
        suspendedWith = nil
        setTapsSuspended(false)
        // After the tap is back, so the level never jumps up in between.
        if let v = ddcRestore {
            Hub.shared.display.setVolume(v)
            ddcRestore = nil
        }
    }

    /// The master tap's exclusion list follows the per-app taps: stop it first, start it last.
    private func setTapsSuspended(_ on: Bool) {
        if on {
            Hub.shared.audio.tapsSuspended = true
            Hub.shared.appAudio.tapsSuspended = true
        } else {
            Hub.shared.appAudio.tapsSuspended = false
            Hub.shared.audio.tapsSuspended = false
        }
    }

    private static func outputProcesses() -> Set<pid_t> {
        let own = getpid()
        return Set(CA.objectList(CA.system, kAudioHardwarePropertyProcessObjectList).compactMap { obj -> pid_t? in
            guard let pid = CA.get(obj, kAudioProcessPropertyPID, pid_t(0)), pid != own,
                  (CA.get(obj, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0) != 0 else { return nil }
            return pid
        })
    }

    // MARK: Automatic

    private func scheduleIdleCheck() {
        idleTimer?.invalidate()
        idleTimer = nil
        guard idleMinutes > 0 else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.checkIdle() }
    }

    private func checkIdle() {
        guard !isActive, idleMinutes > 0 else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle >= Double(idleMinutes * 60), !someoneKeepsDisplayOn() else { return }
        activate()
    }

    /// Video players and presentations hold a display-sleep assertion; don't blank over them.
    /// SetupBar's own "keep the display on" assertion doesn't count.
    private func someoneKeepsDisplayOn() -> Bool {
        var status: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&status) == kIOReturnSuccess,
              let dict = status?.takeRetainedValue() as? [String: Int] else { return false }
        let count = dict[kIOPMAssertPreventUserIdleDisplaySleep as String] ?? 0
        let own = Hub.shared.sleep.preventSleep && Hub.shared.sleep.keepDisplayOn ? 1 : 0
        return count - own > 0
    }
}

/// Borderless windows can't become key by default; the cover must, so key presses reach it.
private final class BlackoutWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// Hides and shows the pointer even while SetupBar isn't the frontmost app. NSCursor.hide() only
/// reliably works for the active app: hidden from the background, the pointer could stay hidden
/// after the cover was gone. "SetsCursorInBackground" is the window server's switch for this.
private enum CursorControl {
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    private static let allowInBackground: Void = {
        let handle = dlopen(nil, RTLD_NOW)
        guard let conn = dlsym(handle, "_CGSDefaultConnection"),
              let set = dlsym(handle, "CGSSetConnectionProperty") else { return }
        let cid = unsafeBitCast(conn, to: DefaultConnection.self)()
        _ = unsafeBitCast(set, to: SetProperty.self)(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }()

    /// Our own count, so show() never runs more often than hide().
    private static var hidden = false

    static func hide() {
        _ = allowInBackground
        guard !hidden else { return }
        CGDisplayHideCursor(CGMainDisplayID())
        hidden = true
    }

    static func show() {
        guard hidden else { return }
        CGDisplayShowCursor(CGMainDisplayID())
        hidden = false
    }
}
