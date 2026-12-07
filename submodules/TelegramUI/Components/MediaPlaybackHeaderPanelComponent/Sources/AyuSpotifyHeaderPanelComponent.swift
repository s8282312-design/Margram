import Foundation
import UIKit
import Display
import TelegramPresentationData
import ComponentFlow
import ComponentDisplayAdapters
import AccountContext
import TelegramCore
import GlobalControlPanelsContext
import SwiftSignalKit
import UniversalMediaPlayer
import TelegramUIPreferences
import AyuSpotify
import SGSimpleSettings

public var ayuSpotifyHeaderOpenPlayer: ((AccountContext, ViewController) -> Void)?

private struct AyuSpotifyPlaylistItemId: SharedMediaPlaylistItemId {
    let uri: String

    func isEqual(to: SharedMediaPlaylistItemId) -> Bool {
        return (to as? AyuSpotifyPlaylistItemId)?.uri == self.uri
    }
}

private final class AyuSpotifyPlaylistItem: SharedMediaPlaylistItem {
    let uri: String
    let title: String
    let artist: String

    init(uri: String, title: String, artist: String) {
        self.uri = uri
        self.title = title
        self.artist = artist
    }

    var stableId: AnyHashable {
        return self.uri
    }

    var id: SharedMediaPlaylistItemId {
        return AyuSpotifyPlaylistItemId(uri: self.uri)
    }

    var playbackData: SharedMediaPlaybackData? {
        return nil
    }

    var displayData: SharedMediaPlaybackDisplayData? {
        return .music(title: self.title, performer: self.artist, albumArt: nil, long: false, caption: nil)
    }
}

public final class AyuSpotifyHeaderPanelComponent: Component {
    public let context: AccountContext
    public let theme: PresentationTheme
    public let strings: PresentationStrings
    public let data: GlobalControlPanelsContext.SpotifyPlayback
    public let controller: () -> ViewController?

    public init(
        context: AccountContext,
        theme: PresentationTheme,
        strings: PresentationStrings,
        data: GlobalControlPanelsContext.SpotifyPlayback,
        controller: @escaping () -> ViewController?
    ) {
        self.context = context
        self.theme = theme
        self.strings = strings
        self.data = data
        self.controller = controller
    }

    public static func ==(lhs: AyuSpotifyHeaderPanelComponent, rhs: AyuSpotifyHeaderPanelComponent) -> Bool {
        if lhs.context !== rhs.context {
            return false
        }
        if lhs.theme !== rhs.theme {
            return false
        }
        if lhs.strings !== rhs.strings {
            return false
        }
        if lhs.data != rhs.data {
            return false
        }
        return true
    }

    private static func presentationData(theme: PresentationTheme, strings: PresentationStrings) -> PresentationData {
        return PresentationData(
            strings: strings,
            theme: theme,
            autoNightModeTriggered: false,
            chatWallpaper: .builtin(WallpaperSettings()),
            chatFontSize: .regular,
            chatBubbleCorners: PresentationChatBubbleCorners(mainRadius: 0.0, auxiliaryRadius: 0.0, mergeBubbleCorners: true),
            listsFontSize: .regular,
            dateTimeFormat: PresentationDateTimeFormat(),
            nameDisplayOrder: .firstLast,
            nameSortOrder: .firstLast,
            reduceMotion: false,
            largeEmoji: false
        )
    }

    public final class View: UIView {
        private var panel: MediaNavigationAccessoryPanel?
        private var component: AyuSpotifyHeaderPanelComponent?
        private var isExpanded = false
        private var inlineExpandedView: AyuInlineMusicExpandedView?
        private var latestSpotifyState: AyuSpotifyPlayerState?
        private var loadedArtworkURI: String?
        private var cachedArtworkImage: UIImage?

        public override init(frame: CGRect) {
            super.init(frame: frame)
        }

        required public init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
            self.inlineExpandedView?.removeFromSuperview()
            self.inlineExpandedView = nil
        }

        public override func didMoveToWindow() {
            super.didMoveToWindow()
            if self.window == nil && self.isExpanded {
                self.collapseInlineExpanded(animated: false, completion: nil)
            }
        }

        public override func layoutSubviews() {
            super.layoutSubviews()
            if self.isExpanded, let window = self.window, let expandedView = self.inlineExpandedView {
                expandedView.frame = window.bounds
                expandedView.updateAnchorFrame(self.convert(self.bounds, to: window))
            }
        }

        private func handleSpotifyStateUpdate(_ state: AyuSpotifyPlayerState?) {
            self.latestSpotifyState = state
            if self.isExpanded {
                if state == nil {
                    self.collapseInlineExpanded(animated: true, completion: nil)
                } else {
                    self.syncInlineExpandedView(animated: true)
                }
            }
        }

        private func toggleInlineExpanded() {
            guard AyuGramSettings.shared.extra.musicIsland else {
                return
            }
            if self.isExpanded {
                self.collapseInlineExpanded(animated: true, completion: nil)
                return
            }
            guard let window = self.window, let component = self.component else {
                return
            }
            self.isExpanded = true
            let anchorFrame = self.convert(self.bounds, to: window)
            let expandedView = AyuInlineMusicExpandedView(frame: window.bounds)
            expandedView.onTogglePlayPause = { [weak self] in
                self?.panel?.togglePlayPause?()
            }
            expandedView.onPrevious = { [weak self] in
                self?.panel?.playPrevious?()
            }
            expandedView.onNext = { [weak self] in
                self?.panel?.playNext?()
            }
            expandedView.onSeek = { seconds in
                AyuSpotify.shared.seek(positionMs: Int(max(0.0, seconds) * 1000.0))
            }
            expandedView.onClosePlayer = { [weak self] in
                self?.collapseInlineExpanded(animated: true, completion: { [weak self] in
                    self?.panel?.close?()
                })
            }
            expandedView.onOpenPlayer = { [weak self] in
                self?.collapseInlineExpanded(animated: true, completion: { [weak self] in
                    self?.panel?.tapAction?()
                })
            }
            expandedView.onRequestCollapse = { [weak self] in
                self?.collapseInlineExpanded(animated: true, completion: nil)
            }

            let inlineState = self.makeInlineState(component: component)
            expandedView.applyState(inlineState, animated: false)
            self.inlineExpandedView = expandedView
            self.syncInlineArtwork(component: component, animated: false)

            window.addSubview(expandedView)
            if UIAccessibility.isReduceMotionEnabled {
                self.panel?.view.alpha = 0.0
            } else {
                UIView.animate(withDuration: 0.12, animations: {
                    self.panel?.view.alpha = 0.0
                })
            }
            expandedView.animateExpand(from: anchorFrame)
        }

        private func collapseInlineExpanded(animated: Bool, completion: (() -> Void)?) {
            guard self.isExpanded || self.inlineExpandedView != nil else {
                completion?()
                return
            }
            self.isExpanded = false
            guard let expandedView = self.inlineExpandedView else {
                self.panel?.view.alpha = 1.0
                completion?()
                return
            }
            self.inlineExpandedView = nil
            if !animated {
                expandedView.removeFromSuperview()
                self.panel?.view.alpha = 1.0
                completion?()
                return
            }
            let anchorFrame = self.window.map { self.convert(self.bounds, to: $0) } ?? CGRect(x: 0.0, y: 0.0, width: self.bounds.width, height: self.bounds.height)
            UIView.animate(withDuration: 0.16, delay: 0.18, options: [.curveEaseOut], animations: {
                self.panel?.view.alpha = 1.0
            }, completion: nil)
            expandedView.animateCollapse(to: anchorFrame, completion: { [weak self, weak expandedView] in
                expandedView?.removeFromSuperview()
                self?.panel?.view.alpha = 1.0
                completion?()
            })
        }

        private func makeInlineState(component: AyuSpotifyHeaderPanelComponent) -> AyuInlineMusicState {
            let state = self.latestSpotifyState ?? AyuSpotify.shared.state
            let theme = component.theme
            let title = state?.track.name ?? component.data.title
            let subtitle = state?.track.artist ?? component.data.artist
            let duration = Double(max(0, state?.track.durationMs ?? 0)) / 1000.0
            let timestamp = Double(max(0, state?.positionMs ?? 0)) / 1000.0
            let speed = (state?.playbackSpeed ?? 1.0) > 0.0 ? (state?.playbackSpeed ?? 1.0) : 1.0
            return AyuInlineMusicState(
                trackId: state?.track.uri ?? component.data.uri,
                title: title,
                subtitle: subtitle,
                isPlaying: !(state?.isPaused ?? component.data.isPaused),
                duration: duration,
                timestamp: timestamp,
                generationTimestamp: state?.receivedAt ?? 0.0,
                baseRate: speed,
                canSeek: (state?.canSeek ?? true) && duration > 0.0,
                hasPrevious: state?.canSkipPrevious ?? true,
                hasNext: state?.canSkipNext ?? true,
                isDark: theme.overallDarkAppearance,
                primaryTextColor: theme.rootController.navigationBar.primaryTextColor,
                secondaryTextColor: theme.rootController.navigationBar.secondaryTextColor,
                controlColor: theme.chat.inputPanel.panelControlColor,
                glassTintColor: theme.rootController.navigationBar.opaqueBackgroundColor
            )
        }

        private func syncInlineExpandedView(animated: Bool) {
            guard self.isExpanded, let expandedView = self.inlineExpandedView, let component = self.component else {
                return
            }
            expandedView.applyState(self.makeInlineState(component: component), animated: animated)
            self.syncInlineArtwork(component: component, animated: animated)
        }

        private func syncInlineArtwork(component: AyuSpotifyHeaderPanelComponent, animated: Bool) {
            guard let expandedView = self.inlineExpandedView else {
                return
            }
            let uri = self.latestSpotifyState?.track.uri ?? component.data.uri
            if self.loadedArtworkURI == uri, let cached = self.cachedArtworkImage {
                expandedView.applyArtwork(cached, animated: false)
                return
            }
            let fallback = ayuInlineMakeFallbackArtwork(title: component.data.title, isVoiceOrVideo: false, isDark: component.theme.overallDarkAppearance)
            expandedView.applyArtwork(fallback, animated: animated)
            if self.loadedArtworkURI == uri {
                return
            }
            self.loadedArtworkURI = uri
            self.cachedArtworkImage = nil
            AyuSpotify.shared.fetchArtwork(side: 120.0, completion: { [weak self] image in
                guard let self, self.loadedArtworkURI == uri, let image else {
                    return
                }
                self.cachedArtworkImage = image
                self.inlineExpandedView?.applyArtwork(image, animated: true)
            })
        }

        func update(component: AyuSpotifyHeaderPanelComponent, availableSize: CGSize, state: EmptyComponentState, environment: Environment<Empty>, transition: ComponentTransition) -> CGSize {
            let themeUpdated = self.component?.theme !== component.theme
            self.component = component

            let panel: MediaNavigationAccessoryPanel
            if let current = self.panel {
                panel = current
            } else {
                panel = MediaNavigationAccessoryPanel(context: component.context, presentationData: AyuSpotifyHeaderPanelComponent.presentationData(theme: component.theme, strings: component.strings))
                self.panel = panel
                self.addSubview(panel.view)

                panel.containerNode.headerNode.playbackStatus = AyuSpotify.shared.stateSignal
                |> deliverOnMainQueue
                |> map { [weak self] state -> MediaPlayerStatus in
                    self?.handleSpotifyStateUpdate(state)
                    guard let state else {
                        return MediaPlayerStatus(generationTimestamp: 0.0, duration: 0.0, dimensions: CGSize(), timestamp: 0.0, baseRate: 1.0, seekId: 0, status: .paused, soundEnabled: true)
                    }
                    let speed = state.playbackSpeed > 0.0 ? state.playbackSpeed : 1.0
                    return MediaPlayerStatus(generationTimestamp: state.receivedAt, duration: Double(max(0, state.track.durationMs)) / 1000.0, dimensions: CGSize(), timestamp: Double(max(0, state.positionMs)) / 1000.0, baseRate: speed, seekId: 0, status: state.isPaused ? .paused : .playing, soundEnabled: true)
                }
                panel.containerNode.headerNode.displayScrubber = true
                panel.getController = { [weak self] in
                    return self?.component?.controller()
                }
                panel.presentInGlobalOverlay = { [weak self] c in
                    self?.component?.controller()?.presentInGlobalOverlay(c)
                }
                panel.togglePlayPause = {
                    if let state = AyuSpotify.shared.state, !state.isPaused {
                        AyuSpotify.shared.pause()
                    } else {
                        AyuSpotify.shared.resume()
                    }
                }
                panel.playPrevious = {
                    AyuSpotify.shared.skipPrevious()
                }
                panel.playNext = {
                    AyuSpotify.shared.skipNext()
                }
                panel.close = { [weak self] in
                    guard let self, let component = self.component else {
                        return
                    }
                    AyuSpotify.shared.pause()
                    GlobalControlPanelsContext.ayuDismissSpotifyPanel(uri: component.data.uri)
                }
                panel.longPressAction = { [weak self] in
                    self?.toggleInlineExpanded()
                }
                panel.tapAction = { [weak self] in
                    guard let self, let component = self.component, let controller = component.controller() else {
                        return
                    }
                    self.window?.endEditing(true)
                    ayuSpotifyHeaderOpenPlayer?(component.context, controller)
                }
            }

            let size = CGSize(width: availableSize.width, height: 40.0)
            let panelFrame = CGRect(origin: CGPoint(), size: size)
            transition.setFrame(view: panel.view, frame: panelFrame)
            panel.updateLayout(size: panelFrame.size, leftInset: 0.0, rightInset: 0.0, transition: transition.containedViewLayoutTransition)
            panel.containerNode.headerNode.playbackItems = (AyuSpotifyPlaylistItem(uri: component.data.uri, title: component.data.title, artist: component.data.artist), nil, nil)

            if themeUpdated {
                panel.containerNode.updatePresentationData(AyuSpotifyHeaderPanelComponent.presentationData(theme: component.theme, strings: component.strings))
            }

            if self.isExpanded {
                self.syncInlineExpandedView(animated: true)
                if let window = self.window, let expandedView = self.inlineExpandedView {
                    expandedView.frame = window.bounds
                    expandedView.updateAnchorFrame(self.convert(panelFrame, to: window))
                }
            }

            return size
        }
    }

    public func makeView() -> View {
        return View(frame: CGRect())
    }

    public func update(view: View, availableSize: CGSize, state: EmptyComponentState, environment: Environment<Empty>, transition: ComponentTransition) -> CGSize {
        return view.update(component: self, availableSize: availableSize, state: state, environment: environment, transition: transition)
    }
}
