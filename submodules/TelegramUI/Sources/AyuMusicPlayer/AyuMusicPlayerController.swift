import Foundation
import UIKit
import AVKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import AccountContext
import PhotoResources
import UndoUI
import AppBundle
import SGStrings
import UniversalMediaPlayer
import PeerMessagesMediaPlaylist
import AyuSpotify
import SGSettingsUI

private final class AyuDisplayLinkTarget: NSObject {
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
    }

    @objc func tick() {
        self.action()
    }
}

private func ayuRenderArtwork(_ generator: (TransformImageArguments) -> DrawingContext?, side: CGFloat) -> UIImage? {
    let size = CGSize(width: side, height: side)
    let arguments = TransformImageArguments(corners: ImageCorners(radius: 0.0), imageSize: size, boundingSize: size, intrinsicInsets: UIEdgeInsets(), resizeMode: .fill(.clear), scale: 1.0)
    return generator(arguments)?.generateImage()
}

private func ayuArtworkSignal(engine: TelegramEngine, fileReference: FileMediaReference?, albumArt: SharedMediaPlaybackAlbumArt?, thumbnail: Bool, side: CGFloat, placeholder: Bool) -> Signal<UIImage?, NoError> {
    return playerAlbumArt(engine: engine, fileReference: fileReference, albumArt: albumArt, thumbnail: thumbnail, drawPlaceholderWhenEmpty: placeholder)
    |> deliverOn(Queue.concurrentDefaultQueue())
    |> map { generator -> UIImage? in
        return ayuRenderArtwork(generator, side: side)
    }
    |> deliverOnMainQueue
}

private func ayuPlaceholderArtwork() -> UIImage? {
    let size = CGSize(width: 400.0, height: 400.0)
    let renderer = UIGraphicsImageRenderer(size: size)
    return renderer.image { context in
        let colors = [UIColor(rgb: 0x5b5b66).cgColor, UIColor(rgb: 0x2c2c33).cgColor] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0]) {
            context.cgContext.drawLinearGradient(gradient, start: CGPoint(), end: CGPoint(x: size.width, y: size.height), options: [])
        }
        let config = UIImage.SymbolConfiguration(pointSize: 130.0, weight: .regular)
        if let note = UIImage(systemName: "music.note", withConfiguration: config)?.withTintColor(UIColor(white: 1.0, alpha: 0.42), renderingMode: .alwaysOriginal) {
            note.draw(at: CGPoint(x: (size.width - note.size.width) / 2.0, y: (size.height - note.size.height) / 2.0))
        }
    }
}

private struct AyuPlayerTrack {
    let itemId: SharedMediaPlaylistItemId?
    let spotifyURI: String?
    let isSpotifySaved: Bool
    let title: String
    let artist: String
    let hasArtist: Bool
    let rawTitle: String?
    let rawPerformer: String?
    let albumArt: SharedMediaPlaybackAlbumArt?
    let fileReference: FileMediaReference?
    let isCopyProtected: Bool
    let isLossless: Bool
    let duration: Double
    let isLong: Bool
    let messageId: EngineMessage.Id?
}

private struct AyuQueueEntry {
    let message: Message
    let title: String
    let artist: String
    let albumArt: SharedMediaPlaybackAlbumArt?
    let fileReference: FileMediaReference?
}

private enum AyuPlayerSource {
    case telegram
    case spotify
}

private enum AyuPlayerMode {
    case nowPlaying
    case lyrics
    case queue
}

private final class AyuQueueCell: UITableViewCell {
    static let reuseIdentifier = "AyuQueueCell"

    let artworkView = UIImageView()
    let titleLabel = UILabel()
    let artistLabel = UILabel()
    let separator = UIView()
    private let artworkDisposable = MetaDisposable()
    private var messageId: MessageId?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.backgroundColor = .clear
        self.contentView.backgroundColor = .clear
        let selected = UIView()
        selected.backgroundColor = UIColor(white: 1.0, alpha: 0.1)
        selected.layer.cornerRadius = 10.0
        self.selectedBackgroundView = selected
        self.artworkView.contentMode = .scaleAspectFill
        self.artworkView.clipsToBounds = true
        self.artworkView.layer.cornerRadius = 5.0
        self.artworkView.backgroundColor = UIColor(white: 1.0, alpha: 0.1)
        self.contentView.addSubview(self.artworkView)
        self.titleLabel.font = UIFont.systemFont(ofSize: 16.0, weight: .regular)
        self.titleLabel.textColor = .white
        self.contentView.addSubview(self.titleLabel)
        self.artistLabel.font = UIFont.systemFont(ofSize: 14.0, weight: .regular)
        self.artistLabel.textColor = UIColor(white: 1.0, alpha: 0.55)
        self.contentView.addSubview(self.artistLabel)
        self.separator.backgroundColor = UIColor(white: 1.0, alpha: 0.12)
        self.contentView.addSubview(self.separator)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.artworkDisposable.dispose()
    }

    func configure(entry: AyuQueueEntry, engine: TelegramEngine) {
        self.titleLabel.text = entry.title
        self.artistLabel.text = entry.artist
        if self.messageId != entry.message.id {
            self.messageId = entry.message.id
            self.artworkView.image = nil
            self.artworkDisposable.set(ayuArtworkSignal(engine: engine, fileReference: entry.fileReference, albumArt: entry.albumArt, thumbnail: true, side: 120.0, placeholder: true).start(next: { [weak self] image in
                self?.artworkView.image = image
            }))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = self.contentView.bounds.width
        let height = self.contentView.bounds.height
        self.selectedBackgroundView?.frame = self.bounds.insetBy(dx: 12.0, dy: 2.0)
        self.artworkView.frame = CGRect(x: 24.0, y: floor((height - 46.0) / 2.0), width: 46.0, height: 46.0)
        let textX: CGFloat = 24.0 + 46.0 + 14.0
        self.titleLabel.frame = CGRect(x: textX, y: floor(height / 2.0) - 20.0, width: width - textX - 24.0, height: 20.0)
        self.artistLabel.frame = CGRect(x: textX, y: floor(height / 2.0) + 1.0, width: width - textX - 24.0, height: 18.0)
        self.separator.frame = CGRect(x: textX, y: height - 0.5, width: width - textX - 24.0, height: 0.5)
    }
}

private final class AyuSpotifyStatusPanel: UIView {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let textLabel = UILabel()
    private let button = UIButton(type: .custom)
    private let spinner = UIActivityIndicatorView(style: .medium)
    var action: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.iconView.contentMode = .center
        self.iconView.tintColor = UIColor(white: 1.0, alpha: 0.85)
        self.addSubview(self.iconView)
        self.titleLabel.font = UIFont.systemFont(ofSize: 20.0, weight: .semibold)
        self.titleLabel.textColor = .white
        self.titleLabel.textAlignment = .center
        self.titleLabel.numberOfLines = 2
        self.addSubview(self.titleLabel)
        self.textLabel.font = UIFont.systemFont(ofSize: 15.0, weight: .regular)
        self.textLabel.textColor = UIColor(white: 1.0, alpha: 0.62)
        self.textLabel.textAlignment = .center
        self.textLabel.numberOfLines = 0
        self.addSubview(self.textLabel)
        self.button.backgroundColor = UIColor(white: 1.0, alpha: 0.2)
        self.button.layer.cornerRadius = 22.0
        self.button.layer.cornerCurve = .continuous
        self.button.titleLabel?.font = UIFont.systemFont(ofSize: 16.0, weight: .semibold)
        self.button.setTitleColor(.white, for: .normal)
        self.button.setTitleColor(UIColor(white: 1.0, alpha: 0.5), for: .highlighted)
        self.button.addTarget(self, action: #selector(self.buttonPressed), for: .touchUpInside)
        self.addSubview(self.button)
        self.spinner.color = .white
        self.spinner.hidesWhenStopped = true
        self.addSubview(self.spinner)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(symbol: String, title: String, text: String, button: String?, loading: Bool) {
        self.iconView.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 40.0, weight: .regular))
        self.titleLabel.text = title
        self.textLabel.text = text
        self.textLabel.isHidden = text.isEmpty
        if let button {
            self.button.setTitle(button, for: .normal)
            self.button.isHidden = false
        } else {
            self.button.isHidden = true
        }
        if loading {
            self.spinner.startAnimating()
        } else {
            self.spinner.stopAnimating()
        }
        self.setNeedsLayout()
    }

    @objc private func buttonPressed() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        self.action?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = self.bounds.width
        let textWidth = max(0.0, width - 24.0)
        let iconHeight: CGFloat = 52.0
        let titleHeight = ceil(self.titleLabel.sizeThatFits(CGSize(width: textWidth, height: 100.0)).height)
        let textHeight = self.textLabel.isHidden ? 0.0 : ceil(self.textLabel.sizeThatFits(CGSize(width: textWidth, height: 400.0)).height)
        let buttonHeight: CGFloat = self.button.isHidden ? 0.0 : 44.0
        let spinnerHeight: CGFloat = self.spinner.isAnimating ? 30.0 : 0.0
        var total = iconHeight + 14.0 + titleHeight
        if textHeight > 0.0 {
            total += 8.0 + textHeight
        }
        if buttonHeight > 0.0 {
            total += 22.0 + buttonHeight
        }
        if spinnerHeight > 0.0 {
            total += 18.0 + spinnerHeight
        }
        var y = floor((self.bounds.height - total) / 2.0)
        self.iconView.frame = CGRect(x: 0.0, y: y, width: width, height: iconHeight)
        y += iconHeight + 14.0
        self.titleLabel.frame = CGRect(x: 12.0, y: y, width: textWidth, height: titleHeight)
        y += titleHeight
        if textHeight > 0.0 {
            y += 8.0
            self.textLabel.frame = CGRect(x: 12.0, y: y, width: textWidth, height: textHeight)
            y += textHeight
        }
        if buttonHeight > 0.0 {
            y += 22.0
            let titleWidth = ceil(self.button.titleLabel?.sizeThatFits(CGSize(width: textWidth, height: 44.0)).width ?? 0.0)
            let buttonWidth = min(textWidth, max(150.0, titleWidth + 52.0))
            self.button.frame = CGRect(x: floor((width - buttonWidth) / 2.0), y: y, width: buttonWidth, height: buttonHeight)
            y += buttonHeight
        }
        if spinnerHeight > 0.0 {
            y += 18.0
            self.spinner.frame = CGRect(x: floor((width - 30.0) / 2.0), y: y, width: 30.0, height: 30.0)
        }
    }
}

final class AyuMusicPlayerController: ViewController, OverlayAudioPlayerController, UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate {
    private let context: AccountContext
    private let chatLocation: ChatLocation
    private let type: MediaManagerPlayerType
    private let initialMessageId: EngineMessage.Id
    private let initialOrder: MusicPlaybackSettingsOrder
    private let playlistLocation: SharedMediaPlaylistLocation?
    private weak var parentNavigationController: NavigationController?
    private let presentationData: PresentationData
    private let locale: String

    private let rootView = UIView()
    private let background = AyuMusicPlayerBackground()
    private let grabber = UIView()
    private let artworkShadow = UIView()
    private let artworkView = UIImageView()
    private let titleLabel = UILabel()
    private let artistButton = UIButton(type: .custom)
    private let explicitBadge = UILabel()
    private let headerTitleLabel = UILabel()
    private let headerArtistLabel = UILabel()
    private let headerExplicitBadge = UILabel()
    private let starButton = AyuPlayerIconButton(symbol: "star", pointSize: 15.0, weight: .semibold)
    private let moreButton = UIButton(type: .custom)
    private let moreBackground = UIView()
    private let lyricsContainer = UIView()
    private let lyricsMask = CAGradientLayer()
    private let lyricsView = AyuMusicPlayerLyricsView()
    private let queueContainer = UIView()
    private let queueMask = CAGradientLayer()
    private let shufflePill = AyuPlayerPillButton(symbol: "shuffle", title: nil)
    private let repeatPill = AyuPlayerPillButton(symbol: "repeat", title: nil)
    private let reversePill = AyuPlayerPillButton(symbol: "arrow.up.arrow.down", title: nil)
    private let queueTitleLabel = UILabel()
    private let queueEmptyLabel = UILabel()
    private let queueTable = UITableView(frame: CGRect(), style: .plain)
    private let scrubber: AyuPlayerScrubber
    private let backwardButton = AyuPlayerIconButton(symbol: "backward.fill", pointSize: 30.0)
    private let playButton = AyuPlayerIconButton(symbol: "pause.fill", pointSize: 42.0)
    private let forwardButton = AyuPlayerIconButton(symbol: "forward.fill", pointSize: 30.0)
    private let volumeView = AyuPlayerVolumeView()
    private let lyricsButton = AyuPlayerIconButton(symbol: "quote.bubble", pointSize: 19.0, weight: .medium)
    private let queueButton = AyuPlayerIconButton(symbol: "list.bullet", pointSize: 19.0, weight: .medium)
    private let routeContainer = UIView()
    private let routePicker = AVRoutePickerView()
    private let routeLabel = UILabel()
    private let contextCaptionLabel = UILabel()
    private let contextTitleLabel = UILabel()
    private let spotifyPanel = AyuSpotifyStatusPanel()

    private var source: AyuPlayerSource = .telegram
    private var telegramState: SharedMediaPlayerItemPlaybackState?
    private var spotifyState: AyuSpotifyPlayerState?
    private var spotifyConnection: AyuSpotifyConnection = .unavailable
    private var spotifyPanelVisible = false
    private var hasSpotifyArtwork = false
    private var playingApplied = false
    private let spotifyDisposable = MetaDisposable()
    private let spotifyConnectionDisposable = MetaDisposable()
    private var spotifyObserver: NSObjectProtocol?

    private var validLayout: ContainerViewLayout?
    private var mode: AyuPlayerMode = .nowPlaying
    private var controlsHidden = false
    private var lastInteraction: Double = 0.0
    private var animatedIn = false
    private var isDismissing = false

    private var currentState: SharedMediaPlayerItemPlaybackState?
    private var currentStatus: MediaPlayerStatus?
    private var currentTrack: AyuPlayerTrack?
    private var artworkResolvedGeneration = 0
    private var currentMatch: AyuTrackMatch?
    private var isPlaying = false
    private var lastSeekId: Int?
    private var savedIds: Set<Int64>?
    private var artworkGeneration = 0
    private var hasRemoteArtwork = false
    private var lyricsAvailable = false
    private var rateBeforeSeek: AudioPlaybackRate?
    private var seekTimer: SwiftSignalKit.Timer?

    private var queueMessages: [Message] = []
    private var queueLocation: SharedMediaPlaylistLocation?
    private var queueIsSavedMusic = false
    private var upNext: [AyuQueueEntry] = []

    private var displayLink: CADisplayLink?
    private var smoothedLyricsTime: Double?
    private var smoothedLyricsStamp: Double = 0.0
    private let statusDisposable = MetaDisposable()
    private let lyricsDisposable = MetaDisposable()
    private let artworkDisposable = MetaDisposable()
    private let remoteArtworkDisposable = MetaDisposable()
    private let savedIdsDisposable = MetaDisposable()
    private let queueDisposable = MetaDisposable()
    private let saveToFilesDisposable = MetaDisposable()
    private var accountInUseDisposable: Disposable?
    private var routeObserver: NSObjectProtocol?

    init(context: AccountContext, chatLocation: ChatLocation, type: MediaManagerPlayerType, initialMessageId: EngineMessage.Id, initialOrder: MusicPlaybackSettingsOrder, playlistLocation: SharedMediaPlaylistLocation?, parentNavigationController: NavigationController?) {
        self.context = context
        self.chatLocation = chatLocation
        self.type = type
        self.initialMessageId = initialMessageId
        self.initialOrder = initialOrder
        self.playlistLocation = playlistLocation
        self.parentNavigationController = parentNavigationController
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let locale = presentationData.strings.baseLanguageCode
        self.presentationData = presentationData
        self.locale = locale
        self.scrubber = AyuPlayerScrubber(losslessText: i18n("Ayu.Player.Lossless", locale))

        super.init(navigationBarPresentationData: nil)

        self.statusBar.statusBarStyle = .White
        self.accountInUseDisposable = context.sharedContext.setAccountUserInterfaceInUse(context.account.id)
    }

    static func spotify(context: AccountContext, parentNavigationController: NavigationController?) -> AyuMusicPlayerController {
        let peerId = context.account.peerId
        let controller = AyuMusicPlayerController(context: context, chatLocation: .peer(id: peerId), type: .music, initialMessageId: EngineMessage.Id(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 0), initialOrder: .regular, playlistLocation: nil, parentNavigationController: parentNavigationController)
        controller.source = .spotify
        return controller
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.spotifyDisposable.dispose()
        self.spotifyConnectionDisposable.dispose()
        if let spotifyObserver = self.spotifyObserver {
            NotificationCenter.default.removeObserver(spotifyObserver)
        }
        self.displayLink?.invalidate()
        self.statusDisposable.dispose()
        self.lyricsDisposable.dispose()
        self.artworkDisposable.dispose()
        self.remoteArtworkDisposable.dispose()
        self.savedIdsDisposable.dispose()
        self.queueDisposable.dispose()
        self.saveToFilesDisposable.dispose()
        self.accountInUseDisposable?.dispose()
        self.seekTimer?.invalidate()
        if let routeObserver = self.routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
        }
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNode.backgroundColor = .clear
        self.displayNodeDidLoad()
        self.setupViews()
        self.subscribe()
    }

    private func setupViews() {
        let view = self.displayNode.view
        view.addSubview(self.rootView)
        self.rootView.clipsToBounds = true
        self.rootView.backgroundColor = .black
        self.rootView.layer.cornerCurve = .continuous
        self.rootView.transform = CGAffineTransform(translationX: 0.0, y: max(UIScreen.main.bounds.height, UIScreen.main.bounds.width) + 40.0)
        self.rootView.addSubview(self.background)

        self.grabber.backgroundColor = UIColor(white: 1.0, alpha: 0.4)
        self.grabber.layer.cornerRadius = 2.5
        self.rootView.addSubview(self.grabber)

        self.contextCaptionLabel.font = UIFont.systemFont(ofSize: 11.0, weight: .semibold)
        self.contextCaptionLabel.textColor = UIColor(white: 1.0, alpha: 0.6)
        self.contextCaptionLabel.textAlignment = .center
        self.contextCaptionLabel.alpha = 0.0
        self.contextCaptionLabel.text = i18n("Ayu.Spotify.PlayingFrom", self.locale).uppercased()
        self.rootView.addSubview(self.contextCaptionLabel)
        self.contextTitleLabel.font = UIFont.systemFont(ofSize: 14.0, weight: .semibold)
        self.contextTitleLabel.textColor = .white
        self.contextTitleLabel.textAlignment = .center
        self.contextTitleLabel.lineBreakMode = .byTruncatingTail
        self.contextTitleLabel.alpha = 0.0
        self.rootView.addSubview(self.contextTitleLabel)

        self.lyricsContainer.layer.mask = self.lyricsMask
        self.lyricsMask.colors = [UIColor.clear.cgColor, UIColor.white.cgColor, UIColor.white.cgColor, UIColor.clear.cgColor]
        self.lyricsContainer.addSubview(self.lyricsView)
        self.lyricsContainer.alpha = 0.0
        self.lyricsContainer.isHidden = true
        self.rootView.addSubview(self.lyricsContainer)
        self.lyricsView.creditTexts = (i18n("Ayu.Player.LyricsFrom", self.locale), i18n("Ayu.Player.LyricsUploadedBy", self.locale), i18n("Ayu.Player.LyricsMadeBy", self.locale))
        self.lyricsView.openURL = { [weak self] url in
            self?.context.sharedContext.applicationBindings.openUrl(url)
        }
        self.lyricsView.seek = { [weak self] time in
            self?.seek(to: time)
        }
        self.lyricsView.interactionChanged = { [weak self] active in
            guard let self else {
                return
            }
            if active {
                self.registerInteraction()
            }
        }

        self.queueContainer.alpha = 0.0
        self.queueContainer.isHidden = true
        self.queueContainer.layer.mask = self.queueMask
        self.queueMask.colors = [UIColor.white.cgColor, UIColor.white.cgColor, UIColor.clear.cgColor]
        self.rootView.addSubview(self.queueContainer)
        for pill in [self.shufflePill, self.repeatPill, self.reversePill] {
            self.queueContainer.addSubview(pill)
        }
        self.shufflePill.action = { [weak self] in
            self?.toggleShuffle()
        }
        self.repeatPill.action = { [weak self] in
            self?.toggleRepeat()
        }
        self.reversePill.action = { [weak self] in
            self?.toggleReverse()
        }
        self.queueTitleLabel.text = i18n("Ayu.Player.UpNext", self.locale)
        self.queueTitleLabel.font = UIFont.systemFont(ofSize: 17.0, weight: .bold)
        self.queueTitleLabel.textColor = .white
        self.queueContainer.addSubview(self.queueTitleLabel)
        self.queueEmptyLabel.text = i18n("Ayu.Player.QueueEmpty", self.locale)
        self.queueEmptyLabel.font = UIFont.systemFont(ofSize: 15.0, weight: .regular)
        self.queueEmptyLabel.textColor = UIColor(white: 1.0, alpha: 0.5)
        self.queueEmptyLabel.textAlignment = .center
        self.queueContainer.addSubview(self.queueEmptyLabel)
        self.queueTable.backgroundColor = .clear
        self.queueTable.separatorStyle = .none
        self.queueTable.rowHeight = 62.0
        self.queueTable.indicatorStyle = .white
        self.queueTable.dataSource = self
        self.queueTable.delegate = self
        self.queueTable.contentInsetAdjustmentBehavior = .never
        self.queueTable.register(AyuQueueCell.self, forCellReuseIdentifier: AyuQueueCell.reuseIdentifier)
        self.queueContainer.addSubview(self.queueTable)

        self.artworkShadow.layer.shadowColor = UIColor.black.cgColor
        self.artworkShadow.layer.shadowOpacity = 0.4
        self.artworkShadow.layer.shadowRadius = 26.0
        self.artworkShadow.layer.shadowOffset = CGSize(width: 0.0, height: 14.0)
        self.artworkView.contentMode = .scaleAspectFill
        self.artworkView.clipsToBounds = true
        self.artworkView.layer.cornerRadius = 10.0
        self.artworkView.layer.cornerCurve = .continuous
        self.artworkView.backgroundColor = UIColor(white: 1.0, alpha: 0.08)
        self.artworkView.image = ayuPlaceholderArtwork()
        self.artworkShadow.addSubview(self.artworkView)
        self.rootView.addSubview(self.artworkShadow)
        let artworkTap = UITapGestureRecognizer(target: self, action: #selector(self.artworkTapped))
        self.artworkShadow.addGestureRecognizer(artworkTap)
        self.spotifyPanel.alpha = 0.0
        self.rootView.addSubview(self.spotifyPanel)

        self.titleLabel.font = UIFont.systemFont(ofSize: 21.0, weight: .semibold)
        self.titleLabel.textColor = .white
        self.rootView.addSubview(self.titleLabel)
        self.artistButton.titleLabel?.font = UIFont.systemFont(ofSize: 21.0, weight: .regular)
        self.artistButton.setTitleColor(UIColor(white: 1.0, alpha: 0.6), for: .normal)
        self.artistButton.setTitleColor(UIColor(white: 1.0, alpha: 0.35), for: .highlighted)
        self.artistButton.contentHorizontalAlignment = .left
        self.artistButton.titleLabel?.lineBreakMode = .byTruncatingTail
        self.artistButton.addTarget(self, action: #selector(self.artistPressed), for: .touchUpInside)
        self.rootView.addSubview(self.artistButton)

        for badge in [self.explicitBadge, self.headerExplicitBadge] {
            badge.text = "E"
            badge.font = UIFont.systemFont(ofSize: 10.0, weight: .bold)
            badge.textAlignment = .center
            badge.textColor = UIColor(white: 0.0, alpha: 0.75)
            badge.backgroundColor = UIColor(white: 1.0, alpha: 0.55)
            badge.layer.cornerRadius = 2.5
            badge.clipsToBounds = true
            badge.isHidden = true
            self.rootView.addSubview(badge)
        }

        self.headerTitleLabel.font = UIFont.systemFont(ofSize: 16.0, weight: .semibold)
        self.headerTitleLabel.textColor = .white
        self.headerTitleLabel.alpha = 0.0
        self.rootView.addSubview(self.headerTitleLabel)
        self.headerArtistLabel.font = UIFont.systemFont(ofSize: 16.0, weight: .regular)
        self.headerArtistLabel.textColor = UIColor(white: 1.0, alpha: 0.6)
        self.headerArtistLabel.alpha = 0.0
        self.rootView.addSubview(self.headerArtistLabel)

        self.starButton.highlightInset = -2.0
        self.starButton.action = { [weak self] in
            self?.toggleSaved()
        }
        self.rootView.addSubview(self.starButton)

        self.moreBackground.backgroundColor = UIColor(white: 1.0, alpha: 0.16)
        self.moreBackground.isUserInteractionEnabled = false
        self.moreBackground.layer.cornerRadius = 15.0
        self.moreButton.addSubview(self.moreBackground)
        let moreConfig = UIImage.SymbolConfiguration(pointSize: 15.0, weight: .bold)
        self.moreButton.setImage(UIImage(systemName: "ellipsis", withConfiguration: moreConfig), for: .normal)
        self.moreButton.tintColor = .white
        self.moreButton.showsMenuAsPrimaryAction = true
        self.rootView.addSubview(self.moreButton)

        self.scrubber.seek = { [weak self] time in
            self?.seek(to: time)
        }
        self.scrubber.scrubbingChanged = { [weak self] _ in
            self?.registerInteraction()
        }
        self.rootView.addSubview(self.scrubber)

        self.backwardButton.action = { [weak self] in
            self?.registerInteraction()
            self?.control(.previous)
        }
        self.forwardButton.action = { [weak self] in
            self?.registerInteraction()
            self?.control(.next)
        }
        self.playButton.action = { [weak self] in
            self?.registerInteraction()
            self?.togglePlayPause()
        }
        for button in [self.backwardButton, self.playButton, self.forwardButton] {
            self.rootView.addSubview(button)
        }
        let forwardHold = UILongPressGestureRecognizer(target: self, action: #selector(self.forwardHold(_:)))
        forwardHold.minimumPressDuration = 0.45
        self.forwardButton.addGestureRecognizer(forwardHold)
        let backwardHold = UILongPressGestureRecognizer(target: self, action: #selector(self.backwardHold(_:)))
        backwardHold.minimumPressDuration = 0.45
        self.backwardButton.addGestureRecognizer(backwardHold)

        self.rootView.addSubview(self.volumeView)

        self.lyricsButton.action = { [weak self] in
            self?.registerInteraction()
            self?.toggleMode(.lyrics)
        }
        self.queueButton.action = { [weak self] in
            self?.registerInteraction()
            self?.toggleMode(.queue)
        }
        self.lyricsButton.highlightInset = -4.0
        self.queueButton.highlightInset = -4.0
        self.rootView.addSubview(self.lyricsButton)
        self.rootView.addSubview(self.queueButton)

        self.routePicker.tintColor = UIColor(white: 1.0, alpha: 0.85)
        self.routePicker.activeTintColor = .white
        self.routePicker.prioritizesVideoDevices = false
        self.routeContainer.addSubview(self.routePicker)
        self.routeLabel.font = UIFont.systemFont(ofSize: 11.0, weight: .semibold)
        self.routeLabel.textColor = UIColor(white: 1.0, alpha: 0.6)
        self.routeLabel.textAlignment = .center
        self.routeLabel.isUserInteractionEnabled = false
        self.routeContainer.addSubview(self.routeLabel)
        self.rootView.addSubview(self.routeContainer)
        self.updateRouteName()
        self.routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main, using: { [weak self] _ in
            self?.updateRouteName()
        })

        let pan = UIPanGestureRecognizer(target: self, action: #selector(self.handlePan(_:)))
        pan.delegate = self
        self.rootView.addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(self.rootTapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        self.rootView.addGestureRecognizer(tap)

        self.updateModeButtons()
        self.applySourceAppearance()
        self.updateMenu()
    }

    private func subscribe() {
        let accountId = self.context.account.id
        self.statusDisposable.set((self.context.sharedContext.mediaManager.musicMediaPlayerState
        |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self else {
                return
            }
            if let (account, stateOrLoading, _) = value {
                if account.id != accountId {
                    return
                }
                if case let .state(state) = stateOrLoading {
                    let hadState = self.telegramState != nil
                    self.telegramState = state
                    if self.source == .telegram {
                        self.apply(state: state)
                    } else if !hadState {
                        self.updateMenu()
                    }
                }
            } else if self.telegramState != nil {
                self.telegramState = nil
                if self.source == .telegram {
                    self.currentState = nil
                    self.dismiss()
                } else {
                    self.updateMenu()
                }
            }
        }))

        self.spotifyConnectionDisposable.set((AyuSpotify.shared.connectionSignal
        |> deliverOnMainQueue).start(next: { [weak self] connection in
            guard let self else {
                return
            }
            self.spotifyConnection = connection
            if self.source == .spotify {
                self.updateSpotifyPanel()
            }
            self.updateMenu()
        }))
        self.spotifyDisposable.set((AyuSpotify.shared.stateSignal
        |> deliverOnMainQueue).start(next: { [weak self] state in
            guard let self else {
                return
            }
            self.spotifyState = state
            if self.source == .spotify {
                self.applySpotify(state)
            }
        }))
        self.spotifyObserver = NotificationCenter.default.addObserver(forName: AyuSpotify.didChange, object: nil, queue: .main, using: { [weak self] _ in
            guard let self, self.source == .spotify else {
                return
            }
            self.updateSpotifyPanel()
        })
        if self.source == .spotify {
            AyuSpotify.shared.reconnectIfPossible()
        }

        self.savedIdsDisposable.set((self.context.engine.peers.savedMusicIds()
        |> deliverOnMainQueue).start(next: { [weak self] ids in
            guard let self else {
                return
            }
            self.savedIds = ids
            self.updateStar()
        }))
    }

    private func updateRouteName() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        var name = ""
        if let output = outputs.first, output.portType != .builtInSpeaker && output.portType != .builtInReceiver {
            name = output.portName
        }
        self.routeLabel.text = name
        self.routeLabel.isHidden = name.isEmpty
        self.layoutBottomRow()
    }

    private func apply(state: SharedMediaPlayerItemPlaybackState) {
        let previousState = self.currentState
        self.currentState = state
        self.currentStatus = state.status

        if self.currentTrack == nil || !areSharedMediaPlaylistItemIdsEqual(state.item.id, self.currentTrack?.itemId) {
            self.applyTrack(state: state, animated: previousState != nil)
        } else if let track = self.currentTrack, track.duration <= 0.0, state.status.duration > 0.0 {
            self.currentTrack = AyuPlayerTrack(itemId: track.itemId, spotifyURI: nil, isSpotifySaved: false, title: track.title, artist: track.artist, hasArtist: track.hasArtist, rawTitle: track.rawTitle, rawPerformer: track.rawPerformer, albumArt: track.albumArt, fileReference: track.fileReference, isCopyProtected: track.isCopyProtected, isLossless: track.isLossless, duration: state.status.duration, isLong: track.isLong, messageId: track.messageId)
            self.loadLyrics()
        }

        let playing: Bool
        switch state.status.status {
        case .playing:
            playing = true
        case .paused:
            playing = false
        case let .buffering(_, whilePlaying, _, _):
            playing = whilePlaying
        }
        self.setPlaying(playing, animated: previousState != nil)

        if self.lastSeekId != state.status.seekId {
            let hadSeek = self.lastSeekId != nil
            self.lastSeekId = state.status.seekId
            if hadSeek {
                self.lyricsView.jump(to: self.currentPosition())
            }
        }

        self.shufflePill.isActive = state.order == .random
        self.reversePill.isActive = state.order == .reversed
        switch state.looping {
        case .none:
            self.repeatPill.isActive = false
            self.repeatPill.setSymbol("repeat")
        case .all:
            self.repeatPill.isActive = true
            self.repeatPill.setSymbol("repeat")
        case .item:
            self.repeatPill.isActive = true
            self.repeatPill.setSymbol("repeat.1")
        }

        self.updateQueueSource(state: state)
        self.rebuildUpNext()
    }

    private func setPlaying(_ playing: Bool, animated: Bool) {
        if playing == self.isPlaying && self.playingApplied {
            return
        }
        self.playingApplied = true
        self.isPlaying = playing
        self.playButton.setSymbol(playing ? "pause.fill" : "play.fill", animated: animated)
        self.background.setPaused(!playing)
        if !playing {
            self.setControlsHidden(false, animated: true)
        }
        self.registerInteraction()
        if animated {
            UIView.animate(withDuration: 0.7, delay: 0.0, usingSpringWithDamping: playing ? 0.62 : 0.82, initialSpringVelocity: 0.0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                self.updateArtworkTransform()
            })
        } else {
            self.updateArtworkTransform()
        }
    }

    private func applySourceAppearance() {
        let isSpotify = self.source == .spotify
        self.reversePill.isHidden = isSpotify
        self.scrubber.isLossless = false
        if isSpotify {
            self.queueTitleLabel.text = self.spotifyState.flatMap { $0.contextTitle.isEmpty ? nil : $0.contextTitle } ?? "Spotify"
            self.queueEmptyLabel.text = i18n("Ayu.Spotify.QueueUnavailable", self.locale)
            self.queueEmptyLabel.numberOfLines = 0
            self.queueEmptyLabel.isHidden = false
        } else {
            self.queueTitleLabel.text = i18n("Ayu.Player.UpNext", self.locale)
            self.queueEmptyLabel.text = i18n("Ayu.Player.QueueEmpty", self.locale)
            self.queueEmptyLabel.numberOfLines = 1
        }
        self.updateSpotifyPanel()
    }

    private func switchSource(_ source: AyuPlayerSource) {
        if self.source == source {
            return
        }
        if source == .telegram && self.telegramState == nil {
            return
        }
        UISelectionFeedbackGenerator().selectionChanged()
        self.source = source
        self.currentTrack = nil
        self.currentMatch = nil
        self.currentState = nil
        self.currentStatus = nil
        self.playingApplied = false
        self.lastSeekId = nil
        self.queueLocation = nil
        self.queueMessages = []
        self.queueDisposable.set(nil)
        self.upNext = []
        self.queueTable.reloadData()
        self.seekTimer?.invalidate()
        self.seekTimer = nil
        self.applySourceAppearance()
        switch source {
        case .telegram:
            if let state = self.telegramState {
                self.apply(state: state)
            }
        case .spotify:
            AyuSpotify.shared.reconnectIfPossible()
            self.applySpotify(self.spotifyState)
        }
        self.updateMenu()
        self.layoutViews(animated: true)
    }

    private func applySpotify(_ state: AyuSpotifyPlayerState?) {
        guard let state else {
            if self.currentTrack != nil || !self.playingApplied {
                self.currentTrack = nil
                self.currentMatch = nil
                self.lyricsDisposable.set(nil)
                self.remoteArtworkDisposable.set(nil)
                self.artworkGeneration += 1
                self.hasSpotifyArtwork = false
                self.setArtwork(nil, animated: true)
                self.titleLabel.text = "Spotify"
                self.artistButton.setTitle("", for: .normal)
                self.headerTitleLabel.text = "Spotify"
                self.headerArtistLabel.text = ""
                self.explicitBadge.isHidden = true
                self.headerExplicitBadge.isHidden = true
                self.lyricsView.setState(.missing, loadingText: i18n("Ayu.Player.LyricsLoading", self.locale), missingText: i18n("Ayu.Player.LyricsMissing", self.locale), unsyncedText: i18n("Ayu.Player.LyricsUnsynced", self.locale))
                self.updateLyricsAvailability(nil)
                self.updateStar()
            }
            self.currentStatus = nil
            self.setPlaying(false, animated: true)
            self.updateSpotifyPanel()
            self.updateMenu()
            return
        }
        let duration = Double(state.track.durationMs) / 1000.0
        let position = Double(state.positionMs) / 1000.0
        let hadStatus = self.currentStatus != nil
        let expected = self.currentPosition()
        let trackChanged = self.currentTrack?.spotifyURI != state.track.uri
        self.currentStatus = MediaPlayerStatus(generationTimestamp: state.receivedAt, duration: duration, dimensions: CGSize(), timestamp: position, baseRate: max(0.1, state.playbackSpeed), seekId: 0, status: state.isPaused ? .paused : .playing, soundEnabled: true)
        if trackChanged {
            self.applySpotifyTrack(state, animated: self.currentTrack != nil)
        } else if let track = self.currentTrack, track.isSpotifySaved != state.track.isSaved {
            self.currentTrack = AyuPlayerTrack(itemId: nil, spotifyURI: track.spotifyURI, isSpotifySaved: state.track.isSaved, title: track.title, artist: track.artist, hasArtist: track.hasArtist, rawTitle: track.rawTitle, rawPerformer: track.rawPerformer, albumArt: nil, fileReference: nil, isCopyProtected: false, isLossless: false, duration: track.duration, isLong: track.isLong, messageId: nil)
            self.updateStar()
        }
        self.setPlaying(!state.isPaused, animated: hadStatus)
        if !trackChanged && hadStatus && abs(expected - position) > 1.5 {
            self.lyricsView.jump(to: position)
        }
        self.shufflePill.isActive = state.isShuffling
        self.shufflePill.alpha = state.canToggleShuffle ? 1.0 : 0.45
        self.repeatPill.alpha = state.canRepeatContext || state.canRepeatTrack ? 1.0 : 0.45
        switch state.repeatMode {
        case .off:
            self.repeatPill.isActive = false
            self.repeatPill.setSymbol("repeat")
        case .context:
            self.repeatPill.isActive = true
            self.repeatPill.setSymbol("repeat")
        case .track:
            self.repeatPill.isActive = true
            self.repeatPill.setSymbol("repeat.1")
        }
        self.forwardButton.imageView.alpha = state.canSkipNext ? 1.0 : 0.4
        self.backwardButton.imageView.alpha = state.canSkipPrevious || state.canSeek ? 1.0 : 0.4
        let contextTitle = state.contextTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let contextChanged = (self.contextTitleLabel.text ?? "") != contextTitle
        self.contextTitleLabel.text = contextTitle
        self.queueTitleLabel.text = contextTitle.isEmpty ? "Spotify" : contextTitle
        let panelChanged = self.updateSpotifyPanel()
        if contextChanged || panelChanged {
            self.layoutViews(animated: hadStatus)
        } else {
            self.applyControlAvailability()
        }
    }

    private func applySpotifyTrack(_ state: AyuSpotifyPlayerState, animated: Bool) {
        let info = state.track
        var displayTitle = info.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if displayTitle.isEmpty {
            displayTitle = self.presentationData.strings.MediaPlayer_UnknownTrack
        }
        var displayArtist = info.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasArtist = !displayArtist.isEmpty
        if displayArtist.isEmpty {
            displayArtist = info.album.isEmpty ? self.presentationData.strings.MediaPlayer_UnknownArtist : info.album
        }
        let track = AyuPlayerTrack(itemId: nil, spotifyURI: info.uri, isSpotifySaved: info.isSaved, title: displayTitle, artist: displayArtist, hasArtist: hasArtist, rawTitle: info.name, rawPerformer: hasArtist ? info.artist : nil, albumArt: nil, fileReference: nil, isCopyProtected: false, isLossless: false, duration: Double(info.durationMs) / 1000.0, isLong: info.isEpisode, messageId: nil)
        self.applyTrackInfo(track, animated: animated)
    }

    @discardableResult
    private func updateSpotifyPanel() -> Bool {
        let visible = self.source == .spotify && self.spotifyState == nil
        if visible {
            let shared = AyuSpotify.shared
            switch self.spotifyConnection {
            case .unavailable, .notConfigured:
                self.spotifyPanel.update(symbol: "gearshape.2.fill", title: i18n("Ayu.Spotify.Status.NotConfigured", self.locale), text: i18n("Ayu.Spotify.SetupHint", self.locale), button: i18n("Ayu.Spotify.SetUp", self.locale), loading: false)
                self.spotifyPanel.action = { [weak self] in
                    self?.openSpotifySetup()
                }
            case .disconnected:
                if shared.lastError == .notInstalled {
                    self.spotifyPanel.update(symbol: "exclamationmark.circle.fill", title: i18n("Ayu.Spotify.NotInstalled", self.locale), text: i18n("Ayu.Spotify.NotInstalledInfo", self.locale), button: nil, loading: false)
                    self.spotifyPanel.action = nil
                } else {
                    var text = i18n("Ayu.Spotify.ConnectInfo", self.locale)
                    if case let .authorization(reason) = shared.lastError {
                        text = i18n("Ayu.Spotify.AuthFailed", self.locale) + (reason.isEmpty ? "" : "\n" + reason)
                    } else if shared.lastError == .connection {
                        text = i18n("Ayu.Spotify.ConnectionFailed", self.locale)
                    }
                    self.spotifyPanel.update(symbol: "dot.radiowaves.left.and.right", title: i18n("Ayu.Spotify.Status.Disconnected", self.locale), text: text, button: i18n("Ayu.Spotify.Connect", self.locale), loading: false)
                    self.spotifyPanel.action = {
                        if AyuSpotify.shared.lastError == .connection {
                            AyuSpotify.shared.authorize()
                        } else {
                            AyuSpotify.shared.connect()
                        }
                    }
                }
            case .connecting:
                self.spotifyPanel.update(symbol: "dot.radiowaves.left.and.right", title: i18n("Ayu.Spotify.Status.Connecting", self.locale), text: "", button: nil, loading: true)
                self.spotifyPanel.action = nil
            case .connected:
                self.spotifyPanel.update(symbol: "music.note", title: i18n("Ayu.Spotify.NothingPlaying", self.locale), text: i18n("Ayu.Spotify.NothingPlayingInfo", self.locale), button: i18n("Ayu.Spotify.OpenApp", self.locale), loading: false)
                self.spotifyPanel.action = {
                    AyuSpotify.shared.openSpotify()
                }
            }
        }
        if visible == self.spotifyPanelVisible {
            return false
        }
        self.spotifyPanelVisible = visible
        if visible && self.mode != .nowPlaying {
            self.mode = .nowPlaying
            self.updateModeButtons()
        }
        self.layoutViews(animated: self.validLayout != nil)
        return true
    }

    private func openSpotifySetup() {
        ayuGramSpotifySettingsMenu(context: self.context, present: { [weak self] controller in
            self?.present(controller, in: .window(.root))
        })
    }

    private func applyControlAvailability() {
        let enabled = !self.spotifyPanelVisible
        var canSeek = enabled
        if self.source == .spotify {
            canSeek = enabled && (self.spotifyState?.canSeek ?? false)
        } else {
            self.forwardButton.imageView.alpha = 1.0
            self.backwardButton.imageView.alpha = 1.0
            self.shufflePill.alpha = 1.0
            self.repeatPill.alpha = 1.0
        }
        self.scrubber.isUserInteractionEnabled = canSeek
        for view in [self.playButton, self.backwardButton, self.forwardButton, self.lyricsButton, self.queueButton] as [UIView] {
            view.isUserInteractionEnabled = enabled
        }
    }

    private func applyTrack(state: SharedMediaPlayerItemPlaybackState, animated: Bool) {
        var title: String?
        var performer: String?
        var albumArt: SharedMediaPlaybackAlbumArt?
        var isLong = false
        if let displayData = state.item.displayData, case let .music(titleValue, performerValue, albumArtValue, longValue, _) = displayData {
            title = titleValue
            performer = performerValue
            albumArt = albumArtValue
            isLong = longValue
        }
        var fileReference: FileMediaReference?
        var isCopyProtected = false
        if let source = state.item.playbackData?.source, case let .telegramFile(reference, copyProtected, _) = source {
            fileReference = reference
            isCopyProtected = copyProtected
        }
        let fileName = fileReference?.media.fileName
        let mimeType = fileReference?.media.mimeType.lowercased() ?? ""
        var isLossless = mimeType.contains("flac")
        if let fileName, (fileName as NSString).pathExtension.lowercased() == "flac" {
            isLossless = true
        }
        var duration = state.status.duration
        if duration <= 0.0, let fileDuration = fileReference?.media.duration {
            duration = Double(fileDuration)
        }
        var displayTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if displayTitle.isEmpty, let fileName {
            displayTitle = (fileName as NSString).deletingPathExtension
        }
        if displayTitle.isEmpty {
            displayTitle = self.presentationData.strings.MediaPlayer_UnknownTrack
        }
        var displayArtist = performer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasArtist = !displayArtist.isEmpty
        if displayArtist.isEmpty {
            displayArtist = self.presentationData.strings.MediaPlayer_UnknownArtist
        }
        let messageId = (state.item.id as? PeerMessagesMediaPlaylistItemId)?.messageId

        let track = AyuPlayerTrack(itemId: state.item.id, spotifyURI: nil, isSpotifySaved: false, title: displayTitle, artist: displayArtist, hasArtist: hasArtist, rawTitle: title, rawPerformer: performer, albumArt: albumArt, fileReference: fileReference, isCopyProtected: isCopyProtected, isLossless: isLossless, duration: duration, isLong: isLong, messageId: messageId)
        self.applyTrackInfo(track, animated: animated)
    }

    private func applyTrackInfo(_ track: AyuPlayerTrack, animated: Bool) {
        self.currentTrack = track
        self.currentMatch = nil
        self.scrubber.isLossless = track.isLossless
        self.scrubber.slider.fineScrubbing = track.isLong

        let updateTexts = {
            self.titleLabel.text = track.title
            self.artistButton.setTitle(track.artist, for: .normal)
            self.headerTitleLabel.text = track.title
            self.headerArtistLabel.text = track.artist
            self.explicitBadge.isHidden = true
            self.headerExplicitBadge.isHidden = true
        }
        if animated {
            UIView.transition(with: self.rootView, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction], animations: updateTexts)
        } else {
            updateTexts()
        }

        self.loadArtwork(track: track, animated: animated)
        self.loadLyrics()
        self.updateStar()
        self.updateMenu()
        self.layoutViews(animated: false)
    }

    private func loadArtwork(track: AyuPlayerTrack, animated: Bool) {
        self.artworkGeneration += 1
        let generation = self.artworkGeneration
        self.hasRemoteArtwork = false
        self.hasSpotifyArtwork = false
        self.remoteArtworkDisposable.set(nil)
        if track.spotifyURI != nil {
            self.artworkDisposable.set(nil)
            AyuSpotify.shared.fetchArtwork(side: 720.0, completion: { [weak self] image in
                guard let self, self.artworkGeneration == generation else {
                    return
                }
                if let image {
                    self.hasSpotifyArtwork = true
                    self.setArtwork(image, animated: animated)
                } else if !self.hasRemoteArtwork {
                    self.setArtwork(nil, animated: animated)
                }
            })
            return
        }
        var isFirst = true
        self.artworkResolvedGeneration = 0
        self.artworkDisposable.set(ayuArtworkSignal(engine: self.context.engine, fileReference: track.fileReference, albumArt: track.albumArt, thumbnail: false, side: 720.0, placeholder: false).start(next: { [weak self] image in
            guard let self, self.artworkGeneration == generation, !self.hasRemoteArtwork else {
                return
            }
            if image == nil && !isFirst {
                return
            }
            let crossfade = animated && isFirst
            isFirst = false
            self.artworkResolvedGeneration = generation
            self.setArtwork(image, animated: crossfade)
        }, completed: { [weak self] in
            guard let self, self.artworkGeneration == generation, !self.hasRemoteArtwork, self.artworkResolvedGeneration != generation else {
                return
            }
            self.artworkResolvedGeneration = generation
            self.setArtwork(nil, animated: animated)
        }))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: { [weak self] in
            guard let self, self.artworkGeneration == generation, !self.hasRemoteArtwork, self.artworkResolvedGeneration != generation else {
                return
            }
            self.setArtwork(nil, animated: animated)
        })
    }

    private func setArtwork(_ image: UIImage?, animated: Bool) {
        let resolved = image ?? ayuPlaceholderArtwork()
        if animated {
            UIView.transition(with: self.artworkView, duration: 0.35, options: [.transitionCrossDissolve, .allowUserInteraction], animations: {
                self.artworkView.image = resolved
            })
        } else {
            self.artworkView.image = resolved
        }
        self.background.setImage(resolved, animated: true)
    }

    private func loadLyrics() {
        let loading = i18n("Ayu.Player.LyricsLoading", self.locale)
        let missing = i18n("Ayu.Player.LyricsMissing", self.locale)
        let unsynced = i18n("Ayu.Player.LyricsUnsynced", self.locale)
        guard let track = self.currentTrack, let query = AyuLyricsProvider.query(title: track.rawTitle, performer: track.rawPerformer, fileName: track.fileReference?.media.fileName, duration: track.duration) else {
            self.lyricsDisposable.set(nil)
            self.lyricsView.setState(.missing, loadingText: loading, missingText: missing, unsyncedText: unsynced)
            self.updateLyricsAvailability(nil)
            return
        }
        self.lyricsView.setState(.loading, loadingText: loading, missingText: missing, unsyncedText: unsynced)
        let generation = self.artworkGeneration
        self.lyricsDisposable.set((AyuLyricsProvider.shared.lyrics(for: query, spotifyURI: track.spotifyURI)
        |> deliverOnMainQueue).start(next: { [weak self] lyrics, match in
            guard let self, self.artworkGeneration == generation else {
                return
            }
            if let lyrics, !lyrics.lines.isEmpty {
                self.lyricsView.setState(.lyrics(lyrics), loadingText: loading, missingText: missing, unsyncedText: unsynced)
            } else {
                self.lyricsView.setState(.missing, loadingText: loading, missingText: missing, unsyncedText: unsynced)
            }
            self.updateLyricsAvailability(lyrics)
            self.applyMatch(match, generation: generation)
            self.lyricsView.jump(to: self.currentPosition())
        }))
    }

    private func updateLyricsAvailability(_ lyrics: AyuLyrics?) {
        self.lyricsAvailable = lyrics.map { !$0.lines.isEmpty } ?? false
        self.refreshLyricsButton()
    }

    private func refreshLyricsButton() {
        self.lyricsButton.imageView.alpha = self.lyricsAvailable || self.mode == .lyrics ? 1.0 : 0.45
    }

    private func applyMatch(_ match: AyuTrackMatch?, generation: Int) {
        if self.currentMatch == match {
            return
        }
        self.currentMatch = match
        let explicit = match?.isExplicit ?? false
        UIView.transition(with: self.rootView, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction], animations: {
            self.explicitBadge.isHidden = !explicit
            self.headerExplicitBadge.isHidden = !explicit
        })
        self.layoutViews(animated: false)
        guard let url = match?.artworkURL, !self.hasSpotifyArtwork else {
            return
        }
        self.remoteArtworkDisposable.set((AyuLyricsProvider.shared.artwork(url)
        |> deliverOnMainQueue).start(next: { [weak self] image in
            guard let self, let image, self.artworkGeneration == generation, !self.hasSpotifyArtwork else {
                return
            }
            self.hasRemoteArtwork = true
            self.setArtwork(image, animated: true)
        }))
    }

    private func updateStar() {
        if self.source == .spotify {
            guard let track = self.currentTrack, track.spotifyURI != nil, !(self.spotifyState?.track.isAdvertisement ?? false), !AyuSpotify.shared.isAppleMusicActive else {
                self.starButton.isHidden = true
                return
            }
            self.starButton.isHidden = false
            self.starButton.setSymbol(track.isSpotifySaved ? "heart.fill" : "heart", animated: true)
            return
        }
        guard let track = self.currentTrack, let fileReference = track.fileReference, !track.isCopyProtected else {
            self.starButton.isHidden = true
            return
        }
        self.starButton.isHidden = false
        let saved = self.savedIds?.contains(fileReference.media.fileId.id) == true
        self.starButton.setSymbol(saved ? "star.fill" : "star", animated: true)
    }

    private func toggleSaved() {
        if self.source == .spotify {
            guard let track = self.currentTrack, track.spotifyURI != nil else {
                return
            }
            let saved = !track.isSpotifySaved
            AyuSpotify.shared.setSaved(saved)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            let icon = generateTintedImage(image: UIImage(systemName: saved ? "heart.fill" : "heart.slash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22.0, weight: .semibold)), color: .white) ?? UIImage()
            let controller = UndoOverlayController(
                presentationData: self.presentationData,
                content: .universalImage(image: icon, size: nil, title: nil, text: i18n(saved ? "Ayu.Spotify.Liked" : "Ayu.Spotify.Unliked", self.locale), customUndoText: nil, timeout: 3.0),
                elevatedLayout: false,
                action: { _ in
                    return false
                }
            )
            self.present(controller, in: .current)
            return
        }
        guard let track = self.currentTrack, let fileReference = track.fileReference else {
            return
        }
        let saved = self.savedIds?.contains(fileReference.media.fileId.id) == true
        let strings = self.presentationData.strings
        if saved {
            let _ = self.context.engine.peers.removeSavedMusic(file: fileReference).start()
            self.savedIds?.remove(fileReference.media.fileId.id)
        } else {
            let _ = self.context.engine.peers.addSavedMusic(file: fileReference).start()
            if self.savedIds == nil {
                self.savedIds = Set()
            }
            self.savedIds?.insert(fileReference.media.fileId.id)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        self.updateStar()
        let icon = generateTintedImage(image: UIImage(bundleImageName: "Peer Info/SavedMusic"), color: .white) ?? UIImage()
        let controller = UndoOverlayController(
            presentationData: self.presentationData,
            content: .universalImage(image: icon, size: nil, title: nil, text: saved ? strings.MediaPlayer_SavedMusic_RemovedFromProfile : strings.MediaPlayer_SavedMusic_AddedToProfile, customUndoText: nil, timeout: 3.0),
            elevatedLayout: false,
            action: { _ in
                return false
            }
        )
        self.present(controller, in: .current)
    }

    private func updateMenu() {
        let strings = self.presentationData.strings
        var actions: [UIMenuElement] = []
        let track = self.currentTrack
        if self.source == .spotify {
            if self.spotifyState != nil {
                actions.append(UIAction(title: AyuSpotify.shared.isAppleMusicActive ? i18n("Ayu.AppleMusic.Open", self.locale) : i18n("Ayu.Spotify.OpenApp", self.locale), image: UIImage(systemName: "arrow.up.forward.app"), handler: { _ in
                    AyuSpotify.shared.openSpotify()
                }))
            }
            if let track, track.hasArtist {
                let artist = track.artist
                actions.append(UIAction(title: i18n("Ayu.Player.SearchArtist", self.locale), image: UIImage(systemName: "magnifyingglass"), handler: { [weak self] _ in
                    guard let self else {
                        return
                    }
                    self.context.sharedContext.openSearch(filter: .music, query: artist)
                    self.dismiss()
                }))
            }
            var footer: [UIMenuElement] = []
            if self.telegramState != nil {
                footer.append(UIAction(title: i18n("Ayu.Spotify.SwitchToTelegram", self.locale), image: UIImage(systemName: "paperplane"), handler: { [weak self] _ in
                    self?.switchSource(.telegram)
                }))
            }
            footer.append(UIAction(title: i18n("Ayu.Spotify.Settings", self.locale), image: UIImage(systemName: "gearshape"), handler: { [weak self] _ in
                self?.openSpotifySetup()
            }))
            if self.spotifyConnection == .connected || self.spotifyConnection == .connecting {
                footer.append(UIAction(title: i18n("Ayu.Spotify.Disconnect", self.locale), image: UIImage(systemName: "xmark.circle"), attributes: .destructive, handler: { _ in
                    AyuSpotify.shared.disconnect()
                }))
            }
            actions.append(UIMenu(title: "", options: .displayInline, children: footer))
            self.moreButton.menu = UIMenu(title: "", children: actions)
            return
        }
        if let track, let fileReference = track.fileReference, !track.isCopyProtected {
            actions.append(UIAction(title: strings.VoiceOver_MessageContextShare, image: UIImage(systemName: "square.and.arrow.up"), handler: { [weak self] _ in
                self?.share(fileReference: fileReference)
            }))
            actions.append(UIAction(title: strings.MediaPlayer_ContextMenu_SaveToFiles, image: UIImage(systemName: "folder"), handler: { [weak self] _ in
                self?.saveToFiles(fileReference: fileReference)
            }))
        }
        if let messageId = track?.messageId, messageId.namespace == Namespaces.Message.Cloud {
            actions.append(UIAction(title: strings.MediaPlayer_ContextMenu_ShowInChat, image: UIImage(systemName: "bubble.left"), handler: { [weak self] _ in
                guard let self else {
                    return
                }
                self.context.sharedContext.navigateToChat(accountId: self.context.account.id, peerId: messageId.peerId, messageId: messageId)
                self.dismiss()
            }))
        }
        if let track, track.hasArtist {
            let artist = track.artist
            actions.append(UIAction(title: i18n("Ayu.Player.SearchArtist", self.locale), image: UIImage(systemName: "magnifyingglass"), handler: { [weak self] _ in
                guard let self else {
                    return
                }
                self.context.sharedContext.openSearch(filter: .music, query: artist)
                self.dismiss()
            }))
        }
        var footer: [UIMenuElement] = []
        if AyuSpotify.shared.isConfigured {
            footer.append(UIAction(title: i18n("Ayu.Spotify.SwitchToSpotify", self.locale), image: UIImage(systemName: "dot.radiowaves.left.and.right"), handler: { [weak self] _ in
                self?.switchSource(.spotify)
            }))
        }
        footer.append(UIAction(title: i18n("Ayu.Player.OpenLegacy", self.locale), image: UIImage(systemName: "rectangle.stack"), handler: { [weak self] _ in
            self?.openLegacyPlayer()
        }))
        actions.append(UIMenu(title: "", options: .displayInline, children: footer))
        self.moreButton.menu = UIMenu(title: "", children: actions)
    }

    private func share(fileReference: FileMediaReference) {
        let controller = self.context.sharedContext.makeShareScreen(context: self.context, params: ShareControllerParams(subject: .media(fileReference.abstract, nil), externalShare: true))
        self.present(controller, in: .window(.root))
    }

    private func saveToFiles(fileReference: FileMediaReference) {
        self.saveToFilesDisposable.set(saveMediaToFiles(context: self.context, fileReference: fileReference, present: { [weak self] controller, arguments in
            self?.present(controller, in: .window(.root), with: arguments)
        }))
    }

    private func openLegacyPlayer() {
        let navigationController = self.parentNavigationController ?? (self.navigationController as? NavigationController)
        var messageId = self.initialMessageId
        if let current = self.currentTrack?.messageId {
            messageId = current
        }
        let controller = OverlayAudioPlayerControllerImpl(context: self.context, chatLocation: self.chatLocation, type: self.type, initialMessageId: messageId, initialOrder: self.currentState?.order ?? self.initialOrder, playlistLocation: self.playlistLocation, parentNavigationController: navigationController)
        controller.navigationPresentation = .flatModal
        self.dismiss(completion: {
            navigationController?.pushViewController(controller)
        })
    }

    private func control(_ action: SharedMediaPlayerControlAction) {
        if self.source == .spotify {
            switch action {
            case .next:
                AyuSpotify.shared.skipNext()
            case .previous:
                if self.currentPosition() > 3.0 || !(self.spotifyState?.canSkipPrevious ?? false) {
                    self.seek(to: 0.0)
                } else {
                    AyuSpotify.shared.skipPrevious()
                }
            default:
                break
            }
            return
        }
        self.context.sharedContext.mediaManager.playlistControl(action, type: .music)
    }

    private func togglePlayPause() {
        if self.source == .spotify {
            guard let state = self.spotifyState else {
                return
            }
            if state.isPaused {
                AyuSpotify.shared.resume()
            } else {
                AyuSpotify.shared.pause()
            }
            return
        }
        self.control(.playback(.togglePlayPause))
    }

    private func seek(to time: Double) {
        self.registerInteraction()
        if self.source == .spotify {
            guard let state = self.spotifyState, state.canSeek, let status = self.currentStatus else {
                return
            }
            let target = max(0.0, min(time, max(0.0, status.duration - 0.5)))
            self.currentStatus = MediaPlayerStatus(generationTimestamp: CACurrentMediaTime(), duration: status.duration, dimensions: status.dimensions, timestamp: target, baseRate: status.baseRate, seekId: status.seekId, status: status.status, soundEnabled: status.soundEnabled)
            AyuSpotify.shared.seek(positionMs: Int(target * 1000.0))
            self.lyricsView.jump(to: target)
            return
        }
        self.control(.seek(max(0.0, time)))
        if let status = self.currentStatus {
            self.currentStatus = MediaPlayerStatus(generationTimestamp: CACurrentMediaTime(), duration: status.duration, dimensions: status.dimensions, timestamp: time, baseRate: status.baseRate, seekId: status.seekId, status: status.status, soundEnabled: status.soundEnabled)
        }
        self.lyricsView.jump(to: time)
    }

    private func toggleShuffle() {
        if self.source == .spotify {
            guard let state = self.spotifyState, state.canToggleShuffle else {
                return
            }
            UISelectionFeedbackGenerator().selectionChanged()
            self.shufflePill.isActive = !state.isShuffling
            AyuSpotify.shared.setShuffle(!state.isShuffling)
            return
        }
        guard let state = self.currentState else {
            return
        }
        let order: MusicPlaybackSettingsOrder = state.order == .random ? .regular : .random
        self.setOrder(order)
    }

    private func toggleReverse() {
        guard let state = self.currentState else {
            return
        }
        let order: MusicPlaybackSettingsOrder = state.order == .reversed ? .regular : .reversed
        self.setOrder(order)
    }

    private func setOrder(_ order: MusicPlaybackSettingsOrder) {
        UISelectionFeedbackGenerator().selectionChanged()
        let _ = updateMusicPlaybackSettingsInteractively(accountManager: self.context.sharedContext.accountManager, {
            return $0.withUpdatedOrder(order)
        }).start()
        self.control(.setOrder(order))
    }

    private func toggleRepeat() {
        if self.source == .spotify {
            guard let state = self.spotifyState, state.canRepeatContext || state.canRepeatTrack else {
                return
            }
            var next: AyuSpotifyRepeatMode
            switch state.repeatMode {
            case .off:
                next = .context
            case .context:
                next = .track
            case .track:
                next = .off
            }
            if next == .context && !state.canRepeatContext {
                next = .track
            }
            if next == .track && !state.canRepeatTrack {
                next = .off
            }
            UISelectionFeedbackGenerator().selectionChanged()
            self.repeatPill.isActive = next != .off
            self.repeatPill.setSymbol(next == .track ? "repeat.1" : "repeat")
            AyuSpotify.shared.setRepeat(next)
            return
        }
        guard let state = self.currentState else {
            return
        }
        let looping: MusicPlaybackSettingsLooping
        switch state.looping {
        case .none:
            looping = .all
        case .all:
            looping = .item
        case .item:
            looping = .none
        }
        UISelectionFeedbackGenerator().selectionChanged()
        let _ = updateMusicPlaybackSettingsInteractively(accountManager: self.context.sharedContext.accountManager, {
            return $0.withUpdatedLooping(looping)
        }).start()
        self.control(.setLooping(looping))
    }

    @objc private func forwardHold(_ recognizer: UILongPressGestureRecognizer) {
        if self.source == .spotify {
            switch recognizer.state {
            case .began:
                guard self.spotifyState?.canSeek ?? false else {
                    return
                }
                self.registerInteraction()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                self.seekTimer?.invalidate()
                let timer = SwiftSignalKit.Timer(timeout: 0.25, repeat: true, completion: { [weak self] () -> Void in
                    guard let self else {
                        return
                    }
                    self.seek(to: self.currentPosition() + 3.0)
                }, queue: Queue.mainQueue())
                self.seekTimer = timer
                timer.start()
            case .ended, .cancelled, .failed:
                self.seekTimer?.invalidate()
                self.seekTimer = nil
            default:
                break
            }
            return
        }
        switch recognizer.state {
        case .began:
            self.registerInteraction()
            let current = AudioPlaybackRate(self.currentStatus?.baseRate ?? 1.0)
            self.rateBeforeSeek = current
            self.control(.setBaseRate(.x4))
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .ended, .cancelled, .failed:
            self.control(.setBaseRate(self.rateBeforeSeek ?? .x1))
            self.rateBeforeSeek = nil
        default:
            break
        }
    }

    @objc private func backwardHold(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            self.registerInteraction()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.seekTimer?.invalidate()
            let timer = SwiftSignalKit.Timer(timeout: 0.2, repeat: true, completion: { [weak self] () -> Void in
                guard let self else {
                    return
                }
                self.seek(to: max(0.0, self.currentPosition() - 2.0))
            }, queue: Queue.mainQueue())
            self.seekTimer = timer
            timer.start()
        case .ended, .cancelled, .failed:
            self.seekTimer?.invalidate()
            self.seekTimer = nil
        default:
            break
        }
    }

    @objc private func artistPressed() {
        guard let track = self.currentTrack, track.hasArtist else {
            return
        }
        self.context.sharedContext.openSearch(filter: .music, query: track.artist)
        self.dismiss()
    }

    @objc private func artworkTapped() {
        if self.mode != .nowPlaying {
            self.setMode(.nowPlaying)
        }
    }

    private func toggleMode(_ mode: AyuPlayerMode) {
        self.setMode(self.mode == mode ? .nowPlaying : mode)
    }

    private func setMode(_ mode: AyuPlayerMode) {
        if self.mode == mode {
            return
        }
        if self.spotifyPanelVisible && mode != .nowPlaying {
            return
        }
        self.mode = mode
        self.controlsHidden = false
        self.lastInteraction = CACurrentMediaTime()
        UISelectionFeedbackGenerator().selectionChanged()
        if mode == .lyrics {
            self.lyricsContainer.isHidden = false
        }
        if mode == .queue {
            self.queueContainer.isHidden = false
            self.rebuildUpNext()
        }
        self.updateModeButtons()
        self.layoutViews(animated: true)
        if mode == .lyrics {
            self.lyricsView.jump(to: self.currentPosition())
        }
    }

    private func updateModeButtons() {
        self.lyricsButton.isOn = self.mode == .lyrics
        self.queueButton.isOn = self.mode == .queue
        self.lyricsButton.setSymbol(self.mode == .lyrics ? "quote.bubble.fill" : "quote.bubble", animated: false)
        self.refreshLyricsButton()
    }

    private func registerInteraction() {
        self.lastInteraction = CACurrentMediaTime()
        if self.controlsHidden {
            self.setControlsHidden(false, animated: true)
        }
    }

    private func setControlsHidden(_ hidden: Bool, animated: Bool) {
        if self.controlsHidden == hidden {
            return
        }
        self.controlsHidden = hidden
        self.layoutViews(animated: animated)
    }

    @objc private func rootTapped(_ recognizer: UITapGestureRecognizer) {
        self.registerInteraction()
    }

    private func currentPosition() -> Double {
        guard let status = self.currentStatus else {
            return 0.0
        }
        var position = status.timestamp
        if case .playing = status.status, status.generationTimestamp > 0.0 {
            position += (CACurrentMediaTime() - status.generationTimestamp) * status.baseRate
        }
        if status.duration > 0.0 {
            position = min(position, status.duration)
        }
        return max(0.0, position)
    }

    private func tick() {
        let duration = self.currentStatus?.duration ?? self.currentTrack?.duration ?? 0.0
        let position = self.currentPosition()
        self.scrubber.update(position: position, duration: duration)
        if !self.lyricsContainer.isHidden {
            self.lyricsView.update(time: self.smoothLyricsTime(position) + 0.08)
        } else {
            self.smoothedLyricsTime = nil
        }
        if self.mode == .lyrics, self.isPlaying, !self.controlsHidden, self.lyricsView.hasSyncedLyrics, !self.scrubber.isScrubbing, CACurrentMediaTime() - self.lastInteraction > 3.5 {
            self.setControlsHidden(true, animated: true)
        }
    }

    private func smoothLyricsTime(_ position: Double) -> Double {
        let now = CACurrentMediaTime()
        if let scrubbing = self.scrubber.scrubbingPosition {
            self.smoothedLyricsTime = scrubbing
            self.smoothedLyricsStamp = now
            return scrubbing
        }
        guard let previous = self.smoothedLyricsTime else {
            self.smoothedLyricsTime = position
            self.smoothedLyricsStamp = now
            return position
        }
        let delta = max(0.0, min(0.1, now - self.smoothedLyricsStamp))
        self.smoothedLyricsStamp = now
        var predicted = previous
        if let status = self.currentStatus, case .playing = status.status {
            predicted += delta * status.baseRate
        }
        let error = position - predicted
        let result: Double
        if abs(error) > 0.35 {
            result = position
        } else {
            result = max(previous, predicted + error * min(1.0, delta * 8.0))
        }
        self.smoothedLyricsTime = result
        return result
    }

    private func startDisplayLink() {
        if self.displayLink != nil {
            return
        }
        let target = AyuDisplayLinkTarget({ [weak self] in
            self?.tick()
        })
        let link = CADisplayLink(target: target, selector: #selector(AyuDisplayLinkTarget.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30.0, maximum: 120.0, preferred: 120.0)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    private func stopDisplayLink() {
        self.displayLink?.invalidate()
        self.displayLink = nil
    }

    private func updateQueueSource(state: SharedMediaPlayerItemPlaybackState) {
        if let current = self.queueLocation, current.isEqual(to: state.playlistLocation) {
            return
        }
        self.queueLocation = state.playlistLocation
        self.queueMessages = []
        guard let location = state.playlistLocation as? PeerMessagesPlaylistLocation else {
            self.queueDisposable.set(nil)
            return
        }
        let signal: Signal<[Message], NoError>
        switch location.effectiveLocation(context: self.context) {
        case let .messages(chatLocation, tagMask, _):
            self.queueIsSavedMusic = false
            guard let anchorId = (state.item.id as? PeerMessagesMediaPlaylistItemId)?.messageId else {
                self.queueDisposable.set(nil)
                return
            }
            let postbox = self.context.account.postbox
            let input = self.context.chatLocationInput(for: chatLocation, contextHolder: Atomic<ChatLocationContextHolder?>(value: nil))
            signal = postbox.messageAtId(anchorId)
            |> take(1)
            |> mapToSignal { message -> Signal<[Message], NoError> in
                guard let message else {
                    return .single([])
                }
                return postbox.aroundMessageHistoryViewForLocation(input, anchor: .index(message.index), ignoreMessagesInTimestampRange: nil, ignoreMessageIds: Set(), count: 120, fixedCombinedReadStates: nil, topTaggedMessageIdNamespaces: [], tag: .tag(tagMask), appendMessagesFromTheSameGroup: false, namespaces: .not(Namespaces.Message.allNonRegular), orderStatistics: [])
                |> map { view -> [Message] in
                    return view.0.entries.map { $0.message }
                }
            }
        case let .custom(messages, _, _, _, _):
            self.queueIsSavedMusic = true
            signal = messages
            |> map { value -> [Message] in
                return value.0
            }
        default:
            self.queueDisposable.set(nil)
            return
        }
        self.queueDisposable.set((signal
        |> deliverOnMainQueue).start(next: { [weak self] messages in
            guard let self else {
                return
            }
            self.queueMessages = messages
            self.rebuildUpNext()
        }))
    }

    private func rebuildUpNext() {
        guard let state = self.currentState else {
            return
        }
        var entries: [AyuQueueEntry] = []
        let currentId = (state.item.id as? PeerMessagesMediaPlaylistItemId)?.messageId
        let nextId = (state.nextItem?.id as? PeerMessagesMediaPlaylistItemId)?.messageId
        let messages = self.queueMessages
        if let currentId, let currentIndex = messages.firstIndex(where: { $0.id == currentId }) {
            var forward = self.queueIsSavedMusic
            if let nextId, let nextIndex = messages.firstIndex(where: { $0.id == nextId }) {
                forward = nextIndex > currentIndex
            } else if !self.queueIsSavedMusic {
                forward = state.order == .reversed
            }
            let slice: [Message]
            if forward {
                slice = currentIndex + 1 < messages.count ? Array(messages[(currentIndex + 1)...]) : []
            } else {
                slice = Array(messages[..<currentIndex].reversed())
            }
            for message in slice {
                let item = MessageMediaPlaylistItem(message: message, isSavedMusic: self.queueIsSavedMusic)
                guard let playbackData = item.playbackData, case .music = playbackData.type else {
                    continue
                }
                var fileReference: FileMediaReference?
                if case let .telegramFile(reference, _, _) = playbackData.source {
                    fileReference = reference
                }
                var title: String?
                var performer: String?
                var albumArt: SharedMediaPlaybackAlbumArt?
                if let displayData = item.displayData, case let .music(titleValue, performerValue, albumArtValue, _, _) = displayData {
                    title = titleValue
                    performer = performerValue
                    albumArt = albumArtValue
                }
                var displayTitle = title ?? ""
                if displayTitle.isEmpty, let fileName = fileReference?.media.fileName {
                    displayTitle = (fileName as NSString).deletingPathExtension
                }
                if displayTitle.isEmpty {
                    displayTitle = self.presentationData.strings.MediaPlayer_UnknownTrack
                }
                let displayArtist = (performer?.isEmpty ?? true) ? self.presentationData.strings.MediaPlayer_UnknownArtist : (performer ?? "")
                entries.append(AyuQueueEntry(message: message, title: displayTitle, artist: displayArtist, albumArt: albumArt, fileReference: fileReference))
            }
        }
        let changed = entries.map { $0.message.id } != self.upNext.map { $0.message.id }
        self.upNext = entries
        self.queueEmptyLabel.isHidden = !entries.isEmpty
        if changed {
            self.queueTable.reloadData()
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return self.upNext.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: AyuQueueCell.reuseIdentifier, for: indexPath)
        if let cell = cell as? AyuQueueCell, indexPath.row < self.upNext.count {
            cell.configure(entry: self.upNext[indexPath.row], engine: self.context.engine)
            cell.separator.isHidden = indexPath.row == self.upNext.count - 1
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < self.upNext.count else {
            return
        }
        self.registerInteraction()
        let message = self.upNext[indexPath.row].message
        var location: PeerMessagesPlaylistLocation?
        if let current = (self.currentState?.playlistLocation ?? self.playlistLocation) as? PeerMessagesPlaylistLocation {
            switch current {
            case let .custom(messages, canReorder, _, loadMore, hidePanel):
                location = .custom(messages: messages, canReorder: canReorder, at: message.id, loadMore: loadMore, hidePanel: hidePanel)
            case let .savedMusic(savedContext, _, canReorder):
                location = .savedMusic(context: savedContext, at: message.id.id, canReorder: canReorder)
            case let .messages(chatLocation, tagMask, _):
                location = .messages(chatLocation: chatLocation, tagMask: tagMask, at: message.id)
            default:
                location = nil
            }
        }
        if let location {
            let playlist = PeerMessagesMediaPlaylist(context: self.context, location: location, chatLocationContextHolder: nil)
            self.context.sharedContext.mediaManager.setPlaylist((self.context, playlist), type: .music, control: .playback(.play))
        } else {
            let _ = self.context.sharedContext.openChatMessage(OpenChatMessageParams(context: self.context, chatLocation: nil, chatFilterTag: nil, chatLocationContextHolder: nil, message: message, standalone: false, reverseMessageGalleryOrder: false, navigationController: nil, dismissInput: { }, present: { _, _, _ in }, transitionNode: { _, _, _ in return nil }, addToTransitionSurface: { _ in }, openUrl: { _ in }, openPeer: { _, _ in }, callPeer: { _, _ in }, openConferenceCall: { _ in
            }, enqueueMessage: { _ in }, sendSticker: nil, sendEmoji: nil, setupTemporaryHiddenMedia: { _, _, _ in }, chatAvatarHiddenMedia: { _, _ in }, playlistLocation: nil))
        }
    }

    private func updateArtworkTransform() {
        if self.mode == .nowPlaying && !self.isPlaying {
            self.artworkShadow.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
            self.artworkShadow.layer.shadowOpacity = 0.22
        } else {
            self.artworkShadow.transform = .identity
            self.artworkShadow.layer.shadowOpacity = self.mode == .nowPlaying ? 0.42 : 0.25
        }
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let isFirst = self.validLayout == nil
        self.validLayout = layout
        self.layoutViews(animated: false)
        if isFirst, let status = self.currentStatus {
            self.lyricsView.jump(to: status.timestamp)
        }
    }

    private func layoutBottomRow() {
        guard let layout = self.validLayout else {
            return
        }
        let metrics = self.metrics(layout)
        let rowY = metrics.bottomRowY
        let width = layout.size.width
        let routeHasLabel = !(self.routeLabel.text ?? "").isEmpty
        self.routeContainer.frame = CGRect(x: floor((width - 160.0) / 2.0), y: rowY - (routeHasLabel ? 6.0 : 0.0), width: 160.0, height: 44.0 + (routeHasLabel ? 12.0 : 0.0))
        self.routePicker.frame = CGRect(x: 58.0, y: 0.0, width: 44.0, height: 44.0)
        self.routeLabel.frame = CGRect(x: 0.0, y: 40.0, width: 160.0, height: 14.0)
    }

    private struct Metrics {
        var contentX: CGFloat
        var contentWidth: CGFloat
        var topInset: CGFloat
        var bottomRowY: CGFloat
        var volumeY: CGFloat
        var transportY: CGFloat
        var scrubberY: CGFloat
        var titleY: CGFloat
        var headerY: CGFloat
        var headerBottom: CGFloat
    }

    private func metrics(_ layout: ContainerViewLayout) -> Metrics {
        let size = layout.size
        let topInset = max(layout.statusBarHeight ?? 0.0, layout.safeInsets.top, 20.0)
        let bottomInset = max(layout.intrinsicInsets.bottom, layout.safeInsets.bottom)
        let contentWidth = min(size.width, 520.0) - 60.0
        let contentX = floor((size.width - contentWidth) / 2.0)
        let compact = size.height < 700.0
        let bottomRowY = size.height - max(bottomInset, 16.0) - (compact ? 46.0 : 52.0)
        let volumeY = bottomRowY - (compact ? 40.0 : 52.0)
        let transportY = volumeY - (compact ? 74.0 : 96.0)
        let scrubberY = transportY - (compact ? 56.0 : 66.0)
        let titleY = scrubberY - (compact ? 62.0 : 72.0)
        let headerY = topInset + 30.0
        return Metrics(contentX: contentX, contentWidth: contentWidth, topInset: topInset, bottomRowY: bottomRowY, volumeY: volumeY, transportY: transportY, scrubberY: scrubberY, titleY: titleY, headerY: headerY, headerBottom: headerY + 64.0 + 14.0)
    }

    private func layoutViews(animated: Bool) {
        guard let layout = self.validLayout else {
            return
        }
        if animated {
            UIView.animate(withDuration: 0.62, delay: 0.0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                self.applyLayout(layout)
            }, completion: { [weak self] _ in
                guard let self else {
                    return
                }
                self.lyricsContainer.isHidden = self.mode != .lyrics
                self.queueContainer.isHidden = self.mode != .queue
            })
        } else {
            self.applyLayout(layout)
            self.lyricsContainer.isHidden = self.mode != .lyrics
            self.queueContainer.isHidden = self.mode != .queue
        }
    }

    private func applyLayout(_ layout: ContainerViewLayout) {
        let size = layout.size
        let m = self.metrics(layout)
        self.rootView.bounds = CGRect(origin: CGPoint(), size: size)
        self.rootView.center = CGPoint(x: size.width / 2.0, y: size.height / 2.0)
        self.rootView.layer.cornerRadius = layout.deviceMetrics.screenCornerRadius
        self.background.frame = CGRect(origin: CGPoint(), size: size)
        self.grabber.frame = CGRect(x: floor((size.width - 36.0) / 2.0), y: m.topInset + 4.0, width: 36.0, height: 5.0)

        let isNowPlaying = self.mode == .nowPlaying
        let controlsAlpha: CGFloat = self.controlsHidden ? 0.0 : 1.0
        let showContext = self.source == .spotify && self.spotifyState != nil
        let contextHasTitle = showContext && !(self.contextTitleLabel.text ?? "").isEmpty
        let contextShift: CGFloat = showContext ? (contextHasTitle ? 30.0 : 16.0) : 0.0
        self.contextCaptionLabel.frame = CGRect(x: m.contentX, y: m.topInset + 17.0, width: m.contentWidth, height: 14.0)
        self.contextTitleLabel.frame = CGRect(x: m.contentX, y: m.topInset + 32.0, width: m.contentWidth, height: 18.0)
        self.contextCaptionLabel.alpha = isNowPlaying && showContext ? 1.0 : 0.0
        self.contextTitleLabel.alpha = isNowPlaying && contextHasTitle ? 1.0 : 0.0

        let buttonSide: CGFloat = 30.0
        let moreFrame: CGRect
        let starFrame: CGRect
        if isNowPlaying {
            let artworkTop = m.topInset + 40.0 + contextShift
            let artworkBottom = m.titleY - 30.0
            let side = max(80.0, min(m.contentWidth, artworkBottom - artworkTop))
            let artworkFrame = CGRect(x: floor((size.width - side) / 2.0), y: floor(artworkTop + (artworkBottom - artworkTop - side) / 2.0), width: side, height: side)
            self.artworkShadow.bounds = CGRect(origin: CGPoint(), size: artworkFrame.size)
            self.artworkShadow.center = CGPoint(x: artworkFrame.midX, y: artworkFrame.midY)
            self.artworkView.frame = CGRect(origin: CGPoint(), size: artworkFrame.size)
            self.artworkView.layer.cornerRadius = 10.0
            self.spotifyPanel.frame = artworkFrame
            self.spotifyPanel.alpha = self.spotifyPanelVisible ? 1.0 : 0.0
            self.artworkShadow.alpha = self.spotifyPanelVisible ? 0.0 : 1.0

            moreFrame = CGRect(x: m.contentX + m.contentWidth - buttonSide, y: m.titleY + 12.0, width: buttonSide, height: buttonSide)
            starFrame = CGRect(x: moreFrame.minX - 14.0 - buttonSide, y: moreFrame.minY, width: buttonSide, height: buttonSide)
            let textWidth = starFrame.minX - 12.0 - m.contentX
            let badgeVisible = !self.explicitBadge.isHidden
            let titleWidth = min(textWidth - (badgeVisible ? 20.0 : 0.0), ceil(self.titleLabel.sizeThatFits(CGSize(width: 1000.0, height: 30.0)).width))
            self.titleLabel.frame = CGRect(x: m.contentX, y: m.titleY + 2.0, width: max(0.0, titleWidth), height: 26.0)
            self.explicitBadge.frame = CGRect(x: self.titleLabel.frame.maxX + 6.0, y: m.titleY + 8.0, width: 14.0, height: 14.0)
            self.artistButton.frame = CGRect(x: m.contentX, y: m.titleY + 28.0, width: textWidth, height: 26.0)
            self.titleLabel.alpha = 1.0
            self.artistButton.alpha = 1.0
            self.explicitBadge.alpha = 1.0
            self.headerTitleLabel.alpha = 0.0
            self.headerArtistLabel.alpha = 0.0
            self.headerExplicitBadge.alpha = 0.0
        } else {
            let artSide: CGFloat = 64.0
            let artworkFrame = CGRect(x: m.contentX - 6.0, y: m.headerY, width: artSide, height: artSide)
            self.artworkShadow.transform = .identity
            self.artworkShadow.bounds = CGRect(origin: CGPoint(), size: artworkFrame.size)
            self.artworkShadow.center = CGPoint(x: artworkFrame.midX, y: artworkFrame.midY)
            self.artworkView.frame = CGRect(origin: CGPoint(), size: artworkFrame.size)
            self.artworkView.layer.cornerRadius = 6.0
            self.spotifyPanel.alpha = 0.0
            self.artworkShadow.alpha = 1.0

            moreFrame = CGRect(x: m.contentX + m.contentWidth - buttonSide + 6.0, y: m.headerY + 17.0, width: buttonSide, height: buttonSide)
            starFrame = CGRect(x: moreFrame.minX - 12.0 - buttonSide, y: moreFrame.minY, width: buttonSide, height: buttonSide)
            let textX = artworkFrame.maxX + 14.0
            let textWidth = starFrame.minX - 10.0 - textX
            let badgeVisible = !self.headerExplicitBadge.isHidden
            let titleWidth = min(textWidth - (badgeVisible ? 20.0 : 0.0), ceil(self.headerTitleLabel.sizeThatFits(CGSize(width: 1000.0, height: 24.0)).width))
            self.headerTitleLabel.frame = CGRect(x: textX, y: m.headerY + 11.0, width: max(0.0, titleWidth), height: 21.0)
            self.headerExplicitBadge.frame = CGRect(x: self.headerTitleLabel.frame.maxX + 6.0, y: m.headerY + 15.0, width: 14.0, height: 14.0)
            self.headerArtistLabel.frame = CGRect(x: textX, y: m.headerY + 33.0, width: textWidth, height: 21.0)
            self.titleLabel.frame = CGRect(x: textX, y: m.headerY + 11.0, width: max(0.0, titleWidth), height: 26.0)
            self.artistButton.frame = CGRect(x: textX, y: m.headerY + 33.0, width: textWidth, height: 26.0)
            self.titleLabel.alpha = 0.0
            self.artistButton.alpha = 0.0
            self.explicitBadge.alpha = 0.0
            self.headerTitleLabel.alpha = 1.0
            self.headerArtistLabel.alpha = 1.0
            self.headerExplicitBadge.alpha = 1.0
        }
        self.updateArtworkTransform()
        self.moreButton.frame = moreFrame
        self.moreBackground.frame = CGRect(origin: CGPoint(), size: moreFrame.size)
        self.starButton.frame = starFrame

        self.scrubber.frame = CGRect(x: m.contentX, y: m.scrubberY, width: m.contentWidth, height: AyuPlayerScrubber.height)
        let transportCenterY = m.transportY + 32.0
        let spacing = min(m.contentWidth / 3.0, 118.0)
        self.playButton.frame = CGRect(x: floor(size.width / 2.0) - 34.0, y: transportCenterY - 34.0, width: 68.0, height: 68.0)
        self.backwardButton.frame = CGRect(x: floor(size.width / 2.0) - spacing - 30.0, y: transportCenterY - 30.0, width: 60.0, height: 60.0)
        self.forwardButton.frame = CGRect(x: floor(size.width / 2.0) + spacing - 30.0, y: transportCenterY - 30.0, width: 60.0, height: 60.0)
        self.volumeView.frame = CGRect(x: m.contentX, y: m.volumeY, width: m.contentWidth, height: 30.0)
        let sideButtonOffset = min(m.contentWidth / 2.0 - 22.0, 118.0)
        self.lyricsButton.frame = CGRect(x: floor(size.width / 2.0) - sideButtonOffset - 22.0, y: m.bottomRowY, width: 44.0, height: 44.0)
        self.queueButton.frame = CGRect(x: floor(size.width / 2.0) + sideButtonOffset - 22.0, y: m.bottomRowY, width: 44.0, height: 44.0)
        self.layoutBottomRow()

        let transportAlpha: CGFloat = self.spotifyPanelVisible ? controlsAlpha * 0.35 : controlsAlpha
        for view in [self.scrubber, self.playButton, self.backwardButton, self.forwardButton, self.lyricsButton, self.queueButton] as [UIView] {
            view.alpha = transportAlpha
        }
        for view in [self.volumeView, self.routeContainer] as [UIView] {
            view.alpha = controlsAlpha
        }
        self.applyControlAvailability()

        let lyricsTop = m.headerBottom - 6.0
        self.lyricsContainer.frame = CGRect(x: 0.0, y: lyricsTop, width: size.width, height: size.height - lyricsTop)
        self.lyricsView.frame = self.lyricsContainer.bounds
        self.lyricsView.topInset = 0.0
        let fadeBottom = self.controlsHidden ? size.height - lyricsTop - 30.0 : m.scrubberY - lyricsTop - 8.0
        self.lyricsView.bottomInset = max(60.0, size.height - lyricsTop - fadeBottom + 40.0)
        let containerHeight = max(1.0, size.height - lyricsTop)
        self.lyricsMask.frame = self.lyricsContainer.bounds
        self.lyricsMask.locations = [0.0, NSNumber(value: Double(18.0 / containerHeight)), NSNumber(value: Double(max(0.2, (fadeBottom - 70.0) / containerHeight))), NSNumber(value: Double(min(1.0, fadeBottom / containerHeight)))]
        self.lyricsContainer.alpha = self.mode == .lyrics ? 1.0 : 0.0

        let queueTop = m.headerBottom
        let queueBottom = m.scrubberY - 14.0
        self.queueContainer.frame = CGRect(x: 0.0, y: queueTop, width: size.width, height: max(0.0, queueBottom - queueTop))
        let pills = self.source == .spotify ? [self.shufflePill, self.repeatPill] : [self.shufflePill, self.repeatPill, self.reversePill]
        let pillCount = CGFloat(pills.count)
        let pillWidth = floor((m.contentWidth - 10.0 * (pillCount - 1.0)) / pillCount)
        for (index, pill) in pills.enumerated() {
            pill.frame = CGRect(x: m.contentX + CGFloat(index) * (pillWidth + 10.0), y: 0.0, width: pillWidth, height: 36.0)
        }
        self.queueTitleLabel.frame = CGRect(x: m.contentX, y: 54.0, width: m.contentWidth, height: 22.0)
        let tableTop: CGFloat = 84.0
        self.queueTable.frame = CGRect(x: 0.0, y: tableTop, width: size.width, height: max(0.0, self.queueContainer.bounds.height - tableTop))
        self.queueTable.contentInset = UIEdgeInsets(top: 0.0, left: 0.0, bottom: 30.0, right: 0.0)
        self.queueEmptyLabel.frame = CGRect(x: m.contentX, y: tableTop + 24.0, width: m.contentWidth, height: self.source == .spotify ? 66.0 : 22.0)
        let queueHeight = max(1.0, self.queueContainer.bounds.height)
        self.queueMask.frame = self.queueContainer.bounds
        self.queueMask.locations = [0.0, NSNumber(value: Double(max(0.0, (queueHeight - 36.0) / queueHeight))), 1.0]
        self.queueContainer.alpha = self.mode == .queue ? 1.0 : 0.0
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.startDisplayLink()
        if !self.animatedIn {
            self.animatedIn = true
            self.animateIn()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        self.stopDisplayLink()
    }

    private func animateIn() {
        UIView.animate(withDuration: 0.5, delay: 0.0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0.0, options: [.allowUserInteraction], animations: {
            self.rootView.transform = .identity
        })
    }

    override func dismiss(completion: (() -> Void)? = nil) {
        self.dismiss(velocity: 0.0, completion: completion)
    }

    private func dismiss(velocity: CGFloat, completion: (() -> Void)? = nil) {
        if self.isDismissing {
            return
        }
        self.isDismissing = true
        self.stopDisplayLink()
        let height = max(self.rootView.bounds.height, self.validLayout?.size.height ?? 0.0)
        let current = self.rootView.layer.presentation()?.affineTransform().ty ?? self.rootView.transform.ty
        let remaining = max(1.0, height - current)
        let duration: Double
        let options: UIView.AnimationOptions
        if velocity > 200.0 {
            duration = Double(max(0.16, min(0.3, remaining / velocity * 1.6)))
            options = [.curveEaseOut, .beginFromCurrentState]
        } else {
            duration = Double(max(0.2, min(0.3, remaining / height * 0.3)))
            options = [.curveEaseInOut, .beginFromCurrentState]
        }
        UIView.animate(withDuration: duration, delay: 0.0, options: options, animations: {
            self.rootView.transform = CGAffineTransform(translationX: 0.0, y: height)
        }, completion: { [weak self] _ in
            if let self {
                if let _ = self.navigationController {
                    self.dismiss(animated: false, completion: nil)
                } else {
                    self.presentingViewController?.dismiss(animated: false, completion: nil)
                }
            }
            completion?()
        })
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return true
        }
        let velocity = pan.velocity(in: self.rootView)
        if velocity.y <= 0.0 || abs(velocity.x) > abs(velocity.y) {
            return false
        }
        let location = pan.location(in: self.rootView)
        for view in [self.scrubber, self.volumeView] as [UIView] {
            if view.frame.insetBy(dx: -10.0, dy: -16.0).contains(location) {
                return false
            }
        }
        switch self.mode {
        case .nowPlaying:
            return true
        case .lyrics:
            if self.lyricsContainer.frame.contains(location) && !(self.scrubber.frame.minY < location.y && !self.controlsHidden) {
                return false
            }
            return true
        case .queue:
            if self.queueTable.convert(self.queueTable.bounds, to: self.rootView).contains(location) {
                return self.queueTable.contentOffset.y <= -self.queueTable.contentInset.top + 0.5
            }
            return true
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UITapGestureRecognizer {
            return true
        }
        return false
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        let translation = max(0.0, recognizer.translation(in: self.rootView).y)
        switch recognizer.state {
        case .changed:
            self.rootView.transform = CGAffineTransform(translationX: 0.0, y: translation)
        case .ended, .cancelled:
            let velocity = recognizer.velocity(in: self.rootView).y
            if (translation > 120.0 && velocity > -200.0) || velocity > 700.0 {
                self.dismiss(velocity: velocity)
            } else {
                UIView.animate(withDuration: 0.42, delay: 0.0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0.0, options: [.allowUserInteraction, .beginFromCurrentState], animations: {
                    self.rootView.transform = .identity
                })
            }
        default:
            break
        }
    }
}
