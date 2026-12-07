import Foundation
import TelegramCore

public enum AyuMusicService: String, Codable, Equatable, Hashable {
    case soundcloud
    case spotify
    case appleMusic

    public var displayName: String {
        switch self {
        case .soundcloud:
            return "SoundCloud"
        case .spotify:
            return "Spotify"
        case .appleMusic:
            return "Apple Music"
        }
    }

    public var accentColorRGB: UInt32 {
        switch self {
        case .soundcloud:
            return 0xFF5500
        case .spotify:
            return 0x1DB954
        case .appleMusic:
            return 0xFA243C
        }
    }

    public var placeholderSymbolName: String {
        switch self {
        case .soundcloud:
            return "waveform"
        case .spotify, .appleMusic:
            return "music.note"
        }
    }
}

public enum AyuMusicItemKind: String, Codable, Equatable, Hashable {
    case track
    case album
    case playlist
    case episode
    case artist

    public var localizationKey: String {
        switch self {
        case .track:
            return "Ayu.MusicCard.Track"
        case .album:
            return "Ayu.MusicCard.Album"
        case .playlist:
            return "Ayu.MusicCard.Playlist"
        case .episode:
            return "Ayu.MusicCard.Episode"
        case .artist:
            return "Ayu.MusicCard.Artist"
        }
    }
}

public struct AyuMusicLinkInitialMetadata: Equatable {
    public let title: String?
    public let artist: String?

    public init(title: String?, artist: String?) {
        self.title = title
        self.artist = artist
    }

    public var hasUsableTitle: Bool {
        if let title = self.title, !title.isEmpty {
            return true
        }
        return false
    }
}

public struct AyuMusicLinkKind: Codable, Equatable, Hashable {
    public let service: AyuMusicService
    public let itemKind: AyuMusicItemKind
    public let originalURL: String
    public let canonicalURL: String
    public let countryCode: String?
    public let itemId: String?
    public let isShortLink: Bool

    public init(
        service: AyuMusicService,
        itemKind: AyuMusicItemKind,
        originalURL: String,
        canonicalURL: String,
        countryCode: String? = nil,
        itemId: String? = nil,
        isShortLink: Bool = false
    ) {
        self.service = service
        self.itemKind = itemKind
        self.originalURL = originalURL
        self.canonicalURL = canonicalURL
        self.countryCode = countryCode
        self.itemId = itemId
        self.isShortLink = isShortLink
    }

    public static func from(webpage: TelegramMediaWebpageLoadedContent) -> AyuMusicLinkKind? {
        if let parsed = AyuMusicLinkKind.parse(webpage.url) {
            return parsed
        }
        if !webpage.displayUrl.isEmpty, let parsed = AyuMusicLinkKind.parse(webpage.displayUrl) {
            return parsed
        }
        return nil
    }

    public static func parse(_ urlString: String) -> AyuMusicLinkKind? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let normalizedInput: String
        if trimmed.contains("://") {
            normalizedInput = trimmed
        } else {
            normalizedInput = "https://\(trimmed)"
        }

        guard let components = URLComponents(string: normalizedInput),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = components.host?.lowercased() else {
            return nil
        }

        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        let pathParts = components.path
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }

        if host == "on.soundcloud.com" {
            guard let first = pathParts.first, !first.isEmpty else {
                return nil
            }
            let canonical = "https://on.soundcloud.com/\(first)"
            return AyuMusicLinkKind(
                service: .soundcloud,
                itemKind: .track,
                originalURL: normalizedInput,
                canonicalURL: canonical,
                countryCode: nil,
                itemId: first,
                isShortLink: true
            )
        }

        if host == "soundcloud.com" || host == "m.soundcloud.com" {
            return parseSoundCloud(originalURL: normalizedInput, pathParts: pathParts)
        }

        if host == "spotify.link" {
            guard let first = pathParts.first, !first.isEmpty else {
                return nil
            }
            let canonical = "https://spotify.link/\(first)"
            return AyuMusicLinkKind(
                service: .spotify,
                itemKind: .track,
                originalURL: normalizedInput,
                canonicalURL: canonical,
                countryCode: nil,
                itemId: first,
                isShortLink: true
            )
        }

        if host == "open.spotify.com" {
            return parseSpotify(originalURL: normalizedInput, pathParts: pathParts)
        }

        if host == "music.apple.com" {
            return parseAppleMusic(originalURL: normalizedInput, components: components, pathParts: pathParts)
        }

        return nil
    }

    private static let soundCloudExcludedRoots: Set<String> = [
        "discover", "stream", "you", "charts", "search", "upload",
        "settings", "notifications", "messages", "people", "pages",
        "terms-of-use", "imprint", "mobile", "pro", "go", "stations",
        "signin", "signup", "logout", "jobs", "press"
    ]

    private static let soundCloudProfileTabs: Set<String> = [
        "tracks", "albums", "sets", "reposts", "likes",
        "followers", "following", "popular-tracks", "comments"
    ]

    private static func parseSoundCloud(originalURL: String, pathParts: [String]) -> AyuMusicLinkKind? {
        guard pathParts.count >= 2 else {
            return nil
        }
        let first = pathParts[0].lowercased()
        let second = pathParts[1].lowercased()
        if soundCloudExcludedRoots.contains(first) {
            return nil
        }
        if second == "sets" {
            guard pathParts.count >= 3 else {
                return nil
            }
            let canonical = "https://soundcloud.com/\(pathParts[0])/sets/\(pathParts[2])"
            return AyuMusicLinkKind(
                service: .soundcloud,
                itemKind: .playlist,
                originalURL: originalURL,
                canonicalURL: canonical,
                countryCode: nil,
                itemId: nil,
                isShortLink: false
            )
        }
        if pathParts.count == 2 && soundCloudProfileTabs.contains(second) {
            return nil
        }
        let canonical = "https://soundcloud.com/\(pathParts[0])/\(pathParts[1])"
        return AyuMusicLinkKind(
            service: .soundcloud,
            itemKind: .track,
            originalURL: originalURL,
            canonicalURL: canonical,
            countryCode: nil,
            itemId: nil,
            isShortLink: false
        )
    }

    private static func parseSpotify(originalURL: String, pathParts: [String]) -> AyuMusicLinkKind? {
        var parts = pathParts
        if let first = parts.first?.lowercased(), first.hasPrefix("intl-") {
            parts.removeFirst()
        }
        guard parts.count >= 2 else {
            return nil
        }
        let kindString = parts[0].lowercased()
        let itemId = parts[1]
        guard !itemId.isEmpty else {
            return nil
        }
        let itemKind: AyuMusicItemKind
        switch kindString {
        case "track":
            itemKind = .track
        case "album":
            itemKind = .album
        case "playlist":
            itemKind = .playlist
        case "episode":
            itemKind = .episode
        case "artist":
            itemKind = .artist
        default:
            return nil
        }
        let canonical = "https://open.spotify.com/\(kindString)/\(itemId)"
        return AyuMusicLinkKind(
            service: .spotify,
            itemKind: itemKind,
            originalURL: originalURL,
            canonicalURL: canonical,
            countryCode: nil,
            itemId: itemId,
            isShortLink: false
        )
    }

    private static func parseAppleMusic(originalURL: String, components: URLComponents, pathParts: [String]) -> AyuMusicLinkKind? {
        guard pathParts.count >= 2 else {
            return nil
        }
        var index = 0
        var countryCode = "us"
        let first = pathParts[0].lowercased()
        if first.count == 2 && first.unicodeScalars.allSatisfy({ ($0.value >= 97 && $0.value <= 122) }) {
            countryCode = first
            index = 1
        }
        guard pathParts.count > index + 1 else {
            return nil
        }
        let kindString = pathParts[index].lowercased()
        let lastPart = pathParts[pathParts.count - 1]
        let trackQueryId = components.queryItems?.first(where: { $0.name == "i" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)

        switch kindString {
        case "song":
            let numericId = extractDigits(from: lastPart)
            let canonicalId = numericId ?? lastPart
            let canonical = "https://music.apple.com/\(countryCode)/song/\(canonicalId)"
            return AyuMusicLinkKind(
                service: .appleMusic,
                itemKind: .track,
                originalURL: originalURL,
                canonicalURL: canonical,
                countryCode: countryCode,
                itemId: numericId,
                isShortLink: false
            )
        case "album":
            let albumNumericId = extractDigits(from: lastPart)
            if let trackId = trackQueryId, let numericTrackId = extractDigits(from: trackId) {
                let canonical = "https://music.apple.com/\(countryCode)/album/\(albumNumericId ?? lastPart)?i=\(numericTrackId)"
                return AyuMusicLinkKind(
                    service: .appleMusic,
                    itemKind: .track,
                    originalURL: originalURL,
                    canonicalURL: canonical,
                    countryCode: countryCode,
                    itemId: numericTrackId,
                    isShortLink: false
                )
            }
            let canonical = "https://music.apple.com/\(countryCode)/album/\(albumNumericId ?? lastPart)"
            return AyuMusicLinkKind(
                service: .appleMusic,
                itemKind: .album,
                originalURL: originalURL,
                canonicalURL: canonical,
                countryCode: countryCode,
                itemId: albumNumericId,
                isShortLink: false
            )
        case "playlist":
            let canonical = "https://music.apple.com/\(countryCode)/playlist/\(lastPart)"
            return AyuMusicLinkKind(
                service: .appleMusic,
                itemKind: .playlist,
                originalURL: originalURL,
                canonicalURL: canonical,
                countryCode: countryCode,
                itemId: extractDigits(from: lastPart),
                isShortLink: false
            )
        default:
            return nil
        }
    }

    private static func extractDigits(from value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) {
            return trimmed
        }
        if trimmed.hasPrefix("id") {
            let suffix = String(trimmed.dropFirst(2))
            if !suffix.isEmpty && suffix.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) {
                return suffix
            }
        }
        return nil
    }

    public func initialMetadata(from webpage: TelegramMediaWebpageLoadedContent) -> AyuMusicLinkInitialMetadata {
        let rawTitle = webpage.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawText = webpage.text?.trimmingCharacters(in: .whitespacesAndNewlines)

        switch self.service {
        case .spotify:
            return parseSpotifyWebpage(title: rawTitle, text: rawText)
        case .soundcloud:
            return parseSoundCloudWebpage(title: rawTitle, text: rawText)
        case .appleMusic:
            return parseAppleMusicWebpage(title: rawTitle, text: rawText)
        }
    }

    private func parseSpotifyWebpage(title: String?, text: String?) -> AyuMusicLinkInitialMetadata {
        var cleanTitle = title
        var artist: String?

        if let value = cleanTitle {
            var working = value
            if let range = working.range(of: " | Spotify", options: [.caseInsensitive, .backwards]) {
                working = String(working[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let titlePatterns = [
                " - song and lyrics by ",
                " - song by ",
                " - Album by ",
                " - Single by ",
                " - EP by ",
                " - playlist by ",
                " - podcast by "
            ]
            for pattern in titlePatterns {
                if let range = working.range(of: pattern, options: .caseInsensitive) {
                    let left = String(working[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let right = String(working[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !left.isEmpty {
                        working = left
                    }
                    if !right.isEmpty {
                        artist = right
                    }
                    break
                }
            }
            cleanTitle = working.isEmpty ? nil : working
        }

        if artist == nil, let text = text, !text.isEmpty {
            artist = extractSpotifyArtist(from: text)
        }

        return AyuMusicLinkInitialMetadata(title: cleanTitle, artist: artist)
    }

    private func extractSpotifyArtist(from text: String) -> String? {
        var working = text
        if working.lowercased().hasPrefix("listen to "), let dotRange = working.range(of: ". ") {
            working = String(working[dotRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let separators = [" · ", " • ", " - "]
        for separator in separators {
            if working.contains(separator) {
                let parts = working.components(separatedBy: separator)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if parts.count >= 2 {
                    let firstLower = parts[0].lowercased()
                    if firstLower == "playlist" || firstLower == "плейлист" {
                        return parts[1]
                    }
                    let ignored: Set<String> = ["song", "album", "single", "ep", "episode", "artist", "podcast", "трек", "альбом", "сингл"]
                    if !ignored.contains(firstLower) {
                        return parts[0]
                    }
                    return parts[1]
                }
            }
        }
        return nil
    }

    private func parseSoundCloudWebpage(title: String?, text: String?) -> AyuMusicLinkInitialMetadata {
        var cleanTitle = title
        var artist: String?

        if var working = cleanTitle {
            if working.hasPrefix("Stream ") {
                working = String(working.dropFirst(7))
            }
            let suffixes = [
                " | Listen online for free on SoundCloud",
                " on SoundCloud"
            ]
            for suffix in suffixes {
                if let range = working.range(of: suffix, options: [.caseInsensitive, .backwards]) {
                    working = String(working[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if let range = working.range(of: " by ", options: .backwards) {
                let left = String(working[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(working[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    working = left
                    artist = right
                }
            }
            cleanTitle = working.isEmpty ? nil : working
        }

        if artist == nil, let text = text, !text.isEmpty {
            if let range = text.range(of: " by ", options: .caseInsensitive) {
                var remainder = String(text[range.upperBound...])
                if let onRange = remainder.range(of: " on ", options: .caseInsensitive) {
                    remainder = String(remainder[..<onRange.lowerBound])
                }
                let trimmed = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && trimmed.count <= 80 {
                    artist = trimmed
                }
            }
        }

        return AyuMusicLinkInitialMetadata(title: cleanTitle, artist: artist)
    }

    private func parseAppleMusicWebpage(title: String?, text: String?) -> AyuMusicLinkInitialMetadata {
        var cleanTitle = title
        var artist: String?

        if var working = cleanTitle {
            let suffixes = [
                " on Apple Music",
                " в Apple Music",
                " - Apple Music"
            ]
            for suffix in suffixes {
                if let range = working.range(of: suffix, options: [.caseInsensitive, .backwards]) {
                    working = String(working[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if let range = working.range(of: " by ", options: .backwards) {
                let left = String(working[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(working[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    working = left
                    artist = right
                }
            }
            cleanTitle = working.isEmpty ? nil : working
        }

        if artist == nil, let text = text, !text.isEmpty {
            let parts = text.components(separatedBy: " · ")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if parts.count >= 2 {
                let firstLower = parts[0].lowercased()
                let ignored: Set<String> = ["song", "album", "playlist", "single", "ep", "песня", "альбом", "плейлист"]
                if !ignored.contains(firstLower) {
                    artist = parts[0]
                }
            }
        }

        return AyuMusicLinkInitialMetadata(title: cleanTitle, artist: artist)
    }
}
