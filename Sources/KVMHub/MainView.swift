import KVMHubShared
import SwiftUI

/// The full app window: sidebar navigation + pages. Shows a Dock icon only while open.
struct MainView: View {
    @ObservedObject var router = Router.shared
    let hub = Hub.shared

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { router.page }, set: { if let p = $0 { router.page = p } })) {
                row(.overview)
                Section("Donanım") {
                    row(.display)
                    row(.audio)
                    row(.mouse)
                    row(.performance)
                }
                Section("Pil Bakımı") { row(.battery) }
                Section("Otomasyon") { row(.kvm) }
                Section { row(.general) }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom) {
                BrandSignature(markSize: 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)
            }
        } detail: {
            ScrollView {
                // No page-wide GlassEffectContainer: merging dozens of card shapes is expensive.
                page
                .frame(maxWidth: 1100, alignment: .topLeading)
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .navigationTitle(router.page.title)
        }
        .frame(minWidth: 900, minHeight: 640)
        .kvmAccentRoot()
        .onAppear { DockIcon.windowOpen = true }
        .onDisappear { DockIcon.windowOpen = false }
    }

    private func row(_ page: Router.Page) -> some View {
        Label(page.title, systemImage: page.symbol).tag(page)
    }

    @ViewBuilder
    private var page: some View {
        switch router.page {
        case .overview: OverviewPage()
        case .display: DisplayPage(display: hub.display)
        case .audio: AudioPage(audio: hub.audio, appAudio: hub.appAudio)
        case .mouse: MousePage(scroll: hub.scroll, input: hub.input)
        case .performance: PerformancePage(stats: hub.stats)
        case .battery: BatteryPage(battery: hub.battery)
        case .kvm: KVMPage(automation: hub.automation, display: hub.display)
        case .general: GeneralPage(battery: hub.battery)
        }
    }
}


// MARK: - Overview

/// Everything in one place: KPIs, every control, telemetry and history.
///
/// Split into sections that each observe only what they show, so the 5 s battery refresh re-renders
/// the KPI row and power cards — not the controls, app list and masonry layout.
struct OverviewPage: View {
    let hub = Hub.shared

    var body: some View {
        let hasBattery = hub.battery.hasBattery
        // Lazy: sections below the fold (power, history charts) are only built when scrolled to,
        // which roughly halves the cost of opening this page.
        LazyVStack(alignment: .leading, spacing: 24) {
            KPIRow(battery: hub.battery, live: hub.battery.live, display: hub.display, audio: hub.audio,
                   level: hub.audio.level)

            OverviewSection(title: String(localized: "Kontroller")) {
                ControlsSection(display: hub.display, audio: hub.audio, hasBattery: hasBattery)
            }

            if hasBattery {
                OverviewSection(title: String(localized: "Pil ve güç")) {
                    PowerSection(battery: hub.battery, live: hub.battery.live)
                }
                OverviewSection(title: String(localized: "Geçmiş · son 24 saat")) {
                    HistoryContainer(battery: hub.battery)
                }
            }
        }
        .task {
            // Live readings while the dashboard is visible.
            while !Task.isCancelled {
                hub.battery.refreshTelemetry()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

private struct OverviewSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.weight(.semibold))
            content
        }
    }
}

private struct KPIRow: View {
    @ObservedObject var battery: BatteryManager
    @ObservedObject var live: BatteryLive
    @ObservedObject var display: DisplayManager
    @ObservedObject var audio: AudioManager
    @ObservedObject var level: AudioLevel

    private var t: BatteryManager.Telemetry { live.telemetry }

    var body: some View {
        CardGrid(minColumnWidth: 150) {
            if battery.hasBattery {
                KPITile(symbol: "battery.75percent", tint: battery.stateTint, title: String(localized: "Pil"),
                        value: String(localized: "%\(battery.percent)"), detail: battery.shortStatus)
                KPITile(symbol: "bolt.fill", tint: .purple, title: String(localized: "Mac tüketimi"),
                        value: String(format: "%.1f W", locale: .ui, t.systemLoad),
                        detail: battery.onAC ? String(format: String(localized: "Adaptör %.1f W"), locale: .ui, t.adapterPower) : String(localized: "Pilden"))
                KPITile(symbol: "thermometer.medium", tint: .orange, title: String(localized: "Pil sıcaklığı"),
                        value: battery.temperature.map { String(format: "%.1f °C", locale: .ui, $0) } ?? "–",
                        detail: (battery.temperature ?? 0) > 35 ? String(localized: "Yüksek") : String(localized: "Normal"))
                KPITile(symbol: "heart.fill", tint: .pink, title: String(localized: "Pil sağlığı"),
                        value: battery.healthPercent.map { String(localized: "%\($0)") } ?? "–",
                        detail: battery.cycleCount.map { String(localized: "\($0) döngü") })
            }
            KPITile(symbol: "sun.max.fill", tint: .yellow, title: String(localized: "Parlaklık"),
                    value: String(localized: "%\(Int(display.activeBrightness.rounded()))"),
                    detail: display.effectiveTarget == .monitor ? String(localized: "Monitör") : "macOS")
            KPITile(symbol: audio.muted ? "speaker.slash.fill" : Hub.volumeSymbol(audio.volume), tint: .blue, title: String(localized: "Ses"),
                    value: audio.muted ? String(localized: "Sessiz") : String(localized: "%\(Int(audio.volume.rounded()))"),
                    detail: audio.defaultOutput?.name)
        }
    }
}

private struct ControlsSection: View {
    @ObservedObject var display: DisplayManager
    @ObservedObject var audio: AudioManager
    let hasBattery: Bool
    let hub = Hub.shared

    var body: some View {
        MasonryGrid {
            Card {
                CardHeader(title: String(localized: "Ekran"), symbol: "display") {
                    Text(display.selected?.name ?? "").font(.callout).foregroundStyle(.secondary)
                }
                BrightnessControls(display: display)
                ResolutionSlider(display: display)
                if display.ddcAvailable {
                    HStack {
                        Text("Giriş kaynağı").font(.callout)
                        Spacer()
                        InputSourceMenu(display: display)
                    }
                }
            }
            Card {
                CardHeader(title: String(localized: "Ses"), symbol: "speaker.wave.2")
                MasterVolumeSlider(audio: audio)
                OutputDeviceList(audio: audio)
                Divider().opacity(0.5)
                InputControls(audio: audio)
            }
            Card {
                CardHeader(title: String(localized: "Uygulama sesleri"), symbol: "square.stack.3d.up")
                AppAudioList(audio: audio, appAudio: hub.appAudio, collapsible: false)
            }
            if hasBattery {
                BatteryControlCard(battery: hub.battery)
            }
            MouseCard(scroll: hub.scroll)
            KVMCard(automation: hub.automation, display: display)
        }
    }
}

private struct BatteryControlCard: View {
    @ObservedObject var battery: BatteryManager

    var body: some View {
        Card {
            CardHeader(title: String(localized: "Pil"), symbol: "battery.75percent", tint: battery.stateTint)
            BatterySummary(battery: battery, large: true)
            ChargeLimitPicker(battery: battery)
            BatteryActionTiles(battery: battery)
            BatteryExplanation(battery: battery, live: battery.live)
        }
    }
}

private struct HistoryContainer: View {
    @ObservedObject var battery: BatteryManager

    var body: some View {
        HistorySection(samples: battery.history, limit: battery.limit).equatable()
    }
}

private struct PowerSection: View {
    @ObservedObject var battery: BatteryManager
    @ObservedObject var live: BatteryLive

    private var t: BatteryManager.Telemetry { live.telemetry }

    var body: some View {
        MasonryGrid {
            Card {
                CardHeader(title: String(localized: "Güç dağılımı"), symbol: "bolt.horizontal")
                PowerSplitBar(adapter: t.adapterPower, battery: t.batteryPower, system: t.systemLoad)
            }
            batteryCard
            healthCard
            adapterCard
        }
    }

    private var batteryCard: some View {
        Card {
            CardHeader(title: String(localized: "Elektriksel"), symbol: "bolt.fill", tint: .yellow)
            StatRow(label: String(localized: "Akım"), value: String(format: "%.2f A", locale: .ui, t.amperage))
            StatRow(label: String(localized: "Voltaj"), value: String(format: "%.2f V", locale: .ui, t.voltage))
            StatRow(label: String(localized: "Pil gücü"), value: String(format: "%+.2f W", locale: .ui, t.batteryPower))
            StatRow(label: String(localized: "Sistem yükü"), value: String(format: "%.1f W", locale: .ui, t.systemLoad))
            if let r = t.remainingCapacity {
                StatRow(label: String(localized: "Kalan şarj"), value: "\(r) mAh", secondary: t.rawPercent.map { String(localized: "%\(String(format: "%.1f", locale: .ui, $0))") })
            }
            if let m = battery.minutesRemaining {
                StatRow(label: battery.isCharging ? String(localized: "Dolmasına") : String(localized: "Kalan süre"), value: String(localized: "\(m / 60) sa \(m % 60) dk"))
            }
        }
    }

    private var healthCard: some View {
        Card {
            CardHeader(title: String(localized: "Sağlık"), symbol: "heart.fill", tint: .pink)
            if let d = t.designCapacity { StatRow(label: String(localized: "Tasarım kapasitesi"), value: "\(d) mAh", secondary: String(localized: "%100")) }
            if let f = t.fullCapacity {
                StatRow(label: String(localized: "Maksimum kapasite"), value: "\(f) mAh", secondary: battery.healthPercent.map { String(localized: "%\($0)") })
            }
            if let c = battery.cycleCount { StatRow(label: String(localized: "Döngü sayısı"), value: "\(c)") }
            if let h = battery.healthPercent {
                BatteryBar(percent: h, limit: 80, tint: h >= 80 ? .green : (h >= 70 ? .yellow : .orange))
                Text(h >= 80 ? String(localized: "Kapasite normal aralıkta") : String(localized: "Kapasite tasarımın %\(h)'i; Apple %80 altını servis eşiği sayar"))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var adapterCard: some View {
        Card {
            CardHeader(title: String(localized: "Güç adaptörü"), symbol: "powerplug.fill", tint: .yellow)
            if battery.onAC {
                if let name = t.adapterName { StatRow(label: String(localized: "Tür"), value: name) }
                StatRow(label: String(localized: "Çekilen güç"), value: String(format: "%.1f W", locale: .ui, t.adapterPower),
                        secondary: t.adapterRated.map { "\($0) W" })
                if let v = t.adapterVoltage { StatRow(label: String(localized: "Voltaj"), value: String(format: "%.1f V", locale: .ui, v)) }
                if let a = t.adapterCurrent { StatRow(label: String(localized: "Maks. akım"), value: String(format: "%.2f A", locale: .ui, a)) }
            } else {
                Text("Adaptör bağlı değil.").foregroundStyle(.secondary)
            }
        }
    }
}

/// Headline number with icon, used on the overview.
struct KPITile: View {
    let symbol: String
    let tint: Color
    let title: String
    let value: String
    var detail: String? = nil

    var body: some View {
        Card(padding: 12) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(tint).font(.callout.weight(.semibold))
                Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            if let detail {
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
    }
}

struct MouseCard: View {
    @ObservedObject var scroll: ScrollManager

    var body: some View {
        Card {
            CardHeader(title: String(localized: "Fare"), symbol: "computermouse") {
                Text("Trackpad etkilenmez").font(.callout).foregroundStyle(.secondary)
            }
            SwitchRow(title: String(localized: "Yumuşak kaydırma"), isOn: $scroll.smoothEnabled)
            SwitchRow(title: String(localized: "Yönü ters çevir"), isOn: $scroll.reverseEnabled)
            ValueSlider(title: String(localized: "Adım"), symbol: "arrow.up.and.down", valueText: "\(Int(scroll.step)) px",
                        value: $scroll.step, range: 20...200)
                .disabled(!scroll.smoothEnabled)
        }
    }
}

struct KVMCard: View {
    @ObservedObject var automation: AutomationManager
    @ObservedObject var display: DisplayManager

    var body: some View {
        Card {
            CardHeader(title: "KVM", symbol: "link") {
                if let active = automation.activeProfile {
                    StatusChip(text: active.title, symbol: "link", tint: .green)
                } else if !automation.profiles.isEmpty {
                    StatusChip(text: String(localized: "Ayrık"), symbol: "link.badge.plus", tint: .secondary)
                }
            }
            SwitchRow(title: String(localized: "Bağlanınca profili uygula"), isOn: $automation.enabled)
            if automation.profiles.isEmpty {
                Text("Profil yok. KVM Profili sayfasından ekleyin.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(automation.profiles) { p in
                    HStack {
                        Circle().fill(automation.isConnected(p) && p.enabled ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 7, height: 7)
                        Text(p.title).lineLimit(1)
                        Spacer()
                        Button("Uygula") { automation.apply(p) }
                            .buttonStyle(.glass).tint(.primary)
                            .controlSize(.small)
                            .disabled(!automation.isConnected(p))
                    }
                }
            }
            MoreLink(title: String(localized: "Profilleri düzenle")) { Router.shared.page = .kvm }
        }
    }
}

// MARK: - Display

struct DisplayPage: View {
    @ObservedObject var display: DisplayManager

    var body: some View {
        VStack(alignment: .leading, spacing: Design.spacing) {
            DisplayArrangementCard(display: display)
            cards
        }
    }

    private var cards: some View {
        CardGrid {
            Card {
                CardHeader(title: String(localized: "Parlaklık"), symbol: "sun.max") {
                    Text(display.controlsAll ? String(localized: "Tüm monitörler") : display.selected?.name ?? "")
                        .font(.callout).foregroundStyle(.secondary)
                }
                MonitorPicker(display: display)
                BrightnessControls(display: display)
                if display.selected?.isBuiltin == true {
                    // Only the MacBook panel is connected: nothing monitor-specific to show.
                } else if display.ddcAvailable {
                    ValueSlider(title: String(localized: "Kontrast"), symbol: "circle.lefthalf.filled",
                                value: Binding(get: { display.contrast }, set: { display.setContrast($0) }))
                    ValueSlider(title: String(localized: "Monitör sesi"), symbol: "speaker.wave.2",
                                value: Binding(get: { display.volume }, set: { display.setVolume($0) }))
                } else {
                    Text("Bu monitör DDC/CI desteklemiyor; yalnızca macOS karartması kullanılabilir.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if display.selected?.isBuiltin != true {
                    Button("Değerleri monitörden yeniden oku") { display.reload() }
                        .buttonStyle(.glass).tint(.primary)
                }
            }

            Card {
                CardHeader(title: String(localized: "Çözünürlük"), symbol: "aspectratio") {
                    Toggle("Tümü", isOn: $display.showAllModes).toggleStyle(.checkbox).font(.callout)
                }
                VStack(spacing: 2) {
                    ForEach(display.modes) { mode in
                        SelectableRow(title: mode.label, symbol: mode.hiDPI ? "sparkles" : "rectangle",
                                      selected: mode.id == display.currentModeID) {
                            display.setMode(id: mode.id)
                        }
                    }
                }
            }

            if display.ddcAvailable {
                InputDevicesCard(display: display)
            }

            if display.canDetach && !display.pictureMonitors.isEmpty {
                Card {
                    CardHeader(title: String(localized: "Sadece şarj"), symbol: "bolt.fill")
                    Text("Görüntüsünü kapattığınız monitörü macOS çıkarılmış sayar: pencereler ve fare MacBook'ta kalır, kablo şarj etmeye devam eder. Sesi de monitöre gitmez, Mac'te çalar. SetupBar kapanınca görüntü geri gelir.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    MonitorPictureToggles(display: display)
                }
            }

            Card {
                CardHeader(title: String(localized: "Tuşlar ve OLED koruma"), symbol: "keyboard")
                SwitchRow(title: String(localized: "Kapak açıkken de monitörü ayarla"),
                          subtitle: String(localized: "Kapak kapalıyken parlaklık tuşları her zaman monitörü ayarlar."),
                          isOn: $display.brightnessKeysEnabled)
                Divider().opacity(0.5)
                OLEDSettings(oled: Hub.shared.oled)
            }
        }
    }
}

/// OLED protection controls; shown in the display page's keys card.
struct OLEDSettings: View {
    @ObservedObject var oled: OLEDGuard

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("OLED koruma", systemImage: "rectangle.inset.filled").font(.body.weight(.medium))
            Text("Ekranı tamamen siyaha alır; OLED'de siyah pikseller kapalıdır. Fareyi oynatmak ya da bir tuşa basmak geri getirir.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button { oled.activate() } label: {
                Label("Ekranı şimdi karart", systemImage: "rectangle.inset.filled")
            }
            .buttonStyle(.glass).tint(.primary)
            VStack(alignment: .leading, spacing: 6) {
                Text("Boşta kalınca otomatik karart")
                SegmentedChoice(
                    options: OLEDGuard.idleChoices.map { ($0, $0 == 0 ? String(localized: "Kapalı") : String(localized: "\($0) dk")) },
                    selection: oled.idleMinutes, maxWidth: .infinity
                ) { oled.idleMinutes = $0 }
                Text("Video oynarken otomatik karartma yapılmaz.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .showcaseAnchor("oled")
    }
}

// MARK: - Audio

struct AudioPage: View {
    @ObservedObject var audio: AudioManager
    @ObservedObject var appAudio: AppAudioManager

    var body: some View {
        CardGrid {
            Card {
                CardHeader(title: String(localized: "Çıkış"), symbol: "speaker.wave.2")
                MasterVolumeSlider(audio: audio)
                OutputDeviceList(audio: audio)
            }
            Card {
                CardHeader(title: String(localized: "Mikrofon"), symbol: "mic")
                InputControls(audio: audio, showList: true)
            }
            Card {
                CardHeader(title: String(localized: "Uygulamalar"), symbol: "square.stack.3d.up")
                AppAudioList(audio: audio, appAudio: appAudio, collapsible: false)
            }
            AudioOptionsCard(useSoftwareVolume: audio.useSoftwareVolume,
                             mediaKeysEnabled: audio.mediaKeysEnabled,
                             volumeStep: audio.volumeStep)
                .equatable()
        }
    }
}

// MARK: - Mouse

struct MousePage: View {
    @ObservedObject var scroll: ScrollManager
    @ObservedObject var input: InputTap

    var body: some View {
        CardGrid {
            Card {
                CardHeader(title: String(localized: "Kaydırma"), symbol: "computermouse")
                SwitchRow(title: String(localized: "Yumuşak kaydırma"), subtitle: String(localized: "Tekerlek adımlarını akıcı bir harekete çevirir."),
                          isOn: $scroll.smoothEnabled)
                SwitchRow(title: String(localized: "Yönü ters çevir"), subtitle: String(localized: "Yalnızca farede; trackpad doğal kaydırmada kalır."),
                          isOn: $scroll.reverseEnabled)
            }
            Card {
                CardHeader(title: String(localized: "Yumuşak kaydırma ayarı"), symbol: "slider.horizontal.3")
                ValueSlider(title: String(localized: "Adım"), symbol: "arrow.up.and.down", valueText: "\(Int(scroll.step)) px",
                            value: $scroll.step, range: 20...200)
                ValueSlider(title: String(localized: "Süzülme"), symbol: "wind",
                            valueText: String(localized: "%\(Int(((scroll.smoothness - 0.6) / 0.35 * 100).rounded()))"),
                            value: $scroll.smoothness, range: 0.6...0.95)
            }
            .disabled(!scroll.smoothEnabled)
            if !input.isRunning {
                Card {
                    CardHeader(title: String(localized: "Erişilebilirlik izni gerekli"), symbol: "hand.raised.fill", tint: .orange)
                    Button("Sistem Ayarlarını Aç") { InputTap.openAccessibilitySettings() }
                        .buttonStyle(.glassProminent).tint(.orange)
                }
            }
        }
    }
}

// MARK: - Battery

struct BatteryPage: View {
    @ObservedObject var battery: BatteryManager

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Design.spacing) {
            Card {
                BatterySummary(battery: battery, large: true)
                ChargeLimitPicker(battery: battery)
                BatteryActionTiles(battery: battery)
                BatteryExplanation(battery: battery, live: battery.live)
                Divider().opacity(0.5)
                LivePowerSplitBar(live: battery.live)
            }

            CardGrid {
                Card {
                    CardHeader(title: String(localized: "Kalibrasyon"), symbol: "arrow.triangle.2.circlepath")
                    Text("%100'e şarj → %\(BatteryManager.calibrationFloor)'e deşarj → %100'e şarj → 1 saat bekleme → sınıra dönüş. Pil yüzdesi göstergesinin doğruluğunu tazeler; ayda bir yeterli.")
                        .font(.callout).foregroundStyle(.secondary)
                    if let text = battery.calibrationText {
                        Label(text, systemImage: "hourglass").font(.callout)
                    }
                }
                Card {
                    CardHeader(title: String(localized: "Yardımcı Servis"), symbol: "lock.shield") {
                        if battery.helperInstalled {
                            StatusChip(text: battery.helperOutdated ? String(localized: "Eski") : String(localized: "Kurulu"), symbol: "checkmark",
                                       tint: battery.helperOutdated ? .orange : .green)
                        }
                    }
                    Text("Deşarj ve kalibrasyon adaptörü SMC üzerinden kapatır; bunun için root yetkili küçük bir servis gerekir. Servis uykuda, kapanışta ve hedefe ulaşınca adaptörü geri açar, %\(HelperConstants.minimumDischargeTarget)'un altına inmez.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        if battery.helperInstalled {
                            if battery.helperOutdated { Button("Güncelle") { battery.installHelper() }.buttonStyle(.glassProminent) }
                            Button("Kaldır", role: .destructive) { battery.uninstallHelper() }.buttonStyle(.glass).tint(.primary)
                        } else {
                            Button("Kur…") { battery.installHelper() }.buttonStyle(.glassProminent)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - KVM

struct KVMPage: View {
    @ObservedObject var automation: AutomationManager
    @ObservedObject var display: DisplayManager
    @State private var selection: UUID?

    private var selected: KVMProfile? {
        automation.profiles.first { $0.id == selection } ?? automation.profiles.first
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Design.spacing) {
            Card {
                CardHeader(title: String(localized: "Otomasyon"), symbol: "bolt.horizontal") {
                    if let active = automation.activeProfile {
                        StatusChip(text: String(localized: "Etkin: \(active.title)"), symbol: "link", tint: .green)
                    }
                }
                SwitchRow(title: String(localized: "Monitör bağlanınca profili uygula"),
                          subtitle: String(localized: "KVM bu Mac'e geçtiğinde, o monitöre bağlı ilk açık profil uygulanır."),
                          isOn: $automation.enabled)
                if let e = automation.lastEvent {
                    Label(e, systemImage: "clock").font(.callout).foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .top, spacing: Design.spacing) {
                profileList.frame(width: 240)
                if let p = selected {
                    ProfileEditor(profile: p, automation: automation, display: display)
                        .id(p.id)
                } else {
                    Card {
                        Text("Henüz profil yok. Monitörü istediğiniz gibi ayarlayıp “Yeni profil” ile mevcut ayarlardan bir profil oluşturun.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var profileList: some View {
        Card(padding: 10) {
            CardHeader(title: String(localized: "Profiller"), symbol: "person.crop.rectangle.stack")
            VStack(spacing: 2) {
                ForEach(automation.profiles) { p in
                    Button { selection = p.id } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(automation.isConnected(p) && p.enabled ? Color.green : Color.secondary.opacity(0.35))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.title).lineLimit(1)
                                Text(p.enabled ? p.displayName : String(localized: "Kapalı · \(p.displayName)"))
                                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .background(
                            RoundedRectangle(cornerRadius: Design.innerRadius, style: .continuous)
                                .fill(Color.primary.opacity(selected?.id == p.id ? 0.1 : 0))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            Button {
                if let p = automation.addProfile() { selection = p.id }
            } label: {
                Label("Yeni profil", systemImage: "plus")
            }
            .buttonStyle(.glass).tint(.primary)
            .disabled(display.selected?.isBuiltin != false)
            .help("Bağlı monitör için mevcut ayarlardan profil oluşturur")
        }
    }
}

/// Edits one profile. Every setting has an on/off switch: off means "leave it as it is".
private struct ProfileEditor: View {
    @State var profile: KVMProfile
    @ObservedObject var automation: AutomationManager
    @ObservedObject var display: DisplayManager
    @ObservedObject var audio = Hub.shared.audio
    @ObservedObject var battery = Hub.shared.battery

    init(profile: KVMProfile, automation: AutomationManager, display: DisplayManager) {
        _profile = State(initialValue: profile)
        self.automation = automation
        self.display = display
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.spacing) {
            Card {
                HStack {
                    TextField("Profil adı", text: $profile.name)
                        .textFieldStyle(.plain)
                        .font(.title3.weight(.semibold))
                    Toggle("Açık", isOn: $profile.enabled).toggleStyle(.switch).controlSize(.small)
                }
                HStack {
                    Text("Monitör").foregroundStyle(.secondary)
                    Spacer()
                    Picker("Monitör", selection: monitorBinding) {
                        ForEach(monitorChoices, id: \.key) { Text($0.name).tag($0.key) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .tint(.primary)
                }
                HStack(spacing: 8) {
                    Button("Şimdi uygula") { automation.apply(profile) }
                        .buttonStyle(.glassProminent)
                        .disabled(!automation.isConnected(profile))
                    Button("Mevcut ayarlardan doldur") { automation.captureCurrent(into: profile); reload() }
                        .buttonStyle(.glass).tint(.primary)
                    Spacer()
                    Menu {
                        Button("Çoğalt") { _ = automation.duplicate(profile) }
                        Divider()
                        Button("Sil", role: .destructive) { automation.delete(profile) }
                    } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.button).buttonStyle(.glass).tint(.primary).menuIndicator(.hidden).fixedSize()
                        .controlSize(.regular) // full-size menu items
                }
                .controlSize(.small)
            }

            CardGrid(minColumnWidth: 280) {
                Card {
                    CardHeader(title: String(localized: "Ses"), symbol: "speaker.wave.2")
                    OptionalRow(title: String(localized: "Çıkış"), isOn: optional(\.audioUID, default: audio.defaultOutput?.uid)) {
                        Picker("Çıkış", selection: nonOptional(\.audioUID, fallback: "")) {
                            ForEach(audio.outputs) { Text($0.name).tag($0.uid) }
                            if let uid = profile.audioUID, !audio.outputs.contains(where: { $0.uid == uid }) {
                                Text(profile.audioName ?? String(localized: "Bağlı değil")).tag(uid)
                            }
                        }
                        .tint(.primary)
                    }
                    OptionalRow(title: String(localized: "Mikrofon"), isOn: optional(\.inputUID, default: audio.defaultInput?.uid)) {
                        Picker("Mikrofon", selection: nonOptional(\.inputUID, fallback: "")) {
                            ForEach(audio.inputs) { Text($0.name).tag($0.uid) }
                            if let uid = profile.inputUID, !audio.inputs.contains(where: { $0.uid == uid }) {
                                Text(profile.inputName ?? String(localized: "Bağlı değil")).tag(uid)
                            }
                        }
                        .tint(.primary)
                    }
                    OptionalRow(title: String(localized: "Ses seviyesi"), isOn: optional(\.volume, default: audio.volume.rounded())) {
                        LevelField(value: nonOptional(\.volume, fallback: 50))
                    }
                    SwitchRow(title: String(localized: "Ayrılınca sesi dahili hoparlöre al"), isOn: $profile.restoreBuiltinAudio)
                }

                Card {
                    CardHeader(title: String(localized: "Ekran"), symbol: "display")
                    OptionalRow(title: String(localized: "Monitör parlaklığı"), isOn: optional(\.brightness, default: display.brightness.rounded())) {
                        LevelField(value: nonOptional(\.brightness, fallback: 50))
                    }
                    OptionalRow(title: String(localized: "macOS karartması"), isOn: optional(\.dimming, default: display.softwareBrightness.rounded())) {
                        LevelField(value: nonOptional(\.dimming, fallback: 100), range: DisplayManager.minimumSoftwareBrightness...100)
                    }
                    OptionalRow(title: String(localized: "Çözünürlük"), isOn: optional(\.modeID, default: display.currentModeID)) {
                        Picker("Çözünürlük", selection: nonOptional(\.modeID, fallback: "")) {
                            ForEach(display.modes) { Text($0.label).tag($0.id) }
                            if let id = profile.modeID, !display.modes.contains(where: { $0.id == id }) {
                                Text(profile.modeLabel ?? id).tag(id)
                            }
                        }
                        .tint(.primary)
                    }
                    OptionalRow(title: String(localized: "Monitör girişi"), isOn: optional(\.inputSource, default: display.currentInput)) {
                        Picker("Giriş", selection: nonOptional(\.inputSource, fallback: 0)) {
                            let choices = display.inputChoices
                            ForEach(choices) { Text($0.menuTitle).tag($0.code) }
                            if let code = profile.inputSource, !choices.contains(where: { $0.code == code }) {
                                Text(DisplayManager.portName(code)).tag(code)
                            }
                        }
                        .tint(.primary)
                    }
                }

                Card {
                    CardHeader(title: String(localized: "Fare"), symbol: "computermouse")
                    OptionalRow(title: String(localized: "Yumuşak kaydırma"), isOn: optional(\.smoothScroll, default: true)) {
                        Toggle("", isOn: nonOptional(\.smoothScroll, fallback: true)).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    OptionalRow(title: String(localized: "Ters yön"), isOn: optional(\.reverseScroll, default: true)) {
                        Toggle("", isOn: nonOptional(\.reverseScroll, fallback: true)).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }

                if battery.limitSupported {
                    Card {
                        CardHeader(title: String(localized: "Pil"), symbol: "battery.75percent")
                        OptionalRow(title: String(localized: "Şarj sınırı"), isOn: optional(\.chargeLimit, default: battery.limit)) {
                            Picker("Şarj sınırı", selection: nonOptional(\.chargeLimit, fallback: 100)) {
                                ForEach(battery.availableLimits, id: \.self) { Text($0 == 100 ? String(localized: "Yok") : String(localized: "%\($0)")).tag($0) }
                            }
                            .tint(.primary)
                        }
                    }
                }
            }
        }
        // Save every edit; names of picked devices/modes are kept for when they're not connected.
        .onChange(of: profile) { _, new in
            var p = new
            p.audioName = p.audioUID.flatMap { uid in audio.outputs.first { $0.uid == uid }?.name } ?? p.audioName
            p.inputName = p.inputUID.flatMap { uid in audio.inputs.first { $0.uid == uid }?.name } ?? p.inputName
            p.modeLabel = p.modeID.flatMap { id in display.modes.first { $0.id == id }?.label } ?? p.modeLabel
            automation.update(p)
        }
    }

    private func reload() {
        if let fresh = automation.profiles.first(where: { $0.id == profile.id }) { profile = fresh }
    }

    // MARK: Monitor choice

    private var monitorChoices: [(key: String, name: String)] {
        var list = display.externals.map { (key: $0.key, name: $0.name) }
        if !list.contains(where: { $0.key == profile.displayKey }) {
            list.append((profile.displayKey, profile.displayName + String(localized: " (bağlı değil)")))
        }
        return list
    }

    private var monitorBinding: Binding<String> {
        Binding(get: { profile.displayKey }, set: { key in
            profile.displayKey = key
            if let d = display.externals.first(where: { $0.key == key }) { profile.displayName = d.name }
        })
    }

    // MARK: Optional bindings

    /// Toggle for "set this value": on fills in the current value, off clears it.
    private func optional<T>(_ path: WritableKeyPath<KVMProfile, T?>, default value: T?) -> Binding<Bool> {
        Binding(get: { profile[keyPath: path] != nil }, set: { on in profile[keyPath: path] = on ? value : nil })
    }

    /// Never force-unwraps: SwiftUI may read a control's binding for a moment after the setting is cleared.
    private func nonOptional<T>(_ path: WritableKeyPath<KVMProfile, T?>, fallback: T) -> Binding<T> {
        Binding(get: { profile[keyPath: path] ?? fallback }, set: { profile[keyPath: path] = $0 })
    }
}

/// "Setting: [switch] [control]" — the control only shows when the setting is on.
private struct OptionalRow<Control: View>: View {
    let title: String
    @Binding var isOn: Bool
    /// Built only while the setting is on, so controls never see an empty value.
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 10) {
            Toggle(title, isOn: $isOn).toggleStyle(.checkbox)
            Spacer(minLength: 8)
            if isOn {
                control().labelsHidden().fixedSize()
            } else {
                Text("Değiştirme").foregroundStyle(.tertiary)
            }
        }
        .frame(minHeight: 24)
    }
}

/// Compact 0–100 slider with its value.
private struct LevelField: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...100

    var body: some View {
        HStack(spacing: 8) {
            Slider(value: $value, in: range).frame(width: 110, height: Design.sliderHeight).controlSize(.small)
            Text("%\(Int(value.rounded()))").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
        }
    }
}

// MARK: - Performance

/// CPU, GPU, memory and chip temperature over the last few minutes, plus the panel row's settings.
/// Measured only while this page or the panel row is on screen.
struct PerformancePage: View {
    @ObservedObject var stats: SystemStats

    private static let gb = 1_073_741_824.0
    /// Matches the five minutes SystemStats keeps.
    private static let window: TimeInterval = 300

    var body: some View {
        VStack(alignment: .leading, spacing: Design.spacing) {
            Text(String(format: String(localized: "%@ · %.0f GB bellek"), locale: .ui, SystemStats.chipName, stats.memoryTotal / Self.gb))
                .font(.callout).foregroundStyle(.secondary)
            CardGrid(minColumnWidth: 340, stretchLastRow: false) {
                HistoryChart(title: "CPU", headline: percent(stats.cpu), symbol: "cpu", color: .blue,
                             samples: stats.history, value: \.cpu, format: percent, domain: 0...100, window: Self.window, area: true)
                HistoryChart(title: "GPU", headline: percent(stats.gpu), symbol: "cube.transparent", color: .purple,
                             samples: stats.history, value: \.gpu, format: percent, domain: 0...100, window: Self.window, area: true)
                HistoryChart(title: String(localized: "Bellek"),
                             headline: stats.memoryUsed.map { String(format: "%.1f / %.0f GB", locale: .ui, $0 / Self.gb, stats.memoryTotal / Self.gb) } ?? "–",
                             symbol: "memorychip", color: .teal, samples: stats.history,
                             value: { $0.memory.map { $0 / Self.gb } }, format: { String(format: "%.1f GB", locale: .ui, $0) },
                             domain: 0...(stats.memoryTotal / Self.gb), window: Self.window, area: true)
                if stats.temperatureAvailable {
                    HistoryChart(title: String(localized: "Çip sıcaklığı"), headline: stats.temperature.map(Self.celsius) ?? "–",
                                 symbol: "thermometer.medium", color: .orange, samples: stats.history,
                                 value: \.temperature, format: Self.celsius, window: Self.window)
                }
                if stats.fansAvailable {
                    HistoryChart(title: String(localized: "Fanlar"),
                                 headline: stats.fans.isEmpty ? "–" : stats.fans.map { String(format: "%.0f", $0) }.joined(separator: " · ") + " rpm",
                                 symbol: "fan", color: .mint, samples: stats.history,
                                 value: \.fan, format: { String(format: "%.0f rpm", $0) },
                                 domain: stats.fanTopSpeed > 0 ? 0...stats.fanTopSpeed : nil, window: Self.window, area: true)
                }
            }
            .showcaseAnchor("performance")
            SystemStatsSettings(stats: stats)
        }
        .onAppear { stats.setVisible(true) }
        .onDisappear { stats.setVisible(false) }
    }

    private func percent(_ value: Double?) -> String { value.map(percent) ?? "–" }
    private func percent(_ value: Double) -> String { String(localized: "%\(Int(value.rounded()))") }
    private static func celsius(_ value: Double) -> String { String(format: "%.0f °C", value) }
}

// MARK: - General

struct GeneralPage: View {
    @ObservedObject var battery: BatteryManager
    @State private var launchAtLogin = Hub.shared.launchAtLogin
    @AppStorage(DockIcon.key) private var showInDock = true

    var body: some View {
        CardGrid {
            Card {
                CardHeader(title: String(localized: "Başlangıç"), symbol: "power")
                SwitchRow(title: String(localized: "Girişte başlat"), isOn: Binding(
                    get: { launchAtLogin },
                    set: { Hub.shared.launchAtLogin = $0; launchAtLogin = Hub.shared.launchAtLogin }
                ))
                SwitchRow(title: String(localized: "Dock'ta göster"), subtitle: String(localized: "Kapalıyken pencere açıkken de yalnızca menü çubuğunda kalır."),
                          isOn: Binding(get: { showInDock }, set: { showInDock = $0; DockIcon.apply() }))
            }
            LanguageCard()
            UpdatesCard()
            SleepCard(sleep: Hub.shared.sleep)
            AppearanceCard()
            Card {
                CardHeader(title: String(localized: "Pil ayarları"), symbol: "battery.75percent")
                Text("Şarj sınırı macOS'un kendi sınırını kullanır (%80–100); root yetkisi gerekmez ve uykuda da çalışır.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Sistem Pil Ayarlarını Aç") { BatteryManager.openSystemBatterySettings() }
                    .buttonStyle(.glass).tint(.primary)
            }
            Card {
                CardHeader(title: String(localized: "Hakkında"), symbol: "info.circle")
                BrandSignature(markSize: 22)
                Text("Harici monitörlü ve KVM'li Mac kurulumları için ekran, ses, fare ve pil kontrolünü tek uygulamada toplar. Kaydırma, ses veya parlaklık tuşlarını yakalayan başka araçlar aynı anda çalışırsa olaylar iki kez işlenebilir; SetupBar'ı kullanırken onları kapatın.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Sürüm \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0") · © 2026 Ömer Dursun · MidZero")
                    .font(.callout).foregroundStyle(.tertiary)
            }
        }
    }
}

/// App language: follows the system by default, or forced to Turkish / English. macOS reads the
/// choice (the app's own AppleLanguages default) at launch, so a change needs a relaunch.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, tr, en
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: String(localized: "Sistem")
        case .tr: "Türkçe"
        case .en: "English"
        }
    }

    static var current: AppLanguage {
        let domain = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")
        guard let first = (domain?["AppleLanguages"] as? [String])?.first else { return .system }
        return first.hasPrefix("en") ? .en : first.hasPrefix("tr") ? .tr : .system
    }

    func apply() {
        if self == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([rawValue], forKey: "AppleLanguages")
        }
    }

    /// Starts a new instance once this one has quit.
    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.8; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }
}

struct LanguageCard: View {
    @State private var selection = AppLanguage.current
    private let launched = AppLanguage.current

    var body: some View {
        Card {
            CardHeader(title: String(localized: "Dil"), symbol: "globe")
            SegmentedChoice(options: AppLanguage.allCases.map { ($0, $0.title) }, selection: selection) {
                selection = $0
                $0.apply()
            }
            if selection != launched {
                HStack {
                    Text("Yeni dil, uygulama yeniden başlayınca geçerli olur.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Yeniden başlat") { AppLanguage.relaunch() }
                        .buttonStyle(.glassProminent)
                }
            } else if selection == .system {
                Text("Sistem: macOS dil tercihlerini izler.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// Whether the app shows in the Dock (and ⌘-Tab) while its window is open. The app is always a
/// menu bar app; with this off it stays an accessory even when the window is up.
enum DockIcon {
    static let key = "ui.showInDock"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static var windowOpen = false { didSet { apply() } }

    static func apply() {
        NSApp.setActivationPolicy(windowOpen && enabled ? .regular : .accessory)
        if windowOpen { NSApp.activate() }
    }
}

/// Ayarlar → Görünüm: surface material, accent color and Dock icon.
struct AppearanceCard: View {
    @AppStorage(GlassStyle.key) private var styleRaw = GlassStyle.clear.rawValue
    @AppStorage(GlassStyle.tintKey) private var accentTint = false
    @AppStorage(AccentChoice.key) private var accentRaw = AccentChoice.system.rawValue

    var body: some View {
        Card {
            CardHeader(title: String(localized: "Görünüm"), symbol: "circle.lefthalf.filled.righthalf.striped.horizontal")
            VStack(alignment: .leading, spacing: 6) {
                Text("Vurgu rengi")
                HStack(spacing: 8) {
                    ForEach(AccentChoice.allCases) { choice in
                        Button {
                            accentRaw = choice.rawValue
                        } label: {
                            ZStack {
                                if choice == .system {
                                    Circle().fill(AngularGradient(
                                        colors: [.red, .orange, .yellow, .green, .blue, .purple, .pink, .red], center: .center))
                                } else {
                                    Circle().fill(choice.color)
                                }
                                if accentRaw == choice.rawValue {
                                    Circle().stroke(Color.primary, lineWidth: 2).padding(-3)
                                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                }
                            }
                            .frame(width: 20, height: 20)
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(choice.title)
                    }
                }
                .padding(.leading, 3)
            }
            HStack {
                Text("Cam stili").lineLimit(1).fixedSize()
                Spacer(minLength: 8)
                SegmentedChoice(options: GlassStyle.allCases.map { ($0.rawValue, $0.title) }, selection: styleRaw) {
                    styleRaw = $0
                }
            }
            SwitchRow(title: String(localized: "Vurgu rengiyle renklendir"), isOn: $accentTint)
            Text("Şeffaf: arkası en çok görünen Liquid Glass. Buzlu: daha okunaklı cam. Opak: cam yerine düz yüzey. Panel, pencere ve ses/parlaklık göstergesi için geçerli.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(["sun.max.fill", "speaker.wave.2.fill", "battery.75percent"], id: \.self) { symbol in
                    Image(systemName: symbol)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .kvmGlass(RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true)
                }
            }
        }
    }
}

/// Audio options as a value-only view: volume changes (many per second while dragging) re-render the
/// audio page, and re-rendering a segmented control replays its glass selection animation.
struct AudioOptionsCard: View, Equatable {
    let useSoftwareVolume: Bool
    let mediaKeysEnabled: Bool
    let volumeStep: Double

    private var audio: AudioManager { Hub.shared.audio }

    var body: some View {
        Card {
            CardHeader(title: String(localized: "Seçenekler"), symbol: "slider.horizontal.3")
            SwitchRow(title: String(localized: "HDMI/DP çıkışında sesi macOS ayarlasın"),
                      subtitle: String(localized: "Kapalıysa monitörün kendi sesi DDC ile değişir."),
                      isOn: Binding(get: { useSoftwareVolume }, set: { audio.useSoftwareVolume = $0 }))
            SwitchRow(title: String(localized: "Ses tuşlarını yakala"),
                      subtitle: String(localized: "macOS'un ayarlayamadığı çıkışlarda tuşları SetupBar'a yönlendirir."),
                      isOn: Binding(get: { mediaKeysEnabled }, set: { audio.mediaKeysEnabled = $0 }))
            HStack {
                Text("Ses adımı").lineLimit(1).fixedSize()
                Spacer(minLength: 8)
                SegmentedChoice(options: AudioManager.stepChoices.map { ($0, $0 == 6.25 ? String(localized: "%6,25") : String(localized: "%\(Int($0))")) },
                                selection: volumeStep) {
                    audio.volumeStep = $0
                }
            }
            Text("Option+Shift ile çeyrek adım.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct SleepCard: View {
    @ObservedObject var sleep: SleepManager

    var body: some View {
        Card {
            CardHeader(title: String(localized: "Uyku"), symbol: "moon")
            SwitchRow(title: String(localized: "SetupBar açıkken uyumasın"),
                      subtitle: String(localized: "Mac boşta kalınca uykuya geçmez. Elle uyutmak (panelde ay düğmesi) her zaman çalışır."),
                      isOn: $sleep.preventSleep)
            SwitchRow(title: String(localized: "Ekran da açık kalsın"), isOn: $sleep.keepDisplayOn)
                .disabled(!sleep.preventSleep)
            SwitchRow(title: String(localized: "Kapak kapanınca uyumasın"),
                      subtitle: String(localized: "Kapağı kapatsan da Mac çalışmaya devam eder; indirme, müzik ve uzak bağlantı sürer. Pilde %10'a inince kendiliğinden kapanır, SetupBar'dan çıkınca da biter. Çantaya koymadan önce kapat."),
                      isOn: Binding(get: { sleep.lidAwake }, set: { sleep.setLidAwake($0) }))
                .disabled(sleep.lidBusy)
            if let error = sleep.lidError {
                Text(error).font(.callout).foregroundStyle(.orange)
            }
            Button {
                sleep.sleepNow()
            } label: {
                Label("Şimdi uyut", systemImage: "moon.fill")
            }
            .buttonStyle(.glass).tint(.primary)
        }
    }
}
