import AppKit
import CoreAudio
import SwiftUI

/// Marketing screenshot mode, used by tools/capture_showcase.sh. Off unless the process is started
/// with KVMHUB_SHOWCASE=1; without it nothing here runs and the app behaves as usual.
///
/// While on: settings are never written (Prefs ignores writes), KVM automation never applies a
/// profile, and one sample profile stands in for the saved ones, for this run only. The screenshots
/// show the monitor and the built-in microphone as selected, and device names without the owner's
/// name; nothing is rerouted (the real default devices are left alone).
///
///   KVMHUB_SHOWCASE_PAGE   overview|display|audio|mouse|battery|kvm|general — opens the main window
///   KVMHUB_SHOWCASE_SIZE   main window size in points: 1440x900 (default), or 1440xfit for the whole page
///   KVMHUB_SHOWCASE_PANEL  1 — opens the menu bar panel instead (section: -ui.panelSection …)
///   KVMHUB_SHOWCASE_INFO   path of a JSON file that receives window IDs and frames for capturing
///   KVMHUB_SHOWCASE_BACKDROP  hex color of a plain window behind ours (default 0B0B0F, "none" = off)
enum Showcase {
    private static let env = ProcessInfo.processInfo.environment
    static let isEnabled = env["KVMHUB_SHOWCASE"] == "1"

    /// Frames (window coordinates, top-left origin) of views marked with `showcaseAnchor`.
    static var anchors: [String: CGRect] = [:]

    private static var backdrop: NSWindow?
    private static var mainWindow: NSWindow?
    private static var panelWindow: NSWindow?

    // MARK: Setup

    /// Runs before Hub reads any setting. Saved profiles are hidden through the argument domain,
    /// which overrides UserDefaults for this process only and is never written to disk.
    static func prepareDefaults() {
        guard isEnabled else { return }
        let defaults = UserDefaults.standard
        var args = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        // `-key value` arguments arrive as strings; numbers and YES/NO become typed values, like
        // stored settings (Prefs reads `as? Int` / `as? Bool`).
        for (key, value) in args {
            guard let text = value as? String else { continue }
            if text == "YES" || text == "NO" {
                args[key] = text == "YES"
            } else if let number = Int(text) {
                args[key] = number
            } else if let number = Double(text) {
                args[key] = number
            }
        }
        if args["kvm.profiles"] == nil { args["kvm.profiles"] = Data("[]".utf8) }
        defaults.setVolatileDomain(args, forName: UserDefaults.argumentDomain)
    }

    /// Runs after Hub.start().
    static func start() {
        guard isEnabled else { return }
        addSampleProfile()
        if let color = backdropColor { showBackdrop(color) }
        // Let the menu bar label (which owns openWindow) come up first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if env["KVMHUB_SHOWCASE_PANEL"] == "1" {
                openPanel()
            } else {
                openMainWindow()
            }
        }
    }

    /// A realistic profile for the connected monitor. Added through duplicate(), which unlike
    /// addProfile() logs no event, so the KVM page shows no "profile created" line.
    private static func addSampleProfile() {
        let hub = Hub.shared
        guard let monitor = hub.display.externals.first else { return }
        let english = Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true
        var p = hub.automation.duplicate(KVMProfile(name: "", displayKey: monitor.key, displayName: monitor.name))
        p.name = english ? "Desk setup" : "Masa kurulumu"
        p.enabled = true
        if let out = hub.audio.outputs.first(where: { $0.isDisplay }) {
            p.audioUID = out.uid
            p.audioName = out.name
        }
        if let mic = hub.audio.inputs.first(where: { $0.isBuiltin }) {
            p.inputUID = mic.uid
            p.inputName = mic.name
        }
        p.volume = 60
        p.brightness = 81
        if let mode = hub.display.modes.first(where: { $0.id == hub.display.currentModeID }) {
            p.modeID = mode.id
            p.modeLabel = mode.label
        }
        p.smoothScroll = true
        p.reverseScroll = true
        if hub.battery.limitSupported { p.chargeLimit = 80 }
        hub.automation.update(p)
    }

    // MARK: Presented state

    /// The output shown as selected: the monitor's, as on a KVM desk. Display only; no rerouting.
    static func presentedOutput(_ outputs: [AudioDevice]) -> AudioDeviceID? {
        guard isEnabled else { return nil }
        return outputs.first(where: \.isDisplay)?.id
    }

    /// The microphone shown as selected: the Mac's own, so screenshots don't depend on headsets.
    static func presentedInput(_ inputs: [AudioDevice]) -> AudioDeviceID? {
        guard isEnabled else { return nil }
        return inputs.first(where: \.isBuiltin)?.id
    }

    /// Device names without the owner's name ("Ömer (AirPods Pro 2)" → "AirPods Pro 2"). CoreAudio
    /// names follow the system language, so the English run gets the names an English Mac shows.
    static func presentedName(_ name: String) -> String {
        guard isEnabled else { return name }
        var n = name
        if n.hasSuffix(")"), let open = n.firstIndex(of: "(") {
            n = String(n[n.index(after: open)..<n.index(before: n.endIndex)])
        }
        let english = Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true
        if n.contains("iPhone") { n = english ? "iPhone Microphone" : "iPhone Mikrofonu" }
        if english {
            n = n.replacingOccurrences(of: "Hoparlörü", with: "Speakers")
                .replacingOccurrences(of: "Mikrofonu", with: "Microphone")
        }
        return n
    }

    // MARK: Windows

    private static var backdropColor: NSColor? {
        let hex = env["KVMHUB_SHOWCASE_BACKDROP"] ?? "0B0B0F"
        guard hex != "none", let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    private static func showBackdrop(_ color: NSColor) {
        guard let screen = NSScreen.main else { return }
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.title = "SetupBar Showcase Backdrop"
        w.backgroundColor = color
        w.isOpaque = true
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        w.orderFront(nil)
        backdrop = w
    }

    private static func openMainWindow() {
        let page = Router.Page(rawValue: env["KVMHUB_SHOWCASE_PAGE"] ?? "") ?? .overview
        Router.shared.page = page
        NotificationCenter.default.post(name: .openMainWindow, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }),
                  let screen = window.screen ?? NSScreen.main else { return }
            window.makeKeyAndOrderFront(nil)
            allowOffscreen(window)
            mainWindow = window
            // "1440x900", or "1440xfit" for a window as tall as the whole page.
            let spec = env["KVMHUB_SHOWCASE_SIZE"] ?? "1440x900"
            let fit = spec.hasSuffix("xfit")
            let size = parseSize(fit ? spec.replacingOccurrences(of: "fit", with: "900") : spec)
                ?? CGSize(width: 1440, height: 900)
            place(window, size: size, on: screen)
            backdrop?.order(.below, relativeTo: window.windowNumber)
            // Overlay scrollers stay hidden while idle, as with a trackpad.
            for scroll in scrollViews(in: window.contentView) { scroll.scrollerStyle = .overlay }
            forceActivate()
            movePointer(outOf: window.frame)
            if fit {
                fitToContent(window, screen: screen, passes: 6) { ready() }
            } else {
                ready()
            }
        }
    }

    private static func place(_ window: NSWindow, size: CGSize, on screen: NSScreen) {
        let visible = screen.visibleFrame
        let top = size.height > visible.height - 24 ? visible.maxY : visible.maxY - 24
        window.setFrame(NSRect(x: visible.minX + 40, y: top - size.height, width: size.width, height: size.height),
                        display: true)
    }

    /// Grows the window until the page no longer scrolls; lazy sections appear as room is made.
    private static func fitToContent(_ window: NSWindow, screen: NSScreen, passes: Int, done: @escaping () -> Void) {
        guard passes > 0, let scroll = pageScrollView(in: window), let doc = scroll.documentView else { return done() }
        let overflow = doc.frame.height + scroll.contentInsets.top + scroll.contentInsets.bottom
            - scroll.contentView.bounds.height
        guard abs(overflow) > 0.5 else { return done() }
        place(window, size: CGSize(width: window.frame.width, height: (window.frame.height + overflow).rounded(.up)), on: screen)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            fitToContent(window, screen: screen, passes: passes - 1, done: done)
        }
    }

    /// SwiftUI keeps its windows on screen; the full-page screenshot needs one taller than the screen.
    private static func allowOffscreen(_ window: NSWindow) {
        guard let cls = object_getClass(window) else { return }
        let sel = #selector(NSWindow.constrainFrameRect(_:to:))
        guard let method = class_getInstanceMethod(cls, sel) else { return }
        let keep: @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect = { _, rect, _ in rect }
        class_replaceMethod(cls, sel, imp_implementationWithBlock(keep), method_getTypeEncoding(method))
    }

    private static func scrollViews(in view: NSView?) -> [NSScrollView] {
        guard let view else { return [] }
        let own = (view as? NSScrollView).map { [$0] } ?? []
        return own + view.subviews.flatMap { scrollViews(in: $0) }
    }

    /// The detail page's scroll view (the sidebar list is a table).
    private static func pageScrollView(in window: NSWindow) -> NSScrollView? {
        scrollViews(in: window.contentView)
            .filter { !($0.documentView is NSTableView) }
            .max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    private static func ready() {
        // Time for DDC/battery readings, the app list and the window's glass to settle. Activated
        // again in case another app came forward meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) {
            if !NSApp.isActive { forceActivate() }
            // No focused text field (the KVM page's profile name would show selected).
            mainWindow?.makeFirstResponder(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { writeInfo() }
        }
    }

    /// Opens the real MenuBarExtra panel (its own glass and corners) with a click on the status
    /// item. The menu bar is drawn by another process on macOS 26+, so only a real click opens it.
    private static func openPanel() {
        forceActivate()
        backdrop?.orderFrontRegardless()
        guard let item = NSApp.windows.first(where: {
            String(describing: type(of: $0)).contains("StatusBarWindow") && $0.title.hasPrefix("Item") && $0.frame.minY > 0
        }) else { return }
        let pointer = NSEvent.mouseLocation
        click(at: NSPoint(x: item.frame.midX, y: item.frame.midY))
        warpPointer(to: pointer)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            panelWindow = NSApp.windows.first {
                $0.isVisible && $0 !== backdrop && !String(describing: type(of: $0)).contains("StatusBarWindow")
                    && abs($0.frame.width - MenuView.width) < 40
            }
            if let panelWindow { movePointer(outOf: panelWindow.frame) }
            ready()
        }
    }

    /// `activate()` only asks, and is turned down while another app is in front (the terminal that
    /// started us); a screenshot needs the window drawn active. The old call still works but is
    /// deprecated, hence the indirect call.
    private static func forceActivate() {
        let sel = NSSelectorFromString("activateIgnoringOtherApps:")
        guard NSApp.responds(to: sel) else { return NSApp.activate() }
        typealias Activate = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(NSApp.method(for: sel), to: Activate.self)(NSApp, sel, true)
    }

    /// A real left click at a point in screen coordinates (bottom-left origin).
    private static func click(at point: NSPoint) {
        guard let primary = NSScreen.screens.first else { return }
        let p = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        let source = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            usleep(60_000)
        }
    }

    private static func warpPointer(to point: NSPoint) {
        guard let primary = NSScreen.screens.first else { return }
        CGWarpMouseCursorPosition(CGPoint(x: point.x, y: primary.frame.maxY - point.y))
    }

    /// Only when the pointer is over our window, so no row is captured with a hover highlight.
    private static func movePointer(outOf frame: NSRect) {
        guard frame.contains(NSEvent.mouseLocation), let screen = NSScreen.screens.first else { return }
        let x = frame.maxX + 40 < screen.frame.maxX ? frame.maxX + 40 : max(frame.minX - 40, screen.frame.minX + 4)
        warpPointer(to: NSPoint(x: x, y: screen.frame.midY))
    }

    private static func parseSize(_ s: String?) -> CGSize? {
        let parts = (s ?? "").split(separator: "x").compactMap { Double($0) }
        return parts.count == 2 ? CGSize(width: parts[0], height: parts[1]) : nil
    }

    // MARK: Info for the capture script

    private static func writeInfo() {
        guard let path = env["KVMHUB_SHOWCASE_INFO"] else { return }
        func frame(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.width, r.height].map(Double.init) }
        var info: [String: Any] = [
            "page": Router.shared.page.rawValue,
            "active": NSApp.isActive,
            "language": Bundle.main.preferredLocalizations.first ?? "",
            "anchors": anchors.mapValues(frame),
            "windows": NSApp.windows.filter(\.isVisible).map {
                ["id": $0.windowNumber, "class": String(describing: type(of: $0)), "title": $0.title,
                 "identifier": $0.identifier?.rawValue ?? "", "frame": frame($0.frame)] as [String: Any]
            },
        ]
        if let mainWindow { info["main"] = mainWindow.windowNumber }
        if let panelWindow { info["panel"] = panelWindow.windowNumber }
        if let backdrop { info["backdrop"] = backdrop.windowNumber }
        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}

extension View {
    /// Reports this view's frame to the showcase capture (window coordinates). No-op normally.
    @ViewBuilder
    func showcaseAnchor(_ name: String) -> some View {
        if Showcase.isEnabled {
            onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { Showcase.anchors[name] = $0 }
        } else {
            self
        }
    }
}
