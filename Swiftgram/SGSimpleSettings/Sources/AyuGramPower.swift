import Foundation

public enum AyuGramPower {
    public static let didChange = Notification.Name("AyuGram.Power.didChange")
    private static let capKey = "ayuGram.power.cap60"
    private static let thermalKey = "ayuGram.power.thermalAdaptive"
    private static let backgroundKey = "ayuGram.power.backgroundPause"
    private static let heatGuardKey = "ayuGram.power.heatGuard"
    private static var capValue: Bool = UserDefaults.standard.bool(forKey: AyuGramPower.capKey)
    private static var thermalValue: Bool = AyuGramPower.load(AyuGramPower.thermalKey)
    private static var backgroundValue: Bool = AyuGramPower.load(AyuGramPower.backgroundKey)
    private static var heatGuardValue: Bool = AyuGramPower.load(AyuGramPower.heatGuardKey)

    private static func load(_ key: String) -> Bool {
        if UserDefaults.standard.object(forKey: key) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: key)
    }

    private static func store(_ value: Bool, key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: AyuGramPower.didChange, object: nil)
    }

    public static var cap60: Bool {
        get {
            return AyuGramPower.capValue
        }
        set {
            AyuGramPower.capValue = newValue
            AyuGramPower.store(newValue, key: AyuGramPower.capKey)
        }
    }

    public static var thermalAdaptive: Bool {
        get {
            return AyuGramPower.thermalValue
        }
        set {
            AyuGramPower.thermalValue = newValue
            AyuGramPower.store(newValue, key: AyuGramPower.thermalKey)
        }
    }

    public static var backgroundPause: Bool {
        get {
            return AyuGramPower.backgroundValue
        }
        set {
            AyuGramPower.backgroundValue = newValue
            AyuGramPower.store(newValue, key: AyuGramPower.backgroundKey)
            if !newValue {
                AyuGramBackgroundLean.update(isActive: false)
            }
        }
    }

    public static var heatGuard: Bool {
        get {
            return AyuGramPower.heatGuardValue
        }
        set {
            AyuGramPower.heatGuardValue = newValue
            AyuGramPower.store(newValue, key: AyuGramPower.heatGuardKey)
        }
    }
}
