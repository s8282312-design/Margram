import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import Postbox
import AccountContext
import TelegramPresentationData
import TelegramStringFormatting
import UniversalMediaPlayer
import PhotoResources

struct AyuInlineMusicState: Equatable {
    let trackId: String
    let title: String
    let subtitle: String
    let isPlaying: Bool
    let duration: Double
    let timestamp: Double
    let generationTimestamp: Double
    let baseRate: Double
    let canSeek: Bool
    let hasPrevious: Bool
    let hasNext: Bool
    let isDark: Bool
    let primaryTextColor: UIColor
    let secondaryTextColor: UIColor
    let controlColor: UIColor
    let glassTintColor: UIColor

    func livePosition(at now: Double = CACurrentMediaTime()) -> Double {
        guard self.duration > 0.0 else {
            return max(0.0, self.timestamp)
        }
        if self.isPlaying && self.generationTimestamp > 0.0 {
            let elapsed = max(0.0, now - self.generationTimestamp) * max(0.1, self.baseRate)
            return max(0.0, min(self.duration, self.timestamp + elapsed))
        }
        return max(0.0, min(self.duration, self.timestamp))
    }
}

private func ayuInlineFormatTime(_ seconds: Double, negative: Bool = false) -> String {
    let clamped = max(0, Int(seconds.rounded(.down)))
    let hours = clamped / 3600
    let minutes = (clamped % 3600) / 60
    let secs = clamped % 60
    let prefix = negative ? "-" : ""
    if hours > 0 {
        return String(format: "%@%d:%02d:%02d", prefix, hours, minutes, secs)
    }
    return String(format: "%@%d:%02d", prefix, minutes, secs)
}

private func ayuInlineIsThermallyConstrained() -> Bool {
    let state = ProcessInfo.processInfo.thermalState
    return state == .serious || state == .critical
}

func ayuInlineMakeFallbackArtwork(title: String, isVoiceOrVideo: Bool, isDark: Bool) -> UIImage {
    let size = CGSize(width: 76.0, height: 76.0)
    let renderer = UIGraphicsImageRenderer(size: size)
    return renderer.image { ctx in
        let rect = CGRect(origin: .zero, size: size)
        let bgColor = isDark ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.08)
        let fgColor = isDark ? UIColor.white.withAlphaComponent(0.82) : UIColor.black.withAlphaComponent(0.65)
        bgColor.setFill()
        ctx.fill(rect)

        if isVoiceOrVideo {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let words = trimmed.split(separator: " ")
            let initials: String
            if words.count >= 2, let first = words[0].first, let second = words[1].first {
                initials = String([first, second]).uppercased()
            } else if let first = trimmed.first {
                initials = String(first).uppercased()
            } else {
                initials = ""
            }
            if !initials.isEmpty {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 28.0, weight: .semibold),
                    .foregroundColor: fgColor
                ]
                let textSize = (initials as NSString).size(withAttributes: attrs)
                let point = CGPoint(x: (size.width - textSize.width) * 0.5, y: (size.height - textSize.height) * 0.5)
                (initials as NSString).draw(at: point, withAttributes: attrs)
                return
            }
        }

        let config = UIImage.SymbolConfiguration(pointSize: 24.0, weight: .medium)
        if let symbol = UIImage(systemName: "music.note", withConfiguration: config)?.withTintColor(fgColor, renderingMode: .alwaysOriginal) {
            let symbolSize = symbol.size
            let origin = CGPoint(x: (size.width - symbolSize.width) * 0.5, y: (size.height - symbolSize.height) * 0.5)
            symbol.draw(in: CGRect(origin: origin, size: symbolSize))
        }
    }
}

func ayuInlineLoadTelegramArtwork(
    account: Account,
    item: SharedMediaPlaylistItem,
    completion: @escaping (UIImage?) -> Void
) -> (Disposable?, Disposable?) {
    guard let displayData = item.displayData else {
        completion(nil)
        return (nil, nil)
    }

    func fetchResource(
        resource: MediaResource,
        reference: MediaResourceReference,
        contentType: MediaResourceUserContentType
    ) -> (Disposable?, Disposable?) {
        let fetchDisposable = fetchedMediaResource(
            mediaBox: account.postbox.mediaBox,
            userLocation: .other,
            userContentType: contentType,
            reference: reference
        ).start()
        let dataDisposable = (account.postbox.mediaBox.resourceData(resource)
        |> map { data -> UIImage? in
            guard data.complete else {
                return nil
            }
            return UIImage(contentsOfFile: data.path)
        }
        |> deliverOnMainQueue).start(next: { image in
            if let image {
                completion(image)
            }
        })
        return (dataDisposable, fetchDisposable)
    }

    switch displayData {
    case let .music(_, _, albumArt, _, _):
        guard let albumArt else {
            completion(nil)
            return (nil, nil)
        }
        let side = CGSize(width: 168.0, height: 168.0)
        let artDisposable = (playerAlbumArt(engine: TelegramEngine(account: account), fileReference: nil, albumArt: albumArt, thumbnail: false, drawPlaceholderWhenEmpty: false)
        |> map { generator -> UIImage? in
            return generator(TransformImageArguments(corners: ImageCorners(), imageSize: side, boundingSize: side, intrinsicInsets: UIEdgeInsets()))?.generateImage()
        }
        |> deliverOnMainQueue).start(next: { image in
            if let image {
                completion(image)
            }
        })
        return (artDisposable, nil)

    case let .voice(author, peer):
        if let targetPeer = author ?? peer, let representation = targetPeer.smallProfileImage {
            let reference: MediaResourceReference
            if let peerRef = PeerReference(targetPeer._asPeer()) {
                reference = .avatar(peer: peerRef, resource: representation.resource)
            } else {
                reference = .standalone(resource: representation.resource)
            }
            return fetchResource(resource: representation.resource, reference: reference, contentType: .avatar)
        }
        completion(nil)
        return (nil, nil)

    case let .instantVideo(author, peer, _):
        if let itemId = item.id as? PeerMessagesMediaPlaylistItemId {
            let metaData = MetaDisposable()
            let metaFetch = MetaDisposable()
            let txDisposable = (account.postbox.transaction { transaction -> (Message, TelegramMediaFile, TelegramMediaImageRepresentation)? in
                guard let message = transaction.getMessage(itemId.messageId) else {
                    return nil
                }
                for media in message.media {
                    if let file = media as? TelegramMediaFile, let rep = file.previewRepresentations.last ?? file.previewRepresentations.first {
                        return (message, file, rep)
                    }
                }
                return nil
            }
            |> deliverOnMainQueue).start(next: { found in
                if let (message, file, rep) = found {
                    let ref = FileMediaReference.message(message: MessageReference(message), media: file).resourceReference(rep.resource)
                    let (d, f) = fetchResource(resource: rep.resource, reference: ref, contentType: .image)
                    metaData.set(d)
                    metaFetch.set(f)
                } else if let targetPeer = author ?? peer, let representation = targetPeer.smallProfileImage {
                    let reference: MediaResourceReference
                    if let peerRef = PeerReference(targetPeer._asPeer()) {
                        reference = .avatar(peer: peerRef, resource: representation.resource)
                    } else {
                        reference = .standalone(resource: representation.resource)
                    }
                    let (d, f) = fetchResource(resource: representation.resource, reference: reference, contentType: .avatar)
                    metaData.set(d)
                    metaFetch.set(f)
                } else {
                    completion(nil)
                }
            })
            metaData.set(txDisposable)
            return (metaData, metaFetch)
        }
        if let targetPeer = author ?? peer, let representation = targetPeer.smallProfileImage {
            let reference: MediaResourceReference
            if let peerRef = PeerReference(targetPeer._asPeer()) {
                reference = .avatar(peer: peerRef, resource: representation.resource)
            } else {
                reference = .standalone(resource: representation.resource)
            }
            return fetchResource(resource: representation.resource, reference: reference, contentType: .avatar)
        }
        completion(nil)
        return (nil, nil)
    }
}

private final class AyuInlineEqualizerView: UIView {
    private var barLayers: [CALayer] = []
    private let weights: [CGFloat] = [0.55, 0.85, 1.0, 0.82, 0.52]
    private let speeds: [Double] = [5.2, 6.8, 7.6, 6.1, 4.9]
    private let offsets: [Double] = [0.0, 1.1, 2.3, 3.6, 4.7]
    private var barColor: UIColor = .white
    private var lastActive = false
    private var lastPhase: Double = 0.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false
        for _ in 0..<5 {
            let bar = CALayer()
            bar.cornerRadius = 1.25
            self.layer.addSublayer(bar)
            self.barLayers.append(bar)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.render(phase: self.lastPhase, active: self.lastActive, animated: false)
    }

    func setColor(_ color: UIColor) {
        self.barColor = color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in self.barLayers {
            bar.backgroundColor = color.cgColor
        }
        CATransaction.commit()
    }

    func render(phase: Double, active: Bool, animated: Bool) {
        self.lastPhase = phase
        self.lastActive = active
        let count = self.barLayers.count
        guard count > 0, self.bounds.width > 0.0, self.bounds.height > 0.0 else {
            return
        }
        let barWidth: CGFloat = 2.5
        let spacing: CGFloat = 3.0
        let totalWidth = CGFloat(count) * barWidth + CGFloat(count - 1) * spacing
        let startX = floor((self.bounds.width - totalWidth) * 0.5)
        let maxHeight = self.bounds.height
        let minHeight: CGFloat = 3.5

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(0.2)
        }
        for i in 0..<count {
            let height: CGFloat
            if active {
                let primary = sin(phase * self.speeds[i] + self.offsets[i])
                let secondary = sin(phase * (self.speeds[i] * 0.63) + self.offsets[i] * 1.7)
                let normalized = CGFloat((primary * 0.65 + secondary * 0.35 + 1.0) * 0.5)
                let targetMax = minHeight + (maxHeight - minHeight) * self.weights[i]
                height = minHeight + (targetMax - minHeight) * normalized
            } else {
                height = minHeight
            }
            let x = startX + CGFloat(i) * (barWidth + spacing)
            let y = (maxHeight - height) * 0.5
            self.barLayers[i].frame = CGRect(x: x, y: y, width: barWidth, height: height)
        }
        CATransaction.commit()
    }
}

private final class AyuInlineScrubberView: UIView {
    private let elapsedLabel = UILabel()
    private let remainingLabel = UILabel()
    private let trackBackground = UIView()
    private let trackFill = UIView()

    private var duration: Double = 0.0
    private var currentTime: Double = 0.0
    private var scrubbingTime: Double = 0.0
    private var isTracking = false
    private var canSeek = true
    private var fillBaseColor: UIColor = .white

    var onSeek: ((Double) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        let font = UIFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .medium)
        self.elapsedLabel.font = font
        self.elapsedLabel.textAlignment = .left
        self.elapsedLabel.text = "0:00"

        self.remainingLabel.font = font
        self.remainingLabel.textAlignment = .right
        self.remainingLabel.text = "-0:00"

        self.trackBackground.clipsToBounds = true
        self.trackBackground.layer.cornerCurve = .continuous

        self.trackFill.layer.cornerCurve = .continuous

        self.addSubview(self.elapsedLabel)
        self.addSubview(self.remainingLabel)
        self.addSubview(self.trackBackground)
        self.trackBackground.addSubview(self.trackFill)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(self.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        self.addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(self.handleTap(_:)))
        self.addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyColors(primary: UIColor, secondary: UIColor) {
        self.fillBaseColor = primary
        self.elapsedLabel.textColor = secondary
        self.remainingLabel.textColor = secondary
        self.trackBackground.backgroundColor = secondary.withAlphaComponent(0.22)
        self.trackFill.backgroundColor = primary.withAlphaComponent(self.isTracking ? 1.0 : 0.85)
    }

    func update(currentTime: Double, duration: Double, canSeek: Bool) {
        self.canSeek = canSeek && duration > 0.0
        self.duration = max(0.0, duration)
        if !self.isTracking {
            self.currentTime = max(0.0, min(self.duration, currentTime))
            self.updateLabelsAndTrack(animated: false)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.layoutTrack(height: self.isTracking ? 7.0 : 4.0)
    }

    private func layoutTrack(height: CGFloat) {
        let labelWidth: CGFloat = 40.0
        let spacing: CGFloat = 8.0
        self.elapsedLabel.frame = CGRect(x: 0.0, y: 0.0, width: labelWidth, height: self.bounds.height)
        self.remainingLabel.frame = CGRect(x: self.bounds.width - labelWidth, y: 0.0, width: labelWidth, height: self.bounds.height)

        let trackX = labelWidth + spacing
        let trackWidth = max(0.0, self.bounds.width - (labelWidth + spacing) * 2.0)
        let trackY = (self.bounds.height - height) * 0.5
        self.trackBackground.frame = CGRect(x: trackX, y: trackY, width: trackWidth, height: height)
        self.trackBackground.layer.cornerRadius = height * 0.5

        let displayedTime = self.isTracking ? self.scrubbingTime : self.currentTime
        let progress = self.duration > 0.0 ? CGFloat(max(0.0, min(1.0, displayedTime / self.duration))) : 0.0
        self.trackFill.frame = CGRect(x: 0.0, y: 0.0, width: trackWidth * progress, height: height)
        self.trackFill.layer.cornerRadius = height * 0.5
    }

    private func updateLabelsAndTrack(animated: Bool) {
        let displayedTime = self.isTracking ? self.scrubbingTime : self.currentTime
        let remaining = max(0.0, self.duration - displayedTime)
        self.elapsedLabel.text = ayuInlineFormatTime(displayedTime, negative: false)
        self.remainingLabel.text = ayuInlineFormatTime(remaining, negative: true)
        let targetHeight: CGFloat = self.isTracking ? 7.0 : 4.0
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.2, delay: 0.0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.0, options: [.allowUserInteraction, .beginFromCurrentState], animations: {
                self.layoutTrack(height: targetHeight)
                self.trackFill.backgroundColor = self.fillBaseColor.withAlphaComponent(self.isTracking ? 1.0 : 0.85)
            }, completion: nil)
        } else {
            self.layoutTrack(height: targetHeight)
            self.trackFill.backgroundColor = self.fillBaseColor.withAlphaComponent(self.isTracking ? 1.0 : 0.85)
        }
    }

    private func time(for locationX: CGFloat) -> Double {
        let trackFrame = self.trackBackground.frame
        guard trackFrame.width > 0.0, self.duration > 0.0 else {
            return 0.0
        }
        let fraction = max(0.0, min(1.0, (locationX - trackFrame.minX) / trackFrame.width))
        return Double(fraction) * self.duration
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard self.canSeek, recognizer.state == .ended else {
            return
        }
        let target = self.time(for: recognizer.location(in: self).x)
        self.currentTime = target
        self.updateLabelsAndTrack(animated: false)
        self.onSeek?(target)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard self.canSeek else {
            return
        }
        let location = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            self.isTracking = true
            self.scrubbingTime = self.time(for: location.x)
            self.updateLabelsAndTrack(animated: true)
        case .changed:
            self.scrubbingTime = self.time(for: location.x)
            self.updateLabelsAndTrack(animated: false)
        case .ended:
            let target = self.time(for: location.x)
            self.isTracking = false
            self.currentTime = target
            self.updateLabelsAndTrack(animated: true)
            self.onSeek?(target)
        case .cancelled, .failed:
            self.isTracking = false
            self.updateLabelsAndTrack(animated: true)
        default:
            break
        }
    }
}

final class AyuInlineMusicExpandedView: UIView, UIGestureRecognizerDelegate {
    private let cardContainer = UIView()
    private let glassView = UIVisualEffectView(effect: nil)
    private let tintOverlayView = UIView()
    private let contentContainer = UIView()

    private let headerTapArea = UIView()
    private let artworkImageView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let closeButton = UIButton(type: .system)

    private let scrubberView = AyuInlineScrubberView()

    private let controlsRow = UIView()
    private let backwardButton = UIButton(type: .system)
    private let playPauseButton = UIButton(type: .custom)
    private let playPauseImageView = UIImageView()
    private let forwardButton = UIButton(type: .system)
    private let equalizerView = AyuInlineEqualizerView()

    private var anchorFrame: CGRect = .zero
    private var state: AyuInlineMusicState?
    private var currentIsDark: Bool?
    private var currentIsPlaying: Bool?
    private var isExpanded = false
    private var isCollapsing = false
    private var isAppActive = true

    private var displayLink: CADisplayLink?
    private var eqPhase: Double = 0.0
    private var lifecycleObservers: [NSObjectProtocol] = []

    var onTogglePlayPause: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onSeek: ((Double) -> Void)?
    var onClosePlayer: (() -> Void)?
    var onOpenPlayer: (() -> Void)?
    var onRequestCollapse: (() -> Void)?

    private let expandedHeight: CGFloat = 152.0
    private let collapsedCornerRadius: CGFloat = 20.0
    private let expandedCornerRadius: CGFloat = 24.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.backgroundColor = .clear

        let outsideTap = UITapGestureRecognizer(target: self, action: #selector(self.handleOutsideTap(_:)))
        outsideTap.delegate = self
        self.addGestureRecognizer(outsideTap)

        self.cardContainer.backgroundColor = .clear
        self.cardContainer.layer.shadowColor = UIColor.black.cgColor
        self.cardContainer.layer.shadowRadius = 18.0
        self.cardContainer.layer.shadowOffset = CGSize(width: 0.0, height: 8.0)
        self.cardContainer.layer.shadowOpacity = 0.0
        self.addSubview(self.cardContainer)

        self.glassView.clipsToBounds = true
        self.glassView.layer.cornerCurve = .continuous
        self.glassView.layer.cornerRadius = self.collapsedCornerRadius
        self.glassView.layer.borderWidth = UIScreenPixel
        self.cardContainer.addSubview(self.glassView)

        self.tintOverlayView.isUserInteractionEnabled = false
        self.glassView.contentView.addSubview(self.tintOverlayView)

        self.contentContainer.alpha = 0.0
        self.glassView.contentView.addSubview(self.contentContainer)

        self.contentContainer.addSubview(self.headerTapArea)
        let headerTap = UITapGestureRecognizer(target: self, action: #selector(self.handleHeaderTap))
        self.headerTapArea.addGestureRecognizer(headerTap)

        self.artworkImageView.contentMode = .scaleAspectFill
        self.artworkImageView.clipsToBounds = true
        self.artworkImageView.layer.cornerRadius = 8.0
        self.artworkImageView.layer.cornerCurve = .continuous
        self.headerTapArea.addSubview(self.artworkImageView)

        self.titleLabel.font = UIFont.systemFont(ofSize: 15.0, weight: .semibold)
        self.titleLabel.lineBreakMode = .byTruncatingTail
        self.headerTapArea.addSubview(self.titleLabel)

        self.subtitleLabel.font = UIFont.systemFont(ofSize: 13.0, weight: .regular)
        self.subtitleLabel.lineBreakMode = .byTruncatingTail
        self.headerTapArea.addSubview(self.subtitleLabel)

        let closeConfig = UIImage.SymbolConfiguration(pointSize: 13.0, weight: .semibold)
        self.closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: closeConfig), for: .normal)
        self.closeButton.addTarget(self, action: #selector(self.closePressed), for: .touchUpInside)
        self.contentContainer.addSubview(self.closeButton)

        self.scrubberView.onSeek = { [weak self] target in
            self?.onSeek?(target)
        }
        self.contentContainer.addSubview(self.scrubberView)

        self.contentContainer.addSubview(self.controlsRow)

        let skipConfig = UIImage.SymbolConfiguration(pointSize: 20.0, weight: .semibold)
        self.backwardButton.setImage(UIImage(systemName: "backward.fill", withConfiguration: skipConfig), for: .normal)
        self.backwardButton.addTarget(self, action: #selector(self.backwardPressed), for: .touchUpInside)
        self.controlsRow.addSubview(self.backwardButton)

        self.playPauseImageView.contentMode = .center
        self.playPauseButton.addSubview(self.playPauseImageView)
        self.playPauseButton.addTarget(self, action: #selector(self.playPausePressed), for: .touchUpInside)
        self.controlsRow.addSubview(self.playPauseButton)

        self.forwardButton.setImage(UIImage(systemName: "forward.fill", withConfiguration: skipConfig), for: .normal)
        self.forwardButton.addTarget(self, action: #selector(self.forwardPressed), for: .touchUpInside)
        self.controlsRow.addSubview(self.forwardButton)

        self.controlsRow.addSubview(self.equalizerView)

        let swipeUpPan = UIPanGestureRecognizer(target: self, action: #selector(self.handleCardPan(_:)))
        swipeUpPan.delegate = self
        self.cardContainer.addGestureRecognizer(swipeUpPan)

        let collapseLongPress = UILongPressGestureRecognizer(target: self, action: #selector(self.handleCardLongPress(_:)))
        collapseLongPress.minimumPressDuration = 0.35
        collapseLongPress.delegate = self
        self.cardContainer.addGestureRecognizer(collapseLongPress)

        let center = NotificationCenter.default
        self.lifecycleObservers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: { [weak self] _ in
            self?.isAppActive = false
            self?.updateDisplayLinkState()
        }))
        self.lifecycleObservers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main, using: { [weak self] _ in
            self?.isAppActive = true
            self?.updateDisplayLinkState()
        }))
        self.lifecycleObservers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main, using: { [weak self] _ in
            self?.updateEqualizerIdleIfNeeded()
        }))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.stopDisplayLink()
        for observer in self.lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        self.lifecycleObservers.removeAll()
    }

    func updateAnchorFrame(_ frame: CGRect) {
        self.anchorFrame = frame
        if self.isExpanded && !self.isCollapsing {
            let target = self.expandedFrame(from: frame)
            self.cardContainer.frame = target
            self.glassView.frame = self.cardContainer.bounds
            self.tintOverlayView.frame = self.glassView.bounds
            self.contentContainer.frame = self.glassView.bounds
            self.layoutInnerContent(size: target.size)
        }
    }

    func applyState(_ state: AyuInlineMusicState, animated: Bool) {
        let trackChanged = self.state?.trackId != state.trackId
        self.state = state

        if self.currentIsDark != state.isDark {
            self.currentIsDark = state.isDark
            self.glassView.effect = UIBlurEffect(style: state.isDark ? .systemChromeMaterialDark : .systemChromeMaterialLight)
            self.glassView.layer.borderColor = (state.isDark ? UIColor.white.withAlphaComponent(0.16) : UIColor.black.withAlphaComponent(0.08)).cgColor
            if self.isExpanded && !self.isCollapsing {
                self.cardContainer.layer.shadowOpacity = state.isDark ? 0.34 : 0.14
            }
        }

        self.tintOverlayView.backgroundColor = state.glassTintColor.withAlphaComponent(state.isDark ? 0.35 : 0.45)
        self.titleLabel.textColor = state.primaryTextColor
        self.subtitleLabel.textColor = state.secondaryTextColor
        self.closeButton.tintColor = state.controlColor
        self.backwardButton.tintColor = state.primaryTextColor
        self.playPauseImageView.tintColor = state.primaryTextColor
        self.forwardButton.tintColor = state.primaryTextColor
        self.equalizerView.setColor(state.controlColor)
        self.scrubberView.applyColors(primary: state.primaryTextColor, secondary: state.secondaryTextColor)

        let applyText = {
            self.titleLabel.text = state.title
            self.subtitleLabel.text = state.subtitle
        }
        if animated && trackChanged && self.isExpanded && !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: self.headerTapArea, duration: 0.2, options: .transitionCrossDissolve, animations: applyText, completion: nil)
        } else {
            applyText()
        }

        self.backwardButton.isEnabled = state.hasPrevious
        self.backwardButton.alpha = state.hasPrevious ? 1.0 : 0.3
        self.forwardButton.isEnabled = state.hasNext
        self.forwardButton.alpha = state.hasNext ? 1.0 : 0.3

        self.updatePlayPauseIcon(isPlaying: state.isPlaying, animated: animated && self.isExpanded)
        self.scrubberView.update(currentTime: state.livePosition(), duration: state.duration, canSeek: state.canSeek)
        self.updateEqualizerIdleIfNeeded()
        self.updateDisplayLinkState()
    }

    func applyArtwork(_ image: UIImage, animated: Bool) {
        if animated && self.isExpanded && !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: self.artworkImageView, duration: 0.2, options: .transitionCrossDissolve, animations: {
                self.artworkImageView.image = image
            }, completion: nil)
        } else {
            self.artworkImageView.image = image
        }
    }

    private func updatePlayPauseIcon(isPlaying: Bool, animated: Bool) {
        guard self.currentIsPlaying != isPlaying else {
            return
        }
        self.currentIsPlaying = isPlaying
        let config = UIImage.SymbolConfiguration(pointSize: 26.0, weight: .bold)
        guard let image = UIImage(systemName: isPlaying ? "pause.fill" : "play.fill", withConfiguration: config) else {
            return
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            if #available(iOS 17.0, *) {
                self.playPauseImageView.setSymbolImage(image, contentTransition: .replace)
            } else {
                UIView.transition(with: self.playPauseImageView, duration: 0.18, options: .transitionCrossDissolve, animations: {
                    self.playPauseImageView.image = image
                }, completion: nil)
            }
        } else {
            self.playPauseImageView.image = image
        }
    }

    private func expandedFrame(from anchor: CGRect) -> CGRect {
        return CGRect(x: anchor.minX, y: anchor.minY, width: anchor.width, height: self.expandedHeight)
    }

    private func layoutInnerContent(size: CGSize) {
        let side: CGFloat = 14.0
        let top: CGFloat = 12.0
        let closeSize: CGFloat = 34.0
        let artworkSize: CGFloat = 38.0

        self.closeButton.frame = CGRect(x: size.width - side - closeSize + 6.0, y: top + 2.0, width: closeSize, height: closeSize)
        self.headerTapArea.frame = CGRect(x: side, y: top, width: max(40.0, self.closeButton.frame.minX - side - 6.0), height: artworkSize)

        self.artworkImageView.frame = CGRect(x: 0.0, y: 0.0, width: artworkSize, height: artworkSize)
        let textX = artworkSize + 10.0
        let textWidth = max(20.0, self.headerTapArea.bounds.width - textX)
        self.titleLabel.frame = CGRect(x: textX, y: 1.0, width: textWidth, height: 19.0)
        self.subtitleLabel.frame = CGRect(x: textX, y: 20.0, width: textWidth, height: 17.0)

        let scrubberY = top + artworkSize + 10.0
        self.scrubberView.frame = CGRect(x: side, y: scrubberY, width: size.width - side * 2.0, height: 28.0)

        let controlsY = scrubberY + 28.0 + 8.0
        self.controlsRow.frame = CGRect(x: side, y: controlsY, width: size.width - side * 2.0, height: 42.0)

        let rowCenterX = self.controlsRow.bounds.width * 0.5
        let rowCenterY = self.controlsRow.bounds.height * 0.5
        let playSize: CGFloat = 42.0
        let skipSize: CGFloat = 38.0
        let skipOffset: CGFloat = 58.0

        self.playPauseButton.frame = CGRect(x: rowCenterX - playSize * 0.5, y: rowCenterY - playSize * 0.5, width: playSize, height: playSize)
        self.playPauseImageView.frame = self.playPauseButton.bounds
        self.backwardButton.frame = CGRect(x: rowCenterX - skipOffset - skipSize * 0.5, y: rowCenterY - skipSize * 0.5, width: skipSize, height: skipSize)
        self.forwardButton.frame = CGRect(x: rowCenterX + skipOffset - skipSize * 0.5, y: rowCenterY - skipSize * 0.5, width: skipSize, height: skipSize)

        let eqSize = CGSize(width: 26.0, height: 18.0)
        self.equalizerView.frame = CGRect(
            x: self.controlsRow.bounds.width - eqSize.width - 2.0,
            y: rowCenterY - eqSize.height * 0.5,
            width: eqSize.width,
            height: eqSize.height
        )
    }

    func animateExpand(from anchorFrame: CGRect) {
        self.anchorFrame = anchorFrame
        self.isExpanded = true
        self.isCollapsing = false

        let targetFrame = self.expandedFrame(from: anchorFrame)
        let targetShadowOpacity: Float = (self.state?.isDark ?? true) ? 0.34 : 0.14
        self.layoutInnerContent(size: targetFrame.size)

        if UIAccessibility.isReduceMotionEnabled {
            self.cardContainer.frame = targetFrame
            self.glassView.frame = self.cardContainer.bounds
            self.glassView.layer.cornerRadius = self.expandedCornerRadius
            self.tintOverlayView.frame = self.glassView.bounds
            self.contentContainer.frame = self.glassView.bounds
            self.contentContainer.transform = .identity
            self.contentContainer.alpha = 1.0
            self.cardContainer.alpha = 0.0
            self.cardContainer.layer.shadowOpacity = targetShadowOpacity

            UIView.animate(withDuration: 0.2, delay: 0.0, options: [.curveEaseOut], animations: {
                self.cardContainer.alpha = 1.0
            }, completion: { [weak self] _ in
                self?.updateDisplayLinkState()
            })
            return
        }

        self.cardContainer.alpha = 1.0
        self.cardContainer.transform = .identity
        self.cardContainer.frame = anchorFrame
        self.glassView.frame = self.cardContainer.bounds
        self.glassView.layer.cornerRadius = min(self.collapsedCornerRadius, anchorFrame.height * 0.5)
        self.tintOverlayView.frame = self.glassView.bounds
        self.contentContainer.frame = CGRect(origin: .zero, size: targetFrame.size)
        self.contentContainer.alpha = 0.0
        self.contentContainer.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)

        UIView.animate(
            withDuration: 0.45,
            delay: 0.0,
            usingSpringWithDamping: 0.8,
            initialSpringVelocity: 0.0,
            options: [.allowUserInteraction, .beginFromCurrentState],
            animations: {
                self.cardContainer.frame = targetFrame
                self.glassView.frame = self.cardContainer.bounds
                self.glassView.layer.cornerRadius = self.expandedCornerRadius
                self.tintOverlayView.frame = self.glassView.bounds
                self.cardContainer.layer.shadowOpacity = targetShadowOpacity
            },
            completion: { [weak self] _ in
                self?.updateDisplayLinkState()
            }
        )

        UIView.animate(
            withDuration: 0.28,
            delay: 0.08,
            options: [.curveEaseOut, .allowUserInteraction],
            animations: {
                self.contentContainer.alpha = 1.0
                self.contentContainer.transform = .identity
            },
            completion: nil
        )
    }

    func animateCollapse(to anchorFrame: CGRect, completion: @escaping () -> Void) {
        guard !self.isCollapsing else {
            return
        }
        self.isCollapsing = true
        self.isExpanded = false
        self.stopDisplayLink()

        if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.18, delay: 0.0, options: [.curveEaseIn], animations: {
                self.cardContainer.alpha = 0.0
            }, completion: { _ in
                completion()
            })
            return
        }

        UIView.animate(withDuration: 0.16, delay: 0.0, options: [.curveEaseIn], animations: {
            self.contentContainer.alpha = 0.0
            self.contentContainer.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        }, completion: nil)

        UIView.animate(
            withDuration: 0.45,
            delay: 0.0,
            usingSpringWithDamping: 0.8,
            initialSpringVelocity: 0.0,
            options: [.beginFromCurrentState],
            animations: {
                self.cardContainer.transform = .identity
                self.cardContainer.frame = anchorFrame
                self.glassView.frame = self.cardContainer.bounds
                self.glassView.layer.cornerRadius = min(self.collapsedCornerRadius, anchorFrame.height * 0.5)
                self.tintOverlayView.frame = self.glassView.bounds
                self.cardContainer.layer.shadowOpacity = 0.0
            },
            completion: { _ in
                completion()
            }
        )
    }

    private func updateDisplayLinkState() {
        let shouldRun = self.isExpanded && !self.isCollapsing && self.isAppActive
        if shouldRun {
            if self.displayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(self.tick(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
                link.add(to: .main, forMode: .common)
                self.displayLink = link
            }
        } else {
            self.stopDisplayLink()
        }
    }

    private func stopDisplayLink() {
        self.displayLink?.invalidate()
        self.displayLink = nil
    }

    private func updateEqualizerIdleIfNeeded() {
        let shouldBounce = (self.state?.isPlaying ?? false) && self.isExpanded && !self.isCollapsing && self.isAppActive && !UIAccessibility.isReduceMotionEnabled && !ayuInlineIsThermallyConstrained()
        if !shouldBounce {
            self.equalizerView.render(phase: self.eqPhase, active: false, animated: true)
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let state = self.state, self.isExpanded && !self.isCollapsing else {
            self.stopDisplayLink()
            return
        }
        self.scrubberView.update(currentTime: state.livePosition(), duration: state.duration, canSeek: state.canSeek)
        let shouldBounce = state.isPlaying && !UIAccessibility.isReduceMotionEnabled && !ayuInlineIsThermallyConstrained()
        if shouldBounce {
            self.eqPhase += link.duration
            self.equalizerView.render(phase: self.eqPhase, active: true, animated: false)
        } else {
            self.equalizerView.render(phase: self.eqPhase, active: false, animated: false)
        }
    }

    @objc private func handleOutsideTap(_ recognizer: UITapGestureRecognizer) {
        if recognizer.state == .ended {
            self.onRequestCollapse?()
        }
    }

    @objc private func handleHeaderTap() {
        self.onOpenPlayer?()
    }

    @objc private func closePressed() {
        self.onClosePlayer?()
    }

    @objc private func backwardPressed() {
        self.onPrevious?()
    }

    @objc private func playPausePressed() {
        self.onTogglePlayPause?()
    }

    @objc private func forwardPressed() {
        self.onNext?()
    }

    @objc private func handleCardLongPress(_ recognizer: UILongPressGestureRecognizer) {
        if recognizer.state == .began {
            self.onRequestCollapse?()
        }
    }

    @objc private func handleCardPan(_ recognizer: UIPanGestureRecognizer) {
        guard self.isExpanded && !self.isCollapsing else {
            return
        }
        let translation = recognizer.translation(in: self)
        let velocity = recognizer.velocity(in: self)
        switch recognizer.state {
        case .changed:
            if translation.y < 0.0 {
                let dampened = -pow(-translation.y, 0.8)
                self.cardContainer.transform = CGAffineTransform(translationX: 0.0, y: dampened)
            } else {
                self.cardContainer.transform = .identity
            }
        case .ended, .cancelled:
            if translation.y < -24.0 || velocity.y < -260.0 {
                self.onRequestCollapse?()
            } else {
                UIView.animate(withDuration: 0.3, delay: 0.0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.0, options: [.allowUserInteraction], animations: {
                    self.cardContainer.transform = .identity
                }, completion: nil)
            }
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: self)
        if gestureRecognizer.view === self {
            return !self.cardContainer.frame.contains(point)
        }
        if let touchedView = touch.view {
            if touchedView.isDescendant(of: self.scrubberView) || touchedView.isDescendant(of: self.controlsRow) || touchedView.isDescendant(of: self.closeButton) {
                return false
            }
        }
        return true
    }
}
