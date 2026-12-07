import Foundation
import UIKit
import WebsiteType

public struct AyuMusicLinkMetadata: Codable, Equatable {
    public let url: String
    public let service: AyuMusicService
    public let itemKind: AyuMusicItemKind
    public let title: String
    public let artist: String?
    public let artworkURL: String?
    public let resolvedURL: String?

    public init(
        url: String,
        service: AyuMusicService,
        itemKind: AyuMusicItemKind,
        title: String,
        artist: String?,
        artworkURL: String?,
        resolvedURL: String?
    ) {
        self.url = url
        self.service = service
        self.itemKind = itemKind
        self.title = title
        self.artist = artist
        self.artworkURL = artworkURL
        self.resolvedURL = resolvedURL
    }
}

private final class AyuMusicLRUCache<Key: Hashable, Value> {
    private final class Node {
        let key: Key
        var value: Value
        var prev: Node?
        var next: Node?

        init(key: Key, value: Value) {
            self.key = key
            self.value = value
        }
    }

    private let capacity: Int
    private var map: [Key: Node] = [:]
    private var head: Node?
    private var tail: Node?

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    func get(_ key: Key) -> Value? {
        guard let node = self.map[key] else {
            return nil
        }
        self.moveToHead(node)
        return node.value
    }

    func set(_ key: Key, value: Value) {
        if let existing = self.map[key] {
            existing.value = value
            self.moveToHead(existing)
            return
        }
        let node = Node(key: key, value: value)
        self.map[key] = node
        self.insertAtHead(node)
        if self.map.count > self.capacity, let last = self.tail {
            self.remove(last)
            self.map.removeValue(forKey: last.key)
        }
    }

    private func moveToHead(_ node: Node) {
        guard self.head !== node else {
            return
        }
        self.remove(node)
        self.insertAtHead(node)
    }

    private func insertAtHead(_ node: Node) {
        node.prev = nil
        node.next = self.head
        self.head?.prev = node
        self.head = node
        if self.tail == nil {
            self.tail = node
        }
    }

    private func remove(_ node: Node) {
        if let prev = node.prev {
            prev.next = node.next
        } else {
            self.head = node.next
        }
        if let next = node.next {
            next.prev = node.prev
        } else {
            self.tail = node.prev
        }
        node.prev = nil
        node.next = nil
    }
}

private struct AyuMusicDiskMetadataEntry: Codable {
    let savedAt: TimeInterval
    let metadata: AyuMusicLinkMetadata
}

private struct SoundCloudOEmbedResponse: Decodable {
    let title: String?
    let author_name: String?
    let thumbnail_url: String?
}

private struct SpotifyOEmbedResponse: Decodable {
    let title: String?
    let thumbnail_url: String?
}

private struct ITunesLookupResponse: Decodable {
    let results: [ITunesLookupItem]
}

private struct ITunesLookupItem: Decodable {
    let wrapperType: String?
    let trackName: String?
    let collectionName: String?
    let artistName: String?
    let artworkUrl100: String?
}

public final class AyuMusicLinkMetadataStore {
    public static let shared = AyuMusicLinkMetadataStore()

    private let lock = NSLock()
    private let diskQueue = DispatchQueue(label: "org.ayugram.musiccards.disk", qos: .utility)
    private let metadataCache = AyuMusicLRUCache<String, AyuMusicLinkMetadata>(capacity: 200)
    private let artworkCache = AyuMusicLRUCache<String, UIImage>(capacity: 100)
    private var failedTimestamps: [String: TimeInterval] = [:]
    private var inFlightMetadata: [String: [(AyuMusicLinkMetadata?) -> Void]] = [:]
    private var inFlightArtwork: [String: [(UIImage?) -> Void]] = [:]

    private let diskTTL: TimeInterval = 7.0 * 24.0 * 60.0 * 60.0
    private let failureTTL: TimeInterval = 300.0
    private let session: URLSession
    private let metaDirectory: URL?
    private let coverDirectory: URL?

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10.0
        config.timeoutIntervalForResource = 15.0
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)

        let fm = FileManager.default
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let root = caches.appendingPathComponent("AyuMusicCards", isDirectory: true)
            let meta = root.appendingPathComponent("Meta", isDirectory: true)
            let covers = root.appendingPathComponent("Covers", isDirectory: true)
            try? fm.createDirectory(at: meta, withIntermediateDirectories: true)
            try? fm.createDirectory(at: covers, withIntermediateDirectories: true)
            self.metaDirectory = meta
            self.coverDirectory = covers
        } else {
            self.metaDirectory = nil
            self.coverDirectory = nil
        }
    }

    public func cachedMetadata(for link: AyuMusicLinkKind) -> AyuMusicLinkMetadata? {
        let key = link.canonicalURL
        self.lock.lock()
        if let cached = self.metadataCache.get(key) {
            self.lock.unlock()
            return cached
        }
        self.lock.unlock()

        if let disk = self.readMetadataFromDisk(key: key) {
            self.lock.lock()
            self.metadataCache.set(key, value: disk)
            self.failedTimestamps.removeValue(forKey: key)
            self.lock.unlock()
            return disk
        }

        return nil
    }

    public func isMarkedFailed(for link: AyuMusicLinkKind) -> Bool {
        let key = link.canonicalURL
        let now = Date().timeIntervalSince1970
        self.lock.lock()
        defer { self.lock.unlock() }
        if let timestamp = self.failedTimestamps[key] {
            if now - timestamp < self.failureTTL {
                return true
            }
            self.failedTimestamps.removeValue(forKey: key)
        }
        return false
    }

    public func fetchMetadata(
        for link: AyuMusicLinkKind,
        fallbackTitle: String?,
        fallbackArtist: String?,
        completion: @escaping (AyuMusicLinkMetadata?) -> Void
    ) {
        if let cached = self.cachedMetadata(for: link) {
            DispatchQueue.main.async {
                completion(cached)
            }
            return
        }

        if self.isMarkedFailed(for: link) {
            DispatchQueue.main.async {
                completion(nil)
            }
            return
        }

        let key = link.canonicalURL
        self.lock.lock()
        if var callbacks = self.inFlightMetadata[key] {
            callbacks.append(completion)
            self.inFlightMetadata[key] = callbacks
            self.lock.unlock()
            return
        }
        self.inFlightMetadata[key] = [completion]
        self.lock.unlock()

        self.performMetadataFetch(link: link, fallbackTitle: fallbackTitle, fallbackArtist: fallbackArtist) { [weak self] metadata in
            guard let self else {
                return
            }
            self.lock.lock()
            if let metadata {
                self.metadataCache.set(key, value: metadata)
                self.failedTimestamps.removeValue(forKey: key)
            } else {
                self.failedTimestamps[key] = Date().timeIntervalSince1970
            }
            let callbacks = self.inFlightMetadata.removeValue(forKey: key) ?? []
            self.lock.unlock()

            if let metadata {
                self.writeMetadataToDisk(key: key, metadata: metadata)
            }

            DispatchQueue.main.async {
                for callback in callbacks {
                    callback(metadata)
                }
            }
        }
    }

    public func cachedArtwork(for urlString: String) -> UIImage? {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.artworkCache.get(urlString)
    }

    public func fetchArtwork(for urlString: String, completion: @escaping (UIImage?) -> Void) {
        if let cached = self.cachedArtwork(for: urlString) {
            DispatchQueue.main.async {
                completion(cached)
            }
            return
        }

        self.lock.lock()
        if var callbacks = self.inFlightArtwork[urlString] {
            callbacks.append(completion)
            self.inFlightArtwork[urlString] = callbacks
            self.lock.unlock()
            return
        }
        self.inFlightArtwork[urlString] = [completion]
        self.lock.unlock()

        self.diskQueue.async { [weak self] in
            guard let self else {
                return
            }
            if let diskImage = self.readArtworkFromDisk(key: urlString) {
                self.finishArtworkFetch(key: urlString, image: diskImage, writeToDisk: false, rawData: nil)
                return
            }

            guard let url = URL(string: urlString) else {
                self.finishArtworkFetch(key: urlString, image: nil, writeToDisk: false, rawData: nil)
                return
            }

            let task = self.session.dataTask(with: url) { [weak self] data, response, error in
                guard let self else {
                    return
                }
                guard error == nil,
                      let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let data,
                      let image = UIImage(data: data) else {
                    self.finishArtworkFetch(key: urlString, image: nil, writeToDisk: false, rawData: nil)
                    return
                }
                self.finishArtworkFetch(key: urlString, image: image, writeToDisk: true, rawData: data)
            }
            task.resume()
        }
    }

    private func finishArtworkFetch(key: String, image: UIImage?, writeToDisk: Bool, rawData: Data?) {
        self.lock.lock()
        if let image {
            self.artworkCache.set(key, value: image)
        }
        let callbacks = self.inFlightArtwork.removeValue(forKey: key) ?? []
        self.lock.unlock()

        if writeToDisk, let rawData {
            self.writeArtworkToDisk(key: key, data: rawData)
        }

        DispatchQueue.main.async {
            for callback in callbacks {
                callback(image)
            }
        }
    }

    private func performMetadataFetch(
        link: AyuMusicLinkKind,
        fallbackTitle: String?,
        fallbackArtist: String?,
        completion: @escaping (AyuMusicLinkMetadata?) -> Void
    ) {
        switch link.service {
        case .soundcloud:
            self.fetchSoundCloud(link: link, fallbackTitle: fallbackTitle, fallbackArtist: fallbackArtist, completion: completion)
        case .spotify:
            self.fetchSpotify(link: link, fallbackTitle: fallbackTitle, fallbackArtist: fallbackArtist, completion: completion)
        case .appleMusic:
            self.fetchAppleMusic(link: link, fallbackTitle: fallbackTitle, fallbackArtist: fallbackArtist, completion: completion)
        }
    }

    private func fetchSoundCloud(
        link: AyuMusicLinkKind,
        fallbackTitle: String?,
        fallbackArtist: String?,
        completion: @escaping (AyuMusicLinkMetadata?) -> Void
    ) {
        var components = URLComponents(string: "https://soundcloud.com/oembed")
        components?.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "url", value: link.originalURL)
        ]
        guard let url = components?.url else {
            completion(nil)
            return
        }

        let task = self.session.dataTask(with: url) { data, response, error in
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data,
                  let decoded = try? JSONDecoder().decode(SoundCloudOEmbedResponse.self, from: data) else {
                completion(nil)
                return
            }

            let author = decoded.author_name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedArtist = (author?.isEmpty == false) ? author : fallbackArtist
            var title = decoded.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? fallbackTitle ?? ""
            if let resolvedArtist, !resolvedArtist.isEmpty {
                let suffix = " by \(resolvedArtist)"
                if title.lowercased().hasSuffix(suffix.lowercased()), title.count > suffix.count {
                    title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            guard !title.isEmpty else {
                completion(nil)
                return
            }

            let metadata = AyuMusicLinkMetadata(
                url: link.canonicalURL,
                service: .soundcloud,
                itemKind: link.itemKind,
                title: title,
                artist: resolvedArtist,
                artworkURL: decoded.thumbnail_url,
                resolvedURL: link.originalURL
            )
            completion(metadata)
        }
        task.resume()
    }

    private func fetchSpotify(
        link: AyuMusicLinkKind,
        fallbackTitle: String?,
        fallbackArtist: String?,
        completion: @escaping (AyuMusicLinkMetadata?) -> Void
    ) {
        if link.isShortLink, let shortURL = URL(string: link.originalURL) {
            var request = URLRequest(url: shortURL)
            request.httpMethod = "HEAD"
            let redirectTask = self.session.dataTask(with: request) { [weak self] _, response, _ in
                guard let self else {
                    completion(nil)
                    return
                }
                if let finalURL = response?.url?.absoluteString,
                   let resolvedLink = AyuMusicLinkKind.parse(finalURL),
                   resolvedLink.service == .spotify,
                   !resolvedLink.isShortLink {
                    self.fetchSpotifyOEmbed(
                        targetURL: resolvedLink.canonicalURL,
                        cacheKey: link.canonicalURL,
                        itemKind: resolvedLink.itemKind,
                        fallbackTitle: fallbackTitle,
                        fallbackArtist: fallbackArtist,
                        completion: completion
                    )
                } else {
                    self.fetchSpotifyOEmbed(
                        targetURL: link.originalURL,
                        cacheKey: link.canonicalURL,
                        itemKind: link.itemKind,
                        fallbackTitle: fallbackTitle,
                        fallbackArtist: fallbackArtist,
                        completion: completion
                    )
                }
            }
            redirectTask.resume()
            return
        }

        self.fetchSpotifyOEmbed(
            targetURL: link.canonicalURL,
            cacheKey: link.canonicalURL,
            itemKind: link.itemKind,
            fallbackTitle: fallbackTitle,
            fallbackArtist: fallbackArtist,
            completion: completion
        )
    }

    private func fetchSpotifyOEmbed(
        targetURL: String,
        cacheKey: String,
        itemKind: AyuMusicItemKind,
        fallbackTitle: String?,
        fallbackArtist: String?,
        completion: @escaping (AyuMusicLinkMetadata?) -> Void
    ) {
        var components = URLComponents(string: "https://open.spotify.com/oembed")
        components?.queryItems = [
            URLQueryItem(name: "url", value: targetURL)
        ]
        guard let url = components?.url else {
            completion(nil)
            return
        }

        let task = self.session.dataTask(with: url) { data, response, error in
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data,
                  let decoded = try? JSONDecoder().decode(SpotifyOEmbedResponse.self, from: data) else {
                completion(nil)
                return
            }

            let rawTitle = decoded.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (rawTitle?.isEmpty == false) ? (rawTitle ?? "") : (fallbackTitle ?? "")
            guard !title.isEmpty else {
                completion(nil)
                return
            }

            let metadata = AyuMusicLinkMetadata(
                url: cacheKey,
                service: .spotify,
                itemKind: itemKind,
                title: title,
                artist: fallbackArtist,
                artworkURL: decoded.thumbnail_url,
                resolvedURL: targetURL
            )
            completion(metadata)
        }
        task.resume()
    }

    private func fetchAppleMusic(
        link: AyuMusicLinkKind,
        fallbackTitle: String?,
        fallbackArtist: String?,
        completion: @escaping (AyuMusicLinkMetadata?) -> Void
    ) {
        guard let itemId = link.itemId, !itemId.isEmpty else {
            if let fallbackTitle, !fallbackTitle.isEmpty {
                let metadata = AyuMusicLinkMetadata(
                    url: link.canonicalURL,
                    service: .appleMusic,
                    itemKind: link.itemKind,
                    title: fallbackTitle,
                    artist: fallbackArtist,
                    artworkURL: nil,
                    resolvedURL: link.originalURL
                )
                completion(metadata)
            } else {
                completion(nil)
            }
            return
        }

        let country = link.countryCode ?? "us"
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = [
            URLQueryItem(name: "id", value: itemId),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "entity", value: "song")
        ]
        guard let url = components?.url else {
            completion(nil)
            return
        }

        let task = self.session.dataTask(with: url) { data, response, error in
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data,
                  let decoded = try? JSONDecoder().decode(ITunesLookupResponse.self, from: data),
                  !decoded.results.isEmpty else {
                completion(nil)
                return
            }

            let selected: ITunesLookupItem
            if link.itemKind == .album {
                selected = decoded.results.first(where: { $0.wrapperType == "collection" }) ?? decoded.results[0]
            } else {
                selected = decoded.results.first(where: { $0.wrapperType == "track" }) ?? decoded.results[0]
            }

            let primaryName: String?
            if link.itemKind == .album {
                primaryName = selected.collectionName ?? selected.trackName
            } else {
                primaryName = selected.trackName ?? selected.collectionName
            }

            let trimmedTitle = primaryName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (trimmedTitle?.isEmpty == false) ? (trimmedTitle ?? "") : (fallbackTitle ?? "")
            guard !title.isEmpty else {
                completion(nil)
                return
            }

            let trimmedArtist = selected.artistName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = (trimmedArtist?.isEmpty == false) ? trimmedArtist : fallbackArtist
            let artwork = selected.artworkUrl100?.replacingOccurrences(of: "100x100", with: "600x600")

            let metadata = AyuMusicLinkMetadata(
                url: link.canonicalURL,
                service: .appleMusic,
                itemKind: link.itemKind,
                title: title,
                artist: artist,
                artworkURL: artwork,
                resolvedURL: link.originalURL
            )
            completion(metadata)
        }
        task.resume()
    }

    private func diskFileURL(directory: URL?, key: String, ext: String) -> URL? {
        guard let directory else {
            return nil
        }
        return directory.appendingPathComponent("\(Self.hashKey(key)).\(ext)")
    }

    private func readMetadataFromDisk(key: String) -> AyuMusicLinkMetadata? {
        guard let fileURL = self.diskFileURL(directory: self.metaDirectory, key: key, ext: "json"),
              let data = try? Data(contentsOf: fileURL),
              let entry = try? JSONDecoder().decode(AyuMusicDiskMetadataEntry.self, from: data) else {
            return nil
        }
        let age = Date().timeIntervalSince1970 - entry.savedAt
        if age < 0 || age > self.diskTTL {
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        return entry.metadata
    }

    private func writeMetadataToDisk(key: String, metadata: AyuMusicLinkMetadata) {
        self.diskQueue.async { [weak self] in
            guard let self,
                  let fileURL = self.diskFileURL(directory: self.metaDirectory, key: key, ext: "json") else {
                return
            }
            let entry = AyuMusicDiskMetadataEntry(savedAt: Date().timeIntervalSince1970, metadata: metadata)
            if let data = try? JSONEncoder().encode(entry) {
                try? data.write(to: fileURL, options: .atomic)
            }
        }
    }

    private func readArtworkFromDisk(key: String) -> UIImage? {
        guard let fileURL = self.diskFileURL(directory: self.coverDirectory, key: key, ext: "img") else {
            return nil
        }
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
              let modDate = attrs[.modificationDate] as? Date else {
            return nil
        }
        let age = Date().timeIntervalSince(modDate)
        if age < 0 || age > self.diskTTL {
            try? fm.removeItem(at: fileURL)
            return nil
        }
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        return UIImage(data: data)
    }

    private func writeArtworkToDisk(key: String, data: Data) {
        self.diskQueue.async { [weak self] in
            guard let self,
                  let fileURL = self.diskFileURL(directory: self.coverDirectory, key: key, ext: "img") else {
                return
            }
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private static func hashKey(_ value: String) -> String {
        var h1: UInt64 = 0xcbf29ce484222325
        var h2: UInt64 = 0x84222325cbf29ce4
        let prime1: UInt64 = 0x100000001b3
        let prime2: UInt64 = 0x100000001b5
        for byte in value.utf8 {
            h1 ^= UInt64(byte)
            h1 = h1 &* prime1
            h2 ^= UInt64(byte) &+ 0x9e
            h2 = h2 &* prime2
        }
        return String(format: "%016llx%016llx", h1, h2)
    }
}
