import Foundation
import NaturalLanguage
import SGSimpleSettings

struct AyuGramTranslatedPlugin: Codable, Equatable {
    let name: String
    let description: String
    let about: String
    let changelog: String
}

final class AyuGramPluginTranslator {
    static let shared = AyuGramPluginTranslator()
    private static let enabledKey = "ayugram.plugins.translateDescriptions"
    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    static var enabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: self.enabledKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: self.enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: self.enabledKey)
            NotificationCenter.default.post(name: AyuGramPluginManager.didChange, object: nil)
        }
    }

    private let lock = NSLock()
    private let recognizer = NLLanguageRecognizer()
    private let session: URLSession
    private var memoryCache: [String: AyuGramTranslatedPlugin] = [:]
    private var stringCache: [String: String] = [:]
    private var pendingPlugins: [String: [(AyuGramTranslatedPlugin?) -> Void]] = [:]
    private var pendingStrings: [String: [(String?) -> Void]] = [:]
    private var rateWindow: [String: [TimeInterval]] = [:]
    private let ioQueue = DispatchQueue(label: "ayugram.plugins.translator.io", qos: .utility)

    private var cacheFileURL: URL? {
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("ayugram-plugin-translations.json")
    }

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15.0
        config.timeoutIntervalForResource = 20.0
        self.session = URLSession(configuration: config)
        self.loadDiskCache()
    }

    private struct DiskPayload: Codable {
        var plugins: [String: AyuGramTranslatedPlugin]
        var strings: [String: String]
    }

    private func loadDiskCache() {
        guard let url = self.cacheFileURL, let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode(DiskPayload.self, from: data) else {
            return
        }
        self.lock.lock()
        self.memoryCache = decoded.plugins
        self.stringCache = decoded.strings
        self.lock.unlock()
    }

    private func saveDiskCache() {
        guard let url = self.cacheFileURL else {
            return
        }
        self.lock.lock()
        let payload = DiskPayload(plugins: self.memoryCache, strings: self.stringCache)
        self.lock.unlock()
        self.ioQueue.async {
            if let data = try? JSONEncoder().encode(payload) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func normalizeLanguage(_ raw: String) -> String {
        var code = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if code.hasSuffix("-raw") {
            code = String(code.dropLast(4))
        }
        if let dash = code.firstIndex(of: "-") {
            code = String(code[..<dash])
        }
        if let under = code.firstIndex(of: "_") {
            code = String(code[..<under])
        }
        if code == "nb" {
            code = "no"
        }
        return code.isEmpty ? "en" : code
    }

    func detectLanguage(_ text: String) -> String? {
        let sample = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !sample.isEmpty else {
            return nil
        }
        self.lock.lock()
        self.recognizer.reset()
        self.recognizer.processString(sample)
        let dominant = self.recognizer.dominantLanguage
        self.recognizer.reset()
        self.lock.unlock()
        guard let dominant, dominant != .undetermined else {
            return nil
        }
        return self.normalizeLanguage(dominant.rawValue)
    }

    private func allowRateLimit(key: String) -> Bool {
        let now = Date().timeIntervalSince1970
        self.lock.lock()
        var stamps = (self.rateWindow[key] ?? []).filter { now - $0 < 60.0 }
        if stamps.count >= 20 {
            self.rateWindow[key] = stamps
            self.lock.unlock()
            return false
        }
        stamps.append(now)
        self.rateWindow[key] = stamps
        self.lock.unlock()
        return true
    }

    func translateText(_ text: String, to targetLanguage: String, rateLimitKey: String? = nil, completion: @escaping (String?, String?) -> Void) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            DispatchQueue.main.async {
                completion(text, nil)
            }
            return
        }
        let clipped = String(trimmed.prefix(4000))
        let target = self.normalizeLanguage(targetLanguage)
        let detected = self.detectLanguage(clipped)
        if let detected, detected == target {
            DispatchQueue.main.async {
                completion(clipped, nil)
            }
            return
        }
        if let rateLimitKey, !self.allowRateLimit(key: rateLimitKey) {
            DispatchQueue.main.async {
                completion(nil, "rate limit exceeded")
            }
            return
        }
        let sourceLang = detected ?? "auto"
        guard let encodedText = clipped.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let encodedFrom = sourceLang.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let encodedTo = target.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            DispatchQueue.main.async {
                completion(nil, "encoding error")
            }
            return
        }
        let urlString = "https://translate.googleapis.com/translate_a/single?client=gtx&sl=" + encodedFrom + "&tl=" + encodedTo + "&dt=t&ie=UTF-8&oe=UTF-8&q=" + encodedText
        guard let url = URL(string: urlString) else {
            DispatchQueue.main.async {
                completion(nil, "invalid url")
            }
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        self.session.dataTask(with: request, completionHandler: { data, response, error in
            if let error {
                DispatchQueue.main.async {
                    completion(nil, error.localizedDescription)
                }
                return
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, let data else {
                DispatchQueue.main.async {
                    completion(nil, "translation unavailable")
                }
                return
            }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  let segments = root.first as? [Any] else {
                DispatchQueue.main.async {
                    completion(nil, "invalid response")
                }
                return
            }
            var result = ""
            for entry in segments {
                if let block = entry as? [Any], let piece = block.first as? String, piece != "null", !piece.isEmpty {
                    result += piece
                }
            }
            let finalText = result.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                if finalText.isEmpty {
                    completion(nil, "empty translation")
                } else {
                    completion(finalText, nil)
                }
            }
        }).resume()
    }

    func cachedPlugin(slug: String, version: String, locale: String) -> AyuGramTranslatedPlugin? {
        let lang = self.normalizeLanguage(locale)
        let key = slug + "|" + version + "|" + lang
        self.lock.lock()
        let hit = self.memoryCache[key]
        self.lock.unlock()
        return hit
    }

    func translatePlugin(_ plugin: AyuGramMarketPlugin, locale: String, includeDetails: Bool, completion: @escaping (AyuGramTranslatedPlugin?) -> Void) {
        guard Self.enabled else {
            completion(nil)
            return
        }
        let lang = self.normalizeLanguage(locale)
        let key = plugin.slug + "|" + plugin.version + "|" + lang
        self.lock.lock()
        if let cached = self.memoryCache[key] {
            let needsMore = includeDetails && ((!plugin.about.isEmpty && cached.about.isEmpty) || (!plugin.changelog.isEmpty && cached.changelog.isEmpty))
            if !needsMore {
                self.lock.unlock()
                completion(cached)
                return
            }
        }
        if self.pendingPlugins[key] != nil {
            self.pendingPlugins[key]?.append(completion)
            self.lock.unlock()
            return
        }
        self.pendingPlugins[key] = [completion]
        self.lock.unlock()

        let sample = [plugin.description, plugin.about, plugin.name].first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? ""
        if let detected = self.detectLanguage(sample), detected == lang {
            self.finishPlugin(key: key, result: nil)
            return
        }

        let fields: [(String, String)] = [
            ("name", plugin.name),
            ("desc", plugin.description),
            ("about", includeDetails ? plugin.about : ""),
            ("changelog", includeDetails ? plugin.changelog : "")
        ]
        var results: [String: String] = [:]
        let group = DispatchGroup()
        let resultsLock = NSLock()
        var translatedAny = false

        for (field, value) in fields {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                resultsLock.lock()
                results[field] = ""
                resultsLock.unlock()
                continue
            }
            if let detected = self.detectLanguage(trimmed), detected == lang {
                resultsLock.lock()
                results[field] = trimmed
                resultsLock.unlock()
                continue
            }
            group.enter()
            self.translateText(trimmed, to: lang, rateLimitKey: nil, completion: { translated, _ in
                resultsLock.lock()
                if let translated, translated != trimmed {
                    results[field] = translated
                    translatedAny = true
                } else {
                    results[field] = trimmed
                }
                resultsLock.unlock()
                group.leave()
            })
        }

        group.notify(queue: .main, execute: { [weak self] in
            guard let self else {
                return
            }
            if !translatedAny {
                self.finishPlugin(key: key, result: nil)
                return
            }
            let packed = AyuGramTranslatedPlugin(
                name: results["name"] ?? plugin.name,
                description: results["desc"] ?? plugin.description,
                about: results["about"] ?? plugin.about,
                changelog: results["changelog"] ?? plugin.changelog
            )
            self.lock.lock()
            self.memoryCache[key] = packed
            self.lock.unlock()
            self.saveDiskCache()
            self.finishPlugin(key: key, result: packed)
        })
    }

    private func finishPlugin(key: String, result: AyuGramTranslatedPlugin?) {
        self.lock.lock()
        let callbacks = self.pendingPlugins.removeValue(forKey: key) ?? []
        self.lock.unlock()
        DispatchQueue.main.async {
            for callback in callbacks {
                callback(result)
            }
        }
    }

    func translateUIString(_ text: String, locale: String, completion: @escaping (String) -> Void) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.enabled, !trimmed.isEmpty else {
            completion(text)
            return
        }
        let lang = self.normalizeLanguage(locale)
        if let detected = self.detectLanguage(trimmed), detected == lang {
            completion(text)
            return
        }
        let key = lang + "|" + trimmed
        self.lock.lock()
        if let cached = self.stringCache[key] {
            self.lock.unlock()
            completion(cached)
            return
        }
        if self.pendingStrings[key] != nil {
            self.pendingStrings[key]?.append({ value in
                completion(value ?? text)
            })
            self.lock.unlock()
            return
        }
        self.pendingStrings[key] = [{ value in
            completion(value ?? text)
        }]
        self.lock.unlock()

        self.translateText(trimmed, to: lang, rateLimitKey: nil, completion: { [weak self] translated, _ in
            guard let self else {
                return
            }
            if let translated, !translated.isEmpty {
                self.lock.lock()
                self.stringCache[key] = translated
                self.lock.unlock()
                self.saveDiskCache()
            }
            self.lock.lock()
            let callbacks = self.pendingStrings.removeValue(forKey: key) ?? []
            self.lock.unlock()
            for callback in callbacks {
                callback(translated)
            }
        })
    }
}
