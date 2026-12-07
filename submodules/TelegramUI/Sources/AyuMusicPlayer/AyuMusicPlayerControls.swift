import Foundation
import UIKit
import AVFoundation
import MediaPlayer

func ayuFormatPlayerTime(_ value: Double) -> String {
    let total = max(0, Int(value.isFinite ? value.rounded(.down) : 0.0))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let seconds = total % 60
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    return String(format: "%d:%02d", minutes, seconds)
}

final class AyuPlayerCapsuleSlider: UIView {
    private let track = UIView()
    private let fill = UIView()
    private(set) var value: CGFloat = 0.0
    private(set) var isTracking = false
    private var trackingStartValue: CGFloat = 0.0
    private var trackingStartX: CGFloat = 0.0
    private let normalHeight: CGFloat
    private let expandedHeight: CGFloat
    var fineScrubbing = false
    var valueChanged: ((CGFloat) -> Void)?
    var trackingChanged: ((Bool) -> Void)?
    var expansionChanged: ((Bool) -> Void)?

    init(normalHeight: CGFloat, expandedHeight: CGFloat) {
        self.normalHeight = normalHeight
        self.expandedHeight = expandedHeight
        super.init(frame: CGRect())
        self.track.backgroundColor = UIColor(white: 1.0, alpha: 0.22)
        self.track.clipsToBounds = true
        self.track.isUserInteractionEnabled = false
        self.fill.backgroundColor = UIColor(white: 1.0, alpha: 0.62)
        self.fill.isUserInteractionEnabled = false
        self.track.addSubview(self.fill)
        self.addSubview(self.track)
        let pan = UILongPressGestureRecognizer(target: self, action: #selector(self.handlePress(_:)))
        pan.minimumPressDuration = 0.0
        pan.cancelsTouchesInView = false
        self.addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var trackFrame: CGRect {
        return self.track.frame
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if self.track.layer.animationKeys()?.isEmpty ?? true {
            self.layoutTrack()
        }
    }

    private func layoutTrack() {
        let height = self.isTracking ? self.expandedHeight : self.normalHeight
        let inset: CGFloat = self.isTracking ? -6.0 : 0.0
        let frame = CGRect(x: inset, y: (self.bounds.height - height) / 2.0, width: self.bounds.width - inset * 2.0, height: height)
        self.track.frame = frame
        self.track.layer.cornerRadius = height / 2.0
        self.fill.frame = CGRect(x: 0.0, y: 0.0, width: frame.width * self.value, height: height)
    }

    func setValue(_ value: CGFloat) {
        if self.isTracking {
            return
        }
        let clamped = max(0.0, min(1.0, value.isFinite ? value : 0.0))
        if abs(clamped - self.value) < 0.0005 {
            return
        }
        self.value = clamped
        self.fill.frame = CGRect(x: 0.0, y: 0.0, width: self.track.bounds.width * clamped, height: self.track.bounds.height)
    }

    private func setTracking(_ tracking: Bool) {
        if self.isTracking == tracking {
            return
        }
        self.isTracking = tracking
        self.trackingChanged?(tracking)
        self.expansionChanged?(tracking)
        UIView.animate(withDuration: 0.42, delay: 0.0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0.0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            self.layoutTrack()
            self.fill.backgroundColor = UIColor(white: 1.0, alpha: tracking ? 0.95 : 0.62)
            self.track.backgroundColor = UIColor(white: 1.0, alpha: tracking ? 0.28 : 0.22)
        })
    }

    @objc private func handlePress(_ recognizer: UILongPressGestureRecognizer) {
        let location = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            self.trackingStartValue = self.value
            self.trackingStartX = location.x
            self.setTracking(true)
        case .changed:
            let width = max(1.0, self.track.bounds.width)
            var delta = (location.x - self.trackingStartX) / width
            if self.fineScrubbing {
                let vertical = abs(location.y - self.bounds.height / 2.0)
                if vertical > 120.0 {
                    delta *= 0.25
                } else if vertical > 60.0 {
                    delta *= 0.5
                }
            }
            let newValue = max(0.0, min(1.0, self.trackingStartValue + delta))
            if newValue != self.value {
                self.value = newValue
                self.fill.frame = CGRect(x: 0.0, y: 0.0, width: self.track.bounds.width * newValue, height: self.track.bounds.height)
                if (newValue == 0.0 || newValue == 1.0) {
                    UISelectionFeedbackGenerator().selectionChanged()
                }
                self.valueChanged?(newValue)
            }
        case .ended, .cancelled, .failed:
            self.setTracking(false)
        default:
            break
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        return self.bounds.insetBy(dx: -10.0, dy: -14.0).contains(point)
    }
}

final class AyuPlayerScrubber: UIView {
    let slider = AyuPlayerCapsuleSlider(normalHeight: 7.0, expandedHeight: 11.0)
    private let elapsedLabel = UILabel()
    private let remainingLabel = UILabel()
    private let badge = UIView()
    private let badgeIcon = UIImageView()
    private let badgeLabel = UILabel()
    private var duration: Double = 0.0
    private var position: Double = 0.0
    private var lastElapsed = ""
    private var lastRemaining = ""
    var seek: ((Double) -> Void)?
    var scrubbingChanged: ((Bool) -> Void)?
    var isLossless = false {
        didSet {
            if oldValue != self.isLossless {
                self.badge.isHidden = !self.isLossless
                self.setNeedsLayout()
            }
        }
    }

    init(losslessText: String) {
        super.init(frame: CGRect())
        for label in [self.elapsedLabel, self.remainingLabel] {
            label.font = UIFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .semibold)
            label.textColor = UIColor(white: 1.0, alpha: 0.5)
            self.addSubview(label)
        }
        self.remainingLabel.textAlignment = .right
        self.badge.isHidden = true
        self.badge.isUserInteractionEnabled = false
        self.badge.backgroundColor = UIColor(white: 1.0, alpha: 0.16)
        self.badge.layer.cornerRadius = 5.0
        let config = UIImage.SymbolConfiguration(pointSize: 9.0, weight: .bold)
        self.badgeIcon.image = UIImage(systemName: "waveform", withConfiguration: config)
        self.badgeIcon.tintColor = UIColor(white: 1.0, alpha: 0.72)
        self.badgeLabel.text = losslessText
        self.badgeLabel.font = UIFont.systemFont(ofSize: 10.0, weight: .bold)
        self.badgeLabel.textColor = UIColor(white: 1.0, alpha: 0.72)
        self.badge.addSubview(self.badgeIcon)
        self.badge.addSubview(self.badgeLabel)
        self.addSubview(self.badge)
        self.addSubview(self.slider)
        self.slider.valueChanged = { [weak self] value in
            guard let self else {
                return
            }
            self.updateLabels(position: Double(value) * self.duration)
        }
        self.slider.trackingChanged = { [weak self] tracking in
            guard let self else {
                return
            }
            self.scrubbingChanged?(tracking)
            UIView.animate(withDuration: 0.25, animations: {
                let color = UIColor(white: 1.0, alpha: tracking ? 0.9 : 0.5)
                self.elapsedLabel.textColor = color
                self.remainingLabel.textColor = color
                self.setNeedsLayout()
                self.layoutIfNeeded()
            })
            if !tracking, self.duration > 0.0 {
                let target = Double(self.slider.value) * self.duration
                self.position = target
                self.seek?(target)
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static let height: CGFloat = 46.0

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = self.bounds.width
        self.slider.frame = CGRect(x: 0.0, y: 0.0, width: width, height: 20.0)
        let labelY: CGFloat = self.slider.isTracking ? 24.0 : 21.0
        self.elapsedLabel.frame = CGRect(x: 0.0, y: labelY, width: 90.0, height: 16.0)
        self.remainingLabel.frame = CGRect(x: width - 90.0, y: labelY, width: 90.0, height: 16.0)
        self.badgeLabel.sizeToFit()
        let badgeWidth = 4.0 + 11.0 + 3.0 + self.badgeLabel.bounds.width + 6.0
        self.badge.frame = CGRect(x: floor((width - badgeWidth) / 2.0), y: labelY - 1.0, width: badgeWidth, height: 18.0)
        self.badgeIcon.frame = CGRect(x: 5.0, y: 3.5, width: 11.0, height: 11.0)
        self.badgeIcon.contentMode = .scaleAspectFit
        self.badgeLabel.frame = CGRect(x: 19.0, y: floor((18.0 - self.badgeLabel.bounds.height) / 2.0), width: self.badgeLabel.bounds.width, height: self.badgeLabel.bounds.height)
    }

    var isScrubbing: Bool {
        return self.slider.isTracking
    }

    var scrubbingPosition: Double? {
        if self.slider.isTracking {
            return Double(self.slider.value) * self.duration
        }
        return nil
    }

    func update(position: Double, duration: Double) {
        self.duration = duration
        if self.slider.isTracking {
            return
        }
        self.position = position
        self.slider.setValue(duration > 0.0 ? CGFloat(position / duration) : 0.0)
        self.updateLabels(position: position)
    }

    private func updateLabels(position: Double) {
        let elapsed = ayuFormatPlayerTime(position)
        let remaining = "-" + ayuFormatPlayerTime(max(0.0, self.duration - position.rounded(.down)))
        if elapsed != self.lastElapsed {
            self.lastElapsed = elapsed
            self.elapsedLabel.text = elapsed
        }
        if remaining != self.lastRemaining {
            self.lastRemaining = remaining
            self.remainingLabel.text = remaining
        }
    }
}

final class AyuPlayerVolumeView: UIView {
    let slider = AyuPlayerCapsuleSlider(normalHeight: 7.0, expandedHeight: 11.0)
    private let minIcon = UIImageView()
    private let maxIcon = UIImageView()
    private let systemVolume = MPVolumeView(frame: CGRect(x: -1000.0, y: -1000.0, width: 100.0, height: 40.0))
    private var observation: NSKeyValueObservation?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let config = UIImage.SymbolConfiguration(pointSize: 12.0, weight: .semibold)
        self.minIcon.image = UIImage(systemName: "speaker.fill", withConfiguration: config)
        self.maxIcon.image = UIImage(systemName: "speaker.wave.3.fill", withConfiguration: config)
        for icon in [self.minIcon, self.maxIcon] {
            icon.tintColor = UIColor(white: 1.0, alpha: 0.5)
            icon.contentMode = .center
            self.addSubview(icon)
        }
        self.systemVolume.alpha = 0.011
        self.systemVolume.isUserInteractionEnabled = false
        self.addSubview(self.systemVolume)
        self.addSubview(self.slider)
        self.slider.setValue(CGFloat(AVAudioSession.sharedInstance().outputVolume))
        self.slider.valueChanged = { [weak self] value in
            self?.setSystemVolume(Float(value))
        }
        self.slider.expansionChanged = { [weak self] expanded in
            guard let self else {
                return
            }
            UIView.animate(withDuration: 0.3, animations: {
                let color = UIColor(white: 1.0, alpha: expanded ? 0.9 : 0.5)
                self.minIcon.tintColor = color
                self.maxIcon.tintColor = color
                self.minIcon.transform = expanded ? CGAffineTransform(translationX: -4.0, y: 0.0) : .identity
                self.maxIcon.transform = expanded ? CGAffineTransform(translationX: 4.0, y: 0.0) : .identity
            })
        }
        self.observation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] session, _ in
            let volume = session.outputVolume
            DispatchQueue.main.async {
                self?.slider.setValue(CGFloat(volume))
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.observation?.invalidate()
    }

    private func setSystemVolume(_ value: Float) {
        for view in self.systemVolume.subviews {
            if let slider = view as? UISlider {
                slider.setValue(value, animated: false)
                slider.sendActions(for: .valueChanged)
                break
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = self.bounds.width
        let height = self.bounds.height
        self.minIcon.frame = CGRect(x: 0.0, y: 0.0, width: 20.0, height: height)
        self.maxIcon.frame = CGRect(x: width - 24.0, y: 0.0, width: 24.0, height: height)
        self.slider.frame = CGRect(x: 32.0, y: 0.0, width: width - 68.0, height: height)
    }
}

final class AyuPlayerIconButton: UIControl {
    private let highlight = UIView()
    let imageView = UIImageView()
    private let pointSize: CGFloat
    private let weight: UIImage.SymbolWeight
    private var symbol: String = ""
    var highlightInset: CGFloat = -12.0
    var action: (() -> Void)?
    var isOn = false {
        didSet {
            if oldValue != self.isOn {
                UIView.animate(withDuration: 0.25, delay: 0.0, options: [.beginFromCurrentState], animations: {
                    self.applyHighlight()
                })
            }
        }
    }

    private func applyHighlight() {
        let visible = self.isHighlighted || self.isOn
        self.highlight.alpha = visible ? 1.0 : 0.0
        self.highlight.backgroundColor = UIColor(white: 1.0, alpha: self.isOn ? (self.isHighlighted ? 0.3 : 0.22) : 0.16)
        self.highlight.transform = visible ? .identity : CGAffineTransform(scaleX: 0.8, y: 0.8)
    }

    init(symbol: String, pointSize: CGFloat, weight: UIImage.SymbolWeight = .regular, tint: UIColor = .white) {
        self.pointSize = pointSize
        self.weight = weight
        super.init(frame: CGRect())
        self.highlight.backgroundColor = UIColor(white: 1.0, alpha: 0.16)
        self.highlight.alpha = 0.0
        self.highlight.isUserInteractionEnabled = false
        self.addSubview(self.highlight)
        self.imageView.contentMode = .center
        self.imageView.tintColor = tint
        self.imageView.isUserInteractionEnabled = false
        self.addSubview(self.imageView)
        self.setSymbol(symbol, animated: false)
        self.addTarget(self, action: #selector(self.pressed), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSymbol(_ symbol: String, animated: Bool) {
        if symbol == self.symbol {
            return
        }
        self.symbol = symbol
        let config = UIImage.SymbolConfiguration(pointSize: self.pointSize, weight: self.weight)
        let image = UIImage(systemName: symbol, withConfiguration: config)
        if animated {
            let snapshot = UIImageView(image: self.imageView.image)
            snapshot.tintColor = self.imageView.tintColor
            snapshot.contentMode = .center
            snapshot.frame = self.imageView.frame
            self.insertSubview(snapshot, aboveSubview: self.imageView)
            self.imageView.image = image
            self.imageView.alpha = 0.0
            self.imageView.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
            UIView.animate(withDuration: 0.32, delay: 0.0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0.0, options: [.beginFromCurrentState], animations: {
                self.imageView.alpha = 1.0
                self.imageView.transform = .identity
                snapshot.alpha = 0.0
                snapshot.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
            }, completion: { _ in
                snapshot.removeFromSuperview()
            })
        } else {
            self.imageView.image = image
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(self.bounds.width, self.bounds.height) - self.highlightInset * 2.0
        self.highlight.bounds = CGRect(x: 0.0, y: 0.0, width: side, height: side)
        self.highlight.center = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
        self.highlight.layer.cornerRadius = side / 2.0
        self.imageView.bounds = self.bounds
        self.imageView.center = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
    }

    override var isHighlighted: Bool {
        didSet {
            if oldValue == self.isHighlighted {
                return
            }
            let highlighted = self.isHighlighted
            UIView.animate(withDuration: highlighted ? 0.12 : 0.36, delay: 0.0, usingSpringWithDamping: highlighted ? 1.0 : 0.6, initialSpringVelocity: 0.0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                self.applyHighlight()
                self.imageView.transform = highlighted ? CGAffineTransform(scaleX: 0.86, y: 0.86) : .identity
            })
        }
    }

    override var isEnabled: Bool {
        didSet {
            self.alpha = self.isEnabled ? 1.0 : 0.4
        }
    }

    @objc private func pressed() {
        self.action?()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        return self.bounds.insetBy(dx: -8.0, dy: -8.0).contains(point)
    }
}

final class AyuPlayerPillButton: UIControl {
    private let background = UIView()
    private let imageView = UIImageView()
    private let label = UILabel()
    var action: (() -> Void)?
    var isActive = false {
        didSet {
            self.updateColors()
        }
    }

    init(symbol: String, title: String?) {
        super.init(frame: CGRect())
        self.background.isUserInteractionEnabled = false
        self.background.layer.cornerRadius = 10.0
        self.addSubview(self.background)
        self.imageView.contentMode = .center
        self.imageView.isUserInteractionEnabled = false
        self.addSubview(self.imageView)
        self.label.font = UIFont.systemFont(ofSize: 13.0, weight: .semibold)
        self.label.text = title
        self.addSubview(self.label)
        self.setSymbol(symbol)
        self.updateColors()
        self.addTarget(self, action: #selector(self.pressed), for: .touchUpInside)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSymbol(_ symbol: String) {
        let config = UIImage.SymbolConfiguration(pointSize: 15.0, weight: .semibold)
        self.imageView.image = UIImage(systemName: symbol, withConfiguration: config)
    }

    private func updateColors() {
        UIView.animate(withDuration: 0.2, animations: {
            self.background.backgroundColor = self.isActive ? UIColor(white: 1.0, alpha: 0.9) : UIColor(white: 1.0, alpha: 0.14)
            let tint = self.isActive ? UIColor(white: 0.0, alpha: 0.75) : UIColor(white: 1.0, alpha: 0.8)
            self.imageView.tintColor = tint
            self.label.textColor = tint
        })
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.2, animations: {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
            })
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.background.frame = self.bounds
        if self.label.text?.isEmpty ?? true {
            self.imageView.frame = self.bounds
            self.label.frame = CGRect()
        } else {
            self.label.sizeToFit()
            let total = 20.0 + 6.0 + self.label.bounds.width
            let x = floor((self.bounds.width - total) / 2.0)
            self.imageView.frame = CGRect(x: x, y: 0.0, width: 20.0, height: self.bounds.height)
            self.label.frame = CGRect(x: x + 26.0, y: floor((self.bounds.height - self.label.bounds.height) / 2.0), width: self.label.bounds.width, height: self.label.bounds.height)
        }
    }

    @objc private func pressed() {
        self.action?()
    }
}
