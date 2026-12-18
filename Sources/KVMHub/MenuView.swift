import SwiftUI

/// Which page the main window shows; shared so the menu bar panel can deep-link into it.
final class Router: ObservableObject {
    static let shared = Router()

    enum Page: String, CaseIterable, Identifiable {
        case overview, display, audio, mouse, performance, battery, kvm, general
        var id: String { rawValue }

        var title: String {
            switch self {
            case .overview: String(localized: "Genel Bakış")
            case .display: String(localized: "Ekran")
            case .audio: String(localized: "Ses")
            case .mouse: String(localized: "Fare")
            case .performance: String(localized: "Performans")
            case .battery: String(localized: "Şarj Kontrolü")
            case .kvm: String(localized: "KVM Profili")
            case .general: String(localized: "Genel")
            }
        }

        var symbol: String {
            switch self {
            case .overview: "square.grid.2x2"
            case .display: "display"
            case .audio: "speaker.wave.2"
            case .mouse: "computermouse"
            case .performance: "gauge.with.dots.needle.33percent"
            case .battery: "battery.75percent"
            case .kvm: "link"
            case .general: "gearshape"
            }
        }
    }

    @Published var page: Page = .overview
}

/// The menu bar panel, laid out like Control Center: two big sliders, a grid of tiles, and one
/// expandable detail section at a time. Height is capped to the screen so lower resolutions scroll.
///
/// The panel itself observes nothing that changes often: each part below observes only the managers
/// it shows, so a volume drag or the battery refresh re-renders that part, not the whole panel.
struct MenuView: View {
    let display: DisplayManager
    let audio: AudioManager
    let appAudio: AppAudioManager
    let scroll: ScrollManager
    let battery: BatteryManager
    @ObservedObject var input: InputTap
    let automation: AutomationManager
    @Environment(\.openWindow) private var openWindow

    enum Section: String { case display, audio, battery }

    @AppStorage("ui.panelSection") private var expandedRaw = ""
    @State private var contentHeight: CGFloat = 420
    @State private var maxHeight = MenuView.availableHeight()

    static let width: CGFloat = 360

    private var expanded: Section? { Section(rawValue: expandedRaw) }

    /// Room below the menu bar on the screen the panel opens on.
    static func availableHeight() -> CGFloat {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        return max(320, (screen?.visibleFrame.height ?? 800) - 16)
    }

    var body: some View {
        ScrollView {
            content
                .padding(12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                // Above the glass: drawn inside the glass container, it would be refracted by the cards.
                .overlay { HoverHintLayer(model: .shared) }
                .coordinateSpace(.named(HoverHintModel.space))
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(contentHeight > maxHeight ? .automatic : .hidden)
        .frame(width: Self.width, height: min(contentHeight, maxHeight))
        .kvmAccentRoot()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            maxHeight = Self.availableHeight()
        }
        .onAppear {
            maxHeight = Self.availableHeight()
            // After the panel is on screen: these read hardware and shouldn't delay its first frame.
            DispatchQueue.main.async {
                display.reload()
                audio.refresh()
                battery.refresh()
                appAudio.refresh()
            }
        }
    }

    private var content: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 10) {
                header
                if !input.isRunning { permissionCard }
                SystemStatsSection(stats: Hub.shared.stats)
                PanelSliders(display: display, audio: audio)
                tiles
                if let expanded { detail(expanded) }
            }
        }
    }

    private func toggle(_ section: Section) {
        // Instant: animating the height resizes the panel window (and re-merges its glass) every frame.
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            expandedRaw = expanded == section ? "" : section.rawValue
        }
    }

    private func open(_ page: Router.Page) {
        Router.shared.page = page
        openWindow(id: "main")
        NSApp.activate()
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            BrandSignature(markSize: 18)
            Spacer()
            Button { Hub.shared.oled.activate() } label: { HeaderIcon(text: "OLED") }
                .buttonStyle(.plain)
                .hoverHint("Ekranı karart (OLED koruma)")
            LidAwakeButton(sleep: Hub.shared.sleep)
            Button { Hub.shared.sleep.sleepNow() } label: { HeaderIcon(symbol: "moon.fill") }
                .buttonStyle(.plain)
                .hoverHint("Mac'i şimdi uyut")
            Menu {
                Button("Genel Bakış") { open(.overview) }
                Button("Ayarlar…") { open(.general) }
                Button("Ekranı karart") { Hub.shared.oled.activate() }
                Button("Şimdi uyut") { Hub.shared.sleep.sleepNow() }
                Button("Güncellemeleri Denetle…") { Updater.shared.checkForUpdates() }
                Divider()
                Button("SetupBar'dan Çık") { NSApp.terminate(nil) }
            } label: {
                HeaderIcon(symbol: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .hoverHint("Diğer")
        }
        .padding(.horizontal, 4)
    }

    private var permissionCard: some View {
        Card {
            CardHeader(title: String(localized: "Erişilebilirlik izni gerekli"), symbol: "hand.raised.fill", tint: .orange)
            Text("Fare kaydırma ve ses/parlaklık tuşları için gerekir.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Sistem Ayarlarını Aç") { InputTap.openAccessibilitySettings() }
                .buttonStyle(.glassProminent)
                .tint(.orange)
        }
    }

    // MARK: Tiles

    private var tiles: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                DisplayTile(display: display, active: expanded == .display) { toggle(.display) }
                OutputTile(audio: audio, active: expanded == .audio) { toggle(.audio) }
            }
            GridRow {
                BatteryTile(battery: battery, active: expanded == .battery) { toggle(.battery) }
                KVMTile(automation: automation, display: display) { open(.kvm) }
            }
            GridRow {
                ScrollTile(scroll: scroll, reverse: false)
                ScrollTile(scroll: scroll, reverse: true)
            }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private func detail(_ section: Section) -> some View {
        switch section {
        case .display: DisplayDetail(display: display) { open(.display) }
        case .audio: AudioDetail(audio: audio, appAudio: appAudio) { open(.audio) }
        case .battery: BatteryDetail(battery: battery)
        }
    }
}

// MARK: - Panel parts

/// The two big sliders. Brightness and volume are separate views, so dragging one doesn't
/// re-render the other (or the brightness source menu).
private struct PanelSliders: View {
    let display: DisplayManager
    let audio: AudioManager

    var body: some View {
        Card(padding: 12) {
            PanelBrightness(display: display)
            PanelVolume(audio: audio)
        }
    }
}

private func panelCaption<Accessory: View>(
    _ title: String, value: Double, muted: Bool = false, @ViewBuilder accessory: () -> Accessory
) -> some View {
    HStack(spacing: 6) {
        Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
        accessory()
        Spacer()
        Text(muted ? String(localized: "Sessiz") : String(localized: "%\(Int(value.rounded()))"))
            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            .contentTransition(.numericText())
    }
}

private struct PanelBrightness: View {
    @ObservedObject var display: DisplayManager

    var body: some View {
        if display.selected?.isBuiltin == false {
            panelCaption(display.controlsAll ? String(localized: "Parlaklık · tüm monitörler") : String(localized: "Parlaklık"),
                         value: display.activeBrightness) {
                if display.ddcAvailable {
                    BrightnessSourceMenu(target: display.effectiveTarget).equatable()
                }
            }
            ControlSlider(
                symbol: display.activeBrightness < 40 ? "sun.min.fill" : "sun.max.fill",
                value: Binding(get: { display.activeBrightness }, set: { display.setActiveBrightness($0) })
            )
            // The slider above is the monitor's own (DDC) brightness: macOS dimming goes on top of
            // it, to go darker than the panel's minimum.
            if display.effectiveTarget == .monitor {
                panelCaption(String(localized: "macOS karartması"), value: display.softwareBrightness) { EmptyView() }
                ControlSlider(
                    symbol: "moon.fill",
                    value: Binding(get: { display.softwareBrightness },
                                   set: { display.setSoftwareBrightness($0) }),
                    range: DisplayManager.minimumSoftwareBrightness...100
                )
            }
        }
        if let b = display.builtinBrightness {
            panelCaption("MacBook", value: b) { EmptyView() }
            ControlSlider(symbol: "laptopcomputer",
                          value: Binding(get: { b }, set: { display.setBuiltinBrightness($0) }))
        }
    }
}

/// Value-only, so a brightness drag doesn't rebuild the menu on every change.
private struct BrightnessSourceMenu: View, Equatable {
    let target: DisplayManager.BrightnessTarget

    var body: some View {
        Menu {
            Picker("Kaynak", selection: Binding(get: { target }, set: { Hub.shared.display.brightnessTarget = $0 })) {
                Text("Monitör (donanım)").tag(DisplayManager.BrightnessTarget.monitor)
                Text("macOS (karartma)").tag(DisplayManager.BrightnessTarget.macOS)
            }
            .pickerStyle(.inline)
        } label: {
            Text(target == .monitor ? "Monitör" : "macOS").font(.callout)
        }
        .menuStyle(.button)
        .buttonStyle(.glass).tint(.primary)
        // No small control size here: a Menu passes it on to its items, which made them tiny.
        .fixedSize()
    }
}

private struct PanelVolume: View {
    @ObservedObject var audio: AudioManager
    @ObservedObject private var level: AudioLevel

    init(audio: AudioManager) {
        _audio = ObservedObject(wrappedValue: audio)
        _level = ObservedObject(wrappedValue: audio.level)
    }

    var body: some View {
        if audio.volumeSource != .none {
            panelCaption(String(localized: "Ses"), value: level.muted ? 0 : level.volume, muted: level.muted) { EmptyView() }
            ControlSlider(
                symbol: level.muted ? "speaker.slash.fill" : Hub.volumeSymbol(level.volume),
                value: Binding(get: { level.muted ? 0 : level.volume }, set: { audio.setVolume($0) }),
                onSymbolTap: { audio.setMuted(!audio.muted) }
            )
        }
        if let err = audio.softwareError {
            Text(err).font(.callout).foregroundStyle(.orange)
        }
    }
}

private struct DisplayTile: View {
    @ObservedObject var display: DisplayManager
    let active: Bool
    let action: () -> Void

    var body: some View {
        ControlTile(
            symbol: "aspectratio", title: String(localized: "Ekran"),
            subtitle: display.modes.first { $0.id == display.currentModeID }
                .map { "\($0.width)×\($0.height)" + ($0.hiDPI ? " HiDPI" : "") },
            active: active, action: action
        )
    }
}

private struct OutputTile: View {
    @ObservedObject var audio: AudioManager
    let active: Bool
    let action: () -> Void

    var body: some View {
        ControlTile(symbol: audio.defaultOutput?.symbol ?? "speaker.wave.2", title: String(localized: "Ses çıkışı"),
                    subtitle: audio.defaultOutput?.name, active: active, action: action)
    }
}

private struct KVMTile: View {
    @ObservedObject var automation: AutomationManager
    @ObservedObject var display: DisplayManager
    let action: () -> Void

    var body: some View {
        ControlTile(
            symbol: automation.activeProfile != nil ? "link" : "link.badge.plus",
            title: "KVM",
            subtitle: automation.activeProfile?.title ?? (automation.profiles.isEmpty ? String(localized: "Profil yok") : String(localized: "Ayrık")),
            active: automation.activeProfile != nil, tint: .green, action: action
        )
    }
}

private struct ScrollTile: View {
    @ObservedObject var scroll: ScrollManager
    let reverse: Bool

    var body: some View {
        let on = reverse ? scroll.reverseEnabled : scroll.smoothEnabled
        ControlTile(symbol: reverse ? "arrow.up.arrow.down" : "computermouse",
                    title: reverse ? String(localized: "Ters yön") : String(localized: "tile.smoothScroll", defaultValue: "Yumuşak kaydırma"),
                    subtitle: on ? String(localized: "Açık") : String(localized: "Kapalı"), active: on) {
            if reverse { scroll.reverseEnabled.toggle() } else { scroll.smoothEnabled.toggle() }
        }
    }
}

private struct BatteryTile: View {
    @ObservedObject var battery: BatteryManager
    let active: Bool
    let action: () -> Void

    var body: some View {
        if battery.hasBattery {
            Button(action: action) {
                HStack(spacing: 10) {
                    // The ring is the gauge, so it keeps its colours; "open" shows on the glass like the other tiles.
                    BatteryRing(percent: battery.percent, limit: battery.limit, tint: battery.stateTint, size: 26, lineWidth: 3)
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Pil %\(battery.percent)").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                        Text(battery.limit < 100 ? String(localized: "Sınır %\(battery.limit)") : String(localized: "Sınır yok"))
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .kvmGlass(RoundedRectangle(cornerRadius: 16, style: .continuous),
                          tint: active ? battery.stateTint.opacity(0.25) : nil, interactive: true)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(battery.explanation)
        } else {
            Color.clear
        }
    }
}

private struct DisplayDetail: View {
    @ObservedObject var display: DisplayManager
    let more: () -> Void

    var body: some View {
        Card(padding: 12) {
            CardHeader(title: String(localized: "Ekran"), symbol: "display") {
                MoreLink(action: more)
            }
            MonitorPicker(display: display)
            ResolutionSlider(display: display)
            if display.ddcAvailable {
                HStack {
                    Text("Giriş").font(.callout)
                    Spacer()
                    InputSourceMenu(display: display)
                }
            }
            if display.displays.count > 1 {
                HStack {
                    Text("Ekran modu").font(.callout)
                    Spacer()
                    MirrorMenu(display: display)
                }
            }
            MainDisplayPicker(display: display)
            MonitorPictureToggles(display: display)
        }
    }
}

/// Holds no observed state itself: each list below observes what it shows.
private struct AudioDetail: View {
    let audio: AudioManager
    let appAudio: AppAudioManager
    let more: () -> Void

    var body: some View {
        Card(padding: 12) {
            CardHeader(title: String(localized: "Çıkış"), symbol: "speaker.wave.2") {
                MoreLink(action: more)
            }
            OutputDeviceList(audio: audio)
            Divider().opacity(0.5)
            InputControls(audio: audio)
            Divider().opacity(0.5)
            AppAudioList(audio: audio, appAudio: appAudio)
        }
    }
}

private struct BatteryDetail: View {
    let battery: BatteryManager

    var body: some View {
        Card(padding: 12) {
            BatterySummary(battery: battery)
            ChargeLimitPicker(battery: battery)
            BatteryActionTiles(battery: battery, showCalibrate: false)
            Divider().opacity(0.5)
            LivePowerSplitBar(live: battery.live)
        }
    }
}

/// Small round clear-glass icon button used in the panel header; both header buttons share it
/// because `Menu` ignores glass button styles.
/// Header toggle: a half-open MacBook seen from the side. Lit in the accent color while the Mac stays
/// awake with its lid closed.
struct LidAwakeButton: View {
    @ObservedObject var sleep: SleepManager
    @State private var hovering = false

    var body: some View {
        Button { sleep.toggleLidAwake() } label: {
            ClosedLaptopShape()
                .frame(width: 16, height: 11)
                .foregroundStyle(sleep.lidAwake ? Color.accentColor : hovering ? .primary : .secondary)
                .opacity(sleep.lidBusy ? 0.4 : 1)
                .frame(width: 26, height: 26)
                .kvmGlass(Circle(), interactive: true)
                .contentShape(Circle())
                .onHover { hovering = $0 }
        }
        .buttonStyle(.plain)
        .disabled(sleep.lidBusy)
        .hoverHint(hint)
        .accessibilityLabel(Text("Kapak kapanınca uyumasın"))
        .accessibilityValue(Text(sleep.lidAwake ? "Açık" : "Kapalı"))
    }

    private var hint: LocalizedStringKey {
        if let error = sleep.lidError { return LocalizedStringKey(error) }
        return sleep.lidAwake ? "Kapak kapalıyken de uyanık · kapatmak için tıkla" : "Kapak kapanınca uyumasın"
    }
}

/// Side profile of a half-open MacBook: the lid raised from the hinge at the back over the base.
struct ClosedLaptopShape: Shape {
    var angle: Double = 40

    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        let t = max(1.4, h * 0.13)        // lid thickness
        let baseH = max(1.8, h * 0.18)    // base thickness
        var p = Path(roundedRect: CGRect(x: r.minX, y: r.maxY - baseH, width: w, height: baseH),
                     cornerRadius: baseH * 0.4, style: .continuous)
        let lid = Path(roundedRect: CGRect(x: 0, y: -t, width: w * 0.88, height: t),
                       cornerRadius: t * 0.45, style: .continuous)
        let hinge = CGPoint(x: r.minX, y: r.maxY - baseH + t * 0.5)
        p.addPath(lid, transform: CGAffineTransform(translationX: hinge.x, y: hinge.y).rotated(by: -angle * .pi / 180))
        return p
    }
}

struct HeaderIcon: View {
    var symbol: String? = nil
    /// A short word instead of a symbol, e.g. "OLED".
    var text: String? = nil
    @State private var hovering = false

    var body: some View {
        Group {
            if let text {
                Text(verbatim: text).font(.system(size: 7.5, weight: .bold)).tracking(-0.2)
            } else {
                Image(systemName: symbol ?? "circle").font(.system(size: 11, weight: .semibold))
            }
        }
            .foregroundStyle(hovering ? .primary : .secondary)
            .frame(width: 26, height: 26)
            .kvmGlass(Circle(), interactive: true)
            .contentShape(Circle())
            .onHover { hovering = $0 }
    }
}

/// Tooltips for the panel: the system one (.help) never shows there, since the panel's app isn't
/// active. Controls report what is hovered; one layer above the panel's glass draws the label.
final class HoverHintModel: ObservableObject {
    static let shared = HoverHintModel()
    static let space = "panel"
    @Published private(set) var hint: (text: LocalizedStringKey, frame: CGRect)?
    private var pending: DispatchWorkItem?
    private var owner: UUID?

    func hover(_ text: LocalizedStringKey, frame: CGRect, id: UUID) {
        pending?.cancel()
        owner = id
        let work = DispatchWorkItem { [weak self] in self?.hint = (text, frame) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func leave(_ id: UUID) {
        guard owner == id else { return }
        pending?.cancel()
        owner = nil
        hint = nil
    }
}

private struct HoverHint: ViewModifier {
    let text: LocalizedStringKey
    @State private var id = UUID()
    @State private var frame = CGRect.zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(HoverHintModel.space)) } action: { frame = $0 }
            .onHover { inside in
                if inside { HoverHintModel.shared.hover(text, frame: frame, id: id) } else { HoverHintModel.shared.leave(id) }
            }
            .simultaneousGesture(TapGesture().onEnded { HoverHintModel.shared.leave(id) })
            .onDisappear { HoverHintModel.shared.leave(id) }
    }
}

private struct HoverHintLayer: View {
    @ObservedObject var model: HoverHintModel
    @State private var size = CGSize.zero

    var body: some View {
        GeometryReader { geo in
            if let hint = model.hint {
                // Centered under the control, kept inside the panel.
                let x = min(max(hint.frame.midX, size.width / 2 + 4), geo.size.width - size.width / 2 - 4)
                Text(hint.text)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.15)))
                    .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                    .position(x: x, y: hint.frame.maxY + 6 + size.height / 2)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.12), value: model.hint?.frame)
    }
}

extension View {
    func hoverHint(_ text: LocalizedStringKey) -> some View { modifier(HoverHint(text: text)) }
}

/// Quiet "more" link: secondary text with a chevron, not a blue hyperlink.
struct MoreLink: View {
    var title = String(localized: "Daha fazla")
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            }
            .font(.callout)
            .foregroundStyle(hovering ? .primary : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
