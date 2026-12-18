import Cocoa

/// Single CGEvent tap shared by the scroll engine and the media-key router.
/// Needs Accessibility permission; retries until it is granted.
///
/// The tap and the smooth-scroll animation run on their own high-priority thread, so a busy UI
/// (charts, glass) can never make scrolling stutter. Media keys hop to the main thread.
final class InputTap: ObservableObject {
    static let shared = InputTap()

    /// Marks events we post ourselves so the tap lets them through untouched.
    static let syntheticMarker: Int64 = 0x4B56_4D48 // "KVMH"

    /// NX_KEYTYPE_* values carried by NX_SYSDEFINED events.
    enum MediaKey: Int32 {
        case soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
    }

    /// Called on the tap thread. Return nil to swallow the event.
    var onScroll: ((CGEvent) -> CGEvent?)?
    /// Called on the main thread. Return true to swallow the key event.
    var onMediaKey: ((_ key: MediaKey, _ down: Bool, _ flags: NSEvent.ModifierFlags) -> Bool)?

    @Published private(set) var isRunning = false

    private var tap: CFMachPort?
    private var wheelTap: CFMachPort?
    private var retryTimer: Timer?

    private init() {}

    func start(promptForPermission: Bool = true) {
        guard tap == nil else { return }
        if promptForPermission {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        if !installTap() {
            retryTimer?.invalidate()
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                if self?.installTap() == true { timer.invalidate() }
            }
        }
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func installTap() -> Bool {
        guard tap == nil else { return true }
        // Media keys: as early as possible. Scrolls: last, once the window server has annotated
        // them with their target app and window (as Mos does), so the glide's copies can be sent
        // straight to that app.
        guard let keyTap = makeTap(.cgSessionEventTap, .headInsertEventTap, mask: CGEventMask(1 << 14)), // 14 = NX_SYSDEFINED
              let wheelTap = makeTap(.cgAnnotatedSessionEventTap, .tailAppendEventTap,
                                     mask: CGEventMask(1 << CGEventType.scrollWheel.rawValue))
        else { return false }

        let sources = [keyTap, wheelTap].map { CFMachPortCreateRunLoopSource(kCFAllocatorDefault, $0, 0) }
        let thread = Thread {
            for source in sources { CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes) }
            CGEvent.tapEnable(tap: keyTap, enable: true)
            CGEvent.tapEnable(tap: wheelTap, enable: true)
            CFRunLoopRun()
        }
        thread.name = "KVMHub.input"
        thread.qualityOfService = .userInteractive
        thread.start()
        tap = keyTap
        self.wheelTap = wheelTap
        isRunning = true
        NSLog("KVMHub: event tap active")
        return true
    }

    private func makeTap(_ location: CGEventTapLocation, _ place: CGEventTapPlacement, mask: CGEventMask) -> CFMachPort? {
        CGEvent.tapCreate(tap: location, place: place, options: .defaultTap, eventsOfInterest: mask,
                          callback: inputTapCallback, userInfo: Unmanaged.passUnretained(self).toOpaque())
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            for t in [tap, wheelTap].compactMap({ $0 }) where !CGEvent.tapIsEnabled(tap: t) { CGEvent.tapEnable(tap: t, enable: true) }
            return pass

        case .scrollWheel:
            if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker { return pass }
            guard let onScroll else { return pass }
            guard let out = onScroll(event) else { return nil }
            return Unmanaged.passUnretained(out)

        default:
            guard type.rawValue == 14,
                  let onMediaKey,
                  let ns = NSEvent(cgEvent: event),
                  ns.subtype.rawValue == 8 // NX_SUBTYPE_AUX_CONTROL_BUTTONS
            else { return pass }
            let data1 = ns.data1
            guard let key = MediaKey(rawValue: Int32((data1 & 0xFFFF_0000) >> 16)) else { return pass }
            let down = ((data1 & 0xFF00) >> 8) == 0xA
            let flags = ns.modifierFlags
            // Volume/brightness state lives on the main thread; media keys are rare, so a sync hop is fine.
            let swallow = Thread.isMainThread ? onMediaKey(key, down, flags) : DispatchQueue.main.sync { onMediaKey(key, down, flags) }
            return swallow ? nil : pass
        }
    }
}

private func inputTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<InputTap>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
}
