import Cocoa
import SwiftUI

/// Volume/brightness indicator shown under the SetupBar menu bar icon, for outputs and displays macOS
/// itself can't control. macOS 26+ draws its own OSD inside Control Center and no longer accepts
/// custom levels (the old OSDUIHelper never launches), so this mirrors it using the system's own
/// AppKit glass (`NSGlassEffectView`) rather than a SwiftUI approximation.
final class HUD {
    static let shared = HUD()

    private let model = Model()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private let size = NSSize(width: 260, height: 44)

    final class Model: ObservableObject {
        @Published var symbol = "speaker.wave.2.fill"
        @Published var title = ""
        @Published var level: Double = 0
    }

    func show(symbol: String, title: String, level: Double) {
        model.symbol = symbol
        model.title = title
        model.level = level.clamped(0, 100)

        let panel = self.panel ?? makePanel()
        self.panel = panel
        applyStyle()
        panel.setFrameOrigin(origin())
        if !panel.isVisible || panel.alphaValue < 1 {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak panel] in
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; panel?.animator().alphaValue = 0 }) {
                if panel?.alphaValue == 0 { panel?.orderOut(nil) }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// Centered under our status item; falls back to the top-right of the active screen.
    private func origin() -> NSPoint {
        let icon = NSApp.windows.first {
            $0.className.contains("StatusBarWindow") && $0.isVisible && $0.frame.height < 60
        }?.frame
        let screen = icon.flatMap { f in NSScreen.screens.first { $0.frame.intersects(f) } }
            ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main
        guard let screen else { return .zero }
        let visible = screen.visibleFrame
        let midX = icon?.midX ?? (visible.maxX - size.width / 2 - 12)
        let x = min(max(midX - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        return NSPoint(x: x, y: visible.maxY - size.height - 8)
    }

    /// Follows Ayarlar → Görünüm: clear/regular glass, or an opaque window-colored tint.
    private func applyStyle() {
        guard let glass = panel?.contentView as? NSGlassEffectView else { return }
        let style = GlassStyle.current
        glass.style = style == .regular ? .regular : .clear
        if style == .solid {
            glass.tintColor = .windowBackgroundColor
        } else if UserDefaults.standard.bool(forKey: GlassStyle.tintKey) {
            glass.tintColor = AccentChoice.current.nsColor.withAlphaComponent(0.2)
        } else {
            glass.tintColor = nil
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        // The glass view draws its own soft shadow; a window shadow would add a hard rectangle.
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

        let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
        // Clear glass: the lightest, most see-through variant, like the system HUD over content.
        glass.style = .clear
        glass.cornerRadius = size.height / 2
        let host = NSHostingView(rootView: HUDView(model: model))
        host.sizingOptions = []
        host.frame = glass.bounds
        glass.contentView = host
        p.contentView = glass
        return p
    }
}

private struct HUDView: View {
    @ObservedObject var model: HUD.Model

    var body: some View {
        // One slim row like the system HUD: icon, level track, value.
        HStack(spacing: 10) {
            Image(systemName: model.symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 18)
                .contentTransition(.symbolEffect(.replace))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.18))
                    Capsule()
                        .fill(.primary)
                        .frame(width: max(5, geo.size.width * model.level / 100))
                        .opacity(model.level > 0 ? 1 : 0)
                }
            }
            .frame(height: 5)
            Text("\(Int(model.level.rounded()))")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .frame(width: 26, alignment: .trailing)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 16)
        .frame(width: 260, height: 44)
        .help(model.title)
        .animation(.easeOut(duration: 0.12), value: model.level)
    }
}
