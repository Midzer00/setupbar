import Foundation

/// SetupBar used to be paid, with a trial. Older versions left the trial start, the license key and
/// its token in ~/Library/Application Support/SetupBar/license*.plist and a few `license.*`
/// preferences. Nothing reads them any more; this removes them. Safe to run on every launch.
enum LegacyLicenseCleanup {
    static func run() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("license.") {
            defaults.removeObject(forKey: key)
        }

        let fm = FileManager.default
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SetupBar", isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in files where name.hasPrefix("license") && name.hasSuffix(".plist") {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }
}
