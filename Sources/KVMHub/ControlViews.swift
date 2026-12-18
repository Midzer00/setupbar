import KVMHubShared
import SwiftUI

// MARK: - Display

/// Brightness for the external monitor (hardware DDC or macOS dimming) and the MacBook panel.
struct BrightnessControls: View {
    @ObservedObject var display: DisplayManager
    var showTargetPicker = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if display.selected?.isBuiltin == false {
                if showTargetPicker && display.ddcAvailable {
                    BrightnessTargetPicker(target: display.brightnessTarget).equatable()
                }
                ValueSlider(
                    title: display.effectiveTarget == .monitor ? String(localized: "Parlaklık · Monitör") : String(localized: "Parlaklık · macOS"),
                    symbol: display.activeBrightness < 40 ? "sun.min.fill" : "sun.max.fill",
                    value: Binding(get: { display.activeBrightness }, set: { display.setActiveBrightness($0) })
                )
            }
            if let b = display.builtinBrightness {
                ValueSlider(
                    title: String(localized: "Parlaklık · MacBook"), symbol: "laptopcomputer",
                    value: Binding(get: { b }, set: { display.setBuiltinBrightness($0) })
                )
            }
        }
    }
}

/// Resolution slider over the available modes; applies on release.
struct ResolutionSlider: View {
    @ObservedObject var display: DisplayManager
    @State private var dragIndex: Double?

    private var modes: [DisplayModeOption] {
        display.modes.sorted { ($0.width, $0.hiDPI ? 1 : 0, $0.refresh) < ($1.width, $1.hiDPI ? 1 : 0, $1.refresh) }
    }

    private var currentIndex: Double {
        Double(modes.firstIndex { $0.id == display.currentModeID } ?? 0)
    }

    var body: some View {
        let list = modes
        if list.count > 1 {
            let index = Int((dragIndex ?? currentIndex).rounded()).clamped(0, list.count - 1)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Çözünürlük").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Text(list[index].label).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                    Slider(
                        value: Binding(get: { dragIndex ?? currentIndex }, set: { dragIndex = $0 }),
                        in: 0...Double(list.count - 1),
                        step: 1
                    ) { editing in
                        if !editing, let i = dragIndex {
                            let target = list[Int(i.rounded()).clamped(0, list.count - 1)]
                            if target.id != display.currentModeID { display.setMode(id: target.id) }
                            dragIndex = nil
                        }
                    }
                    .frame(height: Design.sliderHeight)
                }
            }
        }
    }
}

/// With several external monitors: which one the controls act on, and whether the brightness
/// slider and keys act on all of them. Hidden with a single monitor.
struct MonitorPicker: View {
    @ObservedObject var display: DisplayManager

    var body: some View {
        if display.externals.count > 1 {
            HStack {
                Text("Monitör")
                Spacer(minLength: 8)
                Picker("Monitör", selection: $display.selectedID) {
                    ForEach(display.externals) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .tint(.primary) // accent-blue menu text was hard to read on glass
                .fixedSize()
            }
            SwitchRow(title: String(localized: "Tüm monitörleri birlikte ayarla"),
                      subtitle: String(localized: "Parlaklık kaydırıcısı ve tuşları bütün harici monitörlere uygulanır."),
                      isOn: $display.linkAll)
        }
    }
}

/// The main display (menu bar and Dock), picked directly. Hidden with one display or while mirroring.
struct MainDisplayPicker: View {
    @ObservedObject var display: DisplayManager

    var body: some View {
        let screens = display.screenFrames()
        if screens.count > 1 {
            HStack {
                Text("Ana ekran")
                Spacer(minLength: 8)
                Picker("Ana ekran", selection: Binding(
                    get: { screens.first(where: \.isMain)?.id ?? 0 },
                    set: { display.makeMain($0) }
                )) {
                    ForEach(screens) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .tint(.primary)
                .fixedSize()
            }
        }
    }
}

/// Mirroring, and which display the mirrored picture is optimized for: that display keeps its own
/// resolution and the others copy it.
struct MirrorMenu: View {
    @ObservedObject var display: DisplayManager

    var body: some View {
        let master = display.mirrorMaster
        Menu {
            Toggle("Genişlet (ayrı masaüstü)", isOn: Binding(get: { master == nil }, set: { if $0 { display.setMirroring(false) } }))
            Section("Yansıt (aynı görüntü)") {
                ForEach(display.displays) { d in
                    Toggle(String(localized: "\(d.name) için"), isOn: Binding(
                        get: { master == d.id },
                        set: { if $0 { display.setMirroring(true, optimizedFor: d.id) } }
                    ))
                }
            }
        } label: {
            Text(master.flatMap { id in display.displays.first { $0.id == id } }
                .map { String(localized: "Yansıtılıyor (\($0.name))") } ?? String(localized: "Genişletilmiş"))
                .font(.callout).lineLimit(1).frame(maxWidth: 180)
        }
        .menuStyle(.button)
        .buttonStyle(.glass).tint(.primary)
        .fixedSize()
    }
}

/// Charge only: a monitor's picture switched off, so macOS treats it as unplugged while the cable
/// keeps charging. Hidden when this macOS can't switch displays off.
struct MonitorPictureToggles: View {
    @ObservedObject var display: DisplayManager

    var body: some View {
        if display.canDetach {
            ForEach(display.pictureMonitors) { m in
                let locked = m.on && !display.canDetach(key: m.key)
                SwitchRow(
                    title: String(localized: "\(m.name) görüntüsü"),
                    subtitle: locked ? String(localized: "Kapak kapalıyken kapatılamaz.")
                        : m.on ? nil : String(localized: "Kapalı · sadece şarj"),
                    isOn: Binding(get: { m.on }, set: { display.setPicture($0, key: m.key) })
                )
                .disabled(locked)
            }
        }
    }
}

struct InputSourceMenu: View {
    @ObservedObject var display: DisplayManager

    var body: some View {
        let choices = display.inputChoices
        let current = choices.first { $0.code == display.currentInput }
        Menu {
            Section("Monitörü şuna geçir") {
                ForEach(choices.filter { !$0.device.hidden }) { choice in
                    Toggle(isOn: Binding(
                        get: { choice.code == display.currentInput },
                        set: { if $0 { display.setInput(choice.code) } }
                    )) {
                        Label(choice.menuTitle, systemImage: choice.symbol)
                    }
                }
            }
            Divider()
            Button("Cihazları adlandır…") {
                Router.shared.page = .display
                NotificationCenter.default.post(name: .openMainWindow, object: nil)
            }
        } label: {
            Label(current?.title ?? String(localized: "Giriş"), systemImage: current?.symbol ?? "rectangle.on.rectangle")
                .font(.callout)
        }
        .menuStyle(.button)
        .buttonStyle(.glass).tint(.primary)
        .fixedSize()
    }
}

/// The selected monitor's inputs as the devices plugged into them: named, given an icon, hidden
/// when unused. The names replace port names everywhere (panel menu, KVM profiles).
struct InputDevicesCard: View {
    @ObservedObject var display: DisplayManager
    @State private var showHidden = false

    var body: some View {
        // This Mac first, then the monitor's own order.
        let choices = display.inputChoices.sorted { $0.isThisMac && !$1.isThisMac }
        let hidden = choices.filter(\.device.hidden)
        Card {
            CardHeader(title: String(localized: "Bağlı cihazlar"), symbol: "rectangle.connected.to.line.below")
            Text("Her girişe bağlı cihaza bir ad verin; menüde port yerine bu ad görünür. Başka bir cihaza geçmek KVM'i ona aktarır.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(spacing: 2) {
                ForEach(choices.filter { !$0.device.hidden }) { InputDeviceRow(display: display, choice: $0) }
            }
            if !hidden.isEmpty {
                DisclosureGroup(isExpanded: $showHidden) {
                    VStack(spacing: 2) {
                        ForEach(hidden) { InputDeviceRow(display: display, choice: $0) }
                    }
                    .padding(.top, 4)
                } label: {
                    Text("Gizlenen girişler (\(hidden.count))").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct InputDeviceRow: View {
    @ObservedObject var display: DisplayManager
    let choice: DisplayManager.InputChoice
    @Environment(\.kvmAccent) private var accent

    static let symbols = ["laptopcomputer", "desktopcomputer", "macmini", "pc", "gamecontroller",
                          "tv", "appletv", "play.rectangle", "display", "cable.connector"]

    private var active: Bool { choice.code == display.currentInput }

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                Picker("Simge", selection: binding(\.symbol, current: choice.symbol)) {
                    ForEach(Self.symbols, id: \.self) { Label(symbolName($0), systemImage: $0).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: choice.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(active ? Color.white : Color.secondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(active ? accent : Color.primary.opacity(0.08)))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(String(localized: "Simgeyi değiştir"))

            VStack(alignment: .leading, spacing: 1) {
                TextField(choice.isThisMac ? DisplayManager.thisMacName : String(localized: "Cihaz adı ekle"),
                          text: binding(\.name, current: choice.device.name))
                    .textFieldStyle(.plain)
                    .font(.body.weight(.medium))
                Text(choice.port).font(.subheadline).foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)
            if choice.isThisMac {
                StatusChip(text: String(localized: "Bu Mac"), symbol: "checkmark.circle.fill", tint: .green)
            } else if active {
                StatusChip(text: String(localized: "Etkin"), symbol: "checkmark.circle.fill", tint: accent)
            } else if !choice.device.hidden {
                Button("Geç") { display.setInput(choice.code) }
                    .buttonStyle(.glass).tint(.primary)
                    .help(String(localized: "Monitörü bu girişe geçir"))
            }
            Button {
                var d = choice.device
                d.hidden.toggle()
                display.setInputDevice(d, for: choice.code)
            } label: {
                Image(systemName: choice.device.hidden ? "eye" : "eye.slash")
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(choice.isThisMac || active)
            .opacity(choice.isThisMac || active ? 0.3 : 1)
            .help(choice.device.hidden ? String(localized: "Menüde göster") : String(localized: "Menüde gizle"))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
    }

    private func binding(_ field: WritableKeyPath<DisplayManager.InputDevice, String>, current: String) -> Binding<String> {
        Binding(get: { current }, set: { value in
            var d = choice.device
            d[keyPath: field] = value
            display.setInputDevice(d, for: choice.code)
        })
    }

    private func symbolName(_ symbol: String) -> String {
        switch symbol {
        case "laptopcomputer": String(localized: "Dizüstü")
        case "desktopcomputer": String(localized: "Masaüstü")
        case "macmini": "Mac mini"
        case "pc": "PC"
        case "gamecontroller": String(localized: "Oyun konsolu")
        case "tv": String(localized: "TV kutusu")
        case "appletv": "Apple TV"
        case "play.rectangle": String(localized: "Medya oynatıcı")
        case "display": String(localized: "Ekran")
        default: String(localized: "Genel")
        }
    }
}

// MARK: - Battery

extension BatteryManager {
    /// Accent for the current state, shared by the ring, bar and tiles.
    var stateTint: Color {
        if isDischarging { return .orange }
        if percent <= 20 && !onAC { return .red }
        return .green
    }

    /// One-line state for compact places; `explanation` holds the full story.
    var shortStatus: String {
        if let c = calibration {
            switch c.step {
            case .chargeFull, .rechargeFull: return onAC ? String(localized: "Kalibrasyon · %100'e doluyor") : String(localized: "Kalibrasyon · adaptör bekleniyor")
            case .discharge: return String(localized: "Kalibrasyon · %\(Self.calibrationFloor)'e boşalıyor")
            case .hold: return String(localized: "Kalibrasyon · %100'de bekliyor")
            }
        }
        if isDischarging {
            if let raw = telemetry.rawPercent, Double(percent) - raw >= 1 {
                let real = String(format: "%.1f", locale: .ui, raw)
                return String(localized: "Boşalıyor → %\(dischargeTarget) · gerçek %\(real)")
            }
            return String(localized: "Boşalıyor → %\(dischargeTarget)")
        }
        if isToppingUp {
            let restore = topUpRestoreLimit ?? limit
            return topUpFull ? String(localized: "Dolu · çıkarınca sınır %\(restore)") : String(localized: "Tam dolduruluyor · sonra %\(restore)")
        }
        if isCharging { return limit < 100 ? String(localized: "Şarj oluyor → %\(limit)") : String(localized: "Şarj oluyor") }
        if onAC {
            if limit < 100, percent > limit { return String(localized: "Sınırın üstünde · %\(limit)'e iniyor") }
            if limit < 100, percent >= limit - 1 { return String(localized: "Sınırda tutuluyor · adaptörden") }
            return String(localized: "Adaptörde · şarj beklemede")
        }
        if let m = minutesRemaining { return String(localized: "Pilde · \(m / 60) sa \(m % 60) dk") }
        return String(localized: "Pilde")
    }
}

/// Ring + percentage + one-line status + slim level bar.
/// The plain-language battery explanation; it quotes the live mAh level while discharging.
struct BatteryExplanation: View {
    @ObservedObject var battery: BatteryManager
    @ObservedObject var live: BatteryLive

    var body: some View {
        Text(battery.explanation).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Power split bar fed by the live readings.
struct LivePowerSplitBar: View {
    @ObservedObject var live: BatteryLive

    var body: some View {
        PowerSplitBar(adapter: live.telemetry.adapterPower, battery: live.telemetry.batteryPower,
                      system: live.telemetry.systemLoad)
    }
}

struct BatterySummary: View {
    @ObservedObject var battery: BatteryManager
    var large = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ZStack {
                    BatteryRing(percent: battery.percent, limit: battery.limit, tint: battery.stateTint,
                                size: large ? 52 : 40, lineWidth: large ? 5 : 4)
                    Image(systemName: battery.isCharging ? "bolt.fill" : (battery.isDischarging ? "arrow.down" : (battery.onAC ? "powerplug.fill" : "battery.75percent")))
                        .font(.system(size: large ? 15 : 12, weight: .semibold))
                        .foregroundStyle(battery.stateTint)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("%\(battery.percent)")
                        .font(.system(size: large ? 30 : 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(battery.shortStatus)
                        .font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(battery.explanation)
                }
                Spacer(minLength: 0)
            }
            BatteryBar(percent: battery.percent, limit: battery.limit, tint: battery.stateTint)
        }
    }
}

/// Charge limit as a segmented control.
struct ChargeLimitPicker: View {
    @ObservedObject var battery: BatteryManager

    var body: some View {
        if battery.limitSupported, !battery.availableLimits.isEmpty {
            ChargeLimitSegments(limit: battery.limit, limits: battery.availableLimits,
                                locked: battery.calibration != nil || battery.isToppingUp)
                .equatable()
        }
    }
}

/// Value-only so the 5 s telemetry refresh doesn't re-render the segmented control (and replay
/// its glass selection animation).
private struct ChargeLimitSegments: View, Equatable {
    let limit: Int
    let limits: [Int]
    let locked: Bool

    var body: some View {
        HStack {
            Text("Şarj sınırı").font(.callout).lineLimit(1).fixedSize()
            Spacer(minLength: 8)
            SegmentedChoice(options: limits.map { ($0, $0 == 100 ? String(localized: "Yok") : "\($0)") }, selection: limit) {
                Hub.shared.battery.setLimit($0)
            }
            .disabled(locked)
        }
    }
}

/// Drain / fill / calibrate as toggle tiles; the active one is tinted.
struct BatteryActionTiles: View {
    @ObservedObject var battery: BatteryManager
    var showCalibrate = true

    private var helperReady: Bool { battery.helperInstalled && !battery.helperOutdated }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !helperReady {
                Button {
                    battery.installHelper()
                } label: {
                    Label(battery.helperOutdated ? String(localized: "Pil yardımcısını güncelle") : String(localized: "Boşaltma için pil yardımcısını kur"),
                          systemImage: "lock.shield")
                }
                .buttonStyle(.glass).tint(.primary)
            }
            // Equal-height cells; an odd last tile spans the row instead of sitting alone in a column.
            CardGrid(minColumnWidth: 140, spacing: 8) {
                drainTile
                ControlTile(
                    symbol: "battery.100percent.bolt", title: String(localized: "Tam doldur"),
                    subtitle: battery.isToppingUp ? String(localized: "Durdur") : String(localized: "Bir kez %100"),
                    active: battery.isToppingUp, tint: .green
                ) {
                    battery.isToppingUp ? battery.stopTopUp() : battery.startTopUp()
                }
                .disabled(!battery.isToppingUp && (battery.limit >= 100 || battery.calibration != nil))
                if showCalibrate {
                    ControlTile(
                        symbol: "arrow.triangle.2.circlepath", title: String(localized: "Kalibrasyon"),
                        subtitle: battery.calibration != nil ? String(localized: "İptal et") : "100→15→100",
                        active: battery.calibration != nil, tint: .purple
                    ) {
                        battery.calibration != nil ? battery.stopCalibration() : battery.startCalibration()
                    }
                    .disabled(!helperReady)
                }
            }
            if let err = battery.helperError ?? battery.actionError {
                Label(err, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private var drainTile: some View {
        if battery.isDischarging {
            ControlTile(symbol: "arrow.down.to.line", title: String(localized: "Boşalt"), subtitle: String(localized: "Durdur"), active: true, tint: .orange) {
                battery.stopDischarge()
            }
        } else {
            Menu {
                Section("Adaptör takılıyken pili kullan") {
                    if battery.limit < 100, battery.limit < battery.percent {
                        Button("Şarj sınırına (%\(battery.limit))") { battery.startDischarge(to: battery.limit) }
                    }
                    ForEach([80, 60, 40, 20].filter { $0 < battery.percent }, id: \.self) { t in
                        Button("%\(t)") { battery.startDischarge(to: t) }
                    }
                }
            } label: {
                // A plain label (not a button) so the click reaches the menu.
                TileLabel(symbol: "arrow.down.to.line", title: String(localized: "Boşalt"), subtitle: String(localized: "Hedef seç"))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .disabled(!helperReady || !battery.onAC || battery.calibration != nil)
        }
    }
}

extension Int {
    func clamped(_ lo: Int, _ hi: Int) -> Int { Swift.min(Swift.max(self, lo), hi) }
}

/// Value-only so dragging the brightness slider doesn't re-render (and re-animate) the segmented control.
private struct BrightnessTargetPicker: View, Equatable {
    let target: DisplayManager.BrightnessTarget

    var body: some View {
        SegmentedChoice(options: [(DisplayManager.BrightnessTarget.monitor, String(localized: "Monitör")), (.macOS, "macOS")], selection: target, maxWidth: .infinity) {
            Hub.shared.display.brightnessTarget = $0
        }
    }
}

// MARK: - System stats

/// The panel's system row: shown while it's on and has something to show.
struct SystemStatsSection: View {
    @ObservedObject var stats: SystemStats

    var body: some View {
        if stats.enabled, !stats.visibleMetrics.isEmpty {
            SystemStatsRow(stats: stats)
        }
    }
}

/// One column per chosen value: name, value and a hairline meter. A click (or right-click) opens the
/// menu that picks the values.
private struct SystemStatsRow: View {
    @ObservedObject var stats: SystemStats
    @Environment(\.kvmAccent) private var accent

    var body: some View {
        Menu { SystemStatsMenu(stats: stats) } label: { row }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .contextMenu { SystemStatsMenu(stats: stats) }
            .hoverHint("Gösterilecek değerleri seçmek için tıklayın")
            .onAppear { stats.setVisible(true) }
            .onDisappear { stats.setVisible(false) }
    }

    private var row: some View {
        HStack(spacing: stats.visibleMetrics.count > 4 ? 10 : 14) {
            ForEach(stats.visibleMetrics) { metric in
                let reading = self.reading(metric)
                VStack(alignment: .leading, spacing: 3) {
                    // One line: a long title ("Temperature") shrinks a little instead of breaking mid-word.
                    Text(metric.title).font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(height: 13, alignment: .leading)
                    // Fixed height: a value shrunk to fit ("1576 rpm") stays on the same line as the others.
                    Text(reading.text).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .frame(height: 16, alignment: .leading)
                    MeterBar(fraction: reading.fraction, tint: (reading.fraction ?? 0) > 0.85 ? .orange : accent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .kvmGlass(RoundedRectangle(cornerRadius: 16, style: .continuous), interactive: true)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func reading(_ metric: SystemStats.Metric) -> (text: String, fraction: Double?) {
        switch metric {
        case .cpu: return percent(stats.cpu)
        case .gpu: return percent(stats.gpu)
        case .memory:
            guard let used = stats.memoryUsed else { return ("–", nil) }
            return (String(format: "%.1f GB", locale: .ui, used / 1_073_741_824), used / stats.memoryTotal)
        case .temperature:
            guard let t = stats.temperature else { return ("–", nil) }
            // 30 °C reads as idle, 100 °C as the top of the scale.
            return (String(format: "%.0f°", t), ((t - 30) / 70).clamped(0, 1))
        case .fans:
            guard !stats.fans.isEmpty else { return ("–", nil) }
            return (String(format: "%.0f rpm", stats.fans.reduce(0, +) / Double(stats.fans.count)), stats.fanLoad)
        }
    }

    private func percent(_ value: Double?) -> (text: String, fraction: Double?) {
        guard let value else { return ("–", nil) }
        return (String(localized: "%\(Int(value.rounded()))"), value / 100)
    }
}

/// Hairline level bar.
private struct MeterBar: View {
    let fraction: Double?
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                if let fraction {
                    Capsule().fill(tint).frame(width: max(3, geo.size.width * fraction.clamped(0, 1)))
                }
            }
        }
        .frame(height: 3)
        .animation(.smooth, value: fraction)
    }
}

/// Which values the system row shows; the row's menu.
struct SystemStatsMenu: View {
    @ObservedObject var stats: SystemStats

    var body: some View {
        ForEach(SystemStats.Metric.allCases) { metric in
            Toggle(metric.title, isOn: Binding(get: { stats.shown.contains(metric) }, set: { _ in stats.toggle(metric) }))
                .disabled(!stats.isAvailable(metric))
        }
        Divider()
        Button("Ayarlar…") {
            Router.shared.page = .performance
            NotificationCenter.default.post(name: .openMainWindow, object: nil)
        }
        Button("Sistem satırını gizle") { stats.enabled = false }
    }
}

/// Performance page card for the panel's system row.
struct SystemStatsSettings: View {
    @ObservedObject var stats: SystemStats

    var body: some View {
        Card {
            CardHeader(title: String(localized: "Menü çubuğu paneli"), symbol: "menubar.rectangle")
            SwitchRow(title: String(localized: "Panelde göster"),
                      subtitle: String(localized: "Yalnızca panel açıkken, 2 saniyede bir ölçülür. Paneldeki satıra tıklayarak da seçebilirsiniz."),
                      isOn: $stats.enabled)
            if stats.enabled {
                HStack(spacing: 16) {
                    ForEach(SystemStats.Metric.allCases) { metric in
                        Toggle(metric.title, isOn: Binding(get: { stats.shown.contains(metric) }, set: { _ in stats.toggle(metric) }))
                            .toggleStyle(.checkbox)
                            .disabled(!stats.isAvailable(metric))
                    }
                }
            }
        }
    }
}
