import CHardware
import CryptoKit
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import KVMHubShared
import MachO
import Security

/// Root LaunchDaemon: the only part of KVMHub that writes to the SMC.
/// It owns the discharge state so the adapter is always restored, even if the app quits.
final class Helper: NSObject, KVMHelperProtocol, NSXPCListenerDelegate {
    /// Adapter-control key and its "disabled" value; newer firmware uses CHIE, older CH0I.
    private struct AdapterKey { let name: String; let disabled: UInt8 }
    private static let candidates = [AdapterKey(name: "CHIE", disabled: 0x08), AdapterKey(name: "CH0I", disabled: 0x01)]

    private let queue = DispatchQueue(label: "kvmhub.helper")
    private let smc: io_connect_t
    private let key: AdapterKey?
    private var target = 0
    /// The app connection that turned lid-closed awake mode on; nil when it's off.
    private var lidOwner: ObjectIdentifier?
    private var asleep = false
    private var timer: DispatchSourceTimer?
    private let clientRequirement = Helper.makeClientRequirement()

    override init() {
        let conn = smc_open()
        var buf = [UInt8](repeating: 0, count: 4)
        smc = conn
        key = Self.candidates.first { smc_read(conn, $0.name, &buf, 4) == 1 }
        super.init()
    }

    func start() {
        // Never leave the adapter disabled or sleep blocked from a previous run.
        queue.sync {
            _ = setAdapter(enabled: true)
            if FileManager.default.fileExists(atPath: Self.sleepMarker) { setSleepBlocked(false) }
        }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 15, repeating: 15)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    // MARK: XPC

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        // Fail closed: with no requirement nobody may drive the SMC.
        guard let clientRequirement else { return false }
        c.setCodeSigningRequirement(clientRequirement)
        c.exportedInterface = NSXPCInterface(with: KVMHelperProtocol.self)
        c.exportedObject = self
        // The app quit or crashed: never leave the Mac unable to sleep behind it.
        let id = ObjectIdentifier(c)
        c.invalidationHandler = { [weak self] in
            guard let self else { return }
            self.queue.async {
                if self.lidOwner == id { self.lidOwner = nil; self.applySleepBlock() }
            }
        }
        c.resume()
        return true
    }

    func status(reply: @escaping (Int, Bool, Int, String?) -> Void) {
        queue.async {
            reply(HelperConstants.version, self.adapterEnabled(), self.target,
                  self.key == nil ? "Bu Mac'te adaptör kontrol anahtarı bulunamadı" : nil)
        }
    }

    func startDischarge(to requested: Int, reply: @escaping (Bool, String?) -> Void) {
        queue.async {
            guard self.key != nil else { return reply(false, "Bu Mac'te adaptör kontrol anahtarı bulunamadı") }
            let t = max(requested, HelperConstants.minimumDischargeTarget)
            guard let pct = Self.batteryPercent(), pct > t else { return reply(false, "Pil zaten hedefin altında") }
            guard Self.externalPowerConnected() else { return reply(false, "Deşarj için adaptör takılı olmalı") }
            self.target = t
            let ok = self.setAdapter(enabled: false)
            // With the adapter disabled macOS thinks it's on battery and clamshell-sleeps;
            // keep the Mac awake for the duration.
            if !ok { self.target = 0 }
            self.applySleepBlock()
            reply(ok, ok ? nil : "SMC yazılamadı")
        }
    }

    func stopDischarge(reply: @escaping (Bool) -> Void) {
        queue.async {
            self.endDischarge()
            reply(self.adapterEnabled())
        }
    }

    // MARK: Lid-closed awake

    func setLidAwake(_ on: Bool, reply: @escaping (Bool, String?) -> Void) {
        // Only valid inside the XPC call, not on our queue.
        let caller = NSXPCConnection.current().map(ObjectIdentifier.init)
        queue.async {
            if on {
                guard self.setPowerSetting != nil else { return reply(false, "Bu macOS sürümünde uyku ayarı değiştirilemiyor") }
                if !Self.externalPowerConnected(), let pct = Self.batteryPercent(), pct <= HelperConstants.lidAwakeBatteryFloor {
                    return reply(false, "Pil çok düşük")
                }
                self.lidOwner = caller
            } else {
                self.lidOwner = nil
            }
            self.applySleepBlock()
            reply(self.lidOwner != nil, nil)
        }
    }

    func lidAwake(reply: @escaping (Bool) -> Void) {
        queue.async { reply(self.lidOwner != nil) }
    }

    // MARK: Discharge loop

    private func tick() {
        guard !asleep else { return }
        // On battery, give the Mac back its sleep before the battery runs flat in a bag.
        if lidOwner != nil, !Self.externalPowerConnected(),
           let pct = Self.batteryPercent(), pct <= HelperConstants.lidAwakeBatteryFloor {
            lidOwner = nil
            applySleepBlock()
        }
        if target > 0 {
            // Unplugged: stop, so a closed MacBook in a bag is never kept awake.
            if Self.externalPowerConnected(), let pct = Self.batteryPercent(), pct > target {
                // Re-assert in case something else re-enabled it.
                if adapterEnabled() { setAdapter(enabled: false) }
                return
            }
            endDischarge()
        }
        if !adapterEnabled() { setAdapter(enabled: true) }
    }

    private func endDischarge() {
        target = 0
        setAdapter(enabled: true)
        applySleepBlock()
    }

    // MARK: Sleep blocking

    /// Exists while we hold SleepDisabled, so a crash or reboot can undo it (the setting itself persists).
    private static let sleepMarker = "/Library/Application Support/com.midzero.kvmhub.helper/sleep-disabled"

    private typealias SetPowerSettingFn = @convention(c) (CFString, CFTypeRef) -> IOReturn
    private let setPowerSetting: SetPowerSettingFn? = dlsym(dlopen(nil, RTLD_NOW), "IOPMSetSystemPowerSetting")
        .map { unsafeBitCast($0, to: SetPowerSettingFn.self) }

    /// Sleep stays blocked while a discharge runs or lid-closed awake mode is on.
    private func applySleepBlock() {
        setSleepBlocked(target > 0 || lidOwner != nil)
    }

    /// Equivalent of `pmset disablesleep 1/0`.
    private func setSleepBlocked(_ blocked: Bool) {
        let marked = FileManager.default.fileExists(atPath: Self.sleepMarker)
        guard blocked != marked else { return }
        _ = setPowerSetting?("SleepDisabled" as CFString, blocked ? kCFBooleanTrue : kCFBooleanFalse)
        if blocked {
            try? FileManager.default.createDirectory(
                atPath: (Self.sleepMarker as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: Self.sleepMarker, contents: nil)
        } else {
            try? FileManager.default.removeItem(atPath: Self.sleepMarker)
        }
    }

    static func externalPowerConnected() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "ExternalConnected" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        return (value as? Bool) ?? false
    }

    /// Discharging continues in sleep with nothing to stop it, so restore power before sleeping.
    fileprivate func willSleep() {
        queue.sync {
            asleep = true
            setAdapter(enabled: true)
        }
    }

    fileprivate func didWake() {
        queue.async {
            self.asleep = false
            self.tick()
        }
    }

    fileprivate func shutdown() {
        queue.sync {
            lidOwner = nil
            endDischarge()
        }
    }

    // MARK: SMC

    private func adapterEnabled() -> Bool {
        guard let key else { return true }
        var b: UInt8 = 0
        return smc_read(smc, key.name, &b, 1) != 1 || b != key.disabled
    }

    @discardableResult
    private func setAdapter(enabled: Bool) -> Bool {
        guard let key else { return false }
        var value: UInt8 = enabled ? 0x00 : key.disabled
        return smc_write(smc, key.name, &value, 1)
    }

    static func batteryPercent() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for ps in list {
            if let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
               d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType {
                return d[kIOPSCurrentCapacityKey] as? Int
            }
        }
        return nil
    }

    // MARK: Client validation

    /// Which clients may connect, or nil to refuse them all.
    ///
    /// Certificate-signed helper (official builds, and self-built copies signed with their own identity):
    /// only the app with our identifier signed with the very same leaf certificate. Nothing can loosen
    /// this, so an official helper never accepts an ad-hoc, unsigned or differently signed client.
    ///
    /// Ad-hoc helper (built without a certificate): there is no signature to pin, so it accepts the
    /// requirement named at build time (build.sh: SETUPBAR_HELPER_REQUIREMENT, linked into the
    /// __TEXT,__sb_clientreq section) and otherwise refuses everyone.
    private static func makeClientRequirement() -> String? {
        let base = #"identifier "com.midzero.kvmhub""#
        if let leaf = ownLeafCertificate() {
            let hash = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data)
            return base + " and certificate leaf = H\"" + hash.map { String(format: "%02x", $0) }.joined() + "\""
        }
        guard let custom = buildTimeRequirement() else { return nil }
        var req: SecRequirement?
        guard SecRequirementCreateWithString(custom as CFString, [], &req) == errSecSuccess else { return nil }
        return custom
    }

    private static func ownLeafCertificate() -> SecCertificate? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return ((info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
    }

    private static func buildTimeRequirement() -> String? {
        var size: UInt = 0
        let header = UnsafeRawPointer(#dsohandle).assumingMemoryBound(to: mach_header_64.self)
        guard let bytes = getsectiondata(header, "__TEXT", "__sb_clientreq", &size), size > 0 else { return nil }
        let text = String(decoding: UnsafeBufferPointer(start: bytes, count: Int(size)), as: UTF8.self)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        return text.isEmpty ? nil : text
    }
}

// MARK: - Power notifications

private let kMsgCanSystemSleep: UInt32 = 0xE000_0270
private let kMsgSystemWillSleep: UInt32 = 0xE000_0280
private let kMsgSystemHasPoweredOn: UInt32 = 0xE000_0300

private let helper = Helper()
private var rootPort: io_connect_t = 0

private func powerCallback(_: UnsafeMutableRawPointer?, _: io_service_t, type: UInt32, arg: UnsafeMutableRawPointer?) {
    switch type {
    case kMsgCanSystemSleep:
        IOAllowPowerChange(rootPort, Int(bitPattern: arg))
    case kMsgSystemWillSleep:
        helper.willSleep()
        IOAllowPowerChange(rootPort, Int(bitPattern: arg))
    case kMsgSystemHasPoweredOn:
        helper.didWake()
    default:
        break
    }
}

var notifyPort: IONotificationPortRef?
var notifier: io_object_t = 0
rootPort = IORegisterForSystemPower(nil, &notifyPort, powerCallback, &notifier)
if let notifyPort {
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(notifyPort).takeUnretainedValue(), .defaultMode)
}

signal(SIGTERM, SIG_IGN)
let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termSource.setEventHandler {
    helper.shutdown()
    exit(0)
}
termSource.resume()

helper.start()
let listener = NSXPCListener(machServiceName: HelperConstants.label)
listener.delegate = helper
listener.resume()
RunLoop.main.run()
