import Foundation
import UIKit
import AsyncDisplayKit

private final class SwitchNodeViewLayer: CALayer {
    override func setNeedsDisplay() {
    }
}

private final class SwitchNodeView: UISwitch {
    override class var layerClass: AnyClass {
        if #available(iOS 26.0, *) {
            return super.layerClass
        } else {
            return SwitchNodeViewLayer.self
        }
    }
}

private final class AyuMaterialSwitchView: UIControl {
    private let trackView = UIView()
    private let thumbView = UIView()
    var isOn: Bool = false
    var onTintColorValue: UIColor = UIColor(rgb: 0x42d451) {
        didSet {
            self.updateAppearance(animated: false)
        }
    }
    var offFrameColorValue: UIColor = UIColor(rgb: 0xe0e0e0) {
        didSet {
            self.updateAppearance(animated: false)
        }
    }
    var thumbColorValue: UIColor = .white {
        didSet {
            self.updateAppearance(animated: false)
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.trackView.isUserInteractionEnabled = false
        self.trackView.layer.cornerRadius = 16.0
        self.addSubview(self.trackView)

        self.thumbView.isUserInteractionEnabled = false
        self.addSubview(self.thumbView)

        self.addTarget(self, action: #selector(self.tapped), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func tapped() {
        self.setOn(!self.isOn, animated: true)
        self.sendActions(for: .valueChanged)
    }

    func setOn(_ value: Bool, animated: Bool) {
        self.isOn = value
        self.updateAppearance(animated: animated)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let trackSize = CGSize(width: 52.0, height: 32.0)
        let origin = CGPoint(x: floor((self.bounds.width - trackSize.width) * 0.5), y: floor((self.bounds.height - trackSize.height) * 0.5))
        self.trackView.frame = CGRect(origin: origin, size: trackSize)
        self.trackView.layer.cornerRadius = 16.0
        self.updateAppearance(animated: false)
    }

    private func updateAppearance(animated: Bool) {
        let thumbDiameter: CGFloat = self.isOn ? 24.0 : 16.0
        let trackFrame = self.trackView.frame
        let thumbX: CGFloat = self.isOn ? (trackFrame.maxX - 4.0 - thumbDiameter) : (trackFrame.minX + 8.0)
        let thumbY: CGFloat = trackFrame.minY + floor((trackFrame.height - thumbDiameter) * 0.5)
        let apply = {
            self.trackView.backgroundColor = self.isOn ? self.onTintColorValue : self.offFrameColorValue.withAlphaComponent(0.25)
            self.trackView.layer.borderWidth = self.isOn ? 0.0 : 2.0
            self.trackView.layer.borderColor = self.offFrameColorValue.cgColor
            self.thumbView.frame = CGRect(x: thumbX, y: thumbY, width: thumbDiameter, height: thumbDiameter)
            self.thumbView.layer.cornerRadius = thumbDiameter * 0.5
            self.thumbView.backgroundColor = self.isOn ? self.thumbColorValue : self.offFrameColorValue
        }
        if animated {
            UIView.animate(withDuration: 0.22, delay: 0.0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.4, options: [.beginFromCurrentState, .allowUserInteraction], animations: apply)
        } else {
            apply()
        }
    }
}

open class SwitchNode: ASDisplayNode {
    public var valueUpdated: ((Bool) -> Void)?
    
    public var frameColor = UIColor(rgb: 0xe0e0e0) {
        didSet {
            if self.isNodeLoaded {
                if oldValue != self.frameColor {
                    if let material = self.view as? AyuMaterialSwitchView {
                        material.offFrameColorValue = self.frameColor
                    } else if let sw = self.view as? UISwitch {
                        sw.tintColor = self.frameColor
                    }
                }
            }
        }
    }
    public var handleColor = UIColor(rgb: 0xffffff) {
        didSet {
            if self.isNodeLoaded {
                if let material = self.view as? AyuMaterialSwitchView {
                    material.thumbColorValue = self.handleColor
                }
            }
        }
    }
    public var contentColor = UIColor(rgb: 0x42d451) {
        didSet {
            if self.isNodeLoaded {
                if oldValue != self.contentColor {
                    if let material = self.view as? AyuMaterialSwitchView {
                        material.onTintColorValue = self.contentColor
                    } else if let sw = self.view as? UISwitch {
                        sw.onTintColor = self.contentColor
                    }
                }
            }
        }
    }
    
    private var _isOn: Bool = false
    public var isOn: Bool {
        get {
            return self._isOn
        } set(value) {
            if (value != self._isOn) {
                self._isOn = value
                if self.isNodeLoaded {
                    if let material = self.view as? AyuMaterialSwitchView {
                        material.setOn(value, animated: false)
                    } else if let sw = self.view as? UISwitch {
                        sw.setOn(value, animated: false)
                    }
                }
            }
        }
    }
    
    override public init() {
        super.init()
        
        self.setViewBlock({
            if AyuAndroidUI.isEnabled {
                return AyuMaterialSwitchView()
            }
            return SwitchNodeView()
        })
    }
    
    override open func didLoad() {
        super.didLoad()
        
        self.view.isAccessibilityElement = false
        
        if let material = self.view as? AyuMaterialSwitchView {
            material.backgroundColor = self.backgroundColor
            material.offFrameColorValue = self.frameColor
            material.onTintColorValue = self.contentColor
            material.thumbColorValue = self.handleColor
            material.setOn(self._isOn, animated: false)
            material.addTarget(self, action: #selector(materialSwitchValueChanged(_:)), for: .valueChanged)
        } else if let sw = self.view as? UISwitch {
            sw.backgroundColor = self.backgroundColor
            sw.tintColor = self.frameColor
            sw.onTintColor = self.contentColor
            sw.setOn(self._isOn, animated: false)
            sw.addTarget(self, action: #selector(switchValueChanged(_:)), for: .valueChanged)
        }
    }
    
    public func setOn(_ value: Bool, animated: Bool) {
        self._isOn = value
        if self.isNodeLoaded {
            if let material = self.view as? AyuMaterialSwitchView {
                material.setOn(value, animated: animated)
            } else if let sw = self.view as? UISwitch {
                sw.setOn(value, animated: animated)
            }
        }
    }
    
    override open func calculateSizeThatFits(_ constrainedSize: CGSize) -> CGSize {
        if AyuAndroidUI.isEnabled {
            return CGSize(width: 52.0, height: 32.0)
        }
        if #available(iOS 26.0, *) {
            return CGSize(width: 63.0, height: 28.0)
        } else {
            return CGSize(width: 51.0, height: 31.0)
        }
    }
    
    @objc func switchValueChanged(_ view: UISwitch) {
        self._isOn = view.isOn
        self.valueUpdated?(view.isOn)
    }

    @objc private func materialSwitchValueChanged(_ view: AyuMaterialSwitchView) {
        self._isOn = view.isOn
        self.valueUpdated?(view.isOn)
    }
}
