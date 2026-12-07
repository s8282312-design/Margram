import Foundation
import UIKit
import Security
import CryptoKit
import AuthenticationServices
import SwiftSignalKit
import MediaPlayer

public struct AyuSpotifyTrack: Equatable {
    public let uri: String
    public let name: String
    public let artist: String
    public let album: String
    public let durationMs: Int
    public let isSaved: Bool
    public let isEpisode: Bool
    public let isAdvertisement: Bool
    public let isExplicit: Bool

    public init(uri: String, name: String, artist: String, album: String, durationMs: Int, isSaved: Bool, isEpisode: Bool, isAdvertisement: Bool, isExplicit: Bool = false) {
        self.uri = uri
        self.name = name
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.isSaved = isSaved
        self.isEpisode = isEpisode
        self.isAdvertisement = isAdvertisement
        self.isExplicit = isExplicit
    }
}

public enum AyuSpotifyRepeatMode: Equatable {
    case off
    case track
    case context
}

public struct AyuSpotifyPlayerState: Equatable {
    public let track: AyuSpotifyTrack
    public let positionMs: Int
    public let receivedAt: Double
    public let isPaused: Bool
    public let playbackSpeed: Double
    public let contextTitle: String
    public let contextURI: String
    public let isShuffling: Bool
    public let repeatMode: AyuSpotifyRepeatMode
    public let canSkipNext: Bool
    public let canSkipPrevious: Bool
    public let canSeek: Bool
    public let canToggleShuffle: Bool
    public let canRepeatTrack: Bool
    public let canRepeatContext: Bool

    public init(track: AyuSpotifyTrack, positionMs: Int, receivedAt: Double, isPaused: Bool, playbackSpeed: Double, contextTitle: String, contextURI: String, isShuffling: Bool, repeatMode: AyuSpotifyRepeatMode, canSkipNext: Bool, canSkipPrevious: Bool, canSeek: Bool, canToggleShuffle: Bool, canRepeatTrack: Bool, canRepeatContext: Bool) {
        self.track = track
        self.positionMs = positionMs
        self.receivedAt = receivedAt
        self.isPaused = isPaused
        self.playbackSpeed = playbackSpeed
        self.contextTitle = contextTitle
        self.contextURI = contextURI
        self.isShuffling = isShuffling
        self.repeatMode = repeatMode
        self.canSkipNext = canSkipNext
        self.canSkipPrevious = canSkipPrevious
        self.canSeek = canSeek
        self.canToggleShuffle = canToggleShuffle
        self.canRepeatTrack = canRepeatTrack
        self.canRepeatContext = canRepeatContext
    }

    public func withTrack(_ track: AyuSpotifyTrack) -> AyuSpotifyPlayerState {
        return AyuSpotifyPlayerState(track: track, positionMs: self.positionMs, receivedAt: self.receivedAt, isPaused: self.isPaused, playbackSpeed: self.playbackSpeed, contextTitle: self.contextTitle, contextURI: self.contextURI, isShuffling: self.isShuffling, repeatMode: self.repeatMode, canSkipNext: self.canSkipNext, canSkipPrevious: self.canSkipPrevious, canSeek: self.canSeek, canToggleShuffle: self.canToggleShuffle, canRepeatTrack: self.canRepeatTrack, canRepeatContext: self.canRepeatContext)
    }

    public func withPosition(_ positionMs: Int, receivedAt: Double) -> AyuSpotifyPlayerState {
        return AyuSpotifyPlayerState(track: self.track, positionMs: positionMs, receivedAt: receivedAt, isPaused: self.isPaused, playbackSpeed: self.playbackSpeed, contextTitle: self.contextTitle, contextURI: self.contextURI, isShuffling: self.isShuffling, repeatMode: self.repeatMode, canSkipNext: self.canSkipNext, canSkipPrevious: self.canSkipPrevious, canSeek: self.canSeek, canToggleShuffle: self.canToggleShuffle, canRepeatTrack: self.canRepeatTrack, canRepeatContext: self.canRepeatContext)
    }
}

public enum AyuSpotifyConnection: Equatable {
    case unavailable
    case notConfigured
    case disconnected
    case connecting
    case connected
}

public enum AyuSpotifyError: Equatable {
    case notInstalled
    case authorization(String)
    case connection
}

public protocol AyuSpotifyBackend: AnyObject {
    var isSpotifyInstalled: Bool { get }
    func configure(clientId: String, redirectURL: URL)
    func authorize() -> Bool
    func authorizationResult(from url: URL) -> (token: String?, error: String?)
    func connect(token: String)
    func disconnect()
    func resume()
    func pause()
    func skipNext()
    func skipPrevious()
    func seek(positionMs: Int)
    func setShuffle(_ value: Bool)
    func setRepeat(_ mode: AyuSpotifyRepeatMode)
    func setSaved(uri: String, saved: Bool, completion: @escaping (Bool) -> Void)
    func fetchArtwork(trackURI: String, side: CGFloat, completion: @escaping (UIImage?) -> Void)
    func openSpotify(uri: String?)
}

private enum AyuSpotifyKeychain {
    private static let service = "org.ayugram.spotify"

    static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func write(account: String, value: String) {
        guard let data = value.data(using: .utf8) else {
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

private final class AyuSpotifyWebAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        for scene in UIApplication.shared.connectedScenes {
            if let windowScene = scene as? UIWindowScene {
                if let keyWindow = windowScene.windows.first(where: { $0.isKeyWindow }) {
                    return keyWindow
                }
                if let firstWindow = windowScene.windows.first {
                    return firstWindow
                }
            }
        }
        return ASPresentationAnchor()
    }
}

public final class AyuSpotify {
    public static let shared = AyuSpotify()
    public static let redirectURL = URL(string: "ayugram://spotify-auth")!
    public static let didChange = Notification.Name("Swiftgram.AyuGramSettings.didChange")

    private static let scopes = "app-remote-control user-read-playback-state user-modify-playback-state user-read-currently-playing user-library-read user-library-modify"
    private static let authorizeEndpoint = "https://accounts.spotify.com/authorize"
    private static let tokenEndpoint = "https://accounts.spotify.com/api/token"
    private static let apiBase = "https://api.spotify.com/v1"

    private let clientIdKey = "ayu.spotify.clientId"
    private let tokenKey = "ayu.spotify.token"
    private let tokenDateKey = "ayu.spotify.tokenDate"
    private let enabledKey = "ayu.spotify.enabled"
    private let pkceVerifierKey = "ayu.spotify.pkce.verifier"
    private let pkceStateKey = "ayu.spotify.pkce.state"

    private let keychainAccessAccount = "access_token"
    private let keychainRefreshAccount = "refresh_token"
    private let keychainExpiryAccount = "expires_at"

    public private(set) var backend: AyuSpotifyBackend?
    public private(set) var state: AyuSpotifyPlayerState?
    private var spotifyState: AyuSpotifyPlayerState?
    private var appleMusicState: AyuSpotifyPlayerState?
    private var appleMusicObservers: [NSObjectProtocol] = []
    private var appleMusicTimer: Foundation.Timer?
    private var appleMusicArtworkKey: String?
    private let appleMusicEnabledKey = "ayu.applemusic.enabled"
    public private(set) var connection: AyuSpotifyConnection = .unavailable
    public private(set) var lastError: AyuSpotifyError?

    private let stateValue = ValuePromise<AyuSpotifyPlayerState?>(nil, ignoreRepeated: true)
    private let connectionValue = ValuePromise<AyuSpotifyConnection>(.unavailable, ignoreRepeated: true)
    private let session: URLSession
    private let webAuthPresenter = AyuSpotifyWebAuthPresenter()
    private var authSession: ASWebAuthenticationSession?
    private var configuredClientId: String?
    private var observers: [NSObjectProtocol] = []
    private var isActive = true
    private var isRemoteConnected = false
    private var isRefreshing = false
    private var refreshCompletions: [(String?) -> Void] = []
    private var refreshTimer: Foundation.Timer?
    private var pollTimer: Foundation.Timer?
    private var isPollingRequestInFlight = false
    private var artworkURLs: [String: URL] = [:]
    private var artworkCache: [String: UIImage] = [:]
    private var savedCache: [String: Bool] = [:]
    private var savedFetchInFlight: Set<String> = []
    private var remoteReconnectAttempted = false

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15.0
        config.timeoutIntervalForResource = 30.0
        self.session = URLSession(configuration: config)
    }

    public var stateSignal: Signal<AyuSpotifyPlayerState?, NoError> {
        return self.stateValue.get()
    }

    public var connectionSignal: Signal<AyuSpotifyConnection, NoError> {
        return self.connectionValue.get()
    }

    public var isAvailable: Bool {
        return self.backend != nil
    }

    public var hasSession: Bool {
        return self.refreshToken != nil || self.validAccessToken != nil
    }

    public var clientId: String {
        get {
            return UserDefaults.standard.string(forKey: self.clientIdKey) ?? ""
        }
        set {
            let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if value == self.clientId {
                return
            }
            if value.isEmpty {
                UserDefaults.standard.removeObject(forKey: self.clientIdKey)
            } else {
                UserDefaults.standard.set(value, forKey: self.clientIdKey)
            }
            self.stopTimers()
            self.clearTokens()
            self.isRemoteConnected = false
            self.backend?.disconnect()
            self.updateState(nil)
            self.configuredClientId = nil
            self.reconfigure()
        }
    }

    public var isEnabled: Bool {
        get {
            return UserDefaults.standard.bool(forKey: self.enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: self.enabledKey)
        }
    }

    private var accessToken: String? {
        if let token = AyuSpotifyKeychain.read(account: self.keychainAccessAccount), !token.isEmpty {
            return token
        }
        if let legacy = UserDefaults.standard.string(forKey: self.tokenKey), !legacy.isEmpty {
            return legacy
        }
        return nil
    }

    private var refreshToken: String? {
        guard let token = AyuSpotifyKeychain.read(account: self.keychainRefreshAccount), !token.isEmpty else {
            return nil
        }
        return token
    }

    private var accessTokenExpiresAt: Double {
        if let raw = AyuSpotifyKeychain.read(account: self.keychainExpiryAccount), let value = Double(raw) {
            return value
        }
        let legacyDate = UserDefaults.standard.double(forKey: self.tokenDateKey)
        if legacyDate > 0.0 {
            return legacyDate + 3300.0
        }
        return 0.0
    }

    private var validAccessToken: String? {
        guard let token = self.accessToken, !token.isEmpty else {
            return nil
        }
        if Date().timeIntervalSince1970 >= self.accessTokenExpiresAt - 120.0 {
            return nil
        }
        return token
    }

    private func storeTokens(accessToken: String, refreshToken: String?, expiresIn: Double) {
        let expiresAt = Date().timeIntervalSince1970 + max(60.0, expiresIn)
        AyuSpotifyKeychain.write(account: self.keychainAccessAccount, value: accessToken)
        AyuSpotifyKeychain.write(account: self.keychainExpiryAccount, value: String(expiresAt))
        if let refreshToken, !refreshToken.isEmpty {
            AyuSpotifyKeychain.write(account: self.keychainRefreshAccount, value: refreshToken)
        }
        UserDefaults.standard.removeObject(forKey: self.tokenKey)
        UserDefaults.standard.removeObject(forKey: self.tokenDateKey)
        self.scheduleProactiveRefresh(expiresIn: expiresIn)
    }

    private func clearTokens() {
        AyuSpotifyKeychain.delete(account: self.keychainAccessAccount)
        AyuSpotifyKeychain.delete(account: self.keychainRefreshAccount)
        AyuSpotifyKeychain.delete(account: self.keychainExpiryAccount)
        UserDefaults.standard.removeObject(forKey: self.tokenKey)
        UserDefaults.standard.removeObject(forKey: self.tokenDateKey)
        UserDefaults.standard.removeObject(forKey: self.pkceVerifierKey)
        UserDefaults.standard.removeObject(forKey: self.pkceStateKey)
        self.artworkURLs.removeAll()
        self.artworkCache.removeAll()
        self.savedCache.removeAll()
        self.savedFetchInFlight.removeAll()
    }

    private func scheduleProactiveRefresh(expiresIn: Double) {
        self.refreshTimer?.invalidate()
        self.refreshTimer = nil
        guard self.refreshToken != nil, self.isEnabled else {
            return
        }
        let delay = max(60.0, expiresIn - 300.0)
        self.refreshTimer = Foundation.Timer.scheduledTimer(withTimeInterval: delay, repeats: false, block: { [weak self] _ in
            guard let self, self.isEnabled, self.refreshToken != nil else {
                return
            }
            self.refreshAccessToken(completion: { [weak self] token in
                guard let self, let token, self.isActive, self.isEnabled else {
                    return
                }
                if !self.isRemoteConnected, let backend = self.backend, backend.isSpotifyInstalled {
                    backend.connect(token: token)
                }
            })
        })
    }

    private func stopTimers() {
        self.refreshTimer?.invalidate()
        self.refreshTimer = nil
        self.pollTimer?.invalidate()
        self.pollTimer = nil
    }

    public func register(backend: AyuSpotifyBackend) {
        assert(Thread.isMainThread)
        self.backend = backend
        self.reconfigure()
        if self.isAppleMusicEnabled && MPMediaLibrary.authorizationStatus() == .authorized {
            self.startAppleMusic()
        }
        if self.observers.isEmpty {
            let center = NotificationCenter.default
            self.observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main, using: { [weak self] _ in
                self?.applicationDidBecomeActive()
            }))
            self.observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: { [weak self] _ in
                self?.applicationWillResignActive()
            }))
        }
        if self.isEnabled && self.hasSession {
            DispatchQueue.main.async { [weak self] in
                self?.reconnectIfPossible()
            }
        }
    }

    private func reconfigure() {
        guard let backend = self.backend else {
            self.setConnection(.unavailable)
            return
        }
        let clientId = self.clientId
        if clientId.isEmpty {
            self.setConnection(.notConfigured)
            return
        }
        if self.configuredClientId != clientId {
            self.configuredClientId = clientId
            backend.configure(clientId: clientId, redirectURL: AyuSpotify.redirectURL)
        }
        if self.connection == .unavailable || self.connection == .notConfigured {
            self.setConnection(.disconnected)
        }
    }

    private func setConnection(_ connection: AyuSpotifyConnection) {
        if self.connection == connection {
            return
        }
        self.connection = connection
        self.connectionValue.set(connection)
        NotificationCenter.default.post(name: AyuSpotify.didChange, object: nil)
    }

    private func updateState(_ state: AyuSpotifyPlayerState?) {
        self.spotifyState = state
        self.publishState()
    }

    private func applicationDidBecomeActive() {
        self.isActive = true
        self.remoteReconnectAttempted = false
        if self.isAppleMusicEnabled && MPMediaLibrary.authorizationStatus() == .authorized {
            self.refreshAppleMusic()
        }
        guard self.isEnabled, !self.clientId.isEmpty, self.hasSession else {
            return
        }
        self.startSession()
    }

    private func applicationWillResignActive() {
        self.isActive = false
        self.pollTimer?.invalidate()
        self.pollTimer = nil
        if self.isRemoteConnected {
            self.isRemoteConnected = false
            self.backend?.disconnect()
        }
    }

    public var isConfigured: Bool {
        return self.backend != nil && !self.clientId.isEmpty
    }

    public var isSpotifyInstalled: Bool {
        return self.backend?.isSpotifyInstalled ?? false
    }

    public func reconnectIfPossible() {
        self.reconfigure()
        guard self.isEnabled, !self.clientId.isEmpty, self.hasSession else {
            return
        }
        self.startSession()
    }

    public func connect() {
        self.reconfigure()
        guard self.backend != nil, !self.clientId.isEmpty else {
            return
        }
        self.isEnabled = true
        self.lastError = nil
        if self.hasSession {
            self.startSession()
        } else {
            self.authorize()
        }
    }

    private func startSession() {
        guard self.isEnabled, !self.clientId.isEmpty else {
            return
        }
        if self.connection == .disconnected {
            self.setConnection(.connecting)
        }
        self.withValidAccessToken(forceRefresh: false, completion: { [weak self] token in
            guard let self, self.isEnabled else {
                return
            }
            guard let token else {
                if !self.hasSession {
                    self.setConnection(.disconnected)
                }
                return
            }
            let remaining = self.accessTokenExpiresAt - Date().timeIntervalSince1970
            if remaining > 60.0 {
                self.scheduleProactiveRefresh(expiresIn: remaining)
            }
            if !self.isRemoteConnected, let backend = self.backend, backend.isSpotifyInstalled, !self.remoteReconnectAttempted {
                self.remoteReconnectAttempted = true
                backend.connect(token: token)
            }
            self.startWebAPIPolling()
        })
    }

    public func authorize() {
        self.reconfigure()
        guard !self.clientId.isEmpty else {
            return
        }
        self.isEnabled = true
        self.lastError = nil
        let verifier = AyuSpotify.generateCodeVerifier()
        let challenge = AyuSpotify.generateCodeChallenge(for: verifier)
        let state = AyuSpotify.generateRandomState()
        UserDefaults.standard.set(verifier, forKey: self.pkceVerifierKey)
        UserDefaults.standard.set(state, forKey: self.pkceStateKey)

        var components = URLComponents(string: AyuSpotify.authorizeEndpoint)
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: self.clientId),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: AyuSpotify.redirectURL.absoluteString),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: AyuSpotify.scopes)
        ]
        guard let url = components?.url else {
            self.lastError = .authorization("invalid_url")
            self.setConnection(.disconnected)
            return
        }
        self.setConnection(.connecting)
        self.authSession?.cancel()
        let authSession = ASWebAuthenticationSession(url: url, callbackURLScheme: "ayugram", completionHandler: { [weak self] callbackURL, error in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                self.authSession = nil
                if let callbackURL {
                    let _ = self.handleOpenURL(callbackURL)
                    return
                }
                if let authError = error as? ASWebAuthenticationSessionError, authError.code == .canceledLogin {
                    if !self.hasSession {
                        self.setConnection(.disconnected)
                    }
                    return
                }
                self.lastError = .authorization(error?.localizedDescription ?? "cancelled")
                if !self.hasSession {
                    self.setConnection(.disconnected)
                }
                NotificationCenter.default.post(name: AyuSpotify.didChange, object: nil)
            }
        })
        authSession.presentationContextProvider = self.webAuthPresenter
        authSession.prefersEphemeralWebBrowserSession = false
        self.authSession = authSession
        if !authSession.start() {
            self.authSession = nil
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }

    public func disconnect() {
        self.isEnabled = false
        self.authSession?.cancel()
        self.authSession = nil
        self.stopTimers()
        self.clearTokens()
        self.isRemoteConnected = false
        self.remoteReconnectAttempted = false
        self.lastError = nil
        self.backend?.disconnect()
        self.updateState(nil)
        self.setConnection(self.backend == nil ? .unavailable : (self.clientId.isEmpty ? .notConfigured : .disconnected))
    }

    public func handleOpenURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "ayugram", url.host?.lowercased() == "spotify-auth" else {
            return false
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []
        if let errorParam = queryItems.first(where: { $0.name == "error" })?.value {
            self.lastError = .authorization(errorParam)
            if !self.hasSession {
                self.setConnection(.disconnected)
            }
            NotificationCenter.default.post(name: AyuSpotify.didChange, object: nil)
            return true
        }
        if let code = queryItems.first(where: { $0.name == "code" })?.value, !code.isEmpty {
            let returnedState = queryItems.first(where: { $0.name == "state" })?.value
            let expectedState = UserDefaults.standard.string(forKey: self.pkceStateKey)
            if let expectedState, !expectedState.isEmpty, returnedState != expectedState {
                self.lastError = .authorization("state_mismatch")
                if !self.hasSession {
                    self.setConnection(.disconnected)
                }
                NotificationCenter.default.post(name: AyuSpotify.didChange, object: nil)
                return true
            }
            guard let verifier = UserDefaults.standard.string(forKey: self.pkceVerifierKey), !verifier.isEmpty else {
                self.lastError = .authorization("missing_verifier")
                if !self.hasSession {
                    self.setConnection(.disconnected)
                }
                NotificationCenter.default.post(name: AyuSpotify.didChange, object: nil)
                return true
            }
            UserDefaults.standard.removeObject(forKey: self.pkceVerifierKey)
            UserDefaults.standard.removeObject(forKey: self.pkceStateKey)
            self.exchangeAuthorizationCode(code, verifier: verifier)
            return true
        }
        guard let backend = self.backend else {
            return true
        }
        let result = backend.authorizationResult(from: url)
        if let token = result.token, !token.isEmpty {
            self.storeTokens(accessToken: token, refreshToken: nil, expiresIn: 3600.0)
            self.isEnabled = true
            self.lastError = nil
            self.remoteReconnectAttempted = false
            self.startSession()
        } else {
            self.lastError = .authorization(result.error ?? "")
            if !self.hasSession {
                self.setConnection(.disconnected)
            }
            NotificationCenter.default.post(name: AyuSpotify.didChange, object: nil)
        }
        return true
    }

    private func exchangeAuthorizationCode(_ code: String, verifier: String) {
        guard let url = URL(string: AyuSpotify.tokenEndpoint), !self.clientId.isEmpty else {
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = AyuSpotify.formEncodedBody([
            ("client_id", self.clientId),
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", AyuSpotify.redirectURL.absoluteString),
            ("code_verifier", verifier)
        ])
        self.setConnection(.connecting)
        self.session.dataTask(with: request, completionHandler: { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                if let error {
                    self.lastError = .authorization(error.localizedDescription)
                    if !self.hasSession {
                        self.setConnection(.disconnected)
                    }
                    NotificationCenter.default.post(name: AyuSpotify.didChange, object: nil)
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if status == 200, let accessToken = json?["access_token"] as? String, !accessToken.isEmpty {
                    let refreshToken = json?["refresh_token"] as? String
                    let expiresIn = (json?["expires_in"] as? NSNumber)?.doubleValue ?? 3600.0
                    self.storeTokens(accessToken: accessToken, refreshToken: refreshToken, expiresIn: expiresIn)
                    self.isEnabled = true
                    self.lastError = nil
                    self.remoteReconnectAttempted = false
                    self.startSession()
                } else {
                    let reason = (json?["error_description"] as? String) ?? (json?["error"] as? String) ?? "http_\(status)"
                    self.lastError = .authorization(reason)
                    if !self.hasSession {
                        self.setConnection(.disconnected)
                    }
                    NotificationCenter.default.post(name: AyuSpotify.didChange, object: nil)
                }
            }
        }).resume()
    }

    private func withValidAccessToken(forceRefresh: Bool, completion: @escaping (String?) -> Void) {
        if !forceRefresh, let token = self.validAccessToken {
            completion(token)
            return
        }
        if self.refreshToken != nil {
            self.refreshAccessToken(completion: completion)
            return
        }
        completion(self.validAccessToken)
    }

    private func refreshAccessToken(completion: @escaping (String?) -> Void) {
        self.refreshCompletions.append(completion)
        if self.isRefreshing {
            return
        }
        guard let refreshToken = self.refreshToken, !self.clientId.isEmpty, let url = URL(string: AyuSpotify.tokenEndpoint) else {
            let callbacks = self.refreshCompletions
            self.refreshCompletions = []
            for callback in callbacks {
                callback(nil)
            }
            return
        }
        self.isRefreshing = true
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = AyuSpotify.formEncodedBody([
            ("client_id", self.clientId),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken)
        ])
        self.session.dataTask(with: request, completionHandler: { [weak self] data, response, _ in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                self.isRefreshing = false
                let callbacks = self.refreshCompletions
                self.refreshCompletions = []
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if status == 200, let accessToken = json?["access_token"] as? String, !accessToken.isEmpty {
                    let newRefresh = json?["refresh_token"] as? String
                    let expiresIn = (json?["expires_in"] as? NSNumber)?.doubleValue ?? 3600.0
                    self.storeTokens(accessToken: accessToken, refreshToken: newRefresh, expiresIn: expiresIn)
                    self.lastError = nil
                    for callback in callbacks {
                        callback(accessToken)
                    }
                    return
                }
                if status == 400, let errorCode = json?["error"] as? String, errorCode == "invalid_grant" {
                    self.stopTimers()
                    self.clearTokens()
                    self.isEnabled = false
                    self.isRemoteConnected = false
                    self.backend?.disconnect()
                    self.lastError = .authorization("invalid_grant")
                    self.updateState(nil)
                    self.setConnection(self.backend == nil ? .unavailable : (self.clientId.isEmpty ? .notConfigured : .disconnected))
                    for callback in callbacks {
                        callback(nil)
                    }
                    return
                }
                for callback in callbacks {
                    callback(nil)
                }
            }
        }).resume()
    }

    public func backendDidConnect() {
        self.isRemoteConnected = true
        self.remoteReconnectAttempted = false
        self.lastError = nil
        self.pollTimer?.invalidate()
        self.pollTimer = nil
        self.setConnection(.connected)
    }

    public func backendDidFail(authorizationExpired: Bool) {
        self.isRemoteConnected = false
        if authorizationExpired {
            if self.refreshToken != nil {
                self.withValidAccessToken(forceRefresh: true, completion: { [weak self] token in
                    guard let self, let token, self.isActive, self.isEnabled else {
                        return
                    }
                    if let backend = self.backend, backend.isSpotifyInstalled {
                        backend.connect(token: token)
                    }
                    self.startWebAPIPolling()
                })
                return
            }
            self.clearTokens()
            if self.isActive {
                self.lastError = .connection
            }
            self.updateState(nil)
            self.setConnection(self.backend == nil ? .unavailable : (self.clientId.isEmpty ? .notConfigured : .disconnected))
            return
        }
        if self.isEnabled && self.hasSession {
            if self.isActive {
                self.startWebAPIPolling()
            }
            return
        }
        if self.isActive {
            self.lastError = .connection
        }
        self.updateState(nil)
        self.setConnection(self.backend == nil ? .unavailable : (self.clientId.isEmpty ? .notConfigured : .disconnected))
    }

    public func backendDidUpdate(state: AyuSpotifyPlayerState) {
        self.savedCache[state.track.uri] = state.track.isSaved
        self.updateState(state)
    }

    private func startWebAPIPolling() {
        guard self.isActive, self.isEnabled, self.hasSession, !self.isRemoteConnected else {
            return
        }
        self.pollWebAPI()
        self.scheduleNextPoll()
    }

    private func scheduleNextPoll() {
        self.pollTimer?.invalidate()
        self.pollTimer = nil
        guard self.isActive, self.isEnabled, self.hasSession, !self.isRemoteConnected else {
            return
        }
        let interval: TimeInterval = (self.spotifyState != nil && self.spotifyState?.isPaused == false) ? 3.0 : 8.0
        self.pollTimer = Foundation.Timer.scheduledTimer(withTimeInterval: interval, repeats: false, block: { [weak self] _ in
            guard let self, self.isActive, self.isEnabled, !self.isRemoteConnected else {
                return
            }
            self.pollWebAPI()
        })
    }

    private func pollWebAPI(retryingAuth: Bool = false) {
        guard self.isActive, self.isEnabled, !self.isRemoteConnected else {
            return
        }
        if self.isPollingRequestInFlight && !retryingAuth {
            return
        }
        self.isPollingRequestInFlight = true
        self.withValidAccessToken(forceRefresh: retryingAuth, completion: { [weak self] token in
            guard let self else {
                return
            }
            guard let token else {
                self.isPollingRequestInFlight = false
                self.scheduleNextPoll()
                return
            }
            guard let url = URL(string: AyuSpotify.apiBase + "/me/player?additional_types=track,episode") else {
                self.isPollingRequestInFlight = false
                return
            }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            self.session.dataTask(with: request, completionHandler: { [weak self] data, response, _ in
                DispatchQueue.main.async {
                    guard let self else {
                        return
                    }
                    self.isPollingRequestInFlight = false
                    guard self.isEnabled, !self.isRemoteConnected else {
                        return
                    }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if status == 401 && !retryingAuth && self.refreshToken != nil {
                        self.pollWebAPI(retryingAuth: true)
                        return
                    }
                    if status == 204 {
                        self.lastError = nil
                        self.setConnection(.connected)
                        self.updateState(nil)
                        self.scheduleNextPoll()
                        return
                    }
                    if status == 200, let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        self.lastError = nil
                        self.setConnection(.connected)
                        if let parsed = self.parseWebPlayerState(json) {
                            self.updateState(parsed)
                            self.fetchSavedStateIfNeeded(trackURI: parsed.track.uri)
                        } else {
                            self.updateState(nil)
                        }
                        self.scheduleNextPoll()
                        return
                    }
                    self.scheduleNextPoll()
                }
            }).resume()
        })
    }

    private func parseWebPlayerState(_ json: [String: Any]) -> AyuSpotifyPlayerState? {
        let playingType = (json["currently_playing_type"] as? String) ?? "track"
        let isAd = playingType == "ad"
        guard let item = json["item"] as? [String: Any] else {
            if isAd {
                let track = AyuSpotifyTrack(uri: "spotify:ad", name: "Advertisement", artist: "Spotify", album: "", durationMs: 0, isSaved: false, isEpisode: false, isAdvertisement: true)
                return AyuSpotifyPlayerState(track: track, positionMs: (json["progress_ms"] as? NSNumber)?.intValue ?? 0, receivedAt: CACurrentMediaTime(), isPaused: !(json["is_playing"] as? Bool ?? false), playbackSpeed: 1.0, contextTitle: "", contextURI: "", isShuffling: false, repeatMode: .off, canSkipNext: false, canSkipPrevious: false, canSeek: false, canToggleShuffle: false, canRepeatTrack: false, canRepeatContext: false)
            }
            return nil
        }
        guard let uri = item["uri"] as? String, !uri.isEmpty else {
            return nil
        }
        let name = (item["name"] as? String) ?? ""
        let isEpisode = playingType == "episode" || (item["type"] as? String) == "episode"
        let artist: String
        let album: String
        var imageURLString: String?
        if isEpisode {
            let show = item["show"] as? [String: Any]
            artist = (show?["publisher"] as? String) ?? (show?["name"] as? String) ?? ""
            album = (show?["name"] as? String) ?? ""
            let images = (item["images"] as? [[String: Any]]) ?? (show?["images"] as? [[String: Any]]) ?? []
            imageURLString = images.first?["url"] as? String
        } else {
            let artists = (item["artists"] as? [[String: Any]]) ?? []
            artist = artists.compactMap { $0["name"] as? String }.joined(separator: ", ")
            let albumObj = item["album"] as? [String: Any]
            album = (albumObj?["name"] as? String) ?? ""
            let images = (albumObj?["images"] as? [[String: Any]]) ?? []
            imageURLString = images.first?["url"] as? String
        }
        if let imageURLString, let url = URL(string: imageURLString) {
            self.artworkURLs[uri] = url
        }
        let durationMs = (item["duration_ms"] as? NSNumber)?.intValue ?? 0
        let positionMs = (json["progress_ms"] as? NSNumber)?.intValue ?? 0
        let isPaused = !(json["is_playing"] as? Bool ?? false)
        let isShuffling = (json["shuffle_state"] as? Bool) ?? false
        let repeatMode: AyuSpotifyRepeatMode
        switch (json["repeat_state"] as? String) ?? "off" {
        case "track":
            repeatMode = .track
        case "context":
            repeatMode = .context
        default:
            repeatMode = .off
        }
        let contextObj = json["context"] as? [String: Any]
        let contextURI = (contextObj?["uri"] as? String) ?? ""
        let contextTitle = album
        let disallows = ((json["actions"] as? [String: Any])?["disallows"] as? [String: Any]) ?? [:]
        let isExplicit = (item["explicit"] as? Bool) ?? false
        let isSaved = self.savedCache[uri] ?? (self.spotifyState?.track.uri == uri ? (self.spotifyState?.track.isSaved ?? false) : false)
        let track = AyuSpotifyTrack(uri: uri, name: name, artist: artist, album: album, durationMs: durationMs, isSaved: isSaved, isEpisode: isEpisode, isAdvertisement: isAd, isExplicit: isExplicit)
        return AyuSpotifyPlayerState(
            track: track,
            positionMs: positionMs,
            receivedAt: CACurrentMediaTime(),
            isPaused: isPaused,
            playbackSpeed: 1.0,
            contextTitle: contextTitle,
            contextURI: contextURI,
            isShuffling: isShuffling,
            repeatMode: repeatMode,
            canSkipNext: disallows["skipping_next"] == nil,
            canSkipPrevious: disallows["skipping_prev"] == nil,
            canSeek: disallows["seeking"] == nil,
            canToggleShuffle: disallows["toggling_shuffle"] == nil,
            canRepeatTrack: disallows["toggling_repeat_track"] == nil,
            canRepeatContext: disallows["toggling_repeat_context"] == nil
        )
    }

    private func fetchSavedStateIfNeeded(trackURI: String) {
        guard self.savedCache[trackURI] == nil, !self.savedFetchInFlight.contains(trackURI), let trackId = AyuSpotify.trackId(from: trackURI) else {
            return
        }
        self.savedFetchInFlight.insert(trackURI)
        self.webAPIRequest(method: "GET", path: "/me/tracks/contains?ids=" + trackId, completion: { [weak self] status, data in
            guard let self else {
                return
            }
            self.savedFetchInFlight.remove(trackURI)
            guard status == 200, let data, let array = try? JSONSerialization.jsonObject(with: data) as? [Bool], let saved = array.first else {
                return
            }
            self.savedCache[trackURI] = saved
            if let current = self.spotifyState, current.track.uri == trackURI, current.track.isSaved != saved {
                let t = current.track
                let updated = AyuSpotifyTrack(uri: t.uri, name: t.name, artist: t.artist, album: t.album, durationMs: t.durationMs, isSaved: saved, isEpisode: t.isEpisode, isAdvertisement: t.isAdvertisement, isExplicit: t.isExplicit)
                self.updateState(current.withTrack(updated))
            }
        })
    }

    private func webAPIRequest(method: String, path: String, retryingAuth: Bool = false, completion: ((Int, Data?) -> Void)? = nil) {
        self.withValidAccessToken(forceRefresh: retryingAuth, completion: { [weak self] token in
            guard let self, let token, let url = URL(string: AyuSpotify.apiBase + path) else {
                completion?(0, nil)
                return
            }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            self.session.dataTask(with: request, completionHandler: { [weak self] data, response, _ in
                DispatchQueue.main.async {
                    guard let self else {
                        return
                    }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if status == 401 && !retryingAuth && self.refreshToken != nil {
                        self.webAPIRequest(method: method, path: path, retryingAuth: true, completion: completion)
                        return
                    }
                    completion?(status, data)
                }
            }).resume()
        })
    }

    private func scheduleDelayedPoll() {
        guard !self.isRemoteConnected, self.isActive, self.isEnabled else {
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.pollWebAPI()
        }
    }

    public func resume() {
        if self.isAppleMusicActive {
            self.appleMusicControl { $0.play() }
            return
        }
        if self.isRemoteConnected {
            self.backend?.resume()
        } else {
            self.webAPIRequest(method: "PUT", path: "/me/player/play", completion: { [weak self] _, _ in
                self?.scheduleDelayedPoll()
            })
        }
        if let state = self.spotifyState {
            self.updateState(AyuSpotifyPlayerState(track: state.track, positionMs: state.positionMs, receivedAt: CACurrentMediaTime(), isPaused: false, playbackSpeed: state.playbackSpeed, contextTitle: state.contextTitle, contextURI: state.contextURI, isShuffling: state.isShuffling, repeatMode: state.repeatMode, canSkipNext: state.canSkipNext, canSkipPrevious: state.canSkipPrevious, canSeek: state.canSeek, canToggleShuffle: state.canToggleShuffle, canRepeatTrack: state.canRepeatTrack, canRepeatContext: state.canRepeatContext))
        }
    }

    public func pause() {
        if self.isAppleMusicActive {
            self.appleMusicControl { $0.pause() }
            return
        }
        if self.isRemoteConnected {
            self.backend?.pause()
        } else {
            self.webAPIRequest(method: "PUT", path: "/me/player/pause", completion: { [weak self] _, _ in
                self?.scheduleDelayedPoll()
            })
        }
        if let state = self.spotifyState {
            let position = self.currentPositionMs(state)
            self.updateState(AyuSpotifyPlayerState(track: state.track, positionMs: position, receivedAt: CACurrentMediaTime(), isPaused: true, playbackSpeed: state.playbackSpeed, contextTitle: state.contextTitle, contextURI: state.contextURI, isShuffling: state.isShuffling, repeatMode: state.repeatMode, canSkipNext: state.canSkipNext, canSkipPrevious: state.canSkipPrevious, canSeek: state.canSeek, canToggleShuffle: state.canToggleShuffle, canRepeatTrack: state.canRepeatTrack, canRepeatContext: state.canRepeatContext))
        }
    }

    public func seek(positionMs: Int) {
        if self.isAppleMusicActive {
            self.appleMusicControl { $0.currentPlaybackTime = Double(max(0, positionMs)) / 1000.0 }
            return
        }
        guard let state = self.spotifyState else {
            return
        }
        let clamped = max(0, min(positionMs, max(0, state.track.durationMs - 500)))
        if self.isRemoteConnected {
            self.backend?.seek(positionMs: clamped)
        } else {
            self.webAPIRequest(method: "PUT", path: "/me/player/seek?position_ms=\(clamped)", completion: { [weak self] _, _ in
                self?.scheduleDelayedPoll()
            })
        }
        self.updateState(state.withPosition(clamped, receivedAt: CACurrentMediaTime()))
    }

    public func skipNext() {
        if self.isAppleMusicActive {
            self.appleMusicControl { $0.skipToNextItem() }
            return
        }
        if self.isRemoteConnected {
            self.backend?.skipNext()
        } else {
            self.webAPIRequest(method: "POST", path: "/me/player/next", completion: { [weak self] _, _ in
                self?.scheduleDelayedPoll()
            })
        }
    }

    public func skipPrevious() {
        if self.isAppleMusicActive {
            self.appleMusicControl { player in
                if player.currentPlaybackTime > 3.0 {
                    player.skipToBeginning()
                } else {
                    player.skipToPreviousItem()
                }
            }
            return
        }
        if self.isRemoteConnected {
            self.backend?.skipPrevious()
        } else {
            self.webAPIRequest(method: "POST", path: "/me/player/previous", completion: { [weak self] _, _ in
                self?.scheduleDelayedPoll()
            })
        }
    }

    public func setShuffle(_ value: Bool) {
        if self.isAppleMusicActive {
            self.appleMusicControl { $0.shuffleMode = value ? .songs : .off }
            return
        }
        if self.isRemoteConnected {
            self.backend?.setShuffle(value)
        } else {
            self.webAPIRequest(method: "PUT", path: "/me/player/shuffle?state=\(value ? "true" : "false")", completion: { [weak self] _, _ in
                self?.scheduleDelayedPoll()
            })
            if let state = self.spotifyState {
                self.updateState(AyuSpotifyPlayerState(track: state.track, positionMs: self.currentPositionMs(state), receivedAt: CACurrentMediaTime(), isPaused: state.isPaused, playbackSpeed: state.playbackSpeed, contextTitle: state.contextTitle, contextURI: state.contextURI, isShuffling: value, repeatMode: state.repeatMode, canSkipNext: state.canSkipNext, canSkipPrevious: state.canSkipPrevious, canSeek: state.canSeek, canToggleShuffle: state.canToggleShuffle, canRepeatTrack: state.canRepeatTrack, canRepeatContext: state.canRepeatContext))
            }
        }
    }

    public func setRepeat(_ mode: AyuSpotifyRepeatMode) {
        if self.isAppleMusicActive {
            self.appleMusicControl { player in
                switch mode {
                case .off:
                    player.repeatMode = .none
                case .track:
                    player.repeatMode = .one
                case .context:
                    player.repeatMode = .all
                }
            }
            return
        }
        if self.isRemoteConnected {
            self.backend?.setRepeat(mode)
        } else {
            let modeValue: String
            switch mode {
            case .off:
                modeValue = "off"
            case .track:
                modeValue = "track"
            case .context:
                modeValue = "context"
            }
            self.webAPIRequest(method: "PUT", path: "/me/player/repeat?state=" + modeValue, completion: { [weak self] _, _ in
                self?.scheduleDelayedPoll()
            })
            if let state = self.spotifyState {
                self.updateState(AyuSpotifyPlayerState(track: state.track, positionMs: self.currentPositionMs(state), receivedAt: CACurrentMediaTime(), isPaused: state.isPaused, playbackSpeed: state.playbackSpeed, contextTitle: state.contextTitle, contextURI: state.contextURI, isShuffling: state.isShuffling, repeatMode: mode, canSkipNext: state.canSkipNext, canSkipPrevious: state.canSkipPrevious, canSeek: state.canSeek, canToggleShuffle: state.canToggleShuffle, canRepeatTrack: state.canRepeatTrack, canRepeatContext: state.canRepeatContext))
            }
        }
    }

    public func setSaved(_ saved: Bool) {
        if self.isAppleMusicActive {
            return
        }
        guard let state = self.spotifyState else {
            return
        }
        let track = state.track
        let updated = AyuSpotifyTrack(uri: track.uri, name: track.name, artist: track.artist, album: track.album, durationMs: track.durationMs, isSaved: saved, isEpisode: track.isEpisode, isAdvertisement: track.isAdvertisement, isExplicit: track.isExplicit)
        self.savedCache[track.uri] = saved
        self.updateState(state.withTrack(updated))
        if self.isRemoteConnected, let backend = self.backend {
            backend.setSaved(uri: track.uri, saved: saved, completion: { [weak self] success in
                guard let self, !success, let current = self.spotifyState, current.track.uri == track.uri else {
                    return
                }
                self.savedCache[track.uri] = track.isSaved
                self.updateState(current.withTrack(track))
            })
        } else if let trackId = AyuSpotify.trackId(from: track.uri) {
            self.webAPIRequest(method: saved ? "PUT" : "DELETE", path: "/me/tracks?ids=" + trackId, completion: { [weak self] status, _ in
                guard let self, !(200...299).contains(status), let current = self.spotifyState, current.track.uri == track.uri else {
                    return
                }
                self.savedCache[track.uri] = track.isSaved
                self.updateState(current.withTrack(track))
            })
        }
    }

    public func fetchArtwork(side: CGFloat, completion: @escaping (UIImage?) -> Void) {
        guard let state = self.state else {
            completion(nil)
            return
        }
        let uri = state.track.uri
        if let cached = self.artworkCache[uri] {
            completion(cached)
            return
        }
        if self.isRemoteConnected, let backend = self.backend {
            backend.fetchArtwork(trackURI: uri, side: side, completion: { [weak self] image in
                guard let self else {
                    completion(image)
                    return
                }
                if let image {
                    self.storeArtwork(image, for: uri)
                    completion(image)
                } else {
                    self.fetchWebArtwork(uri: uri, completion: completion)
                }
            })
        } else {
            self.fetchWebArtwork(uri: uri, completion: completion)
        }
    }

    private func fetchWebArtwork(uri: String, completion: @escaping (UIImage?) -> Void) {
        guard let url = self.artworkURLs[uri] else {
            completion(nil)
            return
        }
        self.session.dataTask(with: url, completionHandler: { [weak self] data, _, _ in
            let image = data.flatMap { UIImage(data: $0) }
            DispatchQueue.main.async {
                if let self, let image {
                    self.storeArtwork(image, for: uri)
                }
                completion(image)
            }
        }).resume()
    }

    private func storeArtwork(_ image: UIImage, for uri: String) {
        if self.artworkCache.count >= 24 {
            self.artworkCache.removeAll()
        }
        self.artworkCache[uri] = image
    }

    public func openSpotify() {
        if self.isAppleMusicActive {
            if let url = URL(string: "music://") {
                UIApplication.shared.open(url)
            }
            return
        }
        self.backend?.openSpotify(uri: self.spotifyState?.track.uri)
    }

    private func publishState() {
        let chosen: AyuSpotifyPlayerState?
        if let spotify = self.spotifyState, !spotify.isPaused {
            chosen = spotify
        } else if let apple = self.appleMusicState, !apple.isPaused {
            chosen = apple
        } else {
            chosen = self.spotifyState ?? self.appleMusicState
        }
        if self.state != chosen {
            self.state = chosen
            self.stateValue.set(chosen)
        }
    }

    public var isAppleMusicActive: Bool {
        return self.state?.track.uri.hasPrefix("applemusic:") == true
    }

    public var isAppleMusicEnabled: Bool {
        get {
            return UserDefaults.standard.bool(forKey: self.appleMusicEnabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: self.appleMusicEnabledKey)
            if newValue {
                self.startAppleMusic()
            } else {
                self.stopAppleMusic()
            }
            NotificationCenter.default.post(name: AyuSpotify.didChange, object: nil)
        }
    }

    public var isAppleMusicDenied: Bool {
        let status = MPMediaLibrary.authorizationStatus()
        return status == .denied || status == .restricted
    }

    public func startAppleMusic() {
        guard self.isAppleMusicEnabled else {
            self.stopAppleMusic()
            return
        }
        switch MPMediaLibrary.authorizationStatus() {
        case .authorized:
            break
        case .notDetermined:
            MPMediaLibrary.requestAuthorization({ [weak self] _ in
                DispatchQueue.main.async {
                    self?.startAppleMusic()
                    NotificationCenter.default.post(name: AyuSpotify.didChange, object: nil)
                }
            })
            return
        default:
            self.stopAppleMusic()
            return
        }
        let player = MPMusicPlayerController.systemMusicPlayer
        if self.appleMusicObservers.isEmpty {
            player.beginGeneratingPlaybackNotifications()
            let center = NotificationCenter.default
            for name in [Notification.Name.MPMusicPlayerControllerNowPlayingItemDidChange, Notification.Name.MPMusicPlayerControllerPlaybackStateDidChange] {
                self.appleMusicObservers.append(center.addObserver(forName: name, object: player, queue: .main, using: { [weak self] _ in
                    self?.refreshAppleMusic()
                }))
            }
        }
        if self.appleMusicTimer == nil {
            self.appleMusicTimer = Foundation.Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true, block: { [weak self] _ in
                guard let self, self.isActive else {
                    return
                }
                self.refreshAppleMusic()
            })
        }
        self.refreshAppleMusic()
    }

    private func stopAppleMusic() {
        self.appleMusicTimer?.invalidate()
        self.appleMusicTimer = nil
        if !self.appleMusicObservers.isEmpty {
            for observer in self.appleMusicObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            self.appleMusicObservers = []
            MPMusicPlayerController.systemMusicPlayer.endGeneratingPlaybackNotifications()
        }
        self.appleMusicArtworkKey = nil
        self.appleMusicState = nil
        self.publishState()
    }

    private func refreshAppleMusic() {
        guard self.isAppleMusicEnabled, MPMediaLibrary.authorizationStatus() == .authorized else {
            self.appleMusicState = nil
            self.publishState()
            return
        }
        let player = MPMusicPlayerController.systemMusicPlayer
        guard let item = player.nowPlayingItem else {
            self.appleMusicState = nil
            self.publishState()
            return
        }
        let identifier = item.persistentID != 0 ? String(item.persistentID) : item.playbackStoreID
        let uri = "applemusic:" + (identifier.isEmpty ? (item.title ?? "track") : identifier)
        let durationMs = Int(max(0.0, item.playbackDuration) * 1000.0)
        let time = player.currentPlaybackTime
        let positionMs = max(0, min(durationMs, Int((time.isFinite ? time : 0.0) * 1000.0)))
        let isPaused = player.playbackState != .playing
        let isShuffling = player.shuffleMode != .off
        let repeatMode: AyuSpotifyRepeatMode
        switch player.repeatMode {
        case .one:
            repeatMode = .track
        case .all:
            repeatMode = .context
        default:
            repeatMode = .off
        }
        let track = AyuSpotifyTrack(uri: uri, name: item.title ?? "", artist: item.artist ?? item.albumArtist ?? "", album: item.albumTitle ?? "", durationMs: durationMs, isSaved: false, isEpisode: item.mediaType.contains(.podcast), isAdvertisement: false, isExplicit: item.isExplicitItem)
        if self.appleMusicArtworkKey != uri {
            self.appleMusicArtworkKey = uri
            if let image = item.artwork?.image(at: CGSize(width: 720.0, height: 720.0)) {
                self.storeArtwork(image, for: uri)
            }
        }
        if let current = self.appleMusicState, current.track == track, current.isPaused == isPaused, current.repeatMode == repeatMode, current.isShuffling == isShuffling, abs(self.currentPositionMs(current) - positionMs) < 1200 {
            return
        }
        self.appleMusicState = AyuSpotifyPlayerState(track: track, positionMs: positionMs, receivedAt: CACurrentMediaTime(), isPaused: isPaused, playbackSpeed: 1.0, contextTitle: "Apple Music", contextURI: "", isShuffling: isShuffling, repeatMode: repeatMode, canSkipNext: true, canSkipPrevious: true, canSeek: true, canToggleShuffle: true, canRepeatTrack: true, canRepeatContext: true)
        self.publishState()
    }

    private func appleMusicControl(_ action: (MPMusicPlayerController) -> Void) {
        action(MPMusicPlayerController.systemMusicPlayer)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.refreshAppleMusic()
        }
    }

    public func currentPositionMs(_ state: AyuSpotifyPlayerState) -> Int {
        if state.isPaused {
            return state.positionMs
        }
        let elapsed = (CACurrentMediaTime() - state.receivedAt) * 1000.0 * max(0.1, state.playbackSpeed)
        return min(state.track.durationMs, state.positionMs + Int(elapsed))
    }

    private static func trackId(from uri: String) -> String? {
        let parts = uri.split(separator: ":")
        guard parts.count == 3, parts[0] == "spotify", parts[1] == "track" else {
            return nil
        }
        return String(parts[2])
    }

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 64)
        let _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return AyuSpotify.base64URLEncode(Data(bytes))
    }

    private static func generateCodeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return AyuSpotify.base64URLEncode(Data(digest))
    }

    private static func generateRandomState() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func base64URLEncode(_ data: Data) -> String {
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func formEncodedBody(_ pairs: [(String, String)]) -> Data? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?/")
        let encoded = pairs.map { key, value -> String in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return k + "=" + v
        }.joined(separator: "&")
        return encoded.data(using: .utf8)
    }
}
