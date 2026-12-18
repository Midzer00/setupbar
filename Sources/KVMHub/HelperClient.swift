import Foundation
import KVMHubShared

struct HelperStatus {
    let version: Int
    let adapterEnabled: Bool
    let dischargeTarget: Int
    let error: String?
}

/// Talks to the root helper over XPC and installs/removes it with an admin prompt.
final class HelperClient {
    static let shared = HelperClient()

    private var connection: NSXPCConnection?
    /// Called on main when the connection to the helper drops; whatever was tied to it has ended.
    var onDisconnect: (() -> Void)?

    var isInstalled: Bool { FileManager.default.fileExists(atPath: HelperConstants.installPath) }

    // MARK: Calls (completions run on main)

    func status(_ completion: @escaping (HelperStatus?) -> Void) {
        guard isInstalled else { return completion(nil) }
        let fail = { DispatchQueue.main.async { completion(nil) } }
        proxy(onError: fail)?.status { version, enabled, target, error in
            DispatchQueue.main.async {
                completion(HelperStatus(version: version, adapterEnabled: enabled, dischargeTarget: target, error: error))
            }
        } ?? fail()
    }

    func startDischarge(to target: Int, _ completion: @escaping (Bool, String?) -> Void) {
        let fail = { DispatchQueue.main.async { completion(false, String(localized: "Yardımcıya bağlanılamadı")) } }
        proxy(onError: fail)?.startDischarge(to: target) { ok, error in
            DispatchQueue.main.async { completion(ok, error) }
        } ?? fail()
    }

    func stopDischarge(_ completion: @escaping (Bool) -> Void = { _ in }) {
        let fail = { DispatchQueue.main.async { completion(false) } }
        proxy(onError: fail)?.stopDischarge { ok in
            DispatchQueue.main.async { completion(ok) }
        } ?? fail()
    }

    func setLidAwake(_ on: Bool, _ completion: @escaping (Bool, String?) -> Void) {
        let fail = { DispatchQueue.main.async { completion(false, String(localized: "Yardımcıya bağlanılamadı")) } }
        proxy(onError: fail)?.setLidAwake(on) { active, error in
            DispatchQueue.main.async { completion(active, error) }
        } ?? fail()
    }

    private func proxy(onError: @escaping () -> Void) -> KVMHelperProtocol? {
        if connection == nil {
            let c = NSXPCConnection(machServiceName: HelperConstants.label, options: .privileged)
            c.remoteObjectInterface = NSXPCInterface(with: KVMHelperProtocol.self)
            c.invalidationHandler = { [weak self] in
                DispatchQueue.main.async { self?.connection = nil; self?.onDisconnect?() }
            }
            c.interruptionHandler = { [weak self] in DispatchQueue.main.async { self?.onDisconnect?() } }
            c.resume()
            connection = c
        }
        return connection?.remoteObjectProxyWithErrorHandler { _ in onError() } as? KVMHelperProtocol
    }

    // MARK: Install

    /// Copies the bundled helper to /Library and loads it. Shows the macOS admin password prompt.
    func install() throws {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LaunchServices/\(HelperConstants.label)").path
        guard FileManager.default.fileExists(atPath: bundled) else {
            throw NSError(domain: "KVMHub", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Uygulama içinde yardımcı bulunamadı")])
        }
        let plist: [String: Any] = [
            "Label": HelperConstants.label,
            "Program": HelperConstants.installPath,
            "MachServices": [HelperConstants.label: true],
            "RunAtLoad": true,
            "KeepAlive": true,
        ]
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("\(HelperConstants.label).plist")
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: tmp)

        let dst = HelperConstants.installPath, pl = HelperConstants.plistPath
        try runAsAdmin([
            "/bin/launchctl bootout system/\(HelperConstants.label) 2>/dev/null; true",
            "/bin/mkdir -p /Library/PrivilegedHelperTools",
            "/bin/cp \(q(bundled)) \(q(dst))",
            "/usr/sbin/chown root:wheel \(q(dst))",
            "/bin/chmod 755 \(q(dst))",
            // A downloaded app carries the quarantine flag; launchd won't start a quarantined daemon.
            "/usr/bin/xattr -c \(q(dst))",
            "/bin/cp \(q(tmp.path)) \(q(pl))",
            "/usr/sbin/chown root:wheel \(q(pl))",
            "/bin/chmod 644 \(q(pl))",
            "/bin/launchctl bootstrap system \(q(pl))",
        ].joined(separator: " && "))
        connection?.invalidate()
        connection = nil
    }

    func uninstall() throws {
        try runAsAdmin([
            "/bin/launchctl bootout system/\(HelperConstants.label) 2>/dev/null; true",
            "/bin/rm -f \(q(HelperConstants.installPath)) \(q(HelperConstants.plistPath))",
        ].joined(separator: " && "))
        connection?.invalidate()
        connection = nil
    }

    private func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private func runAsAdmin(_ command: String) throws {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")
        var error: NSDictionary?
        script?.executeAndReturnError(&error)
        if let error {
            let msg = error[NSAppleScript.errorMessage] as? String ?? String(localized: "Yetkilendirme başarısız")
            throw NSError(domain: "KVMHub", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }
}
