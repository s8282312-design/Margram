import Foundation
import UIKit
import Display
import AsyncDisplayKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import PhotoResources
import WebsiteType
import SGStrings

final class AyuMusicLinkCardNode: ASDisplayNode {
    static let preferredMinWidth: CGFloat = 228.0
    static let preferredMaxWidth: CGFloat = 292.0

    static func cardHeight(allowActions: Bool) -> CGFloat {
        return allowActions ? 117.0 : 84.0
    }

    private let containerView: UIView
    private let accentBarView: UIView
    private let coverContainerView: UIView
    private let placeholderIconView: UIImageView
    private let telegramCoverNode: TransformImageNode
    private let remoteArtworkView: UIImageView
    private let serviceLabel: UILabel
    private let titleLabel: UILabel
    private let artistLabel: UILabel
    private let dividerView: UIView
    private let actionButtonNode: HighlightTrackingButtonNode
    private let actionContentView: UIView
    private let actionIconView: UIImageView
    private let actionTitleLabel: UILabel

    private var currentCanonicalURL: String?
    private var currentArtworkURL: String?
    private var currentTelegramImageId: EngineMedia.Id?
    private var hasRemoteArtwork: Bool = false
    private var hasTelegramCover: Bool = false
    private var currentLocale: String = "en"
    private var currentAllowActions: Bool = true

    var openButtonPressed: (() -> Void)?

    override init() {
        self.containerView = UIView()
        self.containerView.clipsToBounds = true
        self.containerView.layer.cornerRadius = 10.0

        self.accentBarView = UIView()

        self.coverContainerView = UIView()
        self.coverContainerView.clipsToBounds = true
        self.coverContainerView.layer.cornerRadius = 8.0

        self.placeholderIconView = UIImageView()
        self.placeholderIconView.contentMode = .scaleAspectFit

        self.telegramCoverNode = TransformImageNode()
        self.telegramCoverNode.isUserInteractionEnabled = false

        self.remoteArtworkView = UIImageView()
        self.remoteArtworkView.contentMode = .scaleAspectFill
        self.remoteArtworkView.clipsToBounds = true
        self.remoteArtworkView.isHidden = true

        self.serviceLabel = UILabel()
        self.serviceLabel.numberOfLines = 1
        self.serviceLabel.lineBreakMode = .byTruncatingTail

        self.titleLabel = UILabel()
        self.titleLabel.numberOfLines = 2
        self.titleLabel.lineBreakMode = .byTruncatingTail

        self.artistLabel = UILabel()
        self.artistLabel.numberOfLines = 1
        self.artistLabel.lineBreakMode = .byTruncatingTail

        self.dividerView = UIView()

        self.actionButtonNode = HighlightTrackingButtonNode()

        self.actionContentView = UIView()
        self.actionContentView.isUserInteractionEnabled = false

        self.actionIconView = UIImageView()
        self.actionIconView.contentMode = .scaleAspectFit
        self.actionIconView.isUserInteractionEnabled = false

        self.actionTitleLabel = UILabel()
        self.actionTitleLabel.numberOfLines = 1
        self.actionTitleLabel.lineBreakMode = .byTruncatingTail
        self.actionTitleLabel.isUserInteractionEnabled = false

        super.init()

        self.clipsToBounds = false
    }

    override func didLoad() {
        super.didLoad()

        self.view.addSubview(self.containerView)
        self.containerView.addSubview(self.accentBarView)
        self.containerView.addSubview(self.coverContainerView)
        self.coverContainerView.addSubview(self.placeholderIconView)
        self.coverContainerView.addSubview(self.telegramCoverNode.view)
        self.coverContainerView.addSubview(self.remoteArtworkView)
        self.containerView.addSubview(self.serviceLabel)
        self.containerView.addSubview(self.titleLabel)
        self.containerView.addSubview(self.artistLabel)
        self.containerView.addSubview(self.dividerView)

        self.actionContentView.addSubview(self.actionIconView)
        self.actionContentView.addSubview(self.actionTitleLabel)
        self.actionButtonNode.view.addSubview(self.actionContentView)
        self.containerView.addSubview(self.actionButtonNode.view)

        self.actionButtonNode.addTarget(self, action: #selector(self.openButtonTapped), forControlEvents: .touchUpInside)
        self.actionButtonNode.highligthedChanged = { [weak self] highlighted in
            guard let self else {
                return
            }
            if highlighted {
                self.actionContentView.alpha = 0.45
            } else {
                UIView.animate(withDuration: 0.18) {
                    self.actionContentView.alpha = 1.0
                }
            }
        }
    }

    @objc private func openButtonTapped() {
        self.openButtonPressed?()
    }

    func isActionButton(at point: CGPoint) -> Bool {
        guard self.currentAllowActions, !self.actionButtonNode.isHidden else {
            return false
        }
        return self.actionButtonNode.frame.contains(point)
    }

    func update(
        size: CGSize,
        musicLink: AyuMusicLinkKind,
        webpage: TelegramMediaWebpageLoadedContent,
        cachedMetadata: AyuMusicLinkMetadata?,
        presentationData: ChatPresentationData,
        context: AccountContext,
        message: EngineRawMessage,
        incoming: Bool,
        allowActions: Bool,
        cornerRadius: CGFloat
    ) {
        let _ = self.view
        let isDark = presentationData.theme.theme.overallDarkAppearance
        let messageTheme = incoming ? presentationData.theme.theme.chat.message.incoming : presentationData.theme.theme.chat.message.outgoing
        let accentColor = UIColor(rgb: musicLink.service.accentColorRGB)
        let locale = presentationData.strings.baseLanguageCode
        self.currentLocale = locale
        self.currentAllowActions = allowActions

        self.containerView.layer.cornerRadius = cornerRadius
        let backgroundAlpha: CGFloat
        if incoming {
            backgroundAlpha = isDark ? 0.14 : 0.08
        } else {
            backgroundAlpha = isDark ? 0.18 : 0.10
        }
        self.containerView.backgroundColor = accentColor.withMultipliedAlpha(backgroundAlpha)
        self.accentBarView.backgroundColor = accentColor

        self.coverContainerView.backgroundColor = messageTheme.mediaPlaceholderColor
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 24.0, weight: .semibold)
        self.placeholderIconView.image = UIImage(systemName: musicLink.service.placeholderSymbolName, withConfiguration: symbolConfig)
        self.placeholderIconView.tintColor = accentColor

        let baseFontSize = presentationData.fontSize.baseDisplaySize
        self.serviceLabel.font = Font.semibold(floor(baseFontSize * 11.0 / 17.0))
        self.serviceLabel.textColor = accentColor

        self.titleLabel.font = Font.semibold(floor(baseFontSize * 14.0 / 17.0))
        self.titleLabel.textColor = messageTheme.primaryTextColor

        self.artistLabel.font = Font.regular(floor(baseFontSize * 12.5 / 17.0))
        self.artistLabel.textColor = messageTheme.primaryTextColor.withMultipliedAlpha(0.72)

        self.dividerView.backgroundColor = accentColor.withMultipliedAlpha(0.22)

        let openIconConfig = UIImage.SymbolConfiguration(pointSize: 12.0, weight: .semibold)
        self.actionIconView.image = UIImage(systemName: "arrow.up.right.square", withConfiguration: openIconConfig)
        self.actionIconView.tintColor = accentColor
        self.actionTitleLabel.font = Font.semibold(floor(baseFontSize * 13.0 / 17.0))
        self.actionTitleLabel.textColor = accentColor
        self.actionTitleLabel.text = i18n("Ayu.MusicCard.OpenIn", locale, musicLink.service.displayName)

        self.dividerView.isHidden = !allowActions
        self.actionButtonNode.isHidden = !allowActions

        let isNewLink = self.currentCanonicalURL != musicLink.canonicalURL
        if isNewLink {
            self.currentCanonicalURL = musicLink.canonicalURL
            self.currentArtworkURL = nil
            self.hasRemoteArtwork = false
            self.remoteArtworkView.image = nil
            self.remoteArtworkView.isHidden = true
        }

        let initial = musicLink.initialMetadata(from: webpage)
        let activeKind = cachedMetadata?.itemKind ?? musicLink.itemKind
        let displayTitle = cachedMetadata?.title ?? initial.title ?? musicLink.service.displayName
        let displayArtist = cachedMetadata?.artist ?? initial.artist

        self.applyText(
            service: musicLink.service,
            itemKind: activeKind,
            title: displayTitle,
            artist: displayArtist,
            locale: locale
        )

        self.updateTelegramCover(
            image: webpage.image,
            context: context,
            message: message,
            placeholderColor: messageTheme.mediaPlaceholderColor
        )

        if let artworkURL = cachedMetadata?.artworkURL, !artworkURL.isEmpty {
            self.loadRemoteArtwork(urlString: artworkURL, forCanonicalURL: musicLink.canonicalURL)
        } else if cachedMetadata == nil {
            let expectedCanonicalURL = musicLink.canonicalURL
            AyuMusicLinkMetadataStore.shared.fetchMetadata(
                for: musicLink,
                fallbackTitle: initial.title,
                fallbackArtist: initial.artist
            ) { [weak self] metadata in
                guard let self, self.currentCanonicalURL == expectedCanonicalURL, let metadata else {
                    return
                }
                self.applyText(
                    service: metadata.service,
                    itemKind: metadata.itemKind,
                    title: metadata.title,
                    artist: metadata.artist ?? initial.artist,
                    locale: self.currentLocale
                )
                self.layoutTextBlock(in: self.bounds.size)
                if let artworkURL = metadata.artworkURL, !artworkURL.isEmpty {
                    self.loadRemoteArtwork(urlString: artworkURL, forCanonicalURL: expectedCanonicalURL)
                }
            }
        }

        self.layoutSubviews(for: size)
    }

    private func applyText(
        service: AyuMusicService,
        itemKind: AyuMusicItemKind,
        title: String,
        artist: String?,
        locale: String
    ) {
        let kindTitle = i18n(itemKind.localizationKey, locale)
        self.serviceLabel.text = "\(service.displayName) · \(kindTitle)"
        self.titleLabel.text = title
        if let artist, !artist.isEmpty {
            self.artistLabel.text = artist
            self.artistLabel.isHidden = false
        } else {
            self.artistLabel.text = nil
            self.artistLabel.isHidden = true
        }
    }

    private func updateTelegramCover(
        image: TelegramMediaImage?,
        context: AccountContext,
        message: EngineRawMessage,
        placeholderColor: UIColor
    ) {
        if let image {
            let coverSize = CGSize(width: 64.0, height: 64.0)
            if self.currentTelegramImageId != image.id {
                self.currentTelegramImageId = image.id
                let signal = chatWebpageSnippetPhoto(
                    account: context.account,
                    userLocation: .peer(message.id.peerId),
                    photoReference: .message(message: MessageReference(message), media: image),
                    placeholderColor: placeholderColor
                )
                self.telegramCoverNode.setSignal(signal)
            }
            let imageDimensions = largestImageRepresentation(image.representations)?.dimensions.cgSize ?? coverSize
            let fittedSize = imageDimensions.aspectFilled(coverSize)
            self.telegramCoverNode.asyncLayout()(TransformImageArguments(
                corners: ImageCorners(radius: 8.0),
                imageSize: fittedSize,
                boundingSize: coverSize,
                intrinsicInsets: UIEdgeInsets(),
                emptyColor: placeholderColor
            ))()
            self.hasTelegramCover = true
            self.telegramCoverNode.isHidden = self.hasRemoteArtwork
        } else {
            self.currentTelegramImageId = nil
            self.hasTelegramCover = false
            self.telegramCoverNode.isHidden = true
        }
        self.updatePlaceholderVisibility()
    }

    private func loadRemoteArtwork(urlString: String, forCanonicalURL canonicalURL: String) {
        if self.currentArtworkURL == urlString && self.hasRemoteArtwork {
            return
        }
        self.currentArtworkURL = urlString

        if let cached = AyuMusicLinkMetadataStore.shared.cachedArtwork(for: urlString) {
            self.applyRemoteArtwork(cached, animated: false)
            return
        }

        AyuMusicLinkMetadataStore.shared.fetchArtwork(for: urlString) { [weak self] image in
            guard let self,
                  self.currentCanonicalURL == canonicalURL,
                  self.currentArtworkURL == urlString,
                  let image else {
                return
            }
            self.applyRemoteArtwork(image, animated: true)
        }
    }

    private func applyRemoteArtwork(_ image: UIImage, animated: Bool) {
        self.hasRemoteArtwork = true
        self.remoteArtworkView.image = image
        self.remoteArtworkView.isHidden = false
        self.telegramCoverNode.isHidden = true
        self.updatePlaceholderVisibility()

        if animated {
            self.remoteArtworkView.alpha = 0.0
            UIView.animate(withDuration: 0.18) {
                self.remoteArtworkView.alpha = 1.0
            }
        } else {
            self.remoteArtworkView.alpha = 1.0
        }
    }

    private func updatePlaceholderVisibility() {
        self.placeholderIconView.isHidden = self.hasRemoteArtwork || self.hasTelegramCover
    }

    private func layoutSubviews(for size: CGSize) {
        self.containerView.frame = CGRect(origin: .zero, size: size)
        self.accentBarView.frame = CGRect(x: 0.0, y: 0.0, width: 3.5, height: size.height)

        let coverSize: CGFloat = 64.0
        let coverFrame = CGRect(x: 12.0, y: 10.0, width: coverSize, height: coverSize)
        self.coverContainerView.frame = coverFrame
        self.placeholderIconView.frame = CGRect(x: 16.0, y: 16.0, width: 32.0, height: 32.0)
        self.telegramCoverNode.frame = CGRect(origin: .zero, size: coverFrame.size)
        self.remoteArtworkView.frame = CGRect(origin: .zero, size: coverFrame.size)

        self.layoutTextBlock(in: size)

        if self.currentAllowActions {
            let dividerY: CGFloat = 82.0
            self.dividerView.frame = CGRect(x: 12.0, y: dividerY, width: max(0.0, size.width - 22.0), height: UIScreenPixel)

            let buttonFrame = CGRect(x: 3.5, y: dividerY + UIScreenPixel, width: max(0.0, size.width - 3.5), height: max(0.0, size.height - dividerY - UIScreenPixel))
            self.actionButtonNode.frame = buttonFrame

            let iconSize: CGFloat = 14.0
            let spacing: CGFloat = 5.0
            let maxLabelWidth = max(0.0, buttonFrame.width - 20.0 - iconSize - spacing)
            let labelSize = self.actionTitleLabel.sizeThatFits(CGSize(width: maxLabelWidth, height: buttonFrame.height))
            let clampedLabelWidth = min(labelSize.width, maxLabelWidth)
            let totalWidth = iconSize + spacing + clampedLabelWidth
            let contentX = floor((buttonFrame.width - totalWidth) * 0.5)
            self.actionContentView.frame = CGRect(x: contentX, y: 0.0, width: totalWidth, height: buttonFrame.height)
            self.actionIconView.frame = CGRect(x: 0.0, y: floor((buttonFrame.height - iconSize) * 0.5), width: iconSize, height: iconSize)
            self.actionTitleLabel.frame = CGRect(x: iconSize + spacing, y: floor((buttonFrame.height - labelSize.height) * 0.5), width: clampedLabelWidth, height: labelSize.height)
        }
    }

    private func layoutTextBlock(in size: CGSize) {
        let textX: CGFloat = 12.0 + 64.0 + 10.0
        let textWidth = max(0.0, size.width - textX - 10.0)
        let rowTop: CGFloat = 10.0
        let rowHeight: CGFloat = 64.0

        let serviceHeight = ceil(self.serviceLabel.font.lineHeight)
        let artistHeight = self.artistLabel.isHidden ? 0.0 : ceil(self.artistLabel.font.lineHeight)
        let spacingAfterService: CGFloat = 2.0
        let spacingBeforeArtist: CGFloat = self.artistLabel.isHidden ? 0.0 : 2.0
        let availableTitleHeight = max(ceil(self.titleLabel.font.lineHeight), rowHeight - serviceHeight - artistHeight - spacingAfterService - spacingBeforeArtist)
        let measuredTitle = self.titleLabel.sizeThatFits(CGSize(width: textWidth, height: availableTitleHeight))
        let titleHeight = min(ceil(measuredTitle.height), availableTitleHeight)

        let totalTextHeight = serviceHeight + spacingAfterService + titleHeight + spacingBeforeArtist + artistHeight
        let startY = rowTop + floor(max(0.0, (rowHeight - totalTextHeight) * 0.5))

        self.serviceLabel.frame = CGRect(x: textX, y: startY, width: textWidth, height: serviceHeight)
        let titleY = startY + serviceHeight + spacingAfterService
        self.titleLabel.frame = CGRect(x: textX, y: titleY, width: textWidth, height: titleHeight)
        if !self.artistLabel.isHidden {
            let artistY = titleY + titleHeight + spacingBeforeArtist
            self.artistLabel.frame = CGRect(x: textX, y: artistY, width: textWidth, height: artistHeight)
        }
    }
}
