import Foundation
import UIKit
import SwiftSignalKit

struct AyuTrackQuery: Equatable {
    let title: String
    let artist: String
    let album: String?
    let duration: Double

    var isTempoShifted: Bool {
        return AyuLyricsTempo.hasSpeedHint(self.title)
    }

    var searchTitle: String {
        return AyuLyricsTempo.cleanTitle(self.title)
    }

    var cacheKey: String {
        return AyuLyricsProvider.normalize(self.artist) + "|" + AyuLyricsProvider.normalize(self.title) + "|" + "\(Int(self.duration.rounded()))"
    }
}

struct AyuTrackMatch: Equatable {
    let title: String
    let artist: String
    let album: String?
    let duration: Double
    let artworkURL: URL?
    let isExplicit: Bool
}

final class AyuLyricsProvider {
    static let shared = AyuLyricsProvider()

    private let queue = Queue(name: "AyuLyricsProvider")
    private let session: URLSession
    private var memoryCache: [String: AyuLyrics] = [:]
    private var missingCache: [String: Double] = [:]
    private var matchCache: [String: AyuTrackMatch] = [:]
    private let lock = NSLock()

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 12.0
        configuration.timeoutIntervalForResource = 20.0
        configuration.httpAdditionalHeaders = ["User-Agent": "AyuGram-iOS/1.0"]
        self.session = URLSession(configuration: configuration)
    }

    private static var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let directory = base.appendingPathComponent("ayu-lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func normalize(_ value: String) -> String {
        var text = value.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        let patterns = [
            "\\((feat|ft|with|prod)[^)]*\\)",
            "\\[(feat|ft|with|prod)[^\\]]*\\]",
            "\\s(feat|ft)\\.?\\s.*$",
            "\\((official|lyric|lyrics|audio|video|visualizer|explicit|clean|remaster|remastered|hd|hq)[^)]*\\)",
            "\\[(official|lyric|lyrics|audio|video|visualizer|explicit|clean|remaster|remastered|hd|hq)[^\\]]*\\]",
            "-\\s*(remaster|remastered)[^-]*$",
            "\\s-\\s*topic$"
        ]
        for pattern in patterns {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: "&", with: " and ")
        text = text.replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static func primaryArtist(_ value: String) -> String {
        let separators = [",", " & ", " x ", " X ", " feat", " ft.", " ft ", ";", "/"]
        var result = value
        for separator in separators {
            if let range = result.range(of: separator) {
                result = String(result[..<range.lowerBound])
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    static func query(title: String?, performer: String?, fileName: String?, duration: Double) -> AyuTrackQuery? {
        var resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var resolvedArtist = performer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if resolvedTitle.isEmpty || resolvedArtist.isEmpty, let fileName {
            var base = (fileName as NSString).deletingPathExtension
            base = base.replacingOccurrences(of: "_", with: " ")
            base = base.replacingOccurrences(of: "^[0-9]{1,3}[.\\s-]+", with: "", options: .regularExpression)
            let parts = base.components(separatedBy: " - ")
            if parts.count >= 2 {
                if resolvedArtist.isEmpty {
                    resolvedArtist = parts[0].trimmingCharacters(in: .whitespaces)
                }
                if resolvedTitle.isEmpty {
                    resolvedTitle = parts[1...].joined(separator: " - ").trimmingCharacters(in: .whitespaces)
                }
            } else if resolvedTitle.isEmpty {
                resolvedTitle = base.trimmingCharacters(in: .whitespaces)
            }
        }
        if resolvedTitle.isEmpty {
            return nil
        }
        return AyuTrackQuery(title: resolvedTitle, artist: resolvedArtist, album: nil, duration: duration)
    }

    private static func similarity(_ lhs: String, _ rhs: String) -> Double {
        let a = self.normalize(lhs)
        let b = self.normalize(rhs)
        if a.isEmpty || b.isEmpty {
            return 0.0
        }
        if a == b {
            return 1.0
        }
        if a.contains(b) || b.contains(a) {
            return 0.8
        }
        let aTokens = Set(a.split(separator: " ").map(String.init))
        let bTokens = Set(b.split(separator: " ").map(String.init))
        let common = aTokens.intersection(bTokens).count
        let union = aTokens.union(bTokens).count
        return union == 0 ? 0.0 : Double(common) / Double(union)
    }

    private static func score(query: AyuTrackQuery, title: String, artist: String, duration: Double?) -> Double {
        var value = max(self.similarity(query.title, title), self.similarity(query.searchTitle, title)) * 2.0
        if !query.artist.isEmpty {
            value += max(self.similarity(query.artist, artist), self.similarity(self.primaryArtist(query.artist), self.primaryArtist(artist))) * 1.5
        } else {
            value += 0.5
        }
        if let duration, query.duration > 1.0 {
            let difference = abs(duration - query.duration)
            if difference <= 2.5 {
                value += 1.0
            } else if difference <= 6.0 {
                value += 0.5
            } else if query.isTempoShifted && AyuLyricsTempo.isPlausible(source: duration, audio: query.duration) {
                value += 0.4
            } else if difference > 20.0 {
                value -= 1.5
            }
        }
        return value
    }

    private func request(_ url: URL) -> Signal<Any?, NoError> {
        let session = self.session
        return Signal { subscriber in
            let task = session.dataTask(with: url, completionHandler: { data, response, _ in
                guard let data, let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    subscriber.putNext(nil)
                    subscriber.putCompletion()
                    return
                }
                subscriber.putNext(try? JSONSerialization.jsonObject(with: data, options: []))
                subscriber.putCompletion()
            })
            task.resume()
            return ActionDisposable {
                task.cancel()
            }
        }
    }

    func match(_ query: AyuTrackQuery) -> Signal<AyuTrackMatch?, NoError> {
        let key = query.cacheKey
        self.lock.lock()
        let cached = self.matchCache[key]
        self.lock.unlock()
        if let cached {
            return .single(cached)
        }
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        let term = (query.artist.isEmpty ? query.searchTitle : self.searchTerm(query))
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "15")
        ]
        guard let url = components.url else {
            return .single(nil)
        }
        return self.request(url)
        |> map { [weak self] json -> AyuTrackMatch? in
            guard let dict = json as? [String: Any], let results = dict["results"] as? [[String: Any]] else {
                return nil
            }
            var best: (AyuTrackMatch, Double)?
            for item in results {
                guard let title = item["trackName"] as? String, let artist = item["artistName"] as? String else {
                    continue
                }
                let duration = (item["trackTimeMillis"] as? Double).map { $0 / 1000.0 } ?? (item["trackTimeMillis"] as? Int).map { Double($0) / 1000.0 }
                let score = AyuLyricsProvider.score(query: query, title: title, artist: artist, duration: duration)
                var artwork: URL?
                if let raw = item["artworkUrl100"] as? String {
                    artwork = URL(string: raw.replacingOccurrences(of: "100x100bb", with: "1000x1000bb"))
                }
                let explicit = (item["trackExplicitness"] as? String) == "explicit"
                let candidate = AyuTrackMatch(title: title, artist: artist, album: item["collectionName"] as? String, duration: duration ?? query.duration, artworkURL: artwork, isExplicit: explicit)
                if best == nil || score > best!.1 {
                    best = (candidate, score)
                }
            }
            guard let best, best.1 >= 2.6 else {
                return nil
            }
            if let self {
                self.lock.lock()
                self.matchCache[key] = best.0
                self.lock.unlock()
            }
            return best.0
        }
    }

    private func searchTerm(_ query: AyuTrackQuery) -> String {
        return AyuLyricsProvider.primaryArtist(query.artist) + " " + query.searchTitle.replacingOccurrences(of: "\\([^)]*\\)", with: "", options: .regularExpression)
    }

    private func lrclibGet(title: String, artist: String, album: String?, duration: Double) -> Signal<[String: Any]?, NoError> {
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        var items = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        if let album, !album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: album))
        }
        if duration > 1.0 {
            items.append(URLQueryItem(name: "duration", value: "\(Int(duration.rounded()))"))
        }
        components.queryItems = items
        guard let url = components.url else {
            return .single(nil)
        }
        return self.request(url)
        |> map { json -> [String: Any]? in
            return json as? [String: Any]
        }
    }

    private func lrclibSearch(query: AyuTrackQuery, title: String, artist: String, freeText: Bool = false) -> Signal<[String: Any]?, NoError> {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        if freeText {
            let primary = AyuLyricsProvider.primaryArtist(artist)
            components.queryItems = [URLQueryItem(name: "q", value: primary.isEmpty ? title : primary + " " + title)]
        } else if artist.isEmpty {
            components.queryItems = [URLQueryItem(name: "q", value: title)]
        } else {
            components.queryItems = [
                URLQueryItem(name: "track_name", value: title),
                URLQueryItem(name: "artist_name", value: AyuLyricsProvider.primaryArtist(artist))
            ]
        }
        guard let url = components.url else {
            return .single(nil)
        }
        return self.request(url)
        |> map { json -> [String: Any]? in
            guard let items = json as? [[String: Any]] else {
                return nil
            }
            var best: ([String: Any], Double)?
            for item in items {
                let itemTitle = item["trackName"] as? String ?? item["name"] as? String ?? ""
                let itemArtist = item["artistName"] as? String ?? ""
                let duration = item["duration"] as? Double ?? (item["duration"] as? Int).map(Double.init)
                var score = AyuLyricsProvider.score(query: query, title: itemTitle, artist: itemArtist, duration: duration)
                if let synced = item["syncedLyrics"] as? String, !synced.isEmpty {
                    score += 0.6
                }
                if best == nil || score > best!.1 {
                    best = (item, score)
                }
            }
            guard let best, best.1 >= 2.4 else {
                return nil
            }
            return best.0
        }
    }

    static func sourceDuration(_ item: [String: Any]) -> Double? {
        if let value = item["duration"] as? Double, value > 1.0 {
            return value
        }
        if let value = item["duration"] as? Int, value > 1 {
            return Double(value)
        }
        return nil
    }

    static func tempoAdjusted(_ lyrics: AyuLyrics, sourceDuration: Double?, audioDuration: Double, hinted: Bool) -> AyuLyrics {
        let lastEnd = lyrics.lines.last(where: { !$0.isInterlude })?.end ?? 0.0
        let factor = AyuLyricsTempo.factor(sourceDuration: sourceDuration, audioDuration: audioDuration, lastLineEnd: lastEnd, hinted: hinted)
        return lyrics.retimed(by: factor)
    }

    private static func lyrics(from item: [String: Any], duration: Double, source: String, audioDuration: Double? = nil, hinted: Bool = false) -> AyuLyrics? {
        if let instrumental = item["instrumental"] as? Bool, instrumental {
            return AyuLyrics(lines: [], isSynced: false, hasWordTiming: false, source: source)
        }
        let itemDuration = AyuLyricsProvider.sourceDuration(item)
        if let synced = item["syncedLyrics"] as? String, let parsed = AyuLyricsParser.parseLRC(synced, duration: itemDuration ?? duration) {
            let lyrics = AyuLyrics(lines: parsed.lines, isSynced: true, hasWordTiming: parsed.hasWordTiming, source: source)
            guard let audioDuration else {
                return lyrics
            }
            return AyuLyricsProvider.tempoAdjusted(lyrics, sourceDuration: itemDuration, audioDuration: audioDuration, hinted: hinted)
        }
        if let plain = item["plainLyrics"] as? String {
            let lines = AyuLyricsParser.parsePlain(plain)
            if !lines.isEmpty {
                return AyuLyrics(lines: lines, isSynced: false, hasWordTiming: false, source: source)
            }
        }
        return nil
    }

    private func diskURL(_ key: String) -> URL {
        let safe = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "\(key.hashValue)"
        return AyuLyricsProvider.cacheDirectory.appendingPathComponent(String(safe.prefix(180)) + ".json")
    }

    private func loadDisk(_ key: String, duration: Double, hinted: Bool) -> AyuLyrics? {
        guard let data = try? Data(contentsOf: self.diskURL(key)), let item = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            return nil
        }
        var lyrics = AyuLyricsProvider.lyrics(from: item, duration: duration, source: item["source"] as? String ?? "LRCLIB", audioDuration: duration, hinted: hinted)
        lyrics?.attribution = AyuLyricsAttribution(provider: "LRCLIB", uploader: nil, maker: nil)
        return lyrics
    }

    private func storeDisk(_ key: String, item: [String: Any]) {
        var stored: [String: Any] = ["source": "LRCLIB"]
        for field in ["syncedLyrics", "plainLyrics", "instrumental", "duration"] {
            if let value = item[field], !(value is NSNull) {
                stored[field] = value
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: stored, options: []) {
            try? data.write(to: self.diskURL(key), options: .atomic)
        }
    }

    private static let spicyTTL: Double = 14.0 * 24.0 * 60.0 * 60.0
    private static let relayURL = "https://relay.mapixdev.com/lyrics"

    static func spotifyId(fromURI uri: String?) -> String? {
        guard let uri else {
            return nil
        }
        let parts = uri.split(separator: ":")
        guard parts.count == 3, parts[0] == "spotify", parts[1] == "track", parts[2].count == 22 else {
            return nil
        }
        return String(parts[2])
    }

    private func spicyDiskURL(_ key: String) -> URL {
        let safe = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "\(key.hashValue)"
        return AyuLyricsProvider.cacheDirectory.appendingPathComponent("spicy-" + String(safe.prefix(170)) + ".json")
    }

    private func loadSpicyDisk(_ key: String, duration: Double, hinted: Bool) -> (found: Bool, lyrics: AyuLyrics?) {
        let url = self.spicyDiskURL(key)
        guard let data = try? Data(contentsOf: url), let item = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any], let fetchedAt = item["fetchedAt"] as? Double else {
            return (false, nil)
        }
        let age = CFAbsoluteTimeGetCurrent() - fetchedAt
        let missing = (item["missing"] as? Bool) ?? false
        if age > (missing ? 2.0 * 60.0 * 60.0 : AyuLyricsProvider.spicyTTL) || age < 0.0 {
            try? FileManager.default.removeItem(at: url)
            return (false, nil)
        }
        if missing {
            return (true, nil)
        }
        guard let body = item["body"] as? [String: Any] else {
            return (false, nil)
        }
        let sourceDuration = item["sourceDuration"] as? Double
        return (true, AyuSpicyLyricsParser.parse(body, duration: sourceDuration ?? duration).map { AyuLyricsProvider.tempoAdjusted($0, sourceDuration: sourceDuration, audioDuration: duration, hinted: hinted) })
    }

    private func storeSpicyDisk(_ key: String, body: [String: Any]?, sourceDuration: Double?) {
        var stored: [String: Any] = ["fetchedAt": CFAbsoluteTimeGetCurrent()]
        if let body {
            stored["body"] = body
            if let sourceDuration {
                stored["sourceDuration"] = sourceDuration
            }
        } else {
            stored["missing"] = true
        }
        if let data = try? JSONSerialization.data(withJSONObject: stored, options: []) {
            try? data.write(to: self.spicyDiskURL(key), options: .atomic)
        }
    }

    private func spicyRequest(_ url: URL) -> Signal<(status: Int, body: [String: Any]?, sourceDuration: Double?), NoError> {
        let session = self.session
        return Signal { subscriber in
            let task = session.dataTask(with: url, completionHandler: { data, response, _ in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                var body: [String: Any]?
                var sourceDuration: Double?
                if status == 200, let data, let json = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] {
                    body = json["Body"] as? [String: Any]
                    if let value = json["Duration"] as? Double, value > 1.0 {
                        sourceDuration = value
                    } else if let value = json["Duration"] as? Int, value > 1 {
                        sourceDuration = Double(value)
                    }
                }
                subscriber.putNext((status, body, sourceDuration))
                subscriber.putCompletion()
            })
            task.resume()
            return ActionDisposable {
                task.cancel()
            }
        }
    }

    private func spicyLyrics(query: AyuTrackQuery, spotifyId: String?) -> Signal<AyuLyrics?, NoError> {
        let key = spotifyId.map { "s2|" + $0 } ?? ("q3|" + query.cacheKey)
        self.lock.lock()
        let cached = self.memoryCache["spicy|" + key]
        self.lock.unlock()
        if let cached {
            return .single(cached)
        }
        var components = URLComponents(string: AyuLyricsProvider.relayURL)!
        if let spotifyId {
            components.queryItems = [URLQueryItem(name: "spotify", value: spotifyId)]
        } else {
            var items = [URLQueryItem(name: "title", value: query.searchTitle)]
            if query.isTempoShifted {
                items.append(URLQueryItem(name: "tempo", value: "1"))
            }
            if !query.artist.isEmpty {
                items.append(URLQueryItem(name: "artist", value: query.artist))
            }
            if query.duration > 1.0 {
                items.append(URLQueryItem(name: "duration", value: String(format: "%.1f", query.duration)))
            }
            components.queryItems = items
        }
        guard let url = components.url else {
            return .single(nil)
        }
        let duration = query.duration
        let hinted = query.isTempoShifted
        let disk: Signal<(found: Bool, lyrics: AyuLyrics?), NoError> = Signal { [weak self] subscriber in
            subscriber.putNext(self?.loadSpicyDisk(key, duration: duration, hinted: hinted) ?? (false, nil))
            subscriber.putCompletion()
            return EmptyDisposable
        } |> runOn(self.queue)
        return disk
        |> mapToSignal { [weak self] stored -> Signal<AyuLyrics?, NoError> in
            guard let self else {
                return .single(nil)
            }
            if stored.found {
                if let lyrics = stored.lyrics {
                    self.lock.lock()
                    self.memoryCache["spicy|" + key] = lyrics
                    self.lock.unlock()
                }
                return .single(stored.lyrics)
            }
            return self.spicyRequest(url)
            |> map { result -> AyuLyrics? in
                if result.status == 200, let body = result.body, let parsed = AyuSpicyLyricsParser.parse(body, duration: result.sourceDuration ?? duration) {
                    let lyrics = AyuLyricsProvider.tempoAdjusted(parsed, sourceDuration: result.sourceDuration, audioDuration: duration, hinted: hinted)
                    self.lock.lock()
                    self.memoryCache["spicy|" + key] = lyrics
                    self.lock.unlock()
                    self.queue.async {
                        self.storeSpicyDisk(key, body: body, sourceDuration: result.sourceDuration)
                    }
                    return lyrics
                }
                if result.status == 404 {
                    self.queue.async {
                        self.storeSpicyDisk(key, body: nil, sourceDuration: nil)
                    }
                }
                return nil
            }
        }
    }

    func lyrics(for query: AyuTrackQuery, spotifyURI: String?) -> Signal<(AyuLyrics?, AyuTrackMatch?), NoError> {
        return self.spicyLyrics(query: query, spotifyId: AyuLyricsProvider.spotifyId(fromURI: spotifyURI))
        |> mapToSignal { [weak self] spicy -> Signal<(AyuLyrics?, AyuTrackMatch?), NoError> in
            guard let self else {
                return .single((spicy, nil))
            }
            if let spicy, !spicy.lines.isEmpty {
                return self.match(query) |> map { match in (spicy, match) }
            }
            let exact = (spotifyURI?.hasPrefix("spotify:") ?? false) || (spotifyURI?.hasPrefix("applemusic:") ?? false)
            return self.lyrics(for: query, strictArtist: exact && !query.artist.isEmpty)
        }
    }

    static func artistMatches(_ candidate: String, _ wanted: String) -> Bool {
        func normalize(_ value: String) -> String {
            return String(value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        }
        let wantedParts = wanted.components(separatedBy: CharacterSet(charactersIn: ",&;/")).flatMap { $0.components(separatedBy: " feat") }.flatMap { $0.components(separatedBy: " x ") }.map(normalize).filter { !$0.isEmpty }
        let candidateValue = normalize(candidate)
        guard !candidateValue.isEmpty else {
            return false
        }
        for part in wantedParts {
            if candidateValue.contains(part) || part.contains(candidateValue) {
                return true
            }
        }
        return false
    }

    func lyrics(for query: AyuTrackQuery, strictArtist: Bool = false) -> Signal<(AyuLyrics?, AyuTrackMatch?), NoError> {
        let key = query.cacheKey + (strictArtist ? "#artist" : "")
        self.lock.lock()
        let cached = self.memoryCache[key]
        let missingAt = self.missingCache[key]
        self.lock.unlock()
        if let cached {
            return self.match(query) |> map { match in (cached, match) }
        }
        if let missingAt, CFAbsoluteTimeGetCurrent() - missingAt < 600.0 {
            return self.match(query) |> map { match in (nil, match) }
        }
        let disk: Signal<AyuLyrics?, NoError> = Signal { [weak self] subscriber in
            subscriber.putNext(self?.loadDisk(key, duration: query.duration, hinted: query.isTempoShifted))
            subscriber.putCompletion()
            return EmptyDisposable
        } |> runOn(self.queue)
        return disk
        |> mapToSignal { [weak self] diskLyrics -> Signal<(AyuLyrics?, AyuTrackMatch?), NoError> in
            guard let self else {
                return .single((nil, nil))
            }
            if let diskLyrics {
                self.lock.lock()
                self.memoryCache[key] = diskLyrics
                self.lock.unlock()
                return self.match(query) |> map { match in (diskLyrics, match) }
            }
            return self.match(query)
            |> mapToSignal { match -> Signal<(AyuLyrics?, AyuTrackMatch?), NoError> in
                let duration = match?.duration ?? query.duration
                let title = query.searchTitle
                let primary = AyuLyricsProvider.primaryArtist(query.artist)
                var attempts: [Signal<[String: Any]?, NoError>] = []
                if let match {
                    attempts.append(self.lrclibGet(title: match.title, artist: match.artist, album: match.album, duration: match.duration))
                    attempts.append(self.lrclibGet(title: match.title, artist: match.artist, album: nil, duration: match.duration))
                }
                if !query.artist.isEmpty {
                    attempts.append(self.lrclibGet(title: title, artist: query.artist, album: nil, duration: query.duration))
                    if primary != query.artist {
                        attempts.append(self.lrclibGet(title: title, artist: primary, album: nil, duration: query.duration))
                    }
                }
                attempts.append(self.lrclibSearch(query: query, title: match?.title ?? title, artist: match?.artist ?? query.artist))
                if match != nil || title != query.title {
                    attempts.append(self.lrclibSearch(query: query, title: title, artist: query.artist))
                }
                attempts.append(self.lrclibSearch(query: query, title: title, artist: query.artist, freeText: true))
                if !query.artist.isEmpty && !strictArtist {
                    attempts.append(self.lrclibSearch(query: query, title: title, artist: ""))
                }
                if !strictArtist, let dash = title.range(of: " - ") {
                    let left = String(title[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let right = String(title[dash.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !left.isEmpty && !right.isEmpty {
                        attempts.append(self.lrclibSearch(query: query, title: right, artist: left))
                    }
                }
                return self.firstLyrics(attempts, duration: duration, key: key, audioDuration: query.duration, hinted: query.isTempoShifted, requiredArtist: strictArtist ? query.artist : nil)
                |> map { lyrics in (lyrics, match) }
            }
        }
    }

    private func firstLyrics(_ attempts: [Signal<[String: Any]?, NoError>], duration: Double, key: String, audioDuration: Double, hinted: Bool, requiredArtist: String? = nil) -> Signal<AyuLyrics?, NoError> {
        guard let first = attempts.first else {
            self.lock.lock()
            self.missingCache[key] = CFAbsoluteTimeGetCurrent()
            self.lock.unlock()
            return .single(nil)
        }
        let rest = Array(attempts.dropFirst())
        return first
        |> mapToSignal { [weak self] item -> Signal<AyuLyrics?, NoError> in
            guard let self else {
                return .single(nil)
            }
            let artistAllowed = requiredArtist.map { required in AyuLyricsProvider.artistMatches(item?["artistName"] as? String ?? "", required) } ?? true
            if artistAllowed, let item, var lyrics = AyuLyricsProvider.lyrics(from: item, duration: duration, source: "LRCLIB", audioDuration: audioDuration, hinted: hinted) {
                lyrics.attribution = AyuLyricsAttribution(provider: "LRCLIB", uploader: nil, maker: nil)
                if lyrics.isSynced || rest.isEmpty || !lyrics.lines.isEmpty {
                    self.lock.lock()
                    self.memoryCache[key] = lyrics
                    self.lock.unlock()
                    self.queue.async {
                        self.storeDisk(key, item: item)
                    }
                    if lyrics.isSynced || lyrics.lines.isEmpty {
                        return .single(lyrics)
                    }
                    return self.firstLyrics(rest, duration: duration, key: key + "#synced", audioDuration: audioDuration, hinted: hinted, requiredArtist: requiredArtist)
                    |> map { better in
                        if let better, better.isSynced {
                            self.lock.lock()
                            self.memoryCache[key] = better
                            self.lock.unlock()
                            return better
                        }
                        return lyrics
                    }
                }
            }
            return self.firstLyrics(rest, duration: duration, key: key, audioDuration: audioDuration, hinted: hinted, requiredArtist: requiredArtist)
        }
    }

    func artwork(_ url: URL) -> Signal<UIImage?, NoError> {
        let session = self.session
        return Signal { subscriber in
            let task = session.dataTask(with: url, completionHandler: { data, _, _ in
                subscriber.putNext(data.flatMap { UIImage(data: $0) })
                subscriber.putCompletion()
            })
            task.resume()
            return ActionDisposable {
                task.cancel()
            }
        }
    }
}
