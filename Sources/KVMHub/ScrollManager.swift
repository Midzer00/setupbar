import Cocoa
import QuartzCore

/// Mouse wheel handling: smooth scrolling and a mouse-only direction flip.
/// Trackpad and Magic Mouse (continuous) events are never touched.
///
/// The smoothing works the way Mos does (same model and constants, so it feels the same):
/// each notch adds to a target distance; every display frame moves a fixed share of what's left,
/// that movement goes through a short lag filter (so speed ramps up and stays level while the
/// wheel turns), and frames of a pixel or less are dropped. Frames are copies of the real wheel
/// event, sent straight to the app it was aimed at.
final class ScrollManager: ObservableObject {
    @Published var smoothEnabled: Bool { didSet { Prefs.set(smoothEnabled, "scroll.smooth") } }
    @Published var reverseEnabled: Bool { didSet { Prefs.set(reverseEnabled, "scroll.reverse") } }
    /// Distance of one slow notch, in pixels (Mos: step 33.6 × speed 2.7). Faster spins go further:
    /// macOS's own wheel acceleration is kept when it exceeds this.
    @Published var step: Double { didSet { Prefs.set(step, "scroll.step") } }
    /// Share of the remaining distance kept after each frame; higher = longer glide.
    @Published var smoothness: Double { didSet { Prefs.set(smoothness, "scroll.smoothness") } }

    /// Mos's speed multiplier; `step` is the notch distance after it.
    private static let speed = 2.7
    /// Mos's filter: the output closes this share of its gap to the movement each frame.
    private static let filterRate = 0.23
    /// Frames of this many pixels or fewer aren't sent, and the glide ends below it.
    private static let deadZone = 1.0
    /// No wheel event for this long ends the "hand on the wheel" part.
    private static let inputEndDelay: CFTimeInterval = 0.18
    private static let stopDelay: CFTimeInterval = 0.04
    /// Notches further apart than this are separate scrolls.
    private static let separation: CFTimeInterval = 0.45

    // Glide state, shared between the tap thread (wheel events) and the glide thread (frames).
    private let lock = NSLock()
    /// Total distance asked for and distance covered so far, per axis.
    private var buffer = CGPoint.zero
    private var current = CGPoint.zero
    /// Sign of the last notch per axis; a notch the other way restarts the glide.
    private var direction = CGPoint.zero
    /// Filter state (the output lags the movement by one frame, like Mos's).
    private var filtered = CGPoint.zero
    private var lastWheel: CFTimeInterval = 0
    private var wheelEnded = true
    private var stopAt: CFTimeInterval?
    /// The latest real wheel event (annotated with its target window) and the app it was aimed at.
    private var template: CGEvent?
    private var targetPID: pid_t = 0

    /// Drives the glide once per frame of the display under the pointer, on a thread of its own.
    private var link: CADisplayLink?
    private var linkRunning = false
    /// Display the link follows; it's rebuilt only when the pointer moved to another display.
    private var linkScreen: CGDirectDisplayID = 0
    private lazy var glideLoop: CFRunLoop = {
        var loop: CFRunLoop?
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            loop = CFRunLoopGetCurrent()
            RunLoop.current.add(NSMachPort(), forMode: .default) // keeps the run loop alive
            ready.signal()
            RunLoop.current.run()
        }
        thread.name = "KVMHub.glide"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return loop!
    }()

    init() {
        smoothEnabled = Prefs.bool("scroll.smooth", default: true)
        reverseEnabled = Prefs.bool("scroll.reverse", default: true)
        step = Prefs.double("scroll.step", default: 33.6 * Self.speed)
        smoothness = Prefs.double("scroll.smoothness", default: 0.915)
        if !Prefs.bool("scroll.engine4", default: false) {
            // Earlier engines' values don't carry over; start from Mos's defaults.
            step = 33.6 * Self.speed
            smoothness = 0.915
            Prefs.set(true, "scroll.engine4")
        }
        // Build the frame clock ahead of the first scroll; building one takes up to ~50 ms.
        CFRunLoopPerformBlock(glideLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            self?.startLink()
            self?.link?.isPaused = true
        }
        CFRunLoopWakeUp(glideLoop)
    }

    /// Called on the tap thread for every wheel event. Returns nil to swallow it.
    func handle(_ event: CGEvent) -> CGEvent? {
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return event }
        guard smoothEnabled || reverseEnabled else { return event }

        if !smoothEnabled {
            Self.negate(event)
            return event
        }

        var value = CGPoint(x: Self.usable(event, vertical: false), y: Self.usable(event, vertical: true))
        guard value != .zero else { return event }
        let copy = event.copy()
        if reverseEnabled {
            value = CGPoint(x: -value.x, y: -value.y)
            if let copy { Self.negate(copy) }
        }
        // A slow notch is at least one step; macOS's acceleration of a fast spin is kept beyond it.
        let base = step / Self.speed
        func notch(_ v: CGFloat) -> CGFloat { v == 0 ? 0 : (v > 0 ? 1 : -1) * max(abs(v), base) * Self.speed }
        let add = CGPoint(x: notch(value.x), y: notch(value.y))

        lock.lock()
        // Same direction adds to the glide; the other way (or after a stop) starts over.
        if value.y * direction.y > 0 { buffer.y += add.y } else { buffer.y = add.y; current.y = 0 }
        if value.x * direction.x > 0 { buffer.x += add.x } else { buffer.x = add.x; current.x = 0 }
        direction = value
        let pid = pid_t(event.getIntegerValueField(.eventTargetUnixProcessID))
        if pid > 0, let copy {
            template = copy
            targetPID = pid
        }
        let now = CACurrentMediaTime()
        // A new scroll (not a notch continuing one) opens with an empty frame right away, as Mos's
        // does: the app takes its first-event hiccup on it instead of merging the first real frames.
        if wheelEnded || now - lastWheel >= Self.separation { post(.zero) }
        lastWheel = now
        wheelEnded = false
        stopAt = nil
        let cold = !linkRunning
        linkRunning = true
        lock.unlock()
        if cold {
            CFRunLoopPerformBlock(glideLoop, CFRunLoopMode.commonModes.rawValue) { [weak self] in self?.startLink() }
            CFRunLoopWakeUp(glideLoop)
        }
        return nil
    }

    /// The wheel delta the way Mos reads it: precise points, else fixed-point lines, else lines.
    private static func usable(_ e: CGEvent, vertical: Bool) -> CGFloat {
        let point = e.getDoubleValueField(vertical ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventPointDeltaAxis2)
        if point != 0 { return point }
        let fixed = e.getDoubleValueField(vertical ? .scrollWheelEventFixedPtDeltaAxis1 : .scrollWheelEventFixedPtDeltaAxis2)
        if fixed != 0 { return fixed }
        return CGFloat(e.getIntegerValueField(vertical ? .scrollWheelEventDeltaAxis1 : .scrollWheelEventDeltaAxis2))
    }

    private static func negate(_ e: CGEvent) {
        for f in [CGEventField.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2] {
            e.setIntegerValueField(f, value: -e.getIntegerValueField(f))
        }
        for f in [CGEventField.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
                  .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2] {
            e.setDoubleValueField(f, value: -e.getDoubleValueField(f))
        }
    }

    // MARK: Frames

    /// On the glide thread. The link is paused rather than torn down when idle.
    private func startLink() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.screens.first else {
            lock.lock(); linkRunning = false; resetGlide(); lock.unlock()
            return
        }
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        if let link, id == linkScreen {
            link.isPaused = false
            return
        }
        link?.invalidate()
        let l = screen.displayLink(target: FrameTarget { [weak self] in self?.tick($0) }, selector: #selector(FrameTarget.frame(_:)))
        l.add(to: .current, forMode: .common)
        link = l
        linkScreen = id
    }

    /// On the glide thread, once per display frame.
    private func tick(_ l: CADisplayLink) {
        lock.lock()
        defer { lock.unlock() }
        guard linkRunning else {
            l.isPaused = true
            return
        }
        let now = CACurrentMediaTime()
        let rate = 1 - min(max(smoothness, 0.5), 0.99)

        // Move a share of what's left, then filter. (The first frame after a start comes at once and
        // sends nothing: the filter's output trails by a frame, as in Mos.)
        let frame = CGPoint(x: (buffer.x - current.x) * rate, y: (buffer.y - current.y) * rate)
        current.x += frame.x
        current.y += frame.y
        let out = filtered
        filtered.x += (frame.x - filtered.x) * Self.filterRate
        filtered.y += (frame.y - filtered.y) * Self.filterRate

        if !wheelEnded, now - lastWheel > Self.inputEndDelay {
            // Hand off the wheel: an empty frame marks it, as in Mos.
            wheelEnded = true
            stopAt = now + Self.stopDelay
            post(.zero)
        }
        let size = max(abs(out.x), abs(out.y))
        if size > Self.deadZone { post(out) }

        let left = max(abs(buffer.x - current.x), abs(buffer.y - current.y))
        if wheelEnded, left <= Self.deadZone, size <= Self.deadZone, let stopAt, now >= stopAt {
            finish()
            l.isPaused = true
            linkRunning = false
        }
    }

    /// A frame: a copy of the real wheel event marked continuous, carrying this frame's distance.
    /// Called under `lock`.
    private func post(_ d: CGPoint) {
        guard let template, let e = template.copy() else { return }
        e.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: Double(d.y))
        e.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: Double(d.x))
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.eventSourceUserData, value: InputTap.syntheticMarker)
        e.postToPid(targetPID)
    }

    /// End of a glide. Chrome keeps a scroll "open" until it sees a gesture end, so it gets one
    /// (as Mos does). Called under `lock`.
    private func finish() {
        if let template, let e = template.copy(),
           NSRunningApplication(processIdentifier: targetPID)?.bundleIdentifier == "com.google.Chrome" {
            e.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
            e.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: 0)
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e.setDoubleValueField(.scrollWheelEventScrollPhase, value: 4)
            e.setDoubleValueField(.scrollWheelEventMomentumPhase, value: 0)
            e.setIntegerValueField(.eventSourceUserData, value: InputTap.syntheticMarker)
            e.postToPid(targetPID)
        }
        resetGlide()
    }

    /// Called under `lock`.
    private func resetGlide() {
        buffer = .zero
        current = .zero
        direction = .zero
        filtered = .zero
        template = nil
        targetPID = 0
        wheelEnded = true
        stopAt = nil
    }
}

/// CADisplayLink wants an Objective-C target.
private final class FrameTarget: NSObject {
    let action: (CADisplayLink) -> Void
    init(_ action: @escaping (CADisplayLink) -> Void) { self.action = action }
    @objc func frame(_ link: CADisplayLink) { action(link) }
}
