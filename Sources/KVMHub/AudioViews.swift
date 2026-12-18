import AppKit
import SwiftUI

/// Master volume slider; tapping the speaker toggles mute.
struct MasterVolumeSlider: View {
    @ObservedObject var audio: AudioManager
    @ObservedObject private var level: AudioLevel

    init(audio: AudioManager) {
        _audio = ObservedObject(wrappedValue: audio)
        _level = ObservedObject(wrappedValue: audio.level)
    }

    var body: some View {
        if audio.volumeSource == .none {
            Text("Bu çıkışın ses seviyesi ayarlanamıyor.")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            ValueSlider(
                title: audio.volumeSource == .ddc ? String(localized: "Ses · Monitör (DDC)") : (audio.volumeSource == .software ? String(localized: "Ses · macOS") : String(localized: "Ses")),
                symbol: audio.muted ? "speaker.slash.fill" : Hub.volumeSymbol(audio.volume),
                valueText: audio.muted ? String(localized: "Sessiz") : nil,
                value: Binding(get: { audio.muted ? 0 : audio.volume }, set: { audio.setVolume($0) }),
                onSymbolTap: { audio.setMuted(!audio.muted) }
            )
        }
        if let err = audio.softwareError {
            Text(err).font(.callout).foregroundStyle(.orange)
        }
    }
}

/// Output picker. Monitors get a speaker switch: off, the sound never stays on that monitor.
struct OutputDeviceList: View {
    @ObservedObject var audio: AudioManager

    var body: some View {
        VStack(spacing: 2) {
            ForEach(audio.outputs) { dev in
                let blocked = audio.isBlocked(dev)
                HStack(spacing: 2) {
                    SelectableRow(title: dev.name, symbol: dev.symbol, selected: dev.id == audio.defaultOutputID) {
                        // Picking a monitor whose sound is off turns it back on.
                        if blocked { audio.setBlocked(false, dev) }
                        audio.setDefaultOutput(dev)
                    }
                    .opacity(blocked ? 0.5 : 1)
                    if dev.isDisplay {
                        Button { audio.setBlocked(!blocked, dev) } label: {
                            Image(systemName: blocked ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(blocked ? Color.secondary : Color.primary)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverHint(blocked ? "Bu monitörün sesi kapalı. Açmak için tıklayın." : "Bu monitöre ses gönderme")
                    }
                }
            }
        }
    }
}

/// Microphone picker plus input gain.
struct InputControls: View {
    @ObservedObject var audio: AudioManager
    var showList = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showList {
                VStack(spacing: 2) {
                    ForEach(audio.inputs) { dev in
                        SelectableRow(title: dev.name, symbol: dev.inputSymbol, selected: dev.id == audio.defaultInputID) {
                            audio.setDefaultInput(dev)
                        }
                    }
                }
            } else {
                HStack {
                    Image(systemName: "mic.fill").foregroundStyle(.secondary).frame(width: 20)
                    Text("Mikrofon").lineLimit(1).fixedSize()
                    Spacer(minLength: 8)
                    Menu {
                        ForEach(audio.inputs) { dev in
                            Toggle(dev.name, isOn: Binding(
                                get: { dev.id == audio.defaultInputID },
                                set: { if $0 { audio.setDefaultInput(dev) } }
                            ))
                        }
                    } label: {
                        // Long device names end in "…" instead of squeezing the label.
                        Text(audio.defaultInput?.name ?? String(localized: "Yok")).font(.callout).lineLimit(1).frame(maxWidth: 160)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.glass).tint(.primary)
                    .fixedSize()
                }
            }
            if let level = audio.inputVolume {
                ValueSlider(
                    title: String(localized: "Giriş seviyesi"), symbol: "waveform",
                    value: Binding(get: { level }, set: { audio.setInputVolume($0) })
                )
            }
        }
    }
}

// MARK: - Per-app

struct AppAudioList: View {
    @ObservedObject var audio: AudioManager
    @ObservedObject var appAudio: AppAudioManager
    var collapsible = true
    @AppStorage("ui.appsExpanded") private var expanded = false
    @AppStorage("ui.appsShowAll") private var showAll = false

    private var visible: [AudioApp] {
        showAll ? appAudio.apps : appAudio.apps.filter(appAudio.isRelevant)
    }

    var body: some View {
        list
            .onAppear { appAudio.setVisible(true) }
            .onDisappear { appAudio.setVisible(false) }
    }

    @ViewBuilder
    private var list: some View {
        if collapsible {
            DisclosureGroup(isExpanded: $expanded) {
                content.padding(.top, 8)
            } label: {
                header
                    .contentShape(Rectangle())
                    // No animation: animating the height resizes the menu bar panel (and re-merges its
                    // glass) on every frame.
                    .onTapGesture {
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) { expanded.toggle() }
                    }
            }
        } else {
            content
        }
    }

    private func outputName(_ setting: AppAudioSetting) -> String {
        setting.outputUID.flatMap { uid in audio.outputs.first { $0.uid == uid }?.name } ?? String(localized: "Varsayılan")
    }

    private var header: some View {
        HStack {
            Image(systemName: "square.stack.3d.up").foregroundStyle(.secondary).frame(width: 20)
            Text("Uygulamalar")
            Spacer()
            let playing = appAudio.apps.filter(\.isPlaying).count
            if playing > 0 {
                Text("\(playing) çalıyor").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            if visible.isEmpty {
                Text("Şu an ses çalan uygulama yok.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(visible) { app in
                let setting = appAudio.setting(for: app)
                AppAudioRow(app: app, setting: setting, outputName: outputName(setting)).equatable()
            }
            Toggle("Tüm uygulamaları göster", isOn: $showAll)
                .toggleStyle(.checkbox)
                .font(.callout)
            if let err = appAudio.error {
                Text(err).font(.callout).foregroundStyle(.orange)
            }
        }
    }
}

/// One app: name, output picker and volume. Value-only (`.equatable()`), so dragging any other
/// slider doesn't re-render every row; actions go straight to the shared managers.
struct AppAudioRow: View, Equatable {
    let app: AudioApp
    let setting: AppAudioSetting
    let outputName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let icon = app.icon {
                    Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                }
                Text(app.name).lineLimit(1)
                if app.isPlaying {
                    // Static on purpose: a looping animation reads as the layout moving.
                    Image(systemName: "waveform")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                }
                Spacer()
                // A plain button that builds its menu on click: a SwiftUI Menu per row made opening
                // the list noticeably slower.
                Button { OutputMenu.show(for: app) } label: {
                    HStack(spacing: 3) {
                        Text(outputName).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
            HStack(spacing: 10) {
                MiniSlider(value: setting.volume) { Hub.shared.appAudio.setVolume($0, for: app) }
                Text("%\(Int(setting.volume.rounded()))")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
        }
    }
}

/// Per-app output menu, built when clicked.
enum OutputMenu {
    static func show(for app: AudioApp) {
        let appAudio = Hub.shared.appAudio
        let setting = appAudio.setting(for: app)
        let menu = NSMenu()
        menu.addItem(ActionItem(String(localized: "Varsayılan çıkış"), checked: setting.outputUID == nil) { appAudio.setOutput(nil, for: app) })
        menu.addItem(.separator())
        for dev in Hub.shared.audio.outputs {
            menu.addItem(ActionItem(dev.name, checked: setting.outputUID == dev.uid) { appAudio.setOutput(dev.uid, for: app) })
        }
        if !setting.isDefault {
            menu.addItem(.separator())
            menu.addItem(ActionItem(String(localized: "Sıfırla"), checked: false) { appAudio.reset(app) })
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private final class ActionItem: NSMenuItem {
        private let handler: () -> Void
        init(_ title: String, checked: Bool, handler: @escaping () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
            state = checked ? .on : .off
        }
        required init(coder: NSCoder) { fatalError() }
        @objc private func run() { handler() }
    }
}
