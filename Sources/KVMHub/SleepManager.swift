import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt
import CHardware
import KVMHubShared

/// Keeps the Mac from idle-sleeping while SetupBar runs (like `caffeinate -i`), optionally keeps the
/// display awake too, and puts the Mac to sleep on demand. Idle-sleep assertions don't block an
/// explicit sleep request, so "Uyut" always works.
final class SleepManager: ObservableObject {
    @Published var preventSleep: Bool {
        didSet { Prefs.set(preventSleep, "power.preventSleep"); update() }
    }
    @Published var keepDisplayOn: Bool {
        didSet { Prefs.set(keepDisplayOn, "power.keepDisplayOn"); update() }
    }

    /// Stays awake with the lid closed. Needs the root helper (`pmset disablesleep`); deliberately
    /// not saved, so it never outlives the app and a forgotten switch can't cook a Mac in a bag.
    @Published private(set) var lidAwake = false
    @Published private(set) var lidBusy = false
    @Published private(set) var lidError: String?

    private let helper = HelperClient.shared
    private var lidPort: IONotificationPortRef?
    private var lidNotifier: io_object_t = 0

    private var systemAssertion = IOPMAssertionID(0)
    private var displayAssertion = IOPMAssertionID(0)

    init() {
        preventSleep = Prefs.bool("power.preventSleep", default: true)
        keepDisplayOn = Prefs.bool("power.keepDisplayOn", default: false)
        update()
        // A previous run quit or crashed with the lid closed and the backlight at 0.
        restoreBacklight()
        // The helper ties the mode to our connection, so a dropped connection means it ended.
        helper.onDisconnect = { [weak self] in self?.lidAwake = false; self?.watchLid(false) }
    }

    deinit { release(&systemAssertion); release(&displayAssertion); watchLid(false) }

    private func update() {
        set(&systemAssertion, kIOPMAssertionTypePreventUserIdleSystemSleep, on: preventSleep)
        set(&displayAssertion, kIOPMAssertionTypePreventUserIdleDisplaySleep, on: preventSleep && keepDisplayOn)
    }

    private func set(_ id: inout IOPMAssertionID, _ type: String, on: Bool) {
        if on, id == 0 {
            IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "SetupBar is running" as CFString, &id)
        } else if !on {
            release(&id)
        }
    }

    private func release(_ id: inout IOPMAssertionID) {
        if id != 0 { IOPMAssertionRelease(id); id = 0 }
    }

    // MARK: Lid closed

    func toggleLidAwake() { setLidAwake(!lidAwake) }

    func setLidAwake(_ on: Bool) {
        guard !lidBusy else { return }
        lidError = nil
        guard on else {
            lidAwake = false
            guard helper.isInstalled else { return }
            lidBusy = true
            helper.setLidAwake(false) { [weak self] active, _ in self?.finish(active, nil) }
            return
        }
        lidBusy = true
        helper.status { [weak self] status in
            guard let self else { return }
            if let status, status.version >= HelperConstants.version {
                self.requestLidAwake()
                return
            }
            // Missing or older helper: install it (macOS asks for the admin password), then retry.
            do {
                try self.helper.install()
            } catch {
                return self.finish(false, error.localizedDescription)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.requestLidAwake() }
        }
    }

    private func requestLidAwake() {
        helper.setLidAwake(true) { [weak self] active, error in self?.finish(active, error) }
    }

    private func finish(_ active: Bool, _ error: String?) {
        lidBusy = false
        lidAwake = active
        watchLid(active)
        lidError = error.map { Bundle.main.localizedString(forKey: $0, value: $0, table: nil) }
    }

    /// With sleep disabled macOS leaves the built-in screen lit under a closed lid. Sleeping the
    /// display would lock the Mac (when a password is required right after display sleep), so the
    /// backlight is turned down to 0 instead and brought back when the lid opens.
    private func watchLid(_ on: Bool) {
        if on, lidNotifier == 0 {
            let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
            guard root != 0 else { return }
            defer { IOObjectRelease(root) }
            guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
            IONotificationPortSetDispatchQueue(port, .main)
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            let kr = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { ctx, _, type, arg in
                // kIOPMMessageClamshellStateChange; bit 0 of the argument is "lid closed".
                guard type == 0xE003_4100, let ctx else { return }
                let me = Unmanaged<SleepManager>.fromOpaque(ctx).takeUnretainedValue()
                if Int(bitPattern: arg) & 1 == 1 { me.lidClosed() } else { me.restoreBacklight() }
            }, ctx, &lidNotifier)
            if kr == KERN_SUCCESS { lidPort = port } else { IONotificationPortDestroy(port) }
        } else if !on {
            restoreBacklight()
            guard lidNotifier != 0 else { return }
            IOObjectRelease(lidNotifier)
            lidNotifier = 0
            if let lidPort { IONotificationPortDestroy(lidPort) }
            lidPort = nil
        }
    }

    /// Saved so a crash with the lid closed can't leave the screen black: restored at next launch.
    private static let savedBacklightKey = "power.lidSavedBacklight"

    private func lidClosed() {
        guard lidAwake else { return }
        dimBacklight()
        // Closing the lid can briefly re-light the panel; make sure it stays dark.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.lidAwake == true, Self.lidIsClosed() { self?.dimBacklight() }
        }
    }

    private func dimBacklight() {
        // With an external monitor macOS already turns the built-in screen off (clamshell mode).
        guard !Self.externalDisplayOnline(), let id = Self.builtinDisplay() else { return }
        var current: Float = 0
        if Prefs.double(Self.savedBacklightKey, default: -1) < 0, builtin_get_brightness(id, &current), current > 0 {
            Prefs.set(Double(current), Self.savedBacklightKey)
        }
        _ = builtin_set_brightness(id, 0)
    }

    /// Brings the backlight back after the lid opens, the mode ends or the app quits.
    func restoreBacklight() {
        let saved = Prefs.double(Self.savedBacklightKey, default: -1)
        guard saved >= 0 else { return }
        Prefs.set(nil, Self.savedBacklightKey)
        if let id = Self.builtinDisplay() { _ = builtin_set_brightness(id, Float(saved)) }
    }

    private static func builtinDisplay() -> CGDirectDisplayID? {
        onlineDisplays().first { CGDisplayIsBuiltin($0) != 0 }
    }

    private static func externalDisplayOnline() -> Bool {
        onlineDisplays().contains { CGDisplayIsBuiltin($0) == 0 }
    }

    private static func onlineDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private static func lidIsClosed() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return (IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool) ?? false
    }

    /// Sleep now (same as Apple menu → Sleep). Lid-closed mode blocks every sleep, so drop it first.
    func sleepNow() {
        if lidAwake {
            lidAwake = false
            helper.setLidAwake(false) { [weak self] active, _ in
                self?.finish(active, nil)
                if !active { self?.sleepNow() }
            }
            return
        }
        let port = IOPMFindPowerManagement(kIOMainPortDefault)
        guard port != 0 else { return }
        IOPMSleepSystem(port)
        IOServiceClose(port)
    }
}
