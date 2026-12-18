import Foundation

/// Tiny UserDefaults wrapper so every manager persists its settings the same way.
enum Prefs {
    private static let d = UserDefaults.standard

    static func set(_ value: Any?, _ key: String) {
        guard !Showcase.isEnabled else { return }  // screenshot runs never touch the user's settings
        d.set(value, forKey: key)
    }
    static func bool(_ key: String, default def: Bool) -> Bool { d.object(forKey: key) as? Bool ?? def }
    static func double(_ key: String, default def: Double) -> Double { d.object(forKey: key) as? Double ?? def }
    static func int(_ key: String, default def: Int) -> Int { d.object(forKey: key) as? Int ?? def }
    static func string(_ key: String) -> String? { d.string(forKey: key) }
    static func strings(_ key: String) -> [String]? { d.stringArray(forKey: key) }

    static func codable<T: Decodable>(_ key: String, as: T.Type) -> T? {
        guard let data = d.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func setCodable<T: Encodable>(_ value: T?, _ key: String) {
        guard !Showcase.isEnabled else { return }
        d.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}

extension Locale {
    /// Number formatting in the app's UI language (decimal comma in Turkish), not the system region.
    static let ui = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "tr")
}
