import Foundation
import UIKit
import SpotifyiOS
import AyuSpotify

private final class AyuSpotifyRemoteBackend: NSObject, AyuSpotifyBackend, SPTAppRemoteDelegate, SPTAppRemotePlayerStateDelegate {
    private var appRemote: SPTAppRemote?
    private var lastTrack: SPTAppRemoteTrack?

    var isSpotifyInstalled: Bool {
        guard let url = URL(string: "spotify:") else {
            return false
        }
        return UIApplication.shared.canOpenURL(url)
    }

    func configure(clientId: String, redirectURL: URL) {
        self.appRemote?.disconnect()
        let configuration = SPTConfiguration(clientID: clientId, redirectURL: redirectURL)
        configuration.playURI = ""
        let remote = SPTAppRemote(configuration: configuration, logLevel: .error)
        remote.delegate = self
        self.appRemote = remote
    }

    func authorize() -> Bool {
        guard let remote = self.appRemote, self.isSpotifyInstalled else {
            return false
        }
        remote.authorizeAndPlayURI("", completionHandler: { success in
            if !success {
                DispatchQueue.main.async {
                    AyuSpotify.shared.backendDidFail(authorizationExpired: false)
                }
            }
        })
        return true
    }

    func authorizationResult(from url: URL) -> (token: String?, error: String?) {
        guard let remote = self.appRemote, let parameters = remote.authorizationParameters(from: url) else {
            return (nil, nil)
        }
        if let token = parameters[SPTAppRemoteAccessTokenKey], !token.isEmpty {
            return (token, nil)
        }
        return (nil, parameters[SPTAppRemoteErrorDescriptionKey] ?? parameters[SPTAppRemoteErrorKey])
    }

    func connect(token: String) {
        guard let remote = self.appRemote else {
            AyuSpotify.shared.backendDidFail(authorizationExpired: false)
            return
        }
        if remote.isConnected {
            AyuSpotify.shared.backendDidConnect()
            self.refreshState()
            return
        }
        remote.connectionParameters.accessToken = token
        remote.connect()
    }

    func disconnect() {
        guard let remote = self.appRemote else {
            return
        }
        if remote.isConnected {
            remote.disconnect()
        }
    }

    private func refreshState() {
        self.appRemote?.playerAPI?.getPlayerState({ [weak self] result, _ in
            if let state = result as? SPTAppRemotePlayerState {
                self?.publish(state)
            }
        })
    }

    private func publish(_ playerState: SPTAppRemotePlayerState) {
        let track = playerState.track
        self.lastTrack = track
        let repeatMode: AyuSpotifyRepeatMode
        switch playerState.playbackOptions.repeatMode {
        case .track:
            repeatMode = .track
        case .context:
            repeatMode = .context
        default:
            repeatMode = .off
        }
        let restrictions = playerState.playbackRestrictions
        let value = AyuSpotifyPlayerState(
            track: AyuSpotifyTrack(uri: track.uri, name: track.name, artist: track.artist.name, album: track.album.name, durationMs: Int(track.duration), isSaved: track.isSaved, isEpisode: track.isEpisode || track.isPodcast, isAdvertisement: track.isAdvertisement),
            positionMs: playerState.playbackPosition,
            receivedAt: CACurrentMediaTime(),
            isPaused: playerState.isPaused,
            playbackSpeed: Double(playerState.playbackSpeed),
            contextTitle: playerState.contextTitle,
            contextURI: playerState.contextURI.absoluteString,
            isShuffling: playerState.playbackOptions.isShuffling,
            repeatMode: repeatMode,
            canSkipNext: restrictions.canSkipNext,
            canSkipPrevious: restrictions.canSkipPrevious,
            canSeek: restrictions.canSeek,
            canToggleShuffle: restrictions.canToggleShuffle,
            canRepeatTrack: restrictions.canRepeatTrack,
            canRepeatContext: restrictions.canRepeatContext
        )
        DispatchQueue.main.async {
            AyuSpotify.shared.backendDidUpdate(state: value)
        }
    }

    func resume() {
        self.appRemote?.playerAPI?.resume(nil)
    }

    func pause() {
        self.appRemote?.playerAPI?.pause(nil)
    }

    func skipNext() {
        self.appRemote?.playerAPI?.skip(toNext: nil)
    }

    func skipPrevious() {
        self.appRemote?.playerAPI?.skip(toPrevious: nil)
    }

    func seek(positionMs: Int) {
        self.appRemote?.playerAPI?.seek(toPosition: positionMs, callback: nil)
    }

    func setShuffle(_ value: Bool) {
        self.appRemote?.playerAPI?.setShuffle(value, callback: { [weak self] _, _ in
            self?.refreshState()
        })
    }

    func setRepeat(_ mode: AyuSpotifyRepeatMode) {
        let value: SPTAppRemotePlaybackOptionsRepeatMode
        switch mode {
        case .off:
            value = .off
        case .track:
            value = .track
        case .context:
            value = .context
        }
        self.appRemote?.playerAPI?.setRepeatMode(value, callback: { [weak self] _, _ in
            self?.refreshState()
        })
    }

    func setSaved(uri: String, saved: Bool, completion: @escaping (Bool) -> Void) {
        guard let userAPI = self.appRemote?.userAPI else {
            completion(false)
            return
        }
        let callback: SPTAppRemoteCallback = { _, error in
            DispatchQueue.main.async {
                completion(error == nil)
            }
        }
        if saved {
            userAPI.addItemToLibrary(withURI: uri, callback: callback)
        } else {
            userAPI.removeItemFromLibrary(withURI: uri, callback: callback)
        }
    }

    func fetchArtwork(trackURI: String, side: CGFloat, completion: @escaping (UIImage?) -> Void) {
        guard let imageAPI = self.appRemote?.imageAPI, let track = self.lastTrack, track.uri == trackURI else {
            completion(nil)
            return
        }
        imageAPI.fetchImage(forItem: track, with: CGSize(width: side, height: side), callback: { result, _ in
            let image = result as? UIImage
            DispatchQueue.main.async {
                completion(image)
            }
        })
    }

    func openSpotify(uri: String?) {
        var target: URL?
        if let uri, !uri.isEmpty {
            target = URL(string: uri)
        }
        if target == nil {
            target = URL(string: "spotify:")
        }
        if let target {
            UIApplication.shared.open(target, options: [:], completionHandler: nil)
        }
    }

    func appRemoteDidEstablishConnection(_ appRemote: SPTAppRemote) {
        appRemote.playerAPI?.delegate = self
        appRemote.playerAPI?.subscribe(toPlayerState: { [weak self] result, _ in
            if let state = result as? SPTAppRemotePlayerState {
                self?.publish(state)
            } else {
                self?.refreshState()
            }
        })
        DispatchQueue.main.async {
            AyuSpotify.shared.backendDidConnect()
        }
    }

    func appRemote(_ appRemote: SPTAppRemote, didFailConnectionAttemptWithError error: Error?) {
        let expired = AyuSpotifyRemoteBackend.isAuthorizationError(error)
        DispatchQueue.main.async {
            AyuSpotify.shared.backendDidFail(authorizationExpired: expired)
        }
    }

    func appRemote(_ appRemote: SPTAppRemote, didDisconnectWithError error: Error?) {
        let expired = AyuSpotifyRemoteBackend.isAuthorizationError(error)
        DispatchQueue.main.async {
            AyuSpotify.shared.backendDidFail(authorizationExpired: expired)
        }
    }

    func playerStateDidChange(_ playerState: SPTAppRemotePlayerState) {
        self.publish(playerState)
    }

    private static func isAuthorizationError(_ error: Error?) -> Bool {
        guard let error = error as NSError? else {
            return false
        }
        let text = (error.localizedDescription + " " + ((error.userInfo[NSUnderlyingErrorKey] as? NSError)?.localizedDescription ?? "")).lowercased()
        return text.contains("token") || text.contains("auth") || text.contains("401")
    }
}

public func ayuSpotifyRegisterBackend() {
    let register = {
        AyuSpotify.shared.register(backend: AyuSpotifyRemoteBackend())
    }
    if Thread.isMainThread {
        register()
    } else {
        DispatchQueue.main.async(execute: register)
    }
}
