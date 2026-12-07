import Foundation

public struct AyuGramProfileLayoutPreset: Equatable {
    public let id: String
    public let titleKey: String
    public let fallbackTitle: String
    public let layout: [String: AyuGramProfileLayoutItem]

    public init(id: String, titleKey: String, fallbackTitle: String, layout: [String: AyuGramProfileLayoutItem]) {
        self.id = id
        self.titleKey = titleKey
        self.fallbackTitle = fallbackTitle
        self.layout = layout
    }
}

public final class AyuGramProfileDesigner {
    public static let shared = AyuGramProfileDesigner()
    public static let didChange = Notification.Name("AyuGram.ProfileDesigner.didChange")

    public static let presets: [AyuGramProfileLayoutPreset] = [
        AyuGramProfileLayoutPreset(
            id: "classic",
            titleKey: "Ayu.Designer.Preset.Classic",
            fallbackTitle: "Classic",
            layout: [:]
        ),
        AyuGramProfileLayoutPreset(
            id: "bottom_center",
            titleKey: "Ayu.Designer.Preset.BottomCenter",
            fallbackTitle: "Bottom Center",
            layout: [
                "avatar": AyuGramProfileLayoutItem(x: 0.0, y: 0.14, scale: 1.05, alpha: 1.0, hidden: false),
                "title": AyuGramProfileLayoutItem(x: 0.0, y: 0.14, scale: 1.0, alpha: 1.0, hidden: false),
                "status": AyuGramProfileLayoutItem(x: 0.0, y: 0.14, scale: 1.0, alpha: 0.9, hidden: false),
                "buttons": AyuGramProfileLayoutItem(x: 0.0, y: 0.12, scale: 0.92, alpha: 1.0, hidden: false),
                "bubbles": AyuGramProfileLayoutItem(x: 0.0, y: 0.14, scale: 1.0, alpha: 1.0, hidden: false)
            ]
        ),
        AyuGramProfileLayoutPreset(
            id: "compact",
            titleKey: "Ayu.Designer.Preset.Compact",
            fallbackTitle: "Compact",
            layout: [
                "avatar": AyuGramProfileLayoutItem(x: 0.0, y: -0.06, scale: 0.78, alpha: 1.0, hidden: false),
                "title": AyuGramProfileLayoutItem(x: 0.0, y: -0.10, scale: 0.90, alpha: 1.0, hidden: false),
                "status": AyuGramProfileLayoutItem(x: 0.0, y: -0.11, scale: 0.90, alpha: 0.9, hidden: false),
                "buttons": AyuGramProfileLayoutItem(x: 0.0, y: -0.10, scale: 0.85, alpha: 1.0, hidden: false),
                "bubbles": AyuGramProfileLayoutItem(x: 0.0, y: -0.06, scale: 0.85, alpha: 1.0, hidden: false)
            ]
        ),
        AyuGramProfileLayoutPreset(
            id: "avatar_only",
            titleKey: "Ayu.Designer.Preset.AvatarOnly",
            fallbackTitle: "Avatar Only",
            layout: [
                "avatar": AyuGramProfileLayoutItem(x: 0.0, y: 0.06, scale: 1.35, alpha: 1.0, hidden: false),
                "title": AyuGramProfileLayoutItem(x: 0.0, y: 0.0, scale: 1.0, alpha: 0.0, hidden: true),
                "status": AyuGramProfileLayoutItem(x: 0.0, y: 0.0, scale: 1.0, alpha: 0.0, hidden: true),
                "server": AyuGramProfileLayoutItem(x: 0.0, y: 0.0, scale: 1.0, alpha: 0.0, hidden: true),
                "balance": AyuGramProfileLayoutItem(x: 0.0, y: 0.0, scale: 1.0, alpha: 0.0, hidden: true),
                "music": AyuGramProfileLayoutItem(x: 0.0, y: 0.0, scale: 1.0, alpha: 0.0, hidden: true),
                "bubbles": AyuGramProfileLayoutItem(x: 0.0, y: 0.0, scale: 1.0, alpha: 0.0, hidden: true),
                "buttons": AyuGramProfileLayoutItem(x: 0.0, y: 0.06, scale: 0.85, alpha: 0.85, hidden: false)
            ]
        ),
        AyuGramProfileLayoutPreset(
            id: "gift_showcase",
            titleKey: "Ayu.Designer.Preset.GiftShowcase",
            fallbackTitle: "Gift Showcase",
            layout: [
                "avatar": AyuGramProfileLayoutItem(x: 0.0, y: 0.02, scale: 0.92, alpha: 1.0, hidden: false),
                "bubbles": AyuGramProfileLayoutItem(x: 0.0, y: 0.02, scale: 1.35, alpha: 1.0, hidden: false),
                "title": AyuGramProfileLayoutItem(x: 0.0, y: 0.10, scale: 1.0, alpha: 1.0, hidden: false),
                "status": AyuGramProfileLayoutItem(x: 0.0, y: 0.10, scale: 0.95, alpha: 0.9, hidden: false),
                "buttons": AyuGramProfileLayoutItem(x: 0.0, y: 0.10, scale: 0.90, alpha: 1.0, hidden: false)
            ]
        )
    ]

    public private(set) var activePeerId: Int64?
    public private(set) var draft: [String: AyuGramProfileLayoutItem] = [:]
    public private(set) var original: [String: AyuGramProfileLayoutItem] = [:]
    public var selected: String? {
        didSet {
            if oldValue != self.selected {
                self.notify()
            }
        }
    }

    private init() {
    }

    private func notify() {
        NotificationCenter.default.post(name: AyuGramProfileDesigner.didChange, object: nil)
    }

    public func isActive(peerId: Int64) -> Bool {
        return self.activePeerId == peerId
    }

    public func begin(peerId: Int64, layout: [String: AyuGramProfileLayoutItem]) {
        self.activePeerId = peerId
        self.draft = layout
        self.original = layout
        self.selected = nil
        self.notify()
    }

    public func end() {
        self.activePeerId = nil
        self.draft = [:]
        self.original = [:]
        self.selected = nil
        self.notify()
    }

    public var hasChanges: Bool {
        return self.draft != self.original
    }

    public func item(_ element: String) -> AyuGramProfileLayoutItem {
        return self.draft[element] ?? .identity
    }

    public func update(_ element: String, _ transform: (inout AyuGramProfileLayoutItem) -> Void) {
        var item = self.item(element)
        transform(&item)
        let normalized = AyuGramProfileLayoutItem(x: item.x, y: item.y, scale: item.scale, alpha: item.alpha, hidden: item.hidden)
        if normalized.isIdentity {
            self.draft.removeValue(forKey: element)
        } else {
            self.draft[element] = normalized
        }
        self.notify()
    }

    public func applyPreset(_ preset: AyuGramProfileLayoutPreset) {
        self.draft = preset.layout.filter { !$0.value.isIdentity }
        self.selected = nil
        self.notify()
    }

    public func applyPreset(id: String) {
        guard let preset = AyuGramProfileDesigner.presets.first(where: { $0.id == id }) else {
            return
        }
        self.applyPreset(preset)
    }

    public func markSaved() {
        self.original = self.draft
        self.notify()
    }

    public func revert() {
        self.draft = self.original
        self.selected = nil
        self.notify()
    }

    public func reset(_ element: String) {
        self.draft.removeValue(forKey: element)
        self.notify()
    }

    public func resetAll() {
        self.draft = [:]
        self.notify()
    }
}
