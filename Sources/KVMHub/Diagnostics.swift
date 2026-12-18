import AppKit
import CoreGraphics

/// Display diagnostics: every reconfiguration macOS reports and every display change SetupBar makes,
/// with the display state around it, appended to ~/Library/Logs/SetupBar/diagnostics.log.
enum Diagnostics {
    static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SetupBar")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("diagnostics.log")
    }()
    private static let queue = DispatchQueue(label: "setupbar.diagnostics")
    private static let maxBytes = 4_000_000
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func log(_ message: String) {
        let line = "\(stamp.string(from: Date())) \(message)\n"
        queue.async {
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes {
                let old = url.deletingPathExtension().appendingPathExtension("old.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        }
    }

    /// One line per online display: id, identity, role, mirroring, bounds and mode.
    static func snapshot(_ title: String) {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &count)
        var lines = ["  [\(title)] \(count) display(s)"]
        for id in ids.prefix(Int(count)) {
            var parts = ["#\(id)",
                         "\(CGDisplayVendorNumber(id)):\(CGDisplayModelNumber(id)):\(CGDisplaySerialNumber(id))"]
            if CGDisplayIsBuiltin(id) != 0 { parts.append("builtin") }
            if CGDisplayIsMain(id) != 0 { parts.append("MAIN") }
            if CGDisplayIsActive(id) == 0 { parts.append("inactive") }
            if CGDisplayIsAsleep(id) != 0 { parts.append("asleep") }
            let m = CGDisplayMirrorsDisplay(id)
            if m != kCGNullDirectDisplay { parts.append("mirrors=#\(m)") }
            else if CGDisplayIsInMirrorSet(id) != 0 { parts.append("mirror-master") }
            let b = CGDisplayBounds(id)
            parts.append("bounds=\(Int(b.minX)),\(Int(b.minY)) \(Int(b.width))x\(Int(b.height))")
            if let mode = CGDisplayCopyDisplayMode(id) {
                parts.append("mode=\(mode.width)x\(mode.height)@\(mode.pixelWidth)x\(mode.pixelHeight)/\(Int(mode.refreshRate.rounded()))")
            }
            lines.append("    " + parts.joined(separator: " "))
        }
        let screens = NSScreen.screens.map { s -> String in
            let n = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let f = s.frame
            return "#\(n) \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)) x\(s.backingScaleFactor)"
        }
        lines.append("    NSScreen: " + screens.joined(separator: " | "))
        log(lines.joined(separator: "\n"))
    }

    static func describe(_ flags: CGDisplayChangeSummaryFlags) -> String {
        let names: [(CGDisplayChangeSummaryFlags, String)] = [
            (.beginConfigurationFlag, "begin"), (.movedFlag, "moved"), (.setMainFlag, "setMain"),
            (.setModeFlag, "setMode"), (.addFlag, "add"), (.removeFlag, "remove"), (.enabledFlag, "enabled"),
            (.disabledFlag, "disabled"), (.mirrorFlag, "mirror"), (.unMirrorFlag, "unMirror"),
            (.desktopShapeChangedFlag, "desktopShape"),
        ]
        let set = names.filter { flags.contains($0.0) }.map(\.1)
        return set.isEmpty ? "0x\(String(flags.rawValue, radix: 16))" : set.joined(separator: ",")
    }

    static func start() {
        let info = Bundle.main.infoDictionary
        log("==== SetupBar \(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?")) started, macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        snapshot("launch")
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { _ in
            snapshot("didChangeScreenParameters")
        }
    }
}
