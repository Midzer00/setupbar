import Foundation

/// Shared between the app and the root helper that toggles the power adapter for discharging.
public enum HelperConstants {
    public static let label = "com.midzero.kvmhub.helper"
    public static let installPath = "/Library/PrivilegedHelperTools/com.midzero.kvmhub.helper"
    public static let plistPath = "/Library/LaunchDaemons/com.midzero.kvmhub.helper.plist"
    /// Bump when the protocol or behavior changes so the app offers to reinstall.
    public static let version = 3
    /// Lid-closed awake mode turns itself off on battery at or below this percent.
    public static let lidAwakeBatteryFloor = 10
    /// The helper never lets a discharge go below this, whatever it is asked.
    public static let minimumDischargeTarget = 10
}

@objc public protocol KVMHelperProtocol {
    /// `dischargeTarget` is 0 when not discharging. `error` is set when the SMC can't control the adapter.
    func status(reply: @escaping (_ version: Int, _ adapterEnabled: Bool, _ dischargeTarget: Int, _ error: String?) -> Void)
    /// Disables the power adapter until the battery drops to `target` percent, then re-enables it.
    func startDischarge(to target: Int, reply: @escaping (_ ok: Bool, _ error: String?) -> Void)
    func stopDischarge(reply: @escaping (_ ok: Bool) -> Void)
    /// Keeps the Mac awake with the lid closed (`pmset disablesleep`). Tied to the calling
    /// connection: it ends when the app quits or crashes. `error` is set when it can't be turned on.
    func setLidAwake(_ on: Bool, reply: @escaping (_ active: Bool, _ error: String?) -> Void)
    func lidAwake(reply: @escaping (_ active: Bool) -> Void)
}
