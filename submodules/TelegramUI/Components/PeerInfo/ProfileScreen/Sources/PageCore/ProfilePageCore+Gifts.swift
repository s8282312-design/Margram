import Foundation
import UIKit
import Display
import TelegramCore
import ProfileModel

/// The gifts' recognizer's target (a recognizer holds its target weakly; the core keeps this one).
final class ProfileGiftsGestureTarget: NSObject {
    weak var core: ProfilePageCore?
    weak var view: UIView?

    init(core: ProfilePageCore, view: UIView) {
        self.core = core
        self.view = view
    }

    @objc func gesture(_ recognizer: ProfileGiftOrbitsGestureRecognizer) {
        guard let view = self.view, let orbits = self.core?.giftOrbits else {
            return
        }
        let scale = self.core?.ayuOrbitContainerScale(orbits.frontContainer) ?? 1.0
        let invScale = scale > 0.001 ? 1.0 / scale : 1.0
        let scaledTranslation = CGSize(width: recognizer.translation.width * invScale, height: recognizer.translation.height * invScale)
        let scaledVelocity = CGSize(width: recognizer.velocity.width * invScale, height: recognizer.velocity.height * invScale)
        switch recognizer.state {
        case .began:
            let start = self.core?.ayuOrbitContainerPoint(recognizer.startPoint, from: view, container: orbits.frontContainer) ?? view.convert(recognizer.startPoint, to: orbits.frontContainer)
            orbits.beginTouch(at: start)
            orbits.moveTouch(translation: scaledTranslation)
        case .changed:
            orbits.moveTouch(translation: scaledTranslation)
        case .ended:
            orbits.endTouch(translation: scaledTranslation, velocity: scaledVelocity)
        case .cancelled, .failed:
            orbits.cancelTouch()
        default:
            break
        }
    }
}

extension ProfilePageCore {
    /// The gifts' gesture (slice 8a, F §4.2) on the host's view: a drop grabbed or the rings spun, after the edge's
    /// swipe-back and before the page's scroll; a horizontal drag on the music island seeks instead; the navigation's
    /// swipe-back keeps only its edge in the gifts' area. A move out of the profile's view (plan 1's final review, I-2).
    func wireGifts(on view: UIView) {
        let target = ProfileGiftsGestureTarget(core: self, view: view)
        self.giftsGestureTarget = target
        let giftsRecognizer = ProfileGiftOrbitsGestureRecognizer(target: target, action: #selector(ProfileGiftsGestureTarget.gesture(_:)))
        giftsRecognizer.canGrab = { [weak self, weak view] point in
            guard let self, let view, let orbits = self.giftOrbits else {
                return false
            }
            return orbits.canGrab(at: self.ayuOrbitContainerPoint(point, from: view, container: orbits.frontContainer))
        }
        giftsRecognizer.isInSpinArea = { [weak self, weak view] point in
            guard let self, let view, let orbits = self.giftOrbits else {
                return false
            }
            if let island = self.musicIslandView, !island.isHidden, island.bounds.contains(view.convert(point, to: island)) {
                return false
            }
            return orbits.isInSpinArea(self.ayuOrbitContainerPoint(point, from: view, container: orbits.frontContainer))
        }
        view.addGestureRecognizer(giftsRecognizer)
        // Declared by the page's pan (it waits for the gifts), as CoreList's contract allows.
        self.pageScroller.panGestureRecognizer.require(toFail: giftsRecognizer)
        // A horizontal drag in the gifts' area spins the rings: the navigation's swipe-back keeps only its edge there.
        view.interactiveTransitionGestureRecognizerTest = { [weak self, weak view] point in
            guard let self, let view, let orbits = self.giftOrbits else {
                return false
            }
            let local = self.ayuOrbitContainerPoint(point, from: view, container: orbits.frontContainer)
            return orbits.isInSpinArea(local) || orbits.canGrab(at: local)
        }
    }

    /// The pattern behind the avatar (as today's cover): only on a coloured page (a profile colour or a collectible), not
    /// on a media-only page; a suspicious peer's emoji status leaves it. A move out of the profile's layout (I-1).
    func updateHeaderPattern(peer: EnginePeer?, isSuspiciousPeer: Bool) {
        if var peer, case .colorful = self.snapshot?.look ?? .standard, self.snapshot?.isMediaOnly != true {
            if case let .user(user) = peer, let context = self.context {
                peer = .user(user.withUpdatedEmojiStatus(ayuProfileEffectiveEmojiStatus(user: user, accountPeerId: context.account.peerId)))
            }
            self.headerPatternSpec = ProfileHeaderPatternView.pattern(peer: peer, hidesEmojiStatus: isSuspiciousPeer)
        } else {
            self.headerPatternSpec = nil
        }
    }
}
