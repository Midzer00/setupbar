import SwiftUI

@main
struct KVMHubApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() { Showcase.prepareDefaults() }

    var body: some Scene {
        MenuBarExtra {
            MenuView(
                display: Hub.shared.display,
                audio: Hub.shared.audio,
                appAudio: Hub.shared.appAudio,
                scroll: Hub.shared.scroll,
                battery: Hub.shared.battery,
                input: Hub.shared.input,
                automation: Hub.shared.automation
            )
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)

        Window("SetupBar", id: "main") {
            MainView()
        }
        .defaultSize(width: 1100, height: 780)
        .defaultLaunchBehavior(.suppressed)
        .windowToolbarStyle(.unified)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var sigterm: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `pkill` (build.sh --install) sends SIGTERM, which skips applicationWillTerminate: make it a
        // normal quit, so charge-only monitors get their picture back.
        signal(SIGTERM, SIG_IGN)
        sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigterm?.setEventHandler { NSApp.terminate(nil) }
        sigterm?.resume()
        Hub.shared.start()
        Showcase.start()
        Updater.shared.start()
    }

    /// Opening the app again (Finder, Spotlight, Dock) while it runs shows the main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NotificationCenter.default.post(name: .openMainWindow, object: nil)
        return false
    }

    /// setupbar://check-updates
    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: { $0.scheme == "setupbar" && $0.host == "check-updates" }) {
            Updater.shared.checkForUpdates()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Hub.shared.oled.deactivate()
        Hub.shared.sleep.restoreBacklight()
        Hub.shared.display.restoreSoftwareBrightness()
        Hub.shared.display.restorePictures()
    }
}

extension Notification.Name {
    static let openMainWindow = Notification.Name("KVMHub.openMainWindow")
}

/// Menu bar icon. It's the one view that is always alive, so it also owns `openWindow` for AppKit callers.
struct MenuBarLabel: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if let icon = MenuBarLabel.icon {
                Image(nsImage: icon)
            } else {
                BrandMark(size: 20)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openMainWindow)) { _ in
            openWindow(id: "main")
            NSApp.activate()
        }
    }

    /// Template image from the bundle (MenuBarIcon.png + @2x), tinted by the menu bar.
    static let icon: NSImage? = {
        guard let image = Bundle.main.image(forResource: "MenuBarIcon") else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: 22, height: 22)
        return image
    }()
}
