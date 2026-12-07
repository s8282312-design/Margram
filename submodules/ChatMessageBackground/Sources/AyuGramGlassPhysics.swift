import Foundation
import UIKit
import SGSimpleSettings
import AyuGramEffects

public final class AyuGramGlassPressRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    public var began: ((CGPoint) -> Bool)?
    public var moved: ((CGPoint) -> Void)?
    public var ended: (() -> Void)?

    private var tracking = false
    private var startPoint = CGPoint()

    public init() {
        super.init(target: nil, action: nil)
        self.cancelsTouchesInView = false
        self.delaysTouchesBegan = false
        self.delaysTouchesEnded = false
        self.delegate = self
    }

    private func finish() {
        if self.tracking {
            self.tracking = false
            self.ended?()
        }
    }

    override public func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard touches.count == 1, let touch = touches.first, let view = self.view, !self.tracking else {
            self.finish()
            self.state = .failed
            return
        }
        let point = touch.location(in: view)
        self.startPoint = point
        self.tracking = self.began?(point) ?? false
        if !self.tracking {
            self.state = .failed
        }
    }

    override public func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard self.tracking, let touch = touches.first, let view = self.view else {
            return
        }
        let point = touch.location(in: view)
        let distance = hypot(point.x - self.startPoint.x, point.y - self.startPoint.y)
        if abs(point.y - self.startPoint.y) > 14.0 || distance > 90.0 {
            self.finish()
            self.state = .failed
            return
        }
        self.moved?(point)
    }

    override public func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        self.finish()
        self.state = .failed
    }

    override public func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        self.finish()
        self.state = .failed
    }

    override public func reset() {
        super.reset()
        self.finish()
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }
}

public enum AyuGramGlassPhysics {
    private static let animationKey = "ayuGramGlassPhysics"

    public static var isEnabled: Bool {
        return AyuGramEffectsRuntime.settings.activeGlassPhysics && AyuGramEffectsRuntime.motionAllowed
    }

    private static func transform(for layer: CALayer, anchor: CGPoint, in view: UIView, scaleX: CGFloat, scaleY: CGFloat, offset: CGPoint) -> CATransform3D {
        let local = view.layer.convert(anchor, to: layer)
        let dx = local.x - layer.bounds.midX
        let dy = local.y - layer.bounds.midY
        var result = CATransform3DMakeTranslation(dx + offset.x, dy + offset.y, 0.0)
        result = CATransform3DScale(result, scaleX, scaleY, 1.0)
        result = CATransform3DTranslate(result, -dx, -dy, 0.0)
        return result
    }

    private static func set(_ layer: CALayer, transform: CATransform3D, animation: CAAnimation?) {
        let from = layer.presentation()?.transform ?? layer.transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = transform
        CATransaction.commit()
        if let animation = animation as? CABasicAnimation {
            animation.fromValue = NSValue(caTransform3D: from)
            animation.toValue = NSValue(caTransform3D: transform)
            layer.add(animation, forKey: AyuGramGlassPhysics.animationKey)
        } else {
            layer.removeAnimation(forKey: AyuGramGlassPhysics.animationKey)
        }
    }

    public static func press(layers: [CALayer], at point: CGPoint, in view: UIView) {
        for layer in layers {
            let target = AyuGramGlassPhysics.transform(for: layer, anchor: point, in: view, scaleX: 0.955, scaleY: 0.955, offset: CGPoint())
            let animation = CABasicAnimation(keyPath: "transform")
            animation.duration = 0.16
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            AyuGramGlassPhysics.set(layer, transform: target, animation: animation)
        }
    }

    public static func drag(layers: [CALayer], from start: CGPoint, to current: CGPoint, in view: UIView) {
        let delta = CGPoint(x: current.x - start.x, y: current.y - start.y)
        let pull = CGPoint(x: max(-10.0, min(10.0, delta.x * 0.12)), y: max(-6.0, min(6.0, delta.y * 0.12)))
        let stretchX = 1.0 + min(0.05, abs(delta.x) / 900.0)
        let stretchY = 1.0 + min(0.04, abs(delta.y) / 700.0)
        let squeezeX = stretchX / sqrt(stretchY)
        let squeezeY = stretchY / sqrt(stretchX)
        for layer in layers {
            let target = AyuGramGlassPhysics.transform(for: layer, anchor: start, in: view, scaleX: 0.965 * squeezeX, scaleY: 0.965 * squeezeY, offset: pull)
            AyuGramGlassPhysics.set(layer, transform: target, animation: nil)
        }
    }

    public static func release(layers: [CALayer]) {
        for layer in layers {
            let animation = CASpringAnimation(keyPath: "transform")
            animation.mass = 1.0
            animation.stiffness = 320.0
            animation.damping = 11.0
            animation.initialVelocity = 0.0
            animation.duration = animation.settlingDuration
            AyuGramGlassPhysics.set(layer, transform: CATransform3DIdentity, animation: animation)
        }
    }
}
