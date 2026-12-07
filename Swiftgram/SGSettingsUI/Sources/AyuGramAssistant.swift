import Foundation
import UIKit
import AVFoundation
import PhotosUI
import AsyncDisplayKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import TelegramPresentationData
import UndoUI
import SGSimpleSettings
import SGStrings
import ComponentFlow
import GlassBackgroundComponent
import Security

let ayuGramAISession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: configuration)
}()

func ayuGramProtectPrivateFile(_ url: URL) {
    try? (url as NSURL).setResourceValue(true, forKey: .isExcludedFromBackupKey)
    try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
}

private let ayuGramAssistantKeyService = "ayugram.assistant.key"

private func ayuGramAssistantKeyQuery(_ provider: String) -> [String: Any] {
    return [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: ayuGramAssistantKeyService,
        kSecAttrAccount as String: provider
    ]
}

private func ayuGramAssistantStoreKey(_ value: String, provider: String) {
    let query = ayuGramAssistantKeyQuery(provider)
    SecItemDelete(query as CFDictionary)
    UserDefaults.standard.removeObject(forKey: ayuGramAssistantKeyService + "." + provider)
    guard !value.isEmpty else {
        return
    }
    var add = query
    add[kSecValueData as String] = Data(value.utf8)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    SecItemAdd(add as CFDictionary, nil)
}

private func ayuGramAssistantStoredKey(_ provider: String) -> String {
    let legacyKey = ayuGramAssistantKeyService + "." + provider
    if let legacy = UserDefaults.standard.string(forKey: legacyKey) {
        ayuGramAssistantStoreKey(legacy, provider: provider)
        return legacy
    }
    var query = ayuGramAssistantKeyQuery(provider)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
        return ""
    }
    return String(decoding: data, as: UTF8.self)
}

struct AyuGramAssistantProvider {
    let id: String
    let title: String
    let endpoint: String
    let model: String
    let keyHint: String
    let needsKey: Bool

    static let all: [AyuGramAssistantProvider] = [
        AyuGramAssistantProvider(id: "ayugram", title: "AyuGram", endpoint: AyuGramPushRelay.baseURL + "/ai", model: "llama-3.3-70b", keyHint: "", needsKey: false),
        AyuGramAssistantProvider(id: "pollinations", title: "Pollinations", endpoint: "https://text.pollinations.ai/openai", model: "openai", keyHint: "", needsKey: false),
        AyuGramAssistantProvider(id: "groq", title: "Groq", endpoint: "https://api.groq.com/openai/v1/chat/completions", model: "llama-3.3-70b-versatile", keyHint: "gsk_...", needsKey: true),
        AyuGramAssistantProvider(id: "gemini", title: "Google Gemini", endpoint: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions", model: "gemini-flash-latest", keyHint: "AIza...", needsKey: true),
        AyuGramAssistantProvider(id: "openrouter", title: "OpenRouter", endpoint: "https://openrouter.ai/api/v1/chat/completions", model: "meta-llama/llama-3.3-70b-instruct:free", keyHint: "sk-or-...", needsKey: true)
    ]
}

struct AyuGramAssistantConfig {
    let provider: AyuGramAssistantProvider
    let key: String
    let model: String

    private static let providerKey = "ayugram.assistant.provider"

    static var providerIndex: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: providerKey)
            return value >= 0 && value < AyuGramAssistantProvider.all.count ? value : 0
        }
        set {
            UserDefaults.standard.set(newValue, forKey: providerKey)
            NotificationCenter.default.post(name: AyuGramSettings.didChange, object: nil)
        }
    }

    static var current: AyuGramAssistantConfig {
        let provider = AyuGramAssistantProvider.all[providerIndex]
        let key = ayuGramAssistantClean(ayuGramAssistantStoredKey(provider.id))
        let model = UserDefaults.standard.string(forKey: "ayugram.assistant.model." + provider.id) ?? ""
        return AyuGramAssistantConfig(provider: provider, key: key, model: model.isEmpty ? provider.model : model)
    }

    static func setKey(_ value: String) {
        let provider = AyuGramAssistantProvider.all[providerIndex]
        ayuGramAssistantStoreKey(ayuGramAssistantClean(value), provider: provider.id)
        NotificationCenter.default.post(name: AyuGramSettings.didChange, object: nil)
    }

    static func setModel(_ value: String) {
        let provider = AyuGramAssistantProvider.all[providerIndex]
        UserDefaults.standard.set(value.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "ayugram.assistant.model." + provider.id)
        UserDefaults.standard.removeObject(forKey: "ayugram.assistant.gemini.working")
        NotificationCenter.default.post(name: AyuGramSettings.didChange, object: nil)
    }
}

private struct AyuGramAssistantMessage {
    let outgoing: Bool
    let text: String
    let failed: Bool
    let image: UIImage?
    let imagePayload: String?
    let meta: String?

    init(outgoing: Bool, text: String, failed: Bool, image: UIImage? = nil, imagePayload: String? = nil, meta: String? = nil) {
        self.outgoing = outgoing
        self.text = text
        self.failed = failed
        self.image = image
        self.imagePayload = imagePayload
        self.meta = meta
    }
}

private final class AyuGramAssistantChat {
    let id: String
    var title: String
    var updated: Double
    var messages: [AyuGramAssistantMessage]

    init(id: String, title: String, updated: Double, messages: [AyuGramAssistantMessage]) {
        self.id = id
        self.title = title
        self.updated = updated
        self.messages = messages
    }
}

private final class AyuGramAssistantStore {
    static let shared = AyuGramAssistantStore()

    private(set) var chats: [AyuGramAssistantChat] = []
    private(set) var current: AyuGramAssistantChat
    private let queue = DispatchQueue(label: "ayugram.assistant.store", qos: .utility)

    private static var file: URL? {
        guard let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return directory.appendingPathComponent("ayugram-assistant-chats.json")
    }

    private init() {
        self.current = AyuGramAssistantChat(id: UUID().uuidString, title: "", updated: Date().timeIntervalSince1970, messages: [])
        guard let file = AyuGramAssistantStore.file, let data = try? Data(contentsOf: file), let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return
        }
        for item in list {
            guard let id = item["id"] as? String, let rawMessages = item["messages"] as? [[String: Any]] else {
                continue
            }
            var messages: [AyuGramAssistantMessage] = []
            for raw in rawMessages {
                guard let text = raw["t"] as? String else {
                    continue
                }
                messages.append(AyuGramAssistantMessage(outgoing: (raw["o"] as? Bool) ?? false, text: text, failed: (raw["f"] as? Bool) ?? false, meta: raw["m"] as? String))
            }
            if messages.isEmpty {
                continue
            }
            self.chats.append(AyuGramAssistantChat(id: id, title: (item["title"] as? String) ?? "", updated: (item["updated"] as? Double) ?? 0.0, messages: messages))
        }
        self.chats.sort(by: { $0.updated > $1.updated })
    }

    private func save() {
        var list: [[String: Any]] = []
        for chat in self.chats.prefix(100) {
            var messages: [[String: Any]] = []
            for message in chat.messages.suffix(200) {
                let text = message.text.isEmpty && message.image != nil ? "🖼" : message.text
                var item: [String: Any] = ["o": message.outgoing, "t": text, "f": message.failed]
                if let meta = message.meta {
                    item["m"] = meta
                }
                messages.append(item)
            }
            list.append(["id": chat.id, "title": chat.title, "updated": chat.updated, "messages": messages])
        }
        guard let file = AyuGramAssistantStore.file, let data = try? JSONSerialization.data(withJSONObject: list) else {
            return
        }
        self.queue.async {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            ayuGramProtectPrivateFile(file)
        }
    }

    func append(_ message: AyuGramAssistantMessage, to chat: AyuGramAssistantChat) {
        chat.messages.append(message)
        chat.updated = Date().timeIntervalSince1970
        if chat.title.isEmpty && message.outgoing {
            let words = message.text.components(separatedBy: .whitespacesAndNewlines).filter({ !$0.isEmpty }).joined(separator: " ")
            chat.title = String(words.prefix(48))
        }
        self.chats.removeAll(where: { $0 === chat })
        self.chats.insert(chat, at: 0)
        self.save()
    }

    func select(_ chat: AyuGramAssistantChat) {
        self.current = chat
    }

    func startNew() {
        if !self.current.messages.isEmpty {
            self.current = AyuGramAssistantChat(id: UUID().uuidString, title: "", updated: Date().timeIntervalSince1970, messages: [])
        }
    }

    func rename(_ chat: AyuGramAssistantChat, title: String) {
        chat.title = String(title.prefix(80))
        self.save()
    }

    func delete(_ chat: AyuGramAssistantChat) {
        self.chats.removeAll(where: { $0 === chat })
        if self.current === chat {
            self.current = AyuGramAssistantChat(id: UUID().uuidString, title: "", updated: Date().timeIntervalSince1970, messages: [])
        }
        self.save()
    }
}

private var ayuGramAssistantMessages: [AyuGramAssistantMessage] {
    return AyuGramAssistantStore.shared.current.messages
}

private func ayuGramAssistantIcon(_ name: String, color: UIColor) -> UIImage? {
    guard let symbol = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20.0, weight: .regular))?.withTintColor(color, renderingMode: .alwaysOriginal) else {
        return nil
    }
    return UIGraphicsImageRenderer(size: symbol.size).image { _ in
        symbol.draw(at: CGPoint())
    }
}

func ayuGramAssistantClean(_ value: String) -> String {
    return String(value.unicodeScalars.filter({ !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "\"" && $0 != "'" && $0.value >= 0x21 && $0.value < 0x7f }))
}

var ayuGramLastServedModel = ""
private let ayuGramServedModelKey = "ayugram.assistant.servedModel"
private var ayuGramPendingModelChange: String?

func ayuGramNoteServedModel(_ model: String) {
    let value = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else {
        return
    }
    let previous = UserDefaults.standard.string(forKey: ayuGramServedModelKey) ?? ""
    UserDefaults.standard.set(value, forKey: ayuGramServedModelKey)
    if !previous.isEmpty && previous != value {
        ayuGramPendingModelChange = value
    }
}

func ayuGramTakeModelChange() -> String? {
    let value = ayuGramPendingModelChange
    ayuGramPendingModelChange = nil
    return value
}

private func ayuGramAssistantOverloaded(status: Int, message: String) -> Bool {
    if [429, 502, 503, 504, 529].contains(status) {
        return true
    }
    let lower = message.lowercased()
    return ["quota", "overloaded", "high demand", "rate limit", "busy", "unavailable", "exhausted"].contains(where: { lower.contains($0) })
}

private func ayuGramAssistantFailure(data: Data?, response: URLResponse?, error: Error?, locale: String) -> String {
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    let detail = ayuGramAssistantFailureDetail(data: data, response: response, error: error, locale: locale)
    if error == nil && status != 0 && ayuGramAssistantOverloaded(status: status, message: detail) {
        return i18n("Ayu.AIOverloaded", locale)
    }
    return detail
}

private func ayuGramAssistantFailureDetail(data: Data?, response: URLResponse?, error: Error?, locale: String) -> String {
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    if let data, let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], let first = list.first, let details = first["error"] as? [String: Any], let message = details["message"] as? String {
        return status != 0 ? "\(message) (HTTP \(status))" : message
    }
    if let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        if let details = object["error"] as? [String: Any], let message = details["message"] as? String {
            return message
        }
        if let message = object["error"] as? String {
            return message
        }
    }
    if let error {
        return error.localizedDescription
    }
    if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
        return "HTTP \(status)"
    }
    return i18n("Ayu.AIError", locale)
}

final class AyuGramAssistantGuide {
    static let shared = AyuGramAssistantGuide()

    private let textKey = "ayugram.assistant.guide.text"
    private let timeKey = "ayugram.assistant.guide.time"
    private var loading = false

    var text: String {
        return UserDefaults.standard.string(forKey: self.textKey) ?? ""
    }

    func refresh() {
        let last = UserDefaults.standard.double(forKey: self.timeKey)
        guard !self.loading, Date().timeIntervalSince1970 - last > 3.0 * 3600.0 || self.text.isEmpty || !self.text.contains("Deep links:"), let url = URL(string: AyuGramPushRelay.baseURL + "/ai/guide") else {
            return
        }
        self.loading = true
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20.0)
        request.httpMethod = "GET"
        ayuGramAISession.dataTask(with: request, completionHandler: { [weak self] data, response, _ in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                self.loading = false
                guard (response as? HTTPURLResponse)?.statusCode == 200, let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let text = object["text"] as? String, !text.isEmpty else {
                    return
                }
                UserDefaults.standard.set(String(text.prefix(60000)), forKey: self.textKey)
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: self.timeKey)
            }
        }).resume()
    }

    func relevant(_ question: String) -> Bool {
        let lower = question.lowercased()
        let words = ["ayu", "аюг", "ссылк", "линк", "link", "где найти", "где включ", "где выключ", "как включ", "как выключ", "как открыть", "открой", "включи", "выключи", "функци", "фич", "кнопк", "скрыть прочт", "прочтен", "онлайн", "посилан", "де знайти", "як увімкн", "аюгр", "айюг", "swiftgram", "свифтгр", "в настройк", "настройки", "настройках", "в приложени", "этом клиент", "этого клиент", "в клиенте", "призрак", "ghost", "режим призрак", "профиль экстр", "фейк нфт", "fake nft", "бульбаш", "бейдж", "ассистент", "assistant", "копилот", "copilot", "провайдер", "api ключ", "api key", "релей", "relay", "bark", "налаштуван", "у застосунку", "this app", "in the app", "app setting", "аюшк"]
        return words.contains(where: { lower.contains($0) })
    }

    var deepLinks: String {
        let full = self.text
        guard let start = full.range(of: "Deep links:") else {
            return ""
        }
        let tail = full[start.lowerBound...]
        if let end = tail.firstIndex(of: "\n") {
            return String(tail[..<end])
        }
        return String(tail)
    }
}

private let ayuGramGeminiFallbacks = ["gemini-2.5-flash", "gemini-2.5-flash-lite", "gemini-flash-latest", "gemini-flash-lite-latest", "gemini-2.0-flash", "gemini-2.0-flash-lite"]
private let ayuGramGeminiWorkingKey = "ayugram.assistant.gemini.working"

private func ayuGramAssistantModels(_ config: AyuGramAssistantConfig) -> [String] {
    guard config.provider.id == "gemini" else {
        return [config.model]
    }
    var result: [String] = []
    for model in [UserDefaults.standard.string(forKey: ayuGramGeminiWorkingKey) ?? "", config.model] + ayuGramGeminiFallbacks where !model.isEmpty && !result.contains(model) {
        result.append(model)
    }
    return result
}

private func ayuGramAssistantPost(config: AyuGramAssistantConfig, url: URL, body: [String: Any], timeout: Double, locale: String, models: [String], completion: @escaping (String?, String?) -> Void) {
    ayuGramAssistantPostCounted(config: config, url: url, body: body, timeout: timeout, locale: locale, models: models, completion: { text, failure, _ in
        completion(text, failure)
    })
}

private func ayuGramAssistantPostCounted(config: AyuGramAssistantConfig, url: URL, body: [String: Any], timeout: Double, locale: String, models: [String], completion: @escaping (String?, String?, Int?) -> Void) {
    guard let model = models.first else {
        DispatchQueue.main.async {
            completion(nil, i18n("Ayu.AIError", locale), nil)
        }
        return
    }
    var body = body
    body["model"] = model
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = timeout
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if !config.key.isEmpty {
        request.setValue("Bearer " + config.key, forHTTPHeaderField: "Authorization")
        if config.provider.id == "gemini" {
            request.setValue(config.key, forHTTPHeaderField: "x-goog-api-key")
        }
    }
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    ayuGramAISession.dataTask(with: request, completionHandler: { data, response, error in
        var text: String?
        var tokens: Int?
        if let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let usage = object["usage"] as? [String: Any] {
                if let total = (usage["total_tokens"] as? NSNumber)?.intValue, total > 0 {
                    tokens = total
                } else {
                    let sum = ((usage["prompt_tokens"] as? NSNumber)?.intValue ?? 0) + ((usage["completion_tokens"] as? NSNumber)?.intValue ?? 0)
                    tokens = sum > 0 ? sum : nil
                }
            }
            if let choices = object["choices"] as? [[String: Any]], let message = choices.first?["message"] as? [String: Any], let content = message["content"] as? String {
                text = content.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else if let data, let raw = String(data: data, encoding: .utf8), (response as? HTTPURLResponse)?.statusCode == 200 {
            text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text?.isEmpty == true {
            text = nil
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if text == nil && models.count > 1 && (error != nil || [404, 408, 429, 500, 502, 503, 504].contains(status)) {
            ayuGramAssistantPostCounted(config: config, url: url, body: body, timeout: timeout, locale: locale, models: Array(models.dropFirst()), completion: completion)
            return
        }
        if text != nil && config.provider.id == "gemini" {
            UserDefaults.standard.set(model, forKey: ayuGramGeminiWorkingKey)
        }
        if text != nil {
            let served = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["model"] as? String) ?? model
            ayuGramLastServedModel = served.isEmpty ? model : served
        }
        let failure = text == nil ? ayuGramAssistantFailure(data: data, response: response, error: error, locale: locale) : nil
        DispatchQueue.main.async {
            completion(text, failure, text == nil ? nil : tokens)
        }
    }).resume()
}


func ayuGramAssistantStreamCompletion(
    prompt: String,
    system: String?,
    locale: String,
    onDelta: @escaping (String) -> Void,
    onComplete: @escaping (String?, String?) -> Void
) -> () -> Void {
    let config = AyuGramAssistantConfig.current
    if config.provider.needsKey && config.key.isEmpty {
        DispatchQueue.main.async {
            onComplete(nil, i18n("Ayu.AINeedKey", locale))
        }
        return {}
    }
    guard let url = URL(string: config.provider.endpoint) else {
        DispatchQueue.main.async {
            onComplete(nil, i18n("Ayu.AIError", locale))
        }
        return {}
    }
    let defaultSystem = "You are a helpful AI assistant inside AyuGram. Answer directly in the language of the user's message. Use clean Markdown formatting (**bold**, *italic*, `code`, links) when helpful. No filler." + AyuGramAssistantPreferences.promptSuffix
    let finalSystem = system ?? defaultSystem
    let payload: [[String: Any]] = [
        ["role": "system", "content": finalSystem],
        ["role": "user", "content": prompt]
    ]
    let models = ayuGramAssistantModels(config)
    let supportsSSE = config.provider.needsKey && !config.key.isEmpty
    if !supportsSSE {
        var cancelled = false
        let body: [String: Any] = ["messages": payload]
        ayuGramAssistantPostCounted(config: config, url: url, body: body, timeout: 90.0, locale: locale, models: models, completion: { text, failure, _ in
            if cancelled {
                return
            }
            guard let text, !text.isEmpty else {
                onComplete(nil, failure ?? i18n("Ayu.AIError", locale))
                return
            }
            let cleaned = ayuGramRemoveEmoji(text)
            let words = cleaned.split(omittingEmptySubsequences: false, whereSeparator: { $0 == " " }).map(String.init)
            var index = 0
            let burst = AyuGramAIStreamSettings.wordsPerBurst
            let interval = AyuGramAIStreamSettings.simulatedStepInterval
            Foundation.Timer.scheduledTimer(withTimeInterval: interval, repeats: true, block: { timer in
                if cancelled {
                    timer.invalidate()
                    return
                }
                let nextEnd = min(words.count, index + burst)
                let slice = words[index ..< nextEnd].joined(separator: " ")
                let sep = index == 0 ? "" : " "
                index = nextEnd
                onDelta(sep + slice)
                if index >= words.count {
                    timer.invalidate()
                    onComplete(cleaned, nil)
                }
            })
        })
        return {
            cancelled = true
        }
    }

    let task = Task {
        let model = models.first ?? config.model
        var body: [String: Any] = [
            "model": model,
            "messages": payload,
            "stream": true
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + config.key, forHTTPHeaderField: "Authorization")
        if config.provider.id == "gemini" {
            request.setValue(config.key, forHTTPHeaderField: "x-goog-api-key")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        var collected = ""
        do {
            let (bytes, response) = try await ayuGramAISession.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status >= 200 && status < 300 {
                for try await line in bytes.lines {
                    if Task.isCancelled {
                        return
                    }
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        continue
                    }
                    if trimmed == "data: [DONE]" || trimmed == "[DONE]" {
                        break
                    }
                    if trimmed.hasPrefix("data:") {
                        let jsonPart = trimmed.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
                        if jsonPart == "[DONE]" {
                            break
                        }
                        if let data = jsonPart.data(using: .utf8),
                           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let choices = object["choices"] as? [[String: Any]],
                           let delta = choices.first?["delta"] as? [String: Any],
                           let content = delta["content"] as? String,
                           !content.isEmpty {
                            collected.append(content)
                            DispatchQueue.main.async {
                                onDelta(content)
                            }
                        }
                    }
                }
                if !collected.isEmpty {
                    let finalValue = collected
                    DispatchQueue.main.async {
                        onComplete(finalValue, nil)
                    }
                    return
                }
            }
        } catch {
            if Task.isCancelled {
                return
            }
        }
        if Task.isCancelled {
            return
        }
        body.removeValue(forKey: "stream")
        ayuGramAssistantPostCounted(config: config, url: url, body: body, timeout: 90.0, locale: locale, models: models, completion: { text, failure, _ in
            if let text, !text.isEmpty {
                let cleaned = ayuGramRemoveEmoji(text)
                onDelta(cleaned)
                onComplete(cleaned, nil)
            } else {
                onComplete(nil, failure ?? i18n("Ayu.AIError", locale))
            }
        })
    }
    return {
        task.cancel()
    }
}

func ayuGramAssistantMeta(started: Date, tokens: Int?, locale: String) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm"
    var parts = [formatter.string(from: Date())]
    if let tokens, tokens > 0 {
        parts.append(i18n("Ayu.AITokens", locale, "\(tokens)"))
    }
    let seconds = max(0.1, Date().timeIntervalSince(started))
    parts.append(i18n("Ayu.AISeconds", locale, String(format: "%.1f", seconds)))
    return parts.joined(separator: " · ")
}

func ayuGramAssistantComplete(system: String, prompt: String, maxTokens: Int, locale: String, images: [String] = [], completion: @escaping (String?, String?) -> Void) {
    let config = AyuGramAssistantConfig.current
    if config.provider.needsKey && config.key.isEmpty {
        completion(nil, i18n("Ayu.AINeedKey", locale))
        return
    }
    guard let url = URL(string: config.provider.endpoint) else {
        completion(nil, i18n("Ayu.AIError", locale))
        return
    }
    var userContent: Any = prompt
    if !images.isEmpty && (config.provider.id == "ayugram" || config.provider.id == "gemini") {
        var parts: [[String: Any]] = [["type": "text", "text": prompt]]
        for image in images.prefix(4) {
            parts.append(["type": "image_url", "image_url": ["url": image]])
        }
        userContent = parts
    }
    var body: [String: Any] = ["messages": [["role": "system", "content": system], ["role": "user", "content": userContent]], "max_tokens": maxTokens, "temperature": 0.8]
    if config.provider.id == "ayugram" {
        body["ayugram_mode"] = "copilot"
    }
    ayuGramAssistantPost(config: config, url: url, body: body, timeout: 60.0, locale: locale, models: ayuGramAssistantModels(config), completion: completion)
}

enum AyuGramAssistantPreferences {
    private static let languageKey = "ayugram.assistant.language"
    private static let personaKey = "ayugram.assistant.persona"
    private static let serverHelpKey = "ayugram.assistant.serverHelp"

    static var serverHelp: Bool {
        get {
            return UserDefaults.standard.object(forKey: serverHelpKey) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: serverHelpKey)
            NotificationCenter.default.post(name: AyuGramSettings.didChange, object: nil)
        }
    }

    static var language: String {
        get {
            return UserDefaults.standard.string(forKey: languageKey) ?? ""
        }
        set {
            UserDefaults.standard.set(String(newValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)), forKey: languageKey)
            NotificationCenter.default.post(name: AyuGramSettings.didChange, object: nil)
        }
    }

    static var persona: String {
        get {
            return UserDefaults.standard.string(forKey: personaKey) ?? ""
        }
        set {
            UserDefaults.standard.set(String(newValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600)), forKey: personaKey)
            NotificationCenter.default.post(name: AyuGramSettings.didChange, object: nil)
        }
    }

    static var promptSuffix: String {
        var result = ""
        if !language.isEmpty {
            result += " Always answer in " + language + ", whatever language the question is in."
        }
        if !persona.isEmpty {
            result += " The user set these preferences, follow them: " + persona
        }
        return result
    }
}

func ayuGramRemoveEmoji(_ text: String) -> String {
    var result = ""
    for character in text {
        if character.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x238C) }) {
            continue
        }
        result.append(character)
    }
    return result.replacingOccurrences(of: "  ", with: " ")
}

private func ayuGramNeedsWeb(_ question: String) -> Bool {
    let lower = question.lowercased()
    let words = ["интернет", "поищи", "найди", "загугли", "погугли", "новост", "сегодня", "сейчас", "вчера", "завтра", "погод", "курс", "цена", "стоит", "актуальн", "последн", "свеж", "расписан", "счёт", "счет матча", "вышел", "вышла", "релиз", "search", "google", "internet", "news", "today", "latest", "current", "weather", "price", "score", "release", "пошукай", "знайди", "новин", "сьогодні", "зараз", "погода", "http://", "https://", "202"]
    return words.contains(where: { lower.contains($0) })
}

private func ayuGramAssistantRequest(messages: [AyuGramAssistantMessage], locale: String, completion: @escaping (String?, String?, Int?) -> Void) {
    var config = AyuGramAssistantConfig.current
    var fallback: AyuGramAssistantConfig?
    if config.provider.id == "gemini", !config.key.isEmpty, AyuGramAssistantPreferences.serverHelp, let question = messages.last(where: { $0.outgoing && !$0.failed }), question.imagePayload == nil, ayuGramNeedsWeb(question.text) {
        fallback = config
        let relay = AyuGramAssistantProvider.all[0]
        config = AyuGramAssistantConfig(provider: relay, key: "", model: relay.model)
    }
    if config.provider.needsKey && config.key.isEmpty {
        completion(nil, i18n("Ayu.AINeedKey", locale), nil)
        return
    }
    guard let url = URL(string: config.provider.endpoint) else {
        completion(nil, i18n("Ayu.AIError", locale), nil)
        return
    }
    let history = Array(messages.filter({ !$0.failed }).suffix(20))
    var system = "You are a capable general-purpose assistant that lives inside AyuGram, a Telegram client. Help with anything the user asks: everyday questions, advice, explanations, writing, translation, studying, coding, math, ideas and so on. Never refuse an ordinary question and never steer the conversation to AyuGram or its settings unless the user asks about the app. Answer in the language of the user's last message. Be direct and concrete: lead with the answer, no filler, no restating the question. Stay strictly within this conversation: answer the latest message, use earlier messages only as context, and never bring up people, companies, banks, services or topics that nobody mentioned. If something is unclear, ask one short question instead of guessing. You can draw and edit pictures. Whenever the user wants a picture made, drawn, generated, shown or edited, including follow-ups such as naming the subject after asking for a picture, asking where the picture is, or asking for another one, reply with only one line in exactly this form and nothing else: [[IMAGE: a detailed English description of the picture to draw, with subject, style, setting and lighting]]. The app then draws it. Never describe a picture in words instead of drawing it, never say you cannot draw, and never claim the picture is shown somewhere else. Never use emoji or emoticons. Formatting: short paragraphs, bold for key terms, bullet lists for several items; never use tables." + AyuGramAssistantPreferences.promptSuffix
    let guide = AyuGramAssistantGuide.shared.text
    if !guide.isEmpty, let question = history.last(where: { $0.outgoing })?.text, AyuGramAssistantGuide.shared.relevant(question) {
        system += "\n\nReference about the AyuGram app, use it only for questions about the app:\n" + guide
    } else if !AyuGramAssistantGuide.shared.deepLinks.isEmpty {
        system += "\n\nAyuGram in-app links, use them only when the user asks about the app or for a link:\n" + AyuGramAssistantGuide.shared.deepLinks
    }
    system += "\n\nWhen the user asks where an AyuGram feature is, how to turn it on or off, or asks for a link to it, always give the exact ayugram:// link from the reference as a plain link or as a Markdown link; these links are safe and open inside the app. Never refuse to give them and never invent link names that are not in the reference."
    var payload: [[String: Any]] = [["role": "system", "content": system]]
    for (index, message) in history.enumerated() {
        let role = message.outgoing ? "user" : "assistant"
        if let imagePayload = message.imagePayload, index == history.count - 1 {
            let picture: [String: Any] = ["type": "image_url", "image_url": ["url": imagePayload]]
            let caption: [String: Any] = ["type": "text", "text": message.text.isEmpty ? "Describe this image." : message.text]
            let parts: [[String: Any]] = [caption, picture]
            payload.append(["role": role, "content": parts])
        } else {
            payload.append(["role": role, "content": message.text.isEmpty ? "[image]" : message.text])
        }
    }
    let body: [String: Any] = ["messages": payload]
    ayuGramAssistantPostCounted(config: config, url: url, body: body, timeout: 90.0, locale: locale, models: ayuGramAssistantModels(config), completion: { text, failure, tokens in
        if text == nil, let fallback, let fallbackUrl = URL(string: fallback.provider.endpoint) {
            ayuGramAssistantPostCounted(config: fallback, url: fallbackUrl, body: body, timeout: 90.0, locale: locale, models: ayuGramAssistantModels(fallback), completion: { text, failure, tokens in
                if text != nil {
                    ayuGramNoteServedModel(ayuGramLastServedModel)
                }
                completion(text.map(ayuGramRemoveEmoji), failure, tokens)
            })
            return
        }
        if text != nil {
            ayuGramNoteServedModel(ayuGramLastServedModel)
        }
        completion(text.map(ayuGramRemoveEmoji), failure, tokens)
    })
}

func ayuGramAssistantImageRequest(_ reply: String) -> String? {
    guard let start = reply.range(of: "[[IMAGE:", options: [.caseInsensitive]) else {
        return nil
    }
    let rest = reply[start.upperBound...]
    let body = rest.range(of: "]]").map { rest[..<$0.lowerBound] } ?? rest
    let prompt = body.trimmingCharacters(in: .whitespacesAndNewlines)
    return prompt.isEmpty ? nil : String(prompt.prefix(1500))
}

func ayuGramWantsImage(_ text: String) -> Bool {
    let lower = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    if lower.hasPrefix("/img") || lower.hasPrefix("/image") || lower.hasPrefix("/draw") {
        return true
    }
    let words = ["нарисуй", "нарисовать", "дорисуй", "перерисуй", "сгенерируй карт", "сгенерируй изоб", "сгенерируй фот", "сгенерируй арт", "сгенерируй логот", "сгенерируй аватар", "сгенерировать карт", "сгенерировать изоб", "создай картин", "создай изображ", "создай арт", "создай логот", "создай аватар", "сделай картин", "сделай изображ", "сделай арт", "сделай аватар", "сделай логот", "отредактируй фото", "отредактируй картин", "измени фото", "измени картин", "намалюй", "згенеруй зобр", "згенеруй карт", "створи зобр", "створи карт", "draw ", "draw me", "generate an image", "generate a picture", "generate image", "generate a photo", "make an image", "make a picture", "create an image", "create a picture", "edit this image", "edit this photo"]
    return words.contains(where: { lower.contains($0) })
}

private let ayuGramOwnImageModels = ["gemini-2.5-flash-image", "gemini-3-pro-image-preview", "gemini-2.0-flash-preview-image-generation"]

private func ayuGramOwnKeyImage(key: String, prompt: String, imagePayload: String?, models: [String], completion: @escaping (UIImage?, String?, Int?, String?) -> Void) {
    guard let model = models.first, let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/" + model + ":generateContent") else {
        completion(nil, nil, nil, nil)
        return
    }
    var parts: [[String: Any]] = [["text": prompt]]
    if let imagePayload, let comma = imagePayload.firstIndex(of: ","), imagePayload.hasPrefix("data:") {
        let mime = String(imagePayload[imagePayload.index(imagePayload.startIndex, offsetBy: 5) ..< (imagePayload.firstIndex(of: ";") ?? comma)])
        parts.append(["inline_data": ["mime_type": mime, "data": String(imagePayload[imagePayload.index(after: comma)...])]])
    }
    let body: [String: Any] = ["contents": [["role": "user", "parts": parts]], "generationConfig": ["responseModalities": ["TEXT", "IMAGE"]]]
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = 120.0
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    ayuGramAISession.dataTask(with: request, completionHandler: { data, _, _ in
        var image: UIImage?
        var text: String?
        var tokens: Int?
        if let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let usage = object["usageMetadata"] as? [String: Any], let total = (usage["totalTokenCount"] as? NSNumber)?.intValue, total > 0 {
                tokens = total
            }
            let answerParts = (((object["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
            for part in answerParts {
                if let inline = (part["inlineData"] ?? part["inline_data"]) as? [String: Any], let raw = inline["data"] as? String, let decoded = Data(base64Encoded: raw) {
                    image = UIImage(data: decoded)
                } else if let value = part["text"] as? String, !value.isEmpty {
                    text = (text ?? "") + value
                }
            }
        }
        if image == nil && models.count > 1 {
            ayuGramOwnKeyImage(key: key, prompt: prompt, imagePayload: imagePayload, models: Array(models.dropFirst()), completion: completion)
            return
        }
        completion(image, text, tokens, image == nil ? nil : model)
    }).resume()
}

func ayuGramAssistantGenerateImage(prompt: String, imagePayload: String?, locale: String, completion: @escaping (UIImage?, String?, String?, Int?) -> Void) {
    let config = AyuGramAssistantConfig.current
    if config.provider.id == "gemini" && !config.key.isEmpty {
        ayuGramOwnKeyImage(key: config.key, prompt: prompt, imagePayload: imagePayload, models: ayuGramOwnImageModels, completion: { image, text, tokens, model in
            if let image {
                if let model {
                    ayuGramNoteServedModel(model)
                }
                DispatchQueue.main.async {
                    completion(image, text.map(ayuGramRemoveEmoji), nil, tokens)
                }
                return
            }
            if !AyuGramAssistantPreferences.serverHelp {
                DispatchQueue.main.async {
                    completion(nil, text.map(ayuGramRemoveEmoji), i18n("Ayu.AIServerHelpOffImage", locale), tokens)
                }
                return
            }
            ayuGramAssistantGenerateImageRelay(prompt: prompt, imagePayload: imagePayload, locale: locale, completion: completion)
        })
        return
    }
    ayuGramAssistantGenerateImageRelay(prompt: prompt, imagePayload: imagePayload, locale: locale, completion: completion)
}

private func ayuGramAssistantGenerateImageRelay(prompt: String, imagePayload: String?, locale: String, completion: @escaping (UIImage?, String?, String?, Int?) -> Void) {
    guard let url = URL(string: AyuGramPushRelay.baseURL + "/ai/image") else {
        completion(nil, nil, i18n("Ayu.AIError", locale), nil)
        return
    }
    var body: [String: Any] = ["prompt": prompt]
    if let imagePayload {
        body["image"] = imagePayload
    }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = 120.0
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    ayuGramAISession.dataTask(with: request, completionHandler: { data, response, error in
        var image: UIImage?
        var text: String?
        var tokens: Int?
        if let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let usage = object["usage"] as? [String: Any], let total = (usage["total_tokens"] as? NSNumber)?.intValue, total > 0 {
                tokens = total
            }
            if let address = object["image"] as? String, let comma = address.firstIndex(of: ","), let decoded = Data(base64Encoded: String(address[address.index(after: comma)...])) {
                image = UIImage(data: decoded)
            }
            if image != nil, let model = object["model"] as? String {
                ayuGramNoteServedModel(model)
            }
            if let value = object["text"] as? String, !value.isEmpty {
                text = value
            }
        }
        let failure = image == nil ? ayuGramAssistantFailure(data: data, response: response, error: error, locale: locale) : nil
        DispatchQueue.main.async {
            completion(image, text.map(ayuGramRemoveEmoji), failure, tokens)
        }
    }).resume()
}

private func ayuGramAssistantTranscribe(file: URL, locale: String, completion: @escaping (String?, String?) -> Void) {
    guard let audio = try? Data(contentsOf: file), !audio.isEmpty else {
        completion(nil, i18n("Ayu.AIError", locale))
        return
    }
    let config = AyuGramAssistantConfig.current
    var request: URLRequest
    if config.provider.id == "groq", !config.key.isEmpty, let url = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions") {
        let boundary = "ayugram-" + UUID().uuidString
        var form = Data()
        form.append(Data(("--" + boundary + "\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\nwhisper-large-v3-turbo\r\n").utf8))
        form.append(Data(("--" + boundary + "\r\nContent-Disposition: form-data; name=\"file\"; filename=\"voice.m4a\"\r\nContent-Type: audio/m4a\r\n\r\n").utf8))
        form.append(audio)
        form.append(Data(("\r\n--" + boundary + "--\r\n").utf8))
        request = URLRequest(url: url)
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + config.key, forHTTPHeaderField: "Authorization")
        request.httpBody = form
    } else if !AyuGramAssistantPreferences.serverHelp && config.provider.needsKey && !config.key.isEmpty {
        completion(nil, i18n("Ayu.AIServerHelpOffVoice", locale))
        return
    } else if let url = URL(string: AyuGramPushRelay.baseURL + "/ai/transcribe") {
        request = URLRequest(url: url)
        request.setValue("audio/m4a", forHTTPHeaderField: "Content-Type")
        request.httpBody = audio
    } else {
        completion(nil, i18n("Ayu.AIError", locale))
        return
    }
    request.httpMethod = "POST"
    request.timeoutInterval = 90.0
    ayuGramAISession.dataTask(with: request, completionHandler: { data, response, error in
        var text: String?
        if let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let value = object["text"] as? String {
            text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text?.isEmpty == true {
            text = nil
        }
        let failure = text == nil ? ayuGramAssistantFailure(data: data, response: response, error: error, locale: locale) : nil
        DispatchQueue.main.async {
            completion(text, failure)
        }
    }).resume()
}

private func ayuGramAssistantPrepare(image: UIImage) -> (UIImage, String)? {
    let side = max(image.size.width, image.size.height)
    guard side > 0.0 else {
        return nil
    }
    let scale = min(1.0, 1024.0 / side)
    let size = CGSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    let scaled = UIGraphicsImageRenderer(size: size, format: format).image { _ in
        image.draw(in: CGRect(origin: CGPoint(), size: size))
    }
    guard let data = scaled.jpegData(compressionQuality: 0.7) else {
        return nil
    }
    return (scaled, "data:image/jpeg;base64," + data.base64EncodedString())
}

private func ayuGramAssistantInline(_ line: String, font: UIFont, color: UIColor) -> NSAttributedString {
    let result = NSMutableAttributedString()
    let chars = Array(line)
    let bold = UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)
    let italic = UIFont.italicSystemFont(ofSize: font.pointSize)
    let mono = UIFont.monospacedSystemFont(ofSize: font.pointSize - 1.0, weight: .regular)
    var plain = ""
    func flush() {
        if !plain.isEmpty {
            result.append(NSAttributedString(string: plain, attributes: [.font: font, .foregroundColor: color]))
            plain = ""
        }
    }
    func find(_ marker: [Character], from start: Int) -> Int? {
        if marker.isEmpty || start >= chars.count {
            return nil
        }
        var index = start
        while index + marker.count <= chars.count {
            if Array(chars[index ..< index + marker.count]) == marker {
                return index
            }
            index += 1
        }
        return nil
    }
    var index = 0
    while index < chars.count {
        let char = chars[index]
        if char == "`", let end = find(["`"], from: index + 1), end > index + 1 {
            flush()
            result.append(NSAttributedString(string: String(chars[index + 1 ..< end]), attributes: [.font: mono, .foregroundColor: color]))
            index = end + 1
            continue
        }
        if char == "*", index + 1 < chars.count, chars[index + 1] == "*", let end = find(["*", "*"], from: index + 2), end > index + 2 {
            flush()
            result.append(NSAttributedString(string: String(chars[index + 2 ..< end]), attributes: [.font: bold, .foregroundColor: color]))
            index = end + 2
            continue
        }
        if char == "_", index + 1 < chars.count, chars[index + 1] == "_", let end = find(["_", "_"], from: index + 2), end > index + 2 {
            flush()
            result.append(NSAttributedString(string: String(chars[index + 2 ..< end]), attributes: [.font: bold, .foregroundColor: color]))
            index = end + 2
            continue
        }
        if char == "*", index + 1 < chars.count, chars[index + 1] != " ", chars[index + 1] != "*", let end = find(["*"], from: index + 1), end > index + 1, chars[end - 1] != " " {
            flush()
            result.append(NSAttributedString(string: String(chars[index + 1 ..< end]), attributes: [.font: italic, .foregroundColor: color]))
            index = end + 1
            continue
        }
        if char == "~", index + 1 < chars.count, chars[index + 1] == "~", let end = find(["~", "~"], from: index + 2), end > index + 2 {
            flush()
            result.append(NSAttributedString(string: String(chars[index + 2 ..< end]), attributes: [.font: font, .foregroundColor: color, .strikethroughStyle: NSUnderlineStyle.single.rawValue]))
            index = end + 2
            continue
        }
        if char == "[", let middle = find(["]", "("], from: index + 1), middle > index + 1, let end = find([")"], from: middle + 2) {
            flush()
            let label = String(chars[index + 1 ..< middle])
            let target = String(chars[(middle + 2) ..< end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: target), let scheme = url.scheme?.lowercased(), ["ayugram", "tg", "http", "https"].contains(scheme) {
                result.append(NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: UIColor.systemBlue, .underlineStyle: NSUnderlineStyle.single.rawValue, ayuGramAssistantLinkKey: url]))
            } else {
                result.append(NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: color, .underlineStyle: NSUnderlineStyle.single.rawValue]))
            }
            index = end + 1
            continue
        }
        plain.append(char)
        index += 1
    }
    flush()
    return result
}

func ayuGramAssistantFormatted(_ text: String, color: UIColor) -> NSAttributedString {
    let result = NSMutableAttributedString()
    let base = UIFont.systemFont(ofSize: 16.0)
    let mono = UIFont.monospacedSystemFont(ofSize: 14.0, weight: .regular)
    var inCode = false
    var first = true
    var tableHeaders: [String]?
    for rawLine in text.components(separatedBy: "\n") {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("```") {
            inCode = !inCode
            continue
        }
        if !inCode && trimmed.count > 2 && trimmed.hasPrefix("|") && trimmed.hasSuffix("|") {
            let cells = String(trimmed.dropFirst().dropLast()).components(separatedBy: "|").map({ $0.trimmingCharacters(in: .whitespaces) })
            if cells.allSatisfy({ cell in !cell.isEmpty && cell.allSatisfy({ $0 == "-" || $0 == ":" }) }) {
                continue
            }
            guard let headers = tableHeaders else {
                tableHeaders = cells
                continue
            }
            if !first {
                result.append(NSAttributedString(string: "\n", attributes: [.font: base, .foregroundColor: color]))
            }
            first = false
            result.append(NSAttributedString(string: "•  ", attributes: [.font: base, .foregroundColor: color]))
            result.append(ayuGramAssistantInline(cells.first ?? "", font: UIFont.systemFont(ofSize: 16.0, weight: .semibold), color: color))
            for (index, cell) in cells.enumerated() where index > 0 && !cell.isEmpty {
                let header = index < headers.count ? headers[index].replacingOccurrences(of: "**", with: "") : ""
                result.append(NSAttributedString(string: "\n     " + (header.isEmpty ? "" : header + ": "), attributes: [.font: UIFont.systemFont(ofSize: 14.0), .foregroundColor: color.withAlphaComponent(0.55)]))
                result.append(ayuGramAssistantInline(cell, font: UIFont.systemFont(ofSize: 15.0), color: color))
            }
            continue
        }
        tableHeaders = nil
        if !first {
            result.append(NSAttributedString(string: "\n", attributes: [.font: base, .foregroundColor: color]))
        }
        first = false
        if inCode {
            result.append(NSAttributedString(string: rawLine, attributes: [.font: mono, .foregroundColor: color]))
            continue
        }
        var level = 0
        for char in trimmed {
            if char == "#" {
                level += 1
            } else {
                break
            }
        }
        if level > 0 && level <= 6 && trimmed.count > level && Array(trimmed)[level] == " " {
            let size: CGFloat = level == 1 ? 20.0 : (level == 2 ? 18.0 : 17.0)
            let content = String(trimmed.dropFirst(level + 1)).replacingOccurrences(of: "**", with: "")
            result.append(ayuGramAssistantInline(content, font: UIFont.systemFont(ofSize: size, weight: .bold), color: color))
            continue
        }
        if trimmed == "---" || trimmed == "***" || trimmed == "___" {
            result.append(NSAttributedString(string: "—————", attributes: [.font: base, .foregroundColor: color.withAlphaComponent(0.4)]))
            continue
        }
        let indent = String(rawLine.prefix(while: { $0 == " " || $0 == "\t" }))
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            result.append(NSAttributedString(string: indent + "•  ", attributes: [.font: base, .foregroundColor: color]))
            result.append(ayuGramAssistantInline(String(trimmed.dropFirst(2)), font: base, color: color))
            continue
        }
        if trimmed.hasPrefix("> ") {
            result.append(NSAttributedString(string: "▎ ", attributes: [.font: base, .foregroundColor: color.withAlphaComponent(0.5)]))
            result.append(ayuGramAssistantInline(String(trimmed.dropFirst(2)), font: UIFont.italicSystemFont(ofSize: 16.0), color: color))
            continue
        }
        result.append(NSAttributedString(string: indent, attributes: [.font: base, .foregroundColor: color]))
        result.append(ayuGramAssistantInline(trimmed, font: base, color: color))
    }
    ayuGramAssistantMarkLinks(result)
    return result
}

let ayuGramAssistantLinkKey = NSAttributedString.Key("AyuGramAssistantLink")

private let ayuGramAssistantLinkPattern = try? NSRegularExpression(pattern: "(?:ayugram|tg|https?)://[^\\s<>\"'«»()\\[\\]]+", options: [.caseInsensitive])

func ayuGramAssistantMarkLinks(_ text: NSMutableAttributedString) {
    guard let pattern = ayuGramAssistantLinkPattern else {
        return
    }
    let string = text.string as NSString
    for match in pattern.matches(in: text.string, options: [], range: NSRange(location: 0, length: string.length)) {
        var range = match.range
        while range.length > 0, let scalar = UnicodeScalar(string.character(at: range.location + range.length - 1)), ".,;:!?".unicodeScalars.contains(scalar) {
            range.length -= 1
        }
        guard range.length > 0, let url = URL(string: string.substring(with: range)) else {
            continue
        }
        text.addAttributes([ayuGramAssistantLinkKey: url, .foregroundColor: UIColor.systemBlue, .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
    }
}

private final class AyuGramAssistantCell: UITableViewCell {
    private let bubble = UIView()
    private let stack = UIStackView()
    private let picture = UIImageView()
    private let label = UILabel()
    private let metaLabel = UILabel()
    private let canvas = UIView()
    private let canvasShimmer = CAGradientLayer()
    private var canvasWidth: NSLayoutConstraint?
    private var canvasHeight: NSLayoutConstraint?
    private var pictureWidthConstraint: NSLayoutConstraint?
    private var pictureHeightConstraint: NSLayoutConstraint?
    private let dots = UIView()
    private let thinkingGhost = AyuGramGhostView()
    private let avatar = AyuGramGhostView()
    private var dotLayers: [CALayer] = []
    private var avatarLeading: NSLayoutConstraint?
    private var leading: NSLayoutConstraint?
    private var trailing: NSLayoutConstraint?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.backgroundColor = .clear
        self.selectionStyle = .none
        for index in 0 ..< 3 {
            let dot = CALayer()
            dot.frame = CGRect(x: 30.0 + CGFloat(index) * 13.0, y: 7.0, width: 8.0, height: 8.0)
            dot.cornerRadius = 4.0
            self.dots.layer.addSublayer(dot)
            self.dotLayers.append(dot)
        }
        self.thinkingGhost.frame = CGRect(x: 0.0, y: 0.0, width: 22.0, height: 22.0)
        self.thinkingGhost.lookTarget = CGPoint(x: 0.9, y: -0.3)
        self.dots.addSubview(self.thinkingGhost)
        self.dots.isHidden = true
        self.bubble.layer.cornerRadius = 18.0
        self.bubble.layer.cornerCurve = .continuous
        self.bubble.translatesAutoresizingMaskIntoConstraints = false
        self.stack.axis = .vertical
        self.stack.spacing = 8.0
        self.stack.alignment = .leading
        self.stack.translatesAutoresizingMaskIntoConstraints = false
        self.picture.contentMode = .scaleAspectFill
        self.picture.clipsToBounds = true
        self.picture.layer.cornerRadius = 12.0
        self.label.numberOfLines = 0
        self.label.font = UIFont.systemFont(ofSize: 16.0)
        self.contentView.addSubview(self.bubble)
        self.bubble.addSubview(self.stack)
        self.canvas.layer.cornerRadius = 14.0
        self.canvas.layer.cornerCurve = .continuous
        self.canvas.clipsToBounds = true
        self.canvas.isHidden = true
        self.canvasShimmer.startPoint = CGPoint(x: 0.0, y: 0.3)
        self.canvasShimmer.endPoint = CGPoint(x: 1.0, y: 0.7)
        self.canvasShimmer.locations = [0.0, 0.5, 1.0]
        self.canvas.layer.addSublayer(self.canvasShimmer)
        self.metaLabel.font = UIFont.systemFont(ofSize: 11.0)
        self.metaLabel.isHidden = true
        self.stack.addArrangedSubview(self.picture)
        self.stack.addArrangedSubview(self.canvas)
        self.stack.addArrangedSubview(self.label)
        self.label.isUserInteractionEnabled = true
        self.label.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.labelTapped(_:))))
        self.stack.addArrangedSubview(self.metaLabel)
        self.stack.addArrangedSubview(self.dots)
        let canvasWidth = self.canvas.widthAnchor.constraint(equalToConstant: 64.0)
        canvasWidth.priority = UILayoutPriority(999.0)
        let canvasHeight = self.canvas.heightAnchor.constraint(equalToConstant: 22.0)
        canvasHeight.priority = UILayoutPriority(999.0)
        NSLayoutConstraint.activate([canvasWidth, canvasHeight])
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
        let dotsWidth = self.dots.widthAnchor.constraint(equalToConstant: 64.0)
        dotsWidth.priority = UILayoutPriority(999.0)
        let dotsHeight = self.dots.heightAnchor.constraint(equalToConstant: 22.0)
        dotsHeight.priority = UILayoutPriority(999.0)
        NSLayoutConstraint.activate([dotsWidth, dotsHeight])
        self.avatar.translatesAutoresizingMaskIntoConstraints = false
        self.avatar.idle = false
        self.avatar.isHidden = true
        self.contentView.addSubview(self.avatar)
        NSLayoutConstraint.activate([
            self.avatar.leadingAnchor.constraint(equalTo: self.contentView.leadingAnchor, constant: 10.0),
            self.avatar.topAnchor.constraint(equalTo: self.contentView.topAnchor, constant: 8.0),
            self.avatar.widthAnchor.constraint(equalToConstant: 26.0),
            self.avatar.heightAnchor.constraint(equalToConstant: 26.0)
        ])
        self.avatarLeading = self.bubble.leadingAnchor.constraint(equalTo: self.contentView.leadingAnchor, constant: 42.0)
        self.bubble.layer.borderWidth = 1.0 / UIScreen.main.scale
        let leading = self.bubble.leadingAnchor.constraint(equalTo: self.contentView.leadingAnchor, constant: 12.0)
        let trailing = self.bubble.trailingAnchor.constraint(equalTo: self.contentView.trailingAnchor, constant: -12.0)
        self.leading = leading
        self.trailing = trailing
        let pictureWidth = self.picture.widthAnchor.constraint(equalToConstant: 180.0)
        pictureWidth.priority = UILayoutPriority(999.0)
        let pictureHeight = self.picture.heightAnchor.constraint(equalToConstant: 180.0)
        pictureHeight.priority = UILayoutPriority(999.0)
        self.pictureWidthConstraint = pictureWidth
        self.pictureHeightConstraint = pictureHeight
        NSLayoutConstraint.activate([
            self.bubble.topAnchor.constraint(equalTo: self.contentView.topAnchor, constant: 4.0),
            self.bubble.bottomAnchor.constraint(equalTo: self.contentView.bottomAnchor, constant: -4.0),
            self.bubble.widthAnchor.constraint(lessThanOrEqualTo: self.contentView.widthAnchor, multiplier: 0.82),
            self.stack.topAnchor.constraint(equalTo: self.bubble.topAnchor, constant: 9.0),
            self.stack.bottomAnchor.constraint(equalTo: self.bubble.bottomAnchor, constant: -9.0),
            self.stack.leadingAnchor.constraint(equalTo: self.bubble.leadingAnchor, constant: 13.0),
            self.stack.trailingAnchor.constraint(equalTo: self.bubble.trailingAnchor, constant: -13.0),
            pictureWidth,
            pictureHeight
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static let canvasSide: CGFloat = 250.0

    override func layoutSubviews() {
        super.layoutSubviews()
        if !self.canvas.isHidden {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.canvasShimmer.frame = CGRect(x: -self.canvas.bounds.width, y: 0.0, width: self.canvas.bounds.width * 3.0, height: self.canvas.bounds.height)
            CATransaction.commit()
        }
    }

    func showGenerating(theme: PresentationTheme, expanded: Bool) {
        self.showTyping(theme: theme)
        self.dots.isHidden = true
        self.metaLabel.isHidden = true
        self.canvas.isHidden = false
        let dark = theme.overallDarkAppearance
        let base = UIColor(white: dark ? 0.26 : 0.78, alpha: 1.0)
        let light = UIColor(white: dark ? 0.42 : 0.9, alpha: 1.0)
        self.canvas.backgroundColor = base
        self.canvasShimmer.colors = [base.cgColor, light.cgColor, base.cgColor]
        if self.canvasShimmer.animation(forKey: "shimmer") == nil {
            let move = CABasicAnimation(keyPath: "transform.translation.x")
            move.fromValue = -Self.canvasSide
            move.toValue = Self.canvasSide
            move.duration = 1.4
            move.repeatCount = .infinity
            move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            self.canvasShimmer.add(move, forKey: "shimmer")
        }
        self.canvasWidth?.constant = expanded ? Self.canvasSide : 64.0
        self.canvasHeight?.constant = expanded ? Self.canvasSide : 22.0
        self.canvas.layer.cornerRadius = expanded ? 14.0 : 11.0
    }

    func expandCanvas() {
        self.canvasWidth?.constant = Self.canvasSide
        self.canvasHeight?.constant = Self.canvasSide
        self.canvas.layer.cornerRadius = 14.0
        self.contentView.layoutIfNeeded()
    }

    func showTyping(theme: PresentationTheme) {
        self.label.isHidden = true
        self.picture.isHidden = true
        self.metaLabel.isHidden = true
        self.dots.isHidden = false
        let accent = theme.list.itemAccentColor
        self.thinkingGhost.colors = (theme.overallDarkAppearance ? .white : accent.ayuMix(.white, alpha: 0.55), accent)
        self.thinkingGhost.eyeColor = theme.list.blocksBackgroundColor
        self.avatar.isHidden = true
        self.avatarLeading?.isActive = false
        self.trailing?.isActive = false
        self.leading?.isActive = true
        self.bubble.backgroundColor = theme.list.itemPrimaryTextColor.withAlphaComponent(theme.overallDarkAppearance ? 0.07 : 0.045)
        self.bubble.layer.borderColor = theme.list.itemAccentColor.withAlphaComponent(0.18).cgColor
        for (index, dot) in self.dotLayers.enumerated() {
            dot.backgroundColor = theme.list.itemSecondaryTextColor.cgColor
            dot.removeAllAnimations()
            let jump = CAKeyframeAnimation(keyPath: "transform.translation.y")
            jump.values = [0.0, -5.0, 0.0, 0.0]
            jump.keyTimes = [0.0, 0.25, 0.5, 1.0]
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0.35, 1.0, 0.35, 0.35]
            fade.keyTimes = [0.0, 0.25, 0.5, 1.0]
            let group = CAAnimationGroup()
            group.animations = [jump, fade]
            group.duration = 1.1
            group.repeatCount = .infinity
            group.beginTime = CACurrentMediaTime() + Double(index) * 0.16
            group.isRemovedOnCompletion = false
            dot.opacity = 0.35
            dot.add(group, forKey: "typing")
        }
    }

    func setWriting(_ text: NSAttributedString) {
        self.label.attributedText = text
    }

    @objc private func labelTapped(_ recognizer: UITapGestureRecognizer) {
        guard let text = self.label.attributedText, text.length > 0, self.label.bounds.width > 0.0 else {
            return
        }
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: self.label.bounds.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0.0
        container.lineBreakMode = self.label.lineBreakMode
        manager.addTextContainer(container)
        let used = manager.usedRect(for: container)
        let point = recognizer.location(in: self.label)
        let offset = max(0.0, (self.label.bounds.height - used.height) / 2.0)
        let target = CGPoint(x: point.x, y: point.y - offset)
        let glyph = manager.glyphIndex(for: target, in: container)
        guard manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).insetBy(dx: -6.0, dy: -6.0).contains(target) else {
            return
        }
        let index = manager.characterIndexForGlyph(at: glyph)
        guard index < text.length, let url = text.attribute(ayuGramAssistantLinkKey, at: index, effectiveRange: nil) as? URL else {
            return
        }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    func animateAppearance() {
        self.contentView.alpha = 0.0
        self.contentView.transform = CGAffineTransform(translationX: 0.0, y: 14.0)
        UIView.animate(withDuration: 0.35, delay: 0.0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.0, options: [.allowUserInteraction], animations: {
            self.contentView.alpha = 1.0
            self.contentView.transform = .identity
        }, completion: nil)
    }

    override func prepareForReuse() {
        super.prepareForReuse()

        self.contentView.alpha = 1.0
        self.contentView.transform = .identity
    }

    func update(message: AyuGramAssistantMessage, theme: PresentationTheme) {
        self.dots.isHidden = true
        for dot in self.dotLayers {
            dot.removeAllAnimations()
        }
        self.label.attributedText = nil
        self.label.font = UIFont.systemFont(ofSize: 16.0)
        self.label.text = message.text
        self.label.isHidden = message.text.isEmpty
        self.picture.image = message.image
        self.picture.isHidden = message.image == nil
        self.canvas.isHidden = true
        self.canvasShimmer.removeAllAnimations()
        if let image = message.image, !message.outgoing, image.size.width > 0 {
            self.pictureWidthConstraint?.constant = Self.canvasSide
            self.pictureHeightConstraint?.constant = min(Self.canvasSide * 1.5, floor(Self.canvasSide * image.size.height / image.size.width))
            self.picture.layer.cornerRadius = 14.0
        } else {
            self.pictureWidthConstraint?.constant = 180.0
            self.pictureHeightConstraint?.constant = 180.0
            self.picture.layer.cornerRadius = 12.0
        }
        self.metaLabel.text = message.meta
        self.metaLabel.isHidden = message.meta == nil || message.outgoing
        self.metaLabel.textColor = theme.list.itemSecondaryTextColor.withAlphaComponent(0.8)
        let showsAvatar = !message.outgoing && !message.failed
        self.avatar.isHidden = !showsAvatar
        if showsAvatar {
            let accent = theme.list.itemAccentColor
            self.avatar.colors = (theme.overallDarkAppearance ? .white : accent.ayuMix(.white, alpha: 0.55), accent)
            self.avatar.eyeColor = theme.list.blocksBackgroundColor
        }
        self.leading?.isActive = false
        self.avatarLeading?.isActive = false
        self.trailing?.isActive = false
        if message.outgoing {
            self.trailing?.isActive = true
        } else if showsAvatar {
            self.avatarLeading?.isActive = true
        } else {
            self.leading?.isActive = true
        }
        if message.outgoing {
            self.bubble.backgroundColor = theme.list.itemCheckColors.fillColor
            self.bubble.layer.borderColor = UIColor.clear.cgColor
            self.label.textColor = theme.list.itemCheckColors.foregroundColor
        } else {
            self.bubble.backgroundColor = message.failed ? theme.list.itemBlocksBackgroundColor : theme.list.itemPrimaryTextColor.withAlphaComponent(theme.overallDarkAppearance ? 0.07 : 0.045)
            self.bubble.layer.borderColor = (message.failed ? theme.list.itemDestructiveColor.withAlphaComponent(0.4) : theme.list.itemAccentColor.withAlphaComponent(0.18)).cgColor
            self.label.textColor = message.failed ? theme.list.itemDestructiveColor : theme.list.itemPrimaryTextColor
            if !message.failed && !message.text.isEmpty {
                self.label.attributedText = ayuGramAssistantFormatted(message.text, color: theme.list.itemPrimaryTextColor)
            }
            if message.failed && !message.text.isEmpty {
                let failedText = NSMutableAttributedString(string: message.text, attributes: [.font: UIFont.systemFont(ofSize: 16.0), .foregroundColor: theme.list.itemDestructiveColor])
                ayuGramAssistantMarkLinks(failedText)
                self.label.attributedText = failedText
            }
        }
    }
}

private final class AyuGramAssistantChatCell: UITableViewCell {
    private let title = UILabel()
    private let subtitle = UILabel()
    private let plate = UIView()
    private let iconPlate = UIView()
    private let icon = UIImageView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        self.backgroundColor = .clear
        self.selectionStyle = .none
        self.plate.layer.cornerRadius = 14.0
        self.plate.layer.cornerCurve = .continuous
        self.iconPlate.layer.cornerRadius = 17.0
        self.iconPlate.layer.cornerCurve = .continuous
        self.icon.contentMode = .center
        self.title.font = UIFont.systemFont(ofSize: 15.5, weight: .semibold)
        self.title.lineBreakMode = .byTruncatingTail
        self.subtitle.font = UIFont.systemFont(ofSize: 13.0)
        self.subtitle.lineBreakMode = .byTruncatingTail
        self.contentView.addSubview(self.plate)
        self.contentView.addSubview(self.iconPlate)
        self.iconPlate.addSubview(self.icon)
        self.contentView.addSubview(self.title)
        self.contentView.addSubview(self.subtitle)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        let bounds = self.contentView.bounds
        self.plate.frame = bounds.insetBy(dx: 10.0, dy: 2.0)
        self.iconPlate.frame = CGRect(x: 20.0, y: floor((bounds.height - 34.0) / 2.0), width: 34.0, height: 34.0)
        self.icon.frame = self.iconPlate.bounds
        let textX: CGFloat = 64.0
        let textWidth = max(0.0, bounds.width - textX - 20.0)
        if self.subtitle.text?.isEmpty ?? true {
            self.title.frame = CGRect(x: textX, y: floor((bounds.height - 20.0) / 2.0), width: textWidth, height: 20.0)
            self.subtitle.frame = CGRect()
        } else {
            self.title.frame = CGRect(x: textX, y: floor(bounds.height / 2.0) - 19.0, width: textWidth, height: 20.0)
            self.subtitle.frame = CGRect(x: textX, y: floor(bounds.height / 2.0) + 1.0, width: textWidth, height: 17.0)
        }
    }

    func update(title: String, preview: String, active: Bool, theme: PresentationTheme) {
        self.title.text = title
        self.subtitle.text = preview
        self.title.textColor = theme.list.itemPrimaryTextColor
        self.subtitle.textColor = theme.list.itemSecondaryTextColor
        let accent = theme.list.itemAccentColor
        self.plate.backgroundColor = active ? accent.withAlphaComponent(0.16) : .clear
        self.iconPlate.backgroundColor = accent.withAlphaComponent(active ? 0.28 : 0.14)
        self.icon.tintColor = accent
        self.icon.image = UIImage(systemName: active ? "sparkles" : "bubble.left.and.bubble.right.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14.0, weight: .semibold))
        self.setNeedsLayout()
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        UIView.animate(withDuration: highlighted ? 0.08 : 0.2, animations: {
            self.contentView.transform = highlighted ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
        })
    }
}

private final class AyuGramAssistantDrawer: UIView, UITableViewDataSource, UITableViewDelegate {
    private let dim = UIButton(type: .custom)
    private let panel = UIView()
    private let blur = UIVisualEffectView(effect: nil)
    private let tint = UIView()
    private let edge = UIView()
    private let heading = UILabel()
    private let counter = UILabel()
    private let newButton = UIButton(type: .custom)
    private let newIcon = UIImageView()
    private let newTitle = UILabel()
    private let tableView = UITableView(frame: CGRect(), style: .plain)
    private var theme: PresentationTheme
    private var locale: String
    private var panelWidth: CGFloat = 0.0
    private var sections: [(String, [AyuGramAssistantChat])] = []
    private(set) var isOpen = false

    var selected: ((AyuGramAssistantChat) -> Void)?
    var created: (() -> Void)?
    var renameRequested: ((AyuGramAssistantChat) -> Void)?
    var deleted: ((AyuGramAssistantChat) -> Void)?

    init(theme: PresentationTheme, locale: String) {
        self.theme = theme
        self.locale = locale
        super.init(frame: CGRect())

        self.isHidden = true
        self.dim.backgroundColor = UIColor(white: 0.0, alpha: 0.45)
        self.dim.alpha = 0.0
        self.dim.addTarget(self, action: #selector(self.dimPressed), for: .touchUpInside)
        self.addSubview(self.dim)

        self.panel.layer.cornerRadius = 28.0
        self.panel.layer.cornerCurve = .continuous
        self.panel.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        self.panel.layer.shadowColor = UIColor.black.cgColor
        self.panel.layer.shadowOpacity = 0.35
        self.panel.layer.shadowRadius = 24.0
        self.panel.layer.shadowOffset = CGSize(width: 6.0, height: 0.0)
        self.blur.layer.cornerRadius = 28.0
        self.blur.layer.cornerCurve = .continuous
        self.blur.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        self.blur.clipsToBounds = true
        self.blur.contentView.addSubview(self.tint)
        self.panel.addSubview(self.blur)
        self.edge.isUserInteractionEnabled = false
        self.panel.addSubview(self.edge)

        self.heading.font = UIFont.systemFont(ofSize: 30.0, weight: .bold)
        self.counter.font = UIFont.systemFont(ofSize: 13.0, weight: .medium)

        self.newButton.layer.cornerRadius = 16.0
        self.newButton.layer.cornerCurve = .continuous
        self.newButton.addTarget(self, action: #selector(self.newPressed), for: .touchUpInside)
        self.newButton.addTarget(self, action: #selector(self.newDown), for: [.touchDown, .touchDragEnter])
        self.newButton.addTarget(self, action: #selector(self.newUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        self.newIcon.contentMode = .center
        self.newIcon.isUserInteractionEnabled = false
        self.newTitle.font = UIFont.systemFont(ofSize: 16.0, weight: .semibold)
        self.newTitle.isUserInteractionEnabled = false
        self.newButton.addSubview(self.newIcon)
        self.newButton.addSubview(self.newTitle)

        self.tableView.dataSource = self
        self.tableView.delegate = self
        self.tableView.separatorStyle = .none
        self.tableView.rowHeight = 60.0
        self.tableView.sectionHeaderHeight = 34.0
        self.tableView.backgroundColor = .clear
        self.tableView.showsVerticalScrollIndicator = false
        if #available(iOS 15.0, *) {
            self.tableView.sectionHeaderTopPadding = 0.0
        }
        self.tableView.register(AyuGramAssistantChatCell.self, forCellReuseIdentifier: "chat")

        self.blur.contentView.addSubview(self.heading)
        self.blur.contentView.addSubview(self.counter)
        self.blur.contentView.addSubview(self.newButton)
        self.blur.contentView.addSubview(self.tableView)
        self.addSubview(self.panel)

        self.update(theme: theme, locale: locale)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(theme: PresentationTheme, locale: String) {
        self.theme = theme
        self.locale = locale
        let dark = theme.overallDarkAppearance
        self.blur.effect = UIBlurEffect(style: dark ? .systemThickMaterialDark : .systemThickMaterialLight)
        self.tint.backgroundColor = theme.list.plainBackgroundColor.withAlphaComponent(dark ? 0.55 : 0.35)
        self.edge.backgroundColor = (dark ? UIColor.white : UIColor.black).withAlphaComponent(0.08)
        self.heading.textColor = theme.list.itemPrimaryTextColor
        self.heading.text = i18n("Ayu.AIChats", locale)
        self.counter.textColor = theme.list.itemSecondaryTextColor
        let accent = theme.list.itemAccentColor
        self.newButton.backgroundColor = accent
        self.newIcon.tintColor = .white
        self.newIcon.image = UIImage(systemName: "square.and.pencil", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16.0, weight: .semibold))
        self.newTitle.textColor = .white
        self.newTitle.text = i18n("Ayu.AINewChat", locale)
        self.reload()
    }

    func reload() {
        self.rebuildSections()
        self.tableView.reloadData()
    }

    private func rebuildSections() {
        let chats = AyuGramAssistantStore.shared.chats
        let calendar = Calendar.current
        let language = Locale(identifier: self.locale)
        let relative = DateFormatter()
        relative.locale = language
        relative.dateStyle = .medium
        relative.timeStyle = .none
        relative.doesRelativeDateFormatting = true
        let month = DateFormatter()
        month.locale = language
        month.setLocalizedDateFormatFromTemplate("LLLL yyyy")
        var result: [(String, [AyuGramAssistantChat])] = []
        let now = Date()
        for chat in chats {
            let date = Date(timeIntervalSince1970: chat.updated)
            let title: String
            if calendar.isDateInToday(date) || calendar.isDateInYesterday(date) {
                title = relative.string(from: date)
            } else if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day, days < 7 {
                let weekday = DateFormatter()
                weekday.locale = language
                weekday.setLocalizedDateFormatFromTemplate("EEEE")
                title = weekday.string(from: date)
            } else {
                title = month.string(from: date)
            }
            let capitalized = title.prefix(1).uppercased() + title.dropFirst()
            if let last = result.last, last.0 == capitalized {
                result[result.count - 1].1.append(chat)
            } else {
                result.append((capitalized, [chat]))
            }
        }
        self.sections = result
        self.counter.text = chats.isEmpty ? "" : "\(chats.count)"
    }

    func layout(size: CGSize, left: CGFloat, bottom: CGFloat) {
        self.dim.frame = CGRect(origin: CGPoint(), size: size)
        let width = min(330.0, floor(size.width * 0.84)) + left
        self.panelWidth = width
        self.panel.frame = CGRect(x: self.isOpen ? 0.0 : -width - 30.0, y: 0.0, width: width, height: size.height)
        self.blur.frame = self.panel.bounds
        self.tint.frame = self.blur.bounds
        self.edge.frame = CGRect(x: width - 1.0 / UIScreen.main.scale, y: 28.0, width: 1.0 / UIScreen.main.scale, height: max(0.0, size.height - 56.0))
        self.panel.layer.shadowPath = UIBezierPath(roundedRect: self.panel.bounds, cornerRadius: 28.0).cgPath
        let inner = width - left
        self.heading.frame = CGRect(x: left + 22.0, y: 16.0, width: inner - 90.0, height: 36.0)
        self.counter.frame = CGRect(x: left + inner - 70.0, y: 26.0, width: 48.0, height: 18.0)
        self.counter.textAlignment = .right
        self.newButton.frame = CGRect(x: left + 16.0, y: 64.0, width: inner - 32.0, height: 50.0)
        self.newIcon.frame = CGRect(x: 16.0, y: 0.0, width: 24.0, height: 50.0)
        self.newTitle.frame = CGRect(x: 50.0, y: 0.0, width: inner - 32.0 - 66.0, height: 50.0)
        self.tableView.frame = CGRect(x: left, y: 124.0, width: inner, height: max(0.0, size.height - 124.0))
        self.tableView.contentInset = UIEdgeInsets(top: 4.0, left: 0.0, bottom: bottom + 10.0, right: 0.0)
    }

    func setOpen(_ open: Bool) {
        guard self.isOpen != open else {
            return
        }
        self.isOpen = open
        if open {
            self.isHidden = false
            self.reload()
        }
        UIView.animate(withDuration: open ? 0.42 : 0.28, delay: 0.0, usingSpringWithDamping: open ? 0.86 : 1.0, initialSpringVelocity: 0.0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            self.dim.alpha = open ? 1.0 : 0.0
            self.panel.frame.origin.x = open ? 0.0 : -self.panelWidth - 30.0
        }, completion: { _ in
            if !self.isOpen {
                self.isHidden = true
            }
        })
    }

    @objc private func dimPressed() {
        self.setOpen(false)
    }

    @objc private func newPressed() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        self.created?()
    }

    @objc private func newDown() {
        UIView.animate(withDuration: 0.08, animations: {
            self.newButton.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
            self.newButton.alpha = 0.85
        })
    }

    @objc private func newUp() {
        UIView.animate(withDuration: 0.25, delay: 0.0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.0, options: [.allowUserInteraction], animations: {
            self.newButton.transform = .identity
            self.newButton.alpha = 1.0
        }, completion: nil)
    }

    private func chat(at indexPath: IndexPath) -> AyuGramAssistantChat? {
        guard indexPath.section < self.sections.count else {
            return nil
        }
        let items = self.sections[indexPath.section].1
        return indexPath.row < items.count ? items[indexPath.row] : nil
    }

    private func name(_ chat: AyuGramAssistantChat) -> String {
        return chat.title.isEmpty ? i18n("Ayu.AINewChat", self.locale) : chat.title
    }

    private func preview(_ chat: AyuGramAssistantChat) -> String {
        guard let message = chat.messages.last(where: { !$0.text.isEmpty }) else {
            return ""
        }
        let flat = message.text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return String(flat.prefix(120))
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        return self.sections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return section < self.sections.count ? self.sections[section].1.count : 0
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let view = UIView()
        view.backgroundColor = .clear
        let label = UILabel(frame: CGRect(x: 22.0, y: 10.0, width: tableView.bounds.width - 44.0, height: 18.0))
        label.font = UIFont.systemFont(ofSize: 12.5, weight: .semibold)
        label.textColor = self.theme.list.itemSecondaryTextColor
        label.text = section < self.sections.count ? self.sections[section].0.uppercased() : ""
        view.addSubview(label)
        return view
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "chat", for: indexPath)
        if let cell = cell as? AyuGramAssistantChatCell, let chat = self.chat(at: indexPath) {
            cell.update(title: self.name(chat), preview: self.preview(chat), active: chat === AyuGramAssistantStore.shared.current, theme: self.theme)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if let chat = self.chat(at: indexPath) {
            UISelectionFeedbackGenerator().selectionChanged()
            self.selected?(chat)
        }
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let chat = self.chat(at: indexPath) else {
            return nil
        }
        let action = UIContextualAction(style: .destructive, title: i18n("Ayu.AIDelete", self.locale), handler: { [weak self] _, _, completion in
            self?.deleted?(chat)
            completion(true)
        })
        return UISwipeActionsConfiguration(actions: [action])
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard let chat = self.chat(at: indexPath) else {
            return nil
        }
        let renameTitle = i18n("Ayu.AIRename", self.locale)
        let deleteTitle = i18n("Ayu.AIDelete", self.locale)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil, actionProvider: { [weak self] _ in
            return UIMenu(title: "", children: [
                UIAction(title: renameTitle, image: UIImage(systemName: "pencil"), handler: { _ in
                    self?.renameRequested?(chat)
                }),
                UIAction(title: deleteTitle, image: UIImage(systemName: "trash"), attributes: .destructive, handler: { _ in
                    self?.deleted?(chat)
                })
            ])
        })
    }
}

private final class AyuGramAssistantNode: ASDisplayNode, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate, PHPickerViewControllerDelegate {
    private let context: AccountContext
    private var presentationData: PresentationData
    private let presentController: (ViewController) -> Void
    private let pushController: (ViewController) -> Void
    private let presentNative: (UIViewController) -> Void
    private let titleUpdated: (String?) -> Void
    private var targetChatPeer: (id: EnginePeer.Id, title: String)?
    private var activeChatStream: AyuGramAIStream?
    private var activeChatStreamDisposable: Disposable?
    private let stopButton = UIButton(type: .system)
    private let targetChatButton = UIButton(type: .system)
    private let targetChatBar = UIView()
    private let targetChatLabel = UILabel()
    private let targetChatClear = UIButton(type: .system)
    private let drawer: AyuGramAssistantDrawer
    private let tableView = UITableView(frame: CGRect(), style: .plain)
    private let inputBar = UIView()
    private let glow = CAGradientLayer()
    private let barFade = CAGradientLayer()
    private let capsule = GlassBackgroundView()
    private var capsuleSize = CGSize()
    private let separator = UIView()
    private let field = UITextField()
    private let attachButton = UIButton(type: .system)
    private let micButton = UIButton(type: .system)
    private let sendButton = UIButton(type: .system)
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let preview = UIImageView()
    private let removeButton = UIButton(type: .system)
    private let modelPill = UIView()
    private let modelPillLabel = UILabel()
    private var modelPillTimer: Foundation.Timer?
    private let emptyView = UIView()
    private let emptyIcon = UIImageView()
    private let emptyGhost = AyuGramGhostView()
    private let emptyGhostButton = UIButton(type: .custom)
    private let emptyLabel = UILabel()
    private var suggestionButtons: [UIButton] = []
    private var loading = false
    private var typingChat: AyuGramAssistantChat?
    private var writingChat: AyuGramAssistantChat?
    private var writingRow = 0
    private var writingFull: NSAttributedString?
    private var writingShown = 0
    private var writingTimer: Foundation.Timer?
    private var appearingRow: Int?
    private var generatingImage = false
    private var canvasExpanded = false
    private var attachment: (UIImage, String)?
    private var recorder: AVAudioRecorder?
    private var recordingFile: URL?
    private var validLayout: (ContainerViewLayout, CGFloat)?

    init(context: AccountContext, presentationData: PresentationData, presentController: @escaping (ViewController) -> Void, pushController: @escaping (ViewController) -> Void, presentNative: @escaping (UIViewController) -> Void, titleUpdated: @escaping (String?) -> Void) {
        self.context = context
        self.presentationData = presentationData
        self.presentController = presentController
        self.pushController = pushController
        self.presentNative = presentNative
        self.titleUpdated = titleUpdated
        self.drawer = AyuGramAssistantDrawer(theme: presentationData.theme, locale: presentationData.strings.baseLanguageCode)
        super.init()

        AyuGramAssistantGuide.shared.refresh()

        self.tableView.dataSource = self
        self.tableView.delegate = self
        self.tableView.separatorStyle = .none
        self.tableView.keyboardDismissMode = .interactive
        self.tableView.rowHeight = UITableView.automaticDimension
        self.tableView.estimatedRowHeight = 60.0
        self.tableView.contentInsetAdjustmentBehavior = .never
        self.tableView.contentInset = UIEdgeInsets(top: 8.0, left: 0.0, bottom: 8.0, right: 0.0)
        self.tableView.register(AyuGramAssistantCell.self, forCellReuseIdentifier: "message")
        self.view.addSubview(self.tableView)

        self.emptyIcon.image = UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 44.0, weight: .medium))
        self.emptyIcon.contentMode = .center
        self.emptyLabel.textAlignment = .center
        self.emptyLabel.numberOfLines = 0
        self.emptyLabel.font = UIFont.systemFont(ofSize: 15.0)
        self.emptyView.addSubview(self.emptyIcon)
        self.emptyIcon.isHidden = true
        self.emptyView.addSubview(self.emptyGhost)
        self.emptyGhostButton.addTarget(self, action: #selector(self.ghostPetted), for: .touchUpInside)
        self.emptyView.addSubview(self.emptyGhostButton)
        self.emptyView.addSubview(self.emptyLabel)
        for index in 0 ..< 3 {
            let button = UIButton(type: .system)
            button.tag = index
            button.titleLabel?.font = UIFont.systemFont(ofSize: 15.0)
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.layer.cornerRadius = 18.0
            button.layer.cornerCurve = .continuous
            button.addTarget(self, action: #selector(self.suggestionPressed(_:)), for: .touchUpInside)
            self.suggestionButtons.append(button)
            self.emptyView.addSubview(button)
        }
        self.view.addSubview(self.emptyView)

        self.field.font = UIFont.systemFont(ofSize: 16.0)
        self.field.returnKeyType = .send
        self.field.delegate = self
        self.field.layer.cornerRadius = 18.0
        self.field.layer.cornerCurve = .continuous
        self.field.leftView = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 14.0, height: 1.0))
        self.field.leftViewMode = .always
        self.field.rightView = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 14.0, height: 1.0))
        self.field.rightViewMode = .always

        let symbols = UIImage.SymbolConfiguration(pointSize: 22.0, weight: .regular)
        self.attachButton.setImage(UIImage(systemName: "photo", withConfiguration: symbols), for: .normal)
        self.attachButton.addTarget(self, action: #selector(self.attachPressed), for: .touchUpInside)
        self.micButton.setImage(UIImage(systemName: "mic.fill", withConfiguration: symbols), for: .normal)
        self.micButton.addTarget(self, action: #selector(self.micPressed), for: .touchUpInside)
        self.sendButton.setImage(UIImage(systemName: "arrow.up.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30.0)), for: .normal)
        self.sendButton.addTarget(self, action: #selector(self.sendPressed), for: .touchUpInside)
        self.stopButton.setImage(UIImage(systemName: "stop.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30.0)), for: .normal)
        self.stopButton.addTarget(self, action: #selector(self.stopStreamPressed), for: .touchUpInside)
        self.stopButton.isHidden = true
        self.targetChatButton.setImage(UIImage(systemName: "paperplane.fill", withConfiguration: symbols), for: .normal)
        self.targetChatButton.addTarget(self, action: #selector(self.pickTargetChatPressed), for: .touchUpInside)
        self.targetChatBar.layer.cornerRadius = 14.0
        self.targetChatBar.layer.cornerCurve = .continuous
        self.targetChatBar.isHidden = true
        self.targetChatLabel.font = UIFont.systemFont(ofSize: 13.0, weight: .medium)
        self.targetChatLabel.lineBreakMode = .byTruncatingTail
        self.targetChatClear.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16.0)), for: .normal)
        self.targetChatClear.addTarget(self, action: #selector(self.clearTargetChatPressed), for: .touchUpInside)
        self.targetChatBar.addSubview(self.targetChatLabel)
        self.targetChatBar.addSubview(self.targetChatClear)
        self.indicator.hidesWhenStopped = true

        self.preview.contentMode = .scaleAspectFill
        self.preview.clipsToBounds = true
        self.preview.layer.cornerRadius = 10.0
        self.preview.isHidden = true
        self.removeButton.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20.0)), for: .normal)
        self.removeButton.addTarget(self, action: #selector(self.removePressed), for: .touchUpInside)
        self.removeButton.isHidden = true

        self.glow.type = .radial
        self.glow.startPoint = CGPoint(x: 0.5, y: 0.0)
        self.glow.endPoint = CGPoint(x: 1.0, y: 1.0)
        self.view.layer.insertSublayer(self.glow, at: 0)
        self.inputBar.layer.addSublayer(self.barFade)
        self.capsule.isUserInteractionEnabled = false
        self.inputBar.addSubview(self.capsule)
        self.inputBar.addSubview(self.separator)
        self.inputBar.addSubview(self.preview)
        self.inputBar.addSubview(self.removeButton)
        self.inputBar.addSubview(self.attachButton)
        self.inputBar.addSubview(self.field)
        self.inputBar.addSubview(self.micButton)
        self.inputBar.addSubview(self.targetChatButton)
        self.inputBar.addSubview(self.targetChatBar)
        self.inputBar.addSubview(self.sendButton)
        self.inputBar.addSubview(self.stopButton)
        self.inputBar.addSubview(self.indicator)
        self.view.addSubview(self.inputBar)
        self.modelPillLabel.font = UIFont.systemFont(ofSize: 13.0, weight: .medium)
        self.modelPillLabel.numberOfLines = 2
        self.modelPillLabel.textAlignment = .center
        self.modelPill.addSubview(self.modelPillLabel)
        self.modelPill.layer.cornerRadius = 16.0
        self.modelPill.layer.cornerCurve = .continuous
        self.modelPill.alpha = 0.0
        self.modelPill.isHidden = true
        self.modelPill.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.modelPillPressed)))
        self.view.addSubview(self.modelPill)
        self.view.addSubview(self.drawer)

        self.drawer.selected = { [weak self] chat in
            AyuGramAssistantStore.shared.select(chat)
            self?.showCurrent()
        }
        self.drawer.created = { [weak self] in
            AyuGramAssistantStore.shared.startNew()
            self?.showCurrent()
        }
        self.drawer.deleted = { [weak self] chat in
            guard let self else {
                return
            }
            let wasCurrent = chat === AyuGramAssistantStore.shared.current
            AyuGramAssistantStore.shared.delete(chat)
            self.drawer.reload()
            if wasCurrent {
                self.reloadMessages()
            }
        }
        self.drawer.renameRequested = { [weak self] chat in
            self?.rename(chat)
        }

        self.applyTheme()
        self.titleUpdated(self.currentTitle)
    }

    private var currentTitle: String? {
        let title = AyuGramAssistantStore.shared.current.title
        return title.isEmpty ? nil : title
    }

    private func reloadMessages() {
        self.stopWriting()
        self.appearingRow = nil
        let empty = ayuGramAssistantMessages.isEmpty && !self.showsTyping
        if empty && self.emptyView.isHidden {
            self.emptyView.alpha = 0.0
            self.emptyView.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
            UIView.animate(withDuration: 0.3, delay: 0.0, options: [.curveEaseOut], animations: {
                self.emptyView.alpha = 1.0
                self.emptyView.transform = .identity
            }, completion: nil)
        }
        self.emptyView.isHidden = !empty
        self.tableView.reloadData()
        self.tableView.layoutIfNeeded()
        self.scrollToBottom(animated: false)
        self.titleUpdated(self.currentTitle)
    }

    private func showCurrent() {
        self.reloadMessages()
        self.drawer.setOpen(false)
    }

    private func rename(_ chat: AyuGramAssistantChat) {
        let strings = self.presentationData.strings
        let alert = UIAlertController(title: i18n("Ayu.AIRename", self.locale), message: nil, preferredStyle: .alert)
        alert.addTextField(configurationHandler: { field in
            field.text = chat.title
            field.autocapitalizationType = .sentences
        })
        alert.addAction(UIAlertAction(title: strings.Common_Cancel, style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: strings.Common_OK, style: .default, handler: { [weak self, weak alert] _ in
            guard let self else {
                return
            }
            let title = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                AyuGramAssistantStore.shared.rename(chat, title: title)
                self.drawer.reload()
                self.titleUpdated(self.currentTitle)
            }
        }))
        self.presentNative(alert)
    }

    func toggleChats() {
        self.field.resignFirstResponder()
        self.drawer.setOpen(!self.drawer.isOpen)
    }

    deinit {
        self.writingTimer?.invalidate()
        self.recorder?.stop()
        if let recordingFile = self.recordingFile {
            try? FileManager.default.removeItem(at: recordingFile)
        }
    }

    func updatePresentationData(_ presentationData: PresentationData) {
        self.presentationData = presentationData
        self.applyTheme()
        self.drawer.update(theme: presentationData.theme, locale: presentationData.strings.baseLanguageCode)
        self.tableView.reloadData()
    }

    private var locale: String {
        return self.presentationData.strings.baseLanguageCode
    }

    private func applyTheme() {
        let theme = self.presentationData.theme
        self.backgroundColor = theme.list.blocksBackgroundColor
        self.tableView.backgroundColor = .clear
        self.inputBar.backgroundColor = .clear
        self.separator.backgroundColor = .clear
        self.field.backgroundColor = .clear
        self.glow.colors = [theme.list.itemAccentColor.withAlphaComponent(theme.overallDarkAppearance ? 0.22 : 0.14).cgColor, theme.list.itemAccentColor.withAlphaComponent(0.0).cgColor]
        self.barFade.colors = [theme.list.blocksBackgroundColor.withAlphaComponent(0.0).cgColor, theme.list.blocksBackgroundColor.cgColor]
        if self.capsuleSize.width > 0.0 {
            self.capsule.update(size: self.capsuleSize, cornerRadius: self.capsuleSize.height / 2.0, isDark: theme.overallDarkAppearance, tintColor: .init(kind: .panel), transition: .immediate)
        }
        self.field.textColor = theme.list.itemPrimaryTextColor
        self.field.tintColor = theme.list.itemAccentColor
        self.field.keyboardAppearance = theme.overallDarkAppearance ? .dark : .light
        self.attachButton.tintColor = theme.list.itemSecondaryTextColor
        self.sendButton.tintColor = theme.list.itemAccentColor
        self.stopButton.tintColor = theme.list.itemAccentColor
        self.targetChatButton.tintColor = self.targetChatPeer != nil ? theme.list.itemAccentColor : theme.list.itemSecondaryTextColor
        self.targetChatBar.backgroundColor = theme.list.itemAccentColor.withAlphaComponent(theme.overallDarkAppearance ? 0.22 : 0.14)
        self.targetChatLabel.textColor = theme.list.itemPrimaryTextColor
        self.targetChatClear.tintColor = theme.list.itemSecondaryTextColor
        self.removeButton.tintColor = theme.list.itemSecondaryTextColor
        self.indicator.color = theme.list.itemAccentColor
        self.emptyIcon.tintColor = theme.list.itemAccentColor
        self.emptyGhost.colors = (theme.overallDarkAppearance ? .white : theme.list.itemAccentColor.ayuMix(.white, alpha: 0.55), theme.list.itemAccentColor)
        self.emptyGhost.eyeColor = theme.list.blocksBackgroundColor
        self.emptyLabel.textColor = theme.list.itemSecondaryTextColor
        self.emptyLabel.text = i18n("Ayu.AIEmpty", self.locale)
        for (index, button) in self.suggestionButtons.enumerated() {
            button.setTitle(i18n("Ayu.AISuggest\(index + 1)", self.locale), for: .normal)
            button.setTitleColor(theme.list.itemPrimaryTextColor, for: .normal)
            button.backgroundColor = theme.list.itemBlocksBackgroundColor
        }
        self.emptyView.isHidden = !ayuGramAssistantMessages.isEmpty
        self.updateRecordingAppearance()
    }

    private func updateRecordingAppearance() {
        let theme = self.presentationData.theme
        let recording = self.recorder != nil
        self.micButton.tintColor = recording ? theme.list.itemDestructiveColor : theme.list.itemSecondaryTextColor
        self.micButton.setImage(UIImage(systemName: recording ? "stop.circle.fill" : "mic.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22.0, weight: .regular)), for: .normal)
        self.field.attributedPlaceholder = NSAttributedString(string: i18n(recording ? "Ayu.AIRecording" : "Ayu.AIPlaceholder", self.locale), attributes: [.foregroundColor: recording ? theme.list.itemDestructiveColor : theme.list.itemPlaceholderTextColor])
        self.field.isEnabled = !recording
    }

    func containerLayoutUpdated(_ layout: ContainerViewLayout, navigationHeight: CGFloat, transition: ContainedViewLayoutTransition) {
        self.validLayout = (layout, navigationHeight)
        let size = layout.size
        let bottom = layout.insets(options: [.input]).bottom
        let side = layout.safeInsets.left
        let previewHeight: CGFloat = self.attachment == nil ? 0.0 : 64.0
        let barHeight: CGFloat = 52.0 + previewHeight + (self.targetChatPeer == nil ? 0.0 : 32.0)
        let barFrame = CGRect(x: 0.0, y: size.height - bottom - barHeight, width: size.width, height: barHeight + bottom)
        transition.updateFrame(view: self.inputBar, frame: barFrame)
        self.separator.frame = CGRect(x: 0.0, y: 0.0, width: size.width, height: 1.0 / UIScreen.main.scale)
        self.preview.frame = CGRect(x: side + 14.0, y: 8.0, width: 56.0, height: 56.0)
        self.removeButton.frame = CGRect(x: side + 14.0 + 56.0 - 14.0, y: 0.0, width: 28.0, height: 28.0)
        let targetBarHeight: CGFloat = self.targetChatPeer == nil ? 0.0 : 32.0
        let row = previewHeight + targetBarHeight + 6.0
        if self.targetChatPeer != nil {
            self.targetChatBar.frame = CGRect(x: side + 12.0, y: previewHeight + 2.0, width: size.width - side * 2.0 - 24.0, height: 28.0)
            self.targetChatClear.frame = CGRect(x: self.targetChatBar.bounds.width - 30.0, y: 0.0, width: 28.0, height: 28.0)
            self.targetChatLabel.frame = CGRect(x: 10.0, y: 0.0, width: max(0.0, self.targetChatBar.bounds.width - 42.0), height: 28.0)
        }
        self.attachButton.frame = CGRect(x: side + 12.0, y: row, width: 36.0, height: 40.0)
        self.targetChatButton.frame = CGRect(x: self.attachButton.frame.maxX, y: row, width: 34.0, height: 40.0)
        self.sendButton.frame = CGRect(x: size.width - side - 52.0, y: row, width: 40.0, height: 40.0)
        self.stopButton.frame = self.sendButton.frame
        self.micButton.frame = CGRect(x: self.sendButton.frame.minX - 38.0, y: row, width: 38.0, height: 40.0)
        self.indicator.center = self.sendButton.center
        self.field.frame = CGRect(x: self.targetChatButton.frame.maxX + 4.0, y: row + 2.0, width: max(0.0, self.micButton.frame.minX - self.targetChatButton.frame.maxX - 8.0), height: 36.0)
        let capsuleFrame = CGRect(x: side + 8.0, y: row - 2.0, width: size.width - side * 2.0 - 16.0, height: 44.0)
        self.capsule.frame = capsuleFrame
        self.capsuleSize = capsuleFrame.size
        self.capsule.update(size: capsuleFrame.size, cornerRadius: capsuleFrame.height / 2.0, isDark: self.presentationData.theme.overallDarkAppearance, tintColor: .init(kind: .panel), transition: .immediate)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.barFade.frame = CGRect(x: 0.0, y: -24.0, width: size.width, height: 24.0 + row)
        self.glow.frame = CGRect(x: -size.width * 0.25, y: navigationHeight - 160.0, width: size.width * 1.5, height: 380.0)
        CATransaction.commit()
        let pillWidth = min(size.width - side * 2.0 - 32.0, 360.0)
        let labelSize = self.modelPillLabel.sizeThatFits(CGSize(width: pillWidth - 28.0, height: 40.0))
        let pillSize = CGSize(width: min(pillWidth, ceil(labelSize.width) + 28.0), height: min(52.0, ceil(labelSize.height) + 16.0))
        self.modelPill.frame = CGRect(x: floor((size.width - pillSize.width) / 2.0), y: barFrame.minY - pillSize.height - 8.0, width: pillSize.width, height: pillSize.height)
        self.modelPillLabel.frame = self.modelPill.bounds.insetBy(dx: 14.0, dy: 8.0)
        let tableFrame = CGRect(x: 0.0, y: navigationHeight, width: size.width, height: max(0.0, barFrame.minY - navigationHeight))
        transition.updateFrame(view: self.tableView, frame: tableFrame)
        self.emptyView.frame = tableFrame
        self.drawer.frame = CGRect(x: 0.0, y: navigationHeight, width: size.width, height: max(0.0, size.height - navigationHeight))
        self.drawer.layout(size: self.drawer.bounds.size, left: side, bottom: layout.intrinsicInsets.bottom)
        let width = min(tableFrame.width - 48.0, 340.0)
        let contentHeight: CGFloat = 60.0 + 12.0 + 44.0 + 16.0 + 3.0 * 44.0
        var y = max(8.0, floor((tableFrame.height - contentHeight) / 2.0))
        let x = floor((tableFrame.width - width) / 2.0)
        self.emptyIcon.frame = CGRect(x: x, y: y, width: width, height: 60.0)
        self.emptyGhost.frame = CGRect(x: floor((tableFrame.width - 64.0) / 2.0), y: y - 4.0, width: 64.0, height: 64.0)
        self.emptyGhostButton.frame = self.emptyGhost.frame.insetBy(dx: -10.0, dy: -10.0)
        y += 72.0
        self.emptyLabel.frame = CGRect(x: x, y: y, width: width, height: 44.0)
        y += 60.0
        for button in self.suggestionButtons {
            button.frame = CGRect(x: x, y: y, width: width, height: 36.0)
            y += 44.0
        }
        self.scrollToBottom(animated: false)
    }

    private func relayout() {
        if let (layout, navigationHeight) = self.validLayout {
            self.containerLayoutUpdated(layout, navigationHeight: navigationHeight, transition: .immediate)
        }
    }

    private var showsTyping: Bool {
        return self.typingChat != nil && self.typingChat === AyuGramAssistantStore.shared.current
    }

    private var rowCount: Int {
        return ayuGramAssistantMessages.count + (self.showsTyping ? 1 : 0)
    }

    private func scrollToBottom(animated: Bool) {
        let count = self.rowCount
        if count > 0 && self.tableView.numberOfRows(inSection: 0) == count {
            self.tableView.scrollToRow(at: IndexPath(row: count - 1, section: 0), at: .bottom, animated: animated)
        }
    }

    private func setLoading(_ value: Bool) {
        self.loading = value
        let streaming = self.activeChatStream != nil
        self.stopButton.isHidden = !streaming
        self.sendButton.isHidden = value || streaming
        if value && !streaming {
            self.indicator.startAnimating()
        } else {
            self.indicator.stopAnimating()
        }
    }

    @objc private func stopStreamPressed() {
        self.activeChatStream?.cancel()
        self.activeChatStream = nil
        self.activeChatStreamDisposable?.dispose()
        self.activeChatStreamDisposable = nil
        self.setLoading(false)
    }

    @objc private func clearTargetChatPressed() {
        self.targetChatPeer = nil
        self.targetChatBar.isHidden = true
        self.targetChatButton.tintColor = self.presentationData.theme.list.itemSecondaryTextColor
        self.relayout()
    }

    @objc private func pickTargetChatPressed() {
        self.openPeerPicker(completion: { [weak self] peerId, title in
            guard let self else {
                return
            }
            self.targetChatPeer = (peerId, title)
            self.targetChatLabel.text = i18n("Ayu.AIReplyInChat", self.locale) + ": " + title
            self.targetChatBar.isHidden = false
            self.targetChatButton.tintColor = self.presentationData.theme.list.itemAccentColor
            self.relayout()
        })
    }

    private func openPeerPicker(completion: @escaping (EnginePeer.Id, String) -> Void) {
        let controller = self.context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(
            context: self.context,
            filter: [.onlyWriteable, .excludeDisabled, .excludeSecretChats],
            hasChatListSelector: true,
            hasContactSelector: true,
            hasGlobalSearch: true,
            title: i18n("Ayu.AISendToChat", self.locale),
            attemptSelection: nil,
            createNewGroup: nil
        ))
        controller.peerSelected = { [weak controller] peer, _ in
            let title = peer.compactDisplayTitle
            controller?.dismiss()
            completion(peer.id, title)
        }
        controller.navigationItem.leftBarButtonItem = UIBarButtonItem(title: self.presentationData.strings.Common_Cancel, style: .plain, target: controller, action: Selector(("cancelPressed")))
        self.pushController(controller)
    }

    private func trackChatStream(_ stream: AyuGramAIStream) {
        self.activeChatStream?.cancel()
        self.activeChatStream = stream
        self.setLoading(true)
        self.activeChatStreamDisposable?.dispose()
        self.activeChatStreamDisposable = (stream.status
        |> deliverOnMainQueue).startStrict(next: { [weak self] state in
            guard let self else {
                return
            }
            switch state {
            case .generating:
                self.setLoading(true)
            case .finished, .failed:
                self.activeChatStream = nil
                self.activeChatStreamDisposable?.dispose()
                self.activeChatStreamDisposable = nil
                self.setLoading(false)
            }
        })
    }

    private func setTyping(_ chat: AyuGramAssistantChat?) {
        self.typingChat = chat
        guard chat == nil || chat === AyuGramAssistantStore.shared.current else {
            return
        }
        if chat != nil {
            self.appearingRow = self.rowCount - 1
        }
        self.tableView.reloadData()
        self.tableView.layoutIfNeeded()
        self.scrollToBottom(animated: chat != nil)
    }

    private func stopWriting() {
        self.writingTimer?.invalidate()
        self.writingTimer = nil
        self.writingChat = nil
        self.writingFull = nil
        self.writingShown = 0
    }

    private func writingPrefix() -> NSAttributedString? {
        guard let full = self.writingFull else {
            return nil
        }
        let result = NSMutableAttributedString(attributedString: full.attributedSubstring(from: NSRange(location: 0, length: min(self.writingShown, full.length))))
        if self.writingShown < full.length {
            result.append(NSAttributedString(string: " ●", attributes: [.font: UIFont.systemFont(ofSize: 11.0), .foregroundColor: self.presentationData.theme.list.itemAccentColor]))
        }
        return result
    }

    private func startWriting(text: String, chat: AyuGramAssistantChat) {
        self.stopWriting()
        let full = ayuGramAssistantFormatted(text, color: self.presentationData.theme.list.itemPrimaryTextColor)
        guard full.length > 0, chat === AyuGramAssistantStore.shared.current, !UIAccessibility.isReduceMotionEnabled else {
            return
        }
        self.writingChat = chat
        self.writingRow = chat.messages.count - 1
        self.writingFull = full
        self.writingShown = 0
        let step = max(2, full.length / 110)
        let timer = Foundation.Timer(timeInterval: 1.0 / 40.0, repeats: true, block: { [weak self] _ in
            self?.writeStep(step)
        })
        self.writingTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func writeStep(_ step: Int) {
        guard let full = self.writingFull, self.writingChat === AyuGramAssistantStore.shared.current else {
            self.stopWriting()
            return
        }
        var next = min(full.length, self.writingShown + step)
        if next > 0 && next < full.length {
            next = NSMaxRange((full.string as NSString).rangeOfComposedCharacterSequence(at: next - 1))
        }
        self.writingShown = next
        let indexPath = IndexPath(row: self.writingRow, section: 0)
        let finished = next >= full.length
        let nearBottom = self.tableView.contentOffset.y + self.tableView.bounds.height >= self.tableView.contentSize.height - 80.0
        if let cell = self.tableView.cellForRow(at: indexPath) as? AyuGramAssistantCell, let prefix = self.writingPrefix() {
            cell.setWriting(prefix)
        }
        UIView.performWithoutAnimation {
            self.tableView.beginUpdates()
            self.tableView.endUpdates()
        }
        if nearBottom && self.tableView.numberOfRows(inSection: 0) > indexPath.row {
            self.tableView.scrollToRow(at: indexPath, at: .bottom, animated: false)
        }
        if finished {
            self.stopWriting()
        }
    }

    private func setAttachment(_ value: (UIImage, String)?) {
        self.attachment = value
        self.preview.image = value?.0
        self.preview.isHidden = value == nil
        self.removeButton.isHidden = value == nil
        self.relayout()
    }

    private func append(_ message: AyuGramAssistantMessage) {
        self.append(message, to: AyuGramAssistantStore.shared.current)
    }

    private func append(_ message: AyuGramAssistantMessage, to chat: AyuGramAssistantChat) {
        AyuGramAssistantStore.shared.append(message, to: chat)
        self.drawer.reload()
        guard chat === AyuGramAssistantStore.shared.current else {
            return
        }
        if !self.emptyView.isHidden {
            self.emptyView.isHidden = true
        }
        self.appearingRow = chat.messages.count - 1
        if !message.outgoing && !message.failed {
            self.appearingRow = nil
            self.startWriting(text: message.text, chat: chat)
        }
        self.tableView.reloadData()
        self.tableView.layoutIfNeeded()
        self.scrollToBottom(animated: true)
        self.titleUpdated(self.currentTitle)
    }

    private func submit(text: String) {
        let attachment = self.attachment
        guard !self.loading, !text.isEmpty || attachment != nil else {
            return
        }
        self.field.text = ""
        self.setAttachment(nil)
        let chat = AyuGramAssistantStore.shared.current
        self.stopWriting()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        self.sendButton.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
        UIView.animate(withDuration: 0.4, delay: 0.0, usingSpringWithDamping: 0.5, initialSpringVelocity: 0.0, options: [], animations: {
            self.sendButton.transform = .identity
        }, completion: nil)
        if let target = self.targetChatPeer, attachment == nil, !text.isEmpty {
            self.append(AyuGramAssistantMessage(outgoing: true, text: text, failed: false, meta: "→ " + target.title), to: chat)
            let stream = ayuGramStreamAIReply(context: self.context, peerId: target.id, threadId: nil, replyTo: nil, prompt: text, system: nil)
            self.trackChatStream(stream)
            return
        }
        self.append(AyuGramAssistantMessage(outgoing: true, text: text, failed: false, image: attachment?.0, imagePayload: attachment?.1), to: chat)
        self.setLoading(true)
        let started = Date()
        if ayuGramWantsImage(text) {
            self.setTyping(chat)
            self.runImage(prompt: text, payload: attachment?.1, chat: chat, started: started)
            return
        }
        self.setTyping(chat)
        let recentPayload = attachment?.1 ?? chat.messages.suffix(4).last(where: { $0.outgoing && $0.imagePayload != nil })?.imagePayload
        ayuGramAssistantRequest(messages: chat.messages, locale: self.locale, completion: { [weak self] reply, failure, tokens in
            guard let self else {
                return
            }
            if let reply, let prompt = ayuGramAssistantImageRequest(reply) {
                self.runImage(prompt: prompt, payload: recentPayload, chat: chat, started: started)
                return
            }
            self.setLoading(false)
            self.typingChat = nil
            if reply != nil, let changed = ayuGramTakeModelChange() {
                self.showModelPill(changed)
            }
            if let reply {
                self.append(AyuGramAssistantMessage(outgoing: false, text: reply, failed: false, meta: ayuGramAssistantMeta(started: started, tokens: tokens, locale: self.locale)), to: chat)
            } else {
                self.append(AyuGramAssistantMessage(outgoing: false, text: failure ?? "", failed: true), to: chat)
            }
        })
    }

    private func runImage(prompt: String, payload: String?, chat: AyuGramAssistantChat, started: Date) {
        self.generatingImage = false
        self.canvasExpanded = false
        self.typingChat = chat
        Queue.mainQueue().after(0.35, { [weak self] in
            self?.beginCanvas(chat: chat)
        })
        ayuGramAssistantGenerateImage(prompt: prompt, imagePayload: payload, locale: self.locale, completion: { [weak self] image, caption, failure, tokens in
            guard let self else {
                return
            }
            self.generatingImage = false
            self.canvasExpanded = false
            self.setLoading(false)
            self.typingChat = nil
            if let image {
                self.append(AyuGramAssistantMessage(outgoing: false, text: caption ?? "", failed: false, image: image, meta: ayuGramAssistantMeta(started: started, tokens: tokens, locale: self.locale)), to: chat)
                if let changed = ayuGramTakeModelChange() {
                    self.showModelPill(changed)
                }
            } else {
                self.append(AyuGramAssistantMessage(outgoing: false, text: failure ?? "", failed: true), to: chat)
            }
        })
    }

    private func beginCanvas(chat: AyuGramAssistantChat) {
        guard self.loading, self.typingChat === chat, chat === AyuGramAssistantStore.shared.current, !self.generatingImage else {
            return
        }
        self.generatingImage = true
        let indexPath = IndexPath(row: self.rowCount - 1, section: 0)
        guard let cell = self.tableView.cellForRow(at: indexPath) as? AyuGramAssistantCell else {
            self.canvasExpanded = true
            self.tableView.reloadData()
            self.scrollToBottom(animated: true)
            return
        }
        cell.showGenerating(theme: self.presentationData.theme, expanded: false)
        cell.contentView.layoutIfNeeded()
        self.canvasExpanded = true
        UIView.animate(withDuration: 0.6, delay: 0.0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0.0, options: [.allowUserInteraction], animations: {
            cell.expandCanvas()
            self.tableView.beginUpdates()
            self.tableView.endUpdates()
        }, completion: { _ in
            self.scrollToBottom(animated: true)
        })
        self.scrollToBottom(animated: true)
    }

    private func showModelPill(_ model: String) {
        let theme = self.presentationData.theme
        self.modelPill.backgroundColor = theme.list.itemBlocksBackgroundColor.withAlphaComponent(0.96)
        self.modelPill.layer.borderWidth = 1.0
        self.modelPill.layer.borderColor = theme.list.itemAccentColor.withAlphaComponent(0.35).cgColor
        self.modelPillLabel.textColor = theme.list.itemPrimaryTextColor
        self.modelPillLabel.text = i18n("Ayu.AIModelChanged", self.locale, model)
        self.modelPill.isHidden = false
        self.relayout()
        self.modelPill.transform = CGAffineTransform(translationX: 0.0, y: 12.0)
        UIView.animate(withDuration: 0.35, delay: 0.0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.0, options: [.allowUserInteraction], animations: {
            self.modelPill.alpha = 1.0
            self.modelPill.transform = .identity
        })
        self.modelPillTimer?.invalidate()
        self.modelPillTimer = Foundation.Timer.scheduledTimer(withTimeInterval: 8.0, repeats: false, block: { [weak self] _ in
            self?.hideModelPill()
        })
    }

    private func hideModelPill() {
        self.modelPillTimer?.invalidate()
        self.modelPillTimer = nil
        UIView.animate(withDuration: 0.25, animations: {
            self.modelPill.alpha = 0.0
        }, completion: { _ in
            if self.modelPill.alpha == 0.0 {
                self.modelPill.isHidden = true
            }
        })
    }

    @objc private func modelPillPressed() {
        self.hideModelPill()
        if let url = URL(string: "ayugram://geminikey") {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }

    @objc private func ghostPetted() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        self.emptyGhost.hop()
    }

    @objc private func sendPressed() {
        self.submit(text: (self.field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @objc private func suggestionPressed(_ button: UIButton) {
        self.submit(text: i18n("Ayu.AISuggest\(button.tag + 1)", self.locale))
    }

    @objc private func removePressed() {
        self.setAttachment(nil)
    }

    @objc private func attachPressed() {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        self.view.endEditing(true)
        self.presentNative(picker)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true, completion: nil)
        guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
            return
        }
        let _ = provider.loadObject(ofClass: UIImage.self, completionHandler: { [weak self] object, _ in
            guard let image = object as? UIImage, let prepared = ayuGramAssistantPrepare(image: image) else {
                return
            }
            DispatchQueue.main.async {
                self?.setAttachment(prepared)
            }
        })
    }

    @objc private func micPressed() {
        if self.recorder != nil {
            self.finishRecording()
            return
        }
        guard !self.loading else {
            return
        }
        AVAudioSession.sharedInstance().requestRecordPermission({ [weak self] granted in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                if granted {
                    self.startRecording()
                } else {
                    self.append(AyuGramAssistantMessage(outgoing: false, text: i18n("Ayu.AIMicDenied", self.locale), failed: true))
                }
            }
        })
    }

    private func startRecording() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ayugram-assistant-" + UUID().uuidString + ".m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32000
        ]
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let recorder = try AVAudioRecorder(url: file, settings: settings)
            guard recorder.record(forDuration: 120.0) else {
                throw NSError(domain: "AyuGramAssistant", code: 1)
            }
            self.recorder = recorder
            self.recordingFile = file
            self.view.endEditing(true)
            self.updateRecordingAppearance()
        } catch {
            self.append(AyuGramAssistantMessage(outgoing: false, text: i18n("Ayu.AIError", self.locale), failed: true))
        }
    }

    private func finishRecording() {
        guard let recorder = self.recorder, let file = self.recordingFile else {
            return
        }
        recorder.stop()
        self.recorder = nil
        self.recordingFile = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        self.updateRecordingAppearance()
        self.setLoading(true)
        ayuGramAssistantTranscribe(file: file, locale: self.locale, completion: { [weak self] text, failure in
            try? FileManager.default.removeItem(at: file)
            guard let self else {
                return
            }
            self.setLoading(false)
            if let text {
                self.submit(text: text)
            } else {
                self.append(AyuGramAssistantMessage(outgoing: false, text: failure ?? "", failed: true))
            }
        })
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        self.sendPressed()
        return false
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return self.rowCount
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "message", for: indexPath)
        if let cell = cell as? AyuGramAssistantCell {
            if indexPath.row < ayuGramAssistantMessages.count {
                cell.update(message: ayuGramAssistantMessages[indexPath.row], theme: self.presentationData.theme)
                if self.writingChat === AyuGramAssistantStore.shared.current, indexPath.row == self.writingRow, let prefix = self.writingPrefix() {
                    cell.setWriting(prefix)
                }
            } else {
                cell.update(message: AyuGramAssistantMessage(outgoing: false, text: "", failed: false), theme: self.presentationData.theme)
                if self.generatingImage {
                    cell.showGenerating(theme: self.presentationData.theme, expanded: self.canvasExpanded)
                } else {
                    cell.showTyping(theme: self.presentationData.theme)
                }
            }
        }
        return cell
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if self.appearingRow == indexPath.row, let cell = cell as? AyuGramAssistantCell {
            self.appearingRow = nil
            cell.animateAppearance()
        }
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPath.row < ayuGramAssistantMessages.count else {
            return nil
        }
        let message = ayuGramAssistantMessages[indexPath.row]
        let text = message.text
        let picture = message.image
        if text.isEmpty && picture == nil {
            return nil
        }
        let title = i18n("Ayu.AICopy", self.locale)
        let saveTitle = i18n("Ayu.AISaveImage", self.locale)
        let copyImageTitle = i18n("Ayu.AICopyImage", self.locale)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil, actionProvider: { _ in
            var actions: [UIAction] = []
            if let picture {
                actions.append(UIAction(title: saveTitle, image: UIImage(systemName: "square.and.arrow.down"), handler: { _ in
                    UIImageWriteToSavedPhotosAlbum(picture, nil, nil, nil)
                }))
                actions.append(UIAction(title: copyImageTitle, image: UIImage(systemName: "photo.on.rectangle"), handler: { _ in
                    UIPasteboard.general.image = picture
                }))
            }
            if !text.isEmpty {
                actions.append(UIAction(title: title, image: UIImage(systemName: "doc.on.doc"), handler: { _ in
                    UIPasteboard.general.string = text
                }))
                if !message.outgoing && !message.failed {
                    let sendToChatTitle = i18n("Ayu.AISendToChat", self.locale)
                    actions.append(UIAction(title: sendToChatTitle, image: UIImage(systemName: "paperplane"), handler: { [weak self] _ in
                        guard let self else {
                            return
                        }
                        self.openPeerPicker(completion: { [weak self] peerId, _ in
                            guard let self else {
                                return
                            }
                            let stream = ayuGramStreamTextToChat(context: self.context, peerId: peerId, threadId: nil, replyTo: nil, text: text)
                            self.trackChatStream(stream)
                        })
                    }))
                }
            }
            return UIMenu(title: "", children: actions)
        })
    }
}

private final class AyuGramAssistantController: ViewController {
    private let context: AccountContext
    private var presentationData: PresentationData
    private var presentationDataDisposable: Disposable?

    private var node: AyuGramAssistantNode {
        return self.displayNode as! AyuGramAssistantNode
    }

    init(context: AccountContext) {
        self.context = context
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        self.presentationData = presentationData

        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: presentationData))

        let locale = presentationData.strings.baseLanguageCode
        self.statusBar.statusBarStyle = presentationData.theme.rootController.statusBarStyle.style
        self.title = i18n("Ayu.Assistant", locale)
        self.navigationItem.backBarButtonItem = UIBarButtonItem(title: presentationData.strings.Common_Back, style: .plain, target: nil, action: nil)
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(image: ayuGramAssistantIcon("sidebar.left", color: presentationData.theme.rootController.navigationBar.accentTextColor), style: .plain, target: self, action: #selector(self.chatsPressed))

        self.presentationDataDisposable = (context.sharedContext.presentationData
        |> deliverOnMainQueue).start(next: { [weak self] presentationData in
            guard let self else {
                return
            }
            let previousTheme = self.presentationData.theme
            self.presentationData = presentationData
            if previousTheme !== presentationData.theme {
                self.statusBar.statusBarStyle = presentationData.theme.rootController.statusBarStyle.style
                self.navigationBar?.updatePresentationData(NavigationBarPresentationData(presentationData: presentationData), transition: .immediate)
                self.navigationItem.rightBarButtonItem = UIBarButtonItem(image: ayuGramAssistantIcon("sidebar.left", color: presentationData.theme.rootController.navigationBar.accentTextColor), style: .plain, target: self, action: #selector(self.chatsPressed))
                if self.isNodeLoaded {
                    self.node.updatePresentationData(presentationData)
                }
            }
        })
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.presentationDataDisposable?.dispose()
    }

    @objc private func chatsPressed() {
        if self.isNodeLoaded {
            self.node.toggleChats()
        }
    }

    override func loadDisplayNode() {
        let context = self.context
        self.displayNode = AyuGramAssistantNode(context: context, presentationData: self.presentationData, presentController: { [weak self] controller in
            self?.present(controller, in: .window(.root))
        }, pushController: { [weak self] controller in
            (self?.navigationController as? NavigationController)?.pushViewController(controller)
        }, presentNative: { controller in
            context.sharedContext.mainWindow?.presentNative(controller)
        }, titleUpdated: { [weak self] title in
            guard let self else {
                return
            }
            self.title = title ?? i18n("Ayu.Assistant", self.presentationData.strings.baseLanguageCode)
        })
        self.displayNodeDidLoad()
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)

        self.node.containerLayoutUpdated(layout, navigationHeight: self.navigationLayout(layout: layout).navigationFrame.maxY, transition: transition)
        self.intro?.frame = self.view.bounds
    }

    private var intro: AyuGramGhostIntroView?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)

        guard !ayuGramAssistantIntroShown, !UIAccessibility.isReduceMotionEnabled else {
            return
        }
        ayuGramAssistantIntroShown = true
        let locale = self.presentationData.strings.baseLanguageCode
        let intro = AyuGramGhostIntroView(accent: self.presentationData.theme.list.itemAccentColor, word: "ayugram ai", tagline: i18n("Ayu.AIIntroTagline", locale), steps: [i18n("Ayu.AIIntro1", locale), i18n("Ayu.AIIntro2", locale), i18n("Ayu.AIIntro3", locale), i18n("Ayu.AIIntro4", locale)], completion: { [weak self] in
            self?.intro = nil
        })
        intro.frame = self.view.bounds
        self.view.addSubview(intro)
        self.intro = intro
        intro.play()
    }
}

private var ayuGramAssistantIntroShown = false

public func ayuGramAssistantController(context: AccountContext) -> ViewController {
    return AyuGramAssistantController(context: context)
}
