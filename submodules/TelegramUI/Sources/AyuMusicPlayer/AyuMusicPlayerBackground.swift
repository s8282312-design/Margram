import Foundation
import UIKit
import CoreImage
import Display

private let ayuBackgroundQueue = DispatchQueue(label: "ayu.player.background", qos: .userInitiated)
private let ayuBackgroundContext = CIContext(options: [.useSoftwareRenderer: false])

final class AyuMusicPlayerBackground: UIView {
    private final class Layer {
        let container = CALayer()
        var blobs: [CALayer] = []
    }

    private var current: Layer?
    private let dimLayer = CALayer()
    private let fallbackLayer = CAGradientLayer()
    private var generation = 0
    private var wantsPaused = false
    private(set) var dominantColor: UIColor = UIColor(white: 0.18, alpha: 1.0)

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.clipsToBounds = true
        self.backgroundColor = UIColor(white: 0.08, alpha: 1.0)
        self.fallbackLayer.colors = [UIColor(rgb: 0x3a3a46).cgColor, UIColor(rgb: 0x16161c).cgColor]
        self.fallbackLayer.startPoint = CGPoint(x: 0.2, y: 0.0)
        self.fallbackLayer.endPoint = CGPoint(x: 0.8, y: 1.0)
        self.layer.addSublayer(self.fallbackLayer)
        self.dimLayer.backgroundColor = UIColor(white: 0.0, alpha: 0.26).cgColor
        self.layer.addSublayer(self.dimLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.fallbackLayer.frame = self.bounds
        self.dimLayer.frame = self.bounds
        if let current = self.current {
            self.layout(current)
        }
        CATransaction.commit()
    }

    private func layout(_ item: Layer) {
        let size = self.bounds.size
        item.container.frame = self.bounds
        let side = max(size.width, size.height) * 1.25
        let positions: [CGPoint] = [
            CGPoint(x: size.width * 0.18, y: size.height * 0.2),
            CGPoint(x: size.width * 0.9, y: size.height * 0.48),
            CGPoint(x: size.width * 0.3, y: size.height * 0.88),
            CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        ]
        for (index, blob) in item.blobs.enumerated() {
            let scale: CGFloat = index == 3 ? 1.35 : 0.95
            blob.bounds = CGRect(x: 0.0, y: 0.0, width: side * scale, height: side * scale)
            blob.position = positions[index % positions.count]
            blob.mask?.frame = blob.bounds
        }
    }

    func setPaused(_ paused: Bool) {
        if paused == self.wantsPaused {
            return
        }
        self.wantsPaused = paused
        if let current = self.current {
            AyuMusicPlayerBackground.apply(paused: paused, to: current.container)
        }
    }

    private static func apply(paused: Bool, to layer: CALayer) {
        let speed: Float = paused ? 0.0 : 1.0
        if (layer.speed == 0.0) == paused {
            return
        }
        if paused {
            let pausedTime = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.speed = speed
            layer.timeOffset = pausedTime
        } else {
            let pausedTime = layer.timeOffset
            layer.speed = speed
            layer.timeOffset = 0.0
            layer.beginTime = 0.0
            let interval = layer.convertTime(CACurrentMediaTime(), from: nil) - pausedTime
            layer.beginTime = interval
        }
    }

    func setImage(_ image: UIImage?, animated: Bool) {
        self.generation += 1
        let generation = self.generation
        guard let image, let cgImage = image.cgImage else {
            self.apply(images: nil, color: nil, generation: generation, animated: animated)
            return
        }
        ayuBackgroundQueue.async { [weak self] in
            let result = AyuMusicPlayerBackground.prepare(cgImage)
            DispatchQueue.main.async {
                self?.apply(images: result?.0, color: result?.1, generation: generation, animated: animated)
            }
        }
    }

    private static func prepare(_ image: CGImage) -> ([CGImage], UIColor)? {
        let side = 64
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            return nil
        }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let small = context.makeImage() else {
            return nil
        }
        var color = UIColor(white: 0.2, alpha: 1.0)
        if let data = context.data {
            let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
            var r = 0.0
            var g = 0.0
            var b = 0.0
            var weight = 0.0
            for i in stride(from: 0, to: side * side, by: 3) {
                let pb = Double(pixels[i * 4 + 0]) / 255.0
                let pg = Double(pixels[i * 4 + 1]) / 255.0
                let pr = Double(pixels[i * 4 + 2]) / 255.0
                let maxValue = max(pr, max(pg, pb))
                let minValue = min(pr, min(pg, pb))
                let w = 0.15 + (maxValue - minValue)
                r += pr * w
                g += pg * w
                b += pb * w
                weight += w
            }
            if weight > 0.0 {
                color = UIColor(red: CGFloat(r / weight), green: CGFloat(g / weight), blue: CGFloat(b / weight), alpha: 1.0)
            }
        }
        let input = CIImage(cgImage: small)
        var results: [CGImage] = []
        let crops: [CGRect] = [
            CGRect(x: 0, y: 32, width: 32, height: 32),
            CGRect(x: 32, y: 16, width: 32, height: 32),
            CGRect(x: 8, y: 0, width: 32, height: 32),
            CGRect(x: 0, y: 0, width: 64, height: 64)
        ]
        for crop in crops {
            let cropped = input.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            let saturated = cropped.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.45, kCIInputBrightnessKey: -0.02, kCIInputContrastKey: 1.05])
            let blurred = saturated.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 5.0]).cropped(to: CGRect(origin: CGPoint(), size: crop.size))
            if let output = ayuBackgroundContext.createCGImage(blurred, from: CGRect(origin: CGPoint(), size: crop.size)) {
                results.append(output)
            }
        }
        if results.count != crops.count {
            return nil
        }
        return (results, color)
    }

    private func apply(images: [CGImage]?, color: UIColor?, generation: Int, animated: Bool) {
        guard generation == self.generation else {
            return
        }
        let previous = self.current
        self.current = nil
        if let color {
            self.dominantColor = color
        } else {
            self.dominantColor = UIColor(white: 0.18, alpha: 1.0)
        }
        if let images {
            let item = Layer()
            item.container.masksToBounds = true
            let order = [3, 0, 1, 2]
            for index in order {
                let blob = CALayer()
                blob.contents = images[index]
                blob.contentsGravity = .resizeAspectFill
                blob.minificationFilter = .linear
                blob.magnificationFilter = .linear
                blob.cornerRadius = 0.0
                if index != 3 {
                    blob.opacity = 0.85
                    let mask = CAGradientLayer()
                    mask.type = .radial
                    mask.colors = [UIColor.white.cgColor, UIColor.white.withAlphaComponent(0.6).cgColor, UIColor.white.withAlphaComponent(0.0).cgColor]
                    mask.locations = [0.0, 0.45, 1.0]
                    mask.startPoint = CGPoint(x: 0.5, y: 0.5)
                    mask.endPoint = CGPoint(x: 1.0, y: 1.0)
                    blob.mask = mask
                }
                item.container.addSublayer(blob)
                item.blobs.append(blob)
            }
            let ordered = [item.blobs[1], item.blobs[2], item.blobs[3], item.blobs[0]]
            item.blobs = ordered
            self.layer.insertSublayer(item.container, above: self.fallbackLayer)
            self.current = item
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.layout(item)
            CATransaction.commit()
            self.startAnimations(item)
            if self.wantsPaused {
                AyuMusicPlayerBackground.apply(paused: true, to: item.container)
            }
            if animated {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0.0
                fade.toValue = 1.0
                fade.duration = 0.9
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                item.container.add(fade, forKey: "fade")
            }
        }
        if let previous {
            if animated {
                CATransaction.begin()
                CATransaction.setCompletionBlock {
                    previous.container.removeFromSuperlayer()
                }
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1.0
                fade.toValue = 0.0
                fade.duration = 0.9
                fade.beginTime = CACurrentMediaTime() + 0.25
                fade.fillMode = .both
                fade.isRemovedOnCompletion = false
                previous.container.add(fade, forKey: "fadeOut")
                CATransaction.commit()
            } else {
                previous.container.removeFromSuperlayer()
            }
        }
    }

    private func startAnimations(_ item: Layer) {
        let durations: [Double] = [46.0, 38.0, 54.0, 70.0]
        let directions: [Double] = [1.0, -1.0, 1.0, -1.0]
        for (index, blob) in item.blobs.enumerated() {
            let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
            rotation.fromValue = 0.0
            rotation.toValue = Double.pi * 2.0 * directions[index]
            rotation.duration = durations[index]
            rotation.repeatCount = .infinity
            rotation.isRemovedOnCompletion = false
            blob.add(rotation, forKey: "rotation")

            let drift = CABasicAnimation(keyPath: "transform.scale")
            drift.fromValue = 1.0
            drift.toValue = index == 3 ? 1.12 : 1.22
            drift.duration = durations[index] / 3.0
            drift.autoreverses = true
            drift.repeatCount = .infinity
            drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            drift.isRemovedOnCompletion = false
            blob.add(drift, forKey: "drift")
        }
    }
}
