import Foundation

public enum AyuGramLegacySettingsLayout {
    private static let key = "ayu.legacySettingsLayout.v1"

    public static let isEnabled: Bool = {
        return UserDefaults.standard.bool(forKey: key)
    }()

    public static var isEnabledOnNextLaunch: Bool {
        get {
            return UserDefaults.standard.bool(forKey: key)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
        }
    }
}
