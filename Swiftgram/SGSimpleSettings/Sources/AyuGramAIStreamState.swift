import Foundation

public enum AyuGramAIStreamSettings {
    private static let commandEnabledKey = "ayugram.ai.stream.commandEnabled"
    private static let commandPrefixKey = "ayugram.ai.stream.commandPrefix"
    private static let signatureKey = "ayugram.ai.stream.signature"
    private static let typingSpeedKey = "ayugram.ai.stream.typingSpeed"

    public static var chatCommandEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: self.commandEnabledKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: self.commandEnabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: self.commandEnabledKey)
            NotificationCenter.default.post(name: AyuGramSettings.didChange, object: nil)
        }
    }

    public static var chatCommandPrefix: String {
        get {
            let stored = UserDefaults.standard.string(forKey: self.commandPrefixKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stored.isEmpty ? ".ai" : stored
        }
        set {
            let cleaned = String(newValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
            UserDefaults.standard.set(cleaned.isEmpty ? ".ai" : cleaned, forKey: self.commandPrefixKey)
            NotificationCenter.default.post(name: AyuGramSettings.didChange, object: nil)
        }
    }

    public static var signatureEnabled: Bool {
        get {
            return UserDefaults.standard.bool(forKey: self.signatureKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: self.signatureKey)
            NotificationCenter.default.post(name: AyuGramSettings.didChange, object: nil)
        }
    }

    public static var typingSpeed: Int32 {
        get {
            if UserDefaults.standard.object(forKey: self.typingSpeedKey) == nil {
                return 1
            }
            let raw = Int32(UserDefaults.standard.integer(forKey: self.typingSpeedKey))
            return min(2, max(0, raw))
        }
        set {
            UserDefaults.standard.set(Int(min(2, max(0, newValue))), forKey: self.typingSpeedKey)
            NotificationCenter.default.post(name: AyuGramSettings.didChange, object: nil)
        }
    }

    public static var wordsPerBurst: Int {
        switch self.typingSpeed {
        case 0:
            return 14
        case 2:
            return 4
        default:
            return 8
        }
    }

    public static var simulatedStepInterval: TimeInterval {
        switch self.typingSpeed {
        case 0:
            return 0.35
        case 2:
            return 0.9
        default:
            return 0.55
        }
    }
}

public final class AyuGramAIStreamRegistry {
    public static let shared = AyuGramAIStreamRegistry()
    public static let didChangeNotification = Notification.Name("AyuGram.AIStream.didChange")

    private let lock = NSLock()
    private var activeCancels: [Int64: (token: Int, cancel: () -> Void)] = [:]
    private var nextToken = 0

    private init() {
    }

    @discardableResult
    public func register(peerId: Int64, cancel: @escaping () -> Void) -> Int {
        self.lock.lock()
        self.nextToken += 1
        let token = self.nextToken
        let previous = self.activeCancels[peerId]
        self.activeCancels[peerId] = (token, cancel)
        self.lock.unlock()
        previous?.cancel()
        self.notify(peerId: peerId)
        return token
    }

    public func unregister(peerId: Int64, token: Int) {
        self.lock.lock()
        var removed = false
        if let current = self.activeCancels[peerId], current.token == token {
            self.activeCancels.removeValue(forKey: peerId)
            removed = true
        }
        self.lock.unlock()
        if removed {
            self.notify(peerId: peerId)
        }
    }

    public func isStreaming(peerId: Int64) -> Bool {
        self.lock.lock()
        let active = self.activeCancels[peerId] != nil
        self.lock.unlock()
        return active
    }

    @discardableResult
    public func cancel(peerId: Int64) -> Bool {
        self.lock.lock()
        let entry = self.activeCancels.removeValue(forKey: peerId)
        self.lock.unlock()
        if let entry {
            entry.cancel()
            self.notify(peerId: peerId)
            return true
        }
        return false
    }

    private func notify(peerId: Int64) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: AyuGramAIStreamRegistry.didChangeNotification, object: nil, userInfo: ["peerId": peerId])
        }
    }
}
