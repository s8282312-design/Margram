import UIKit
import QuartzCore

public final class AyuRippleLayer: CALayer {
    private static let layerName = "AyuRippleLayer"

    public static func trigger(in hostLayer: CALayer, at point: CGPoint, color: UIColor) {
        guard AyuAndroidUI.isEnabled else {
            return
        }
        let bounds = hostLayer.bounds
        guard bounds.width > 0.0, bounds.height > 0.0 else {
            return
        }
        let rippleLayer: AyuRippleLayer
        if let existing = hostLayer.sublayers?.first(where: { $0.name == Self.layerName }) as? AyuRippleLayer {
            rippleLayer = existing
        } else {
            rippleLayer = AyuRippleLayer()
            rippleLayer.name = Self.layerName
            rippleLayer.masksToBounds = true
            rippleLayer.zPosition = 1000.0
            hostLayer.addSublayer(rippleLayer)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rippleLayer.frame = bounds
        rippleLayer.cornerRadius = hostLayer.cornerRadius
        if #available(iOS 13.0, *) {
            rippleLayer.cornerCurve = hostLayer.cornerCurve
        }
        rippleLayer.maskedCorners = hostLayer.maskedCorners
        CATransaction.commit()
        rippleLayer.animateRipple(at: point, color: color, bounds: bounds)
    }

    public func animateRipple(at point: CGPoint, color: UIColor, bounds: CGRect) {
        let clampedX = min(max(point.x, 0.0), bounds.width)
        let clampedY = min(max(point.y, 0.0), bounds.height)
        let maxDX = max(clampedX, bounds.width - clampedX)
        let maxDY = max(clampedY, bounds.height - clampedY)
        let radius = max(12.0, hypot(maxDX, maxDY))
        let diameter = radius * 2.0

        let circle = CAShapeLayer()
        circle.bounds = CGRect(x: 0.0, y: 0.0, width: diameter, height: diameter)
        circle.position = CGPoint(x: clampedX, y: clampedY)
        circle.path = UIBezierPath(ovalIn: circle.bounds).cgPath
        circle.fillColor = color.withAlphaComponent(0.12).cgColor
        circle.opacity = 0.0
        self.addSublayer(circle)

        let duration: CFTimeInterval = 0.3
        let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.0, 0.0, 1.0)

        let group = CAAnimationGroup()
        group.duration = duration
        group.timingFunction = timing
        group.isRemovedOnCompletion = true

        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = [1.0, 1.0, 0.0]
        opacity.keyTimes = [0.0, 0.45, 1.0]

        if UIAccessibility.isReduceMotionEnabled {
            group.animations = [opacity]
        } else {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.08
            scale.toValue = 1.0
            group.animations = [scale, opacity]
        }

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak circle] in
            circle?.removeFromSuperlayer()
        }
        circle.add(group, forKey: "ayuRipple")
        CATransaction.commit()
    }
}
