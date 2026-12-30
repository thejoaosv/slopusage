import Foundation

extension UserDefaults {
    /// Where the settings are kept. An iPhone's widgets read them too.
    static var slopUsage: UserDefaults {
        #if os(macOS)
        .standard
        #else
        PhoneStorage.defaults
        #endif
    }

    func enumValue<T: RawRepresentable>(forKey key: String, default fallback: T) -> T where T.RawValue == String {
        string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
    }

    func bool(forKey key: String, default fallback: Bool) -> Bool {
        object(forKey: key) as? Bool ?? fallback
    }
}
