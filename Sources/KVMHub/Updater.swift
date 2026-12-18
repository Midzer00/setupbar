import Sparkle
import SwiftUI

/// Automatic updates through Sparkle. The feed (https://setupbar.com/appcast.xml) and the update
/// signing key come from Info.plist (build.sh); updates are EdDSA-signed by tools/make_dmg.sh.
final class Updater: NSObject, ObservableObject, SPUStandardUserDriverDelegate {
    static let shared = Updater()

    @Published private(set) var canCheck = false
    private var controller: SPUStandardUpdaterController!

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: !Showcase.isEnabled, updaterDelegate: nil, userDriverDelegate: self)
        controller.updater.publisher(for: \.canCheckForUpdates).receive(on: DispatchQueue.main).assign(to: &$canCheck)
    }

    func start() { _ = controller }

    func checkForUpdates() {
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    var automaticallyChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue; objectWillChange.send() }
    }

    // A menu bar app has no Dock icon to bounce: show scheduled update alerts without stealing focus.
    var supportsGentleScheduledUpdateReminders: Bool { true }
}

/// Ayarlar → Genel: version, update check and the automatic-check switch.
struct UpdatesCard: View {
    @ObservedObject var updater = Updater.shared

    var body: some View {
        Card {
            CardHeader(title: String(localized: "Güncellemeler"), symbol: "arrow.down.circle")
            SwitchRow(title: String(localized: "Güncellemeleri otomatik denetle"),
                      subtitle: String(localized: "Günde bir kez bakar; yeni sürüm varsa kurmadan önce sorar."),
                      isOn: Binding(get: { updater.automaticallyChecks }, set: { updater.automaticallyChecks = $0 }))
            HStack {
                Text("Sürüm \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Güncellemeleri Denetle") { updater.checkForUpdates() }
                    .pillButton()
                    .disabled(!updater.canCheck)
            }
        }
    }
}
