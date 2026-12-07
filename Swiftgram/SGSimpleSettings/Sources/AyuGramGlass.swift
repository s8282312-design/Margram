import Foundation

public enum AyuGramGlass {
    public static let didChange = Notification.Name("AyuGram.Glass.didChange")
    public static let standardOpacity: Int32 = 50
    public static let minimumOpacity: Int32 = 5
    public static let maximumOpacity: Int32 = 100

    private static let key = "ayu.glass.opacity.v1"
    private static let lock = NSLock()
    private static var cached: Int32?

    public static var opacity: Int32 {
        lock.lock()
        defer { lock.unlock() }
        if let cached {
            return cached
        }
        let stored = UserDefaults.standard.object(forKey: key) as? NSNumber
        let value = stored.map { clamp($0.int32Value) } ?? standardOpacity
        cached = value
        return value
    }

    public static var level: Double {
        return Double(opacity) / 100.0
    }

    public static var isStandard: Bool {
        return opacity == standardOpacity
    }

    public static func setOpacity(_ value: Int32) {
        let clamped = clamp(value)
        lock.lock()
        let previous = cached ?? (UserDefaults.standard.object(forKey: key) as? NSNumber).map { clamp($0.int32Value) } ?? standardOpacity
        cached = clamped
        UserDefaults.standard.set(NSNumber(value: clamped), forKey: key)
        lock.unlock()
        if previous != clamped {
            if Thread.isMainThread {
                NotificationCenter.default.post(name: didChange, object: nil)
            } else {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: didChange, object: nil)
                }
            }
        }
    }

    private static func clamp(_ value: Int32) -> Int32 {
        return min(maximumOpacity, max(minimumOpacity, value))
    }
}
