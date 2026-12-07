import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import TelegramPresentationData
import UndoUI
import SGSimpleSettings
import SGStrings

public enum AyuGramAIStreamStatus: Equatable {
    case generating
    case finished
    case failed(String)
}

public final class AyuGramAIStream {
    private let statusPromise = ValuePromise<AyuGramAIStreamStatus>(.generating, ignoreRepeated: true)
    private let lock = NSLock()
    private var cancelled = false
    private var onCancel: (() -> Void)?

    public var status: Signal<AyuGramAIStreamStatus, NoError> {
        return self.statusPromise.get()
    }

    init() {
    }

    func bindCancel(_ handler: @escaping () -> Void) {
        self.lock.lock()
        let alreadyCancelled = self.cancelled
        self.onCancel = handler
        self.lock.unlock()
        if alreadyCancelled {
            handler()
        }
    }

    func update(_ value: AyuGramAIStreamStatus) {
        self.statusPromise.set(value)
    }

    public func cancel() {
        self.lock.lock()
        if self.cancelled {
            self.lock.unlock()
            return
        }
        self.cancelled = true
        let handler = self.onCancel
        self.onCancel = nil
        self.lock.unlock()
        handler?()
    }
}

private struct AyuParsedMarkdown {
    let text: String
    let entities: [MessageTextEntity]
}

private func ayuUTF16Length(_ string: String) -> Int {
    return string.utf16.count
}

private func ayuParseMarkdownToTelegram(_ input: String) -> AyuParsedMarkdown {
    var result = ""
    var entities: [MessageTextEntity] = []
    let chars = Array(input)
    let count = chars.count
    var index = 0

    func matchPrefix(_ token: [Character], at pos: Int) -> Bool {
        if pos + token.count > count {
            return false
        }
        for offset in 0 ..< token.count {
            if chars[pos + offset] != token[offset] {
                return false
            }
        }
        return true
    }

    func findToken(_ token: [Character], from start: Int) -> Int? {
        var pos = start
        while pos + token.count <= count {
            if matchPrefix(token, at: pos) {
                return pos
            }
            pos += 1
        }
        return nil
    }

    let tripleTick: [Character] = ["`", "`", "`"]
    let doubleStar: [Character] = ["*", "*"]
    let doubleTilde: [Character] = ["~", "~"]
    let singleTick: [Character] = ["`"]
    let singleStar: [Character] = ["*"]

    while index < count {
        if matchPrefix(tripleTick, at: index) {
            var bodyStart = index + 3
            var language = ""
            while bodyStart < count && chars[bodyStart] != "\n" {
                language.append(chars[bodyStart])
                bodyStart += 1
            }
            if bodyStart < count && chars[bodyStart] == "\n" {
                bodyStart += 1
            }
            if let close = findToken(tripleTick, from: bodyStart) {
                let code = String(chars[bodyStart ..< close])
                let startOffset = ayuUTF16Length(result)
                result.append(code)
                let endOffset = ayuUTF16Length(result)
                if endOffset > startOffset {
                    entities.append(MessageTextEntity(range: startOffset ..< endOffset, type: .Pre(language: language.trimmingCharacters(in: .whitespacesAndNewlines))))
                }
                index = close + 3
                continue
            }
        }
        if matchPrefix(singleTick, at: index), let close = findToken(singleTick, from: index + 1), close > index + 1 {
            let code = String(chars[(index + 1) ..< close])
            let startOffset = ayuUTF16Length(result)
            result.append(code)
            let endOffset = ayuUTF16Length(result)
            if endOffset > startOffset {
                entities.append(MessageTextEntity(range: startOffset ..< endOffset, type: .Code))
            }
            index = close + 1
            continue
        }
        if matchPrefix(doubleStar, at: index), let close = findToken(doubleStar, from: index + 2), close > index + 2 {
            let inner = String(chars[(index + 2) ..< close])
            let startOffset = ayuUTF16Length(result)
            result.append(inner)
            let endOffset = ayuUTF16Length(result)
            if endOffset > startOffset {
                entities.append(MessageTextEntity(range: startOffset ..< endOffset, type: .Bold))
            }
            index = close + 2
            continue
        }
        if matchPrefix(doubleTilde, at: index), let close = findToken(doubleTilde, from: index + 2), close > index + 2 {
            let inner = String(chars[(index + 2) ..< close])
            let startOffset = ayuUTF16Length(result)
            result.append(inner)
            let endOffset = ayuUTF16Length(result)
            if endOffset > startOffset {
                entities.append(MessageTextEntity(range: startOffset ..< endOffset, type: .Strikethrough))
            }
            index = close + 2
            continue
        }
        if matchPrefix(singleStar, at: index), !matchPrefix(doubleStar, at: index), let close = findToken(singleStar, from: index + 1), close > index + 1 {
            let inner = String(chars[(index + 1) ..< close])
            if !inner.contains("\n") {
                let startOffset = ayuUTF16Length(result)
                result.append(inner)
                let endOffset = ayuUTF16Length(result)
                if endOffset > startOffset {
                    entities.append(MessageTextEntity(range: startOffset ..< endOffset, type: .Italic))
                }
                index = close + 1
                continue
            }
        }
        if chars[index] == "[" {
            if let closeBracket = findToken(["]"], from: index + 1), closeBracket + 1 < count, chars[closeBracket + 1] == "(", let closeParen = findToken([")"], from: closeBracket + 2) {
                let label = String(chars[(index + 1) ..< closeBracket])
                let url = String(chars[(closeBracket + 2) ..< closeParen]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !label.isEmpty && (url.hasPrefix("http://") || url.hasPrefix("https://") || url.hasPrefix("tg://") || url.hasPrefix("ayugram://")) {
                    let startOffset = ayuUTF16Length(result)
                    result.append(label)
                    let endOffset = ayuUTF16Length(result)
                    if endOffset > startOffset {
                        entities.append(MessageTextEntity(range: startOffset ..< endOffset, type: .TextUrl(url: url)))
                    }
                    index = closeParen + 1
                    continue
                }
            }
        }
        result.append(chars[index])
        index += 1
    }

    return AyuParsedMarkdown(text: result, entities: entities)
}

private func ayuTrimToWordBoundary(_ text: String, limit: Int) -> String {
    if text.count <= limit {
        return text
    }
    let prefix = String(text.prefix(limit))
    if let space = prefix.lastIndex(where: { $0.isWhitespace }) {
        let candidate = String(prefix[..<space]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !candidate.isEmpty {
            return candidate
        }
    }
    return prefix
}

private func ayuSplitForTelegram(_ text: String, maxLength: Int = 4000) -> [String] {
    var remaining = text
    var chunks: [String] = []
    while !remaining.isEmpty {
        if remaining.count <= maxLength {
            chunks.append(remaining)
            break
        }
        let slice = String(remaining.prefix(maxLength))
        let cutIndex: String.Index
        if let newline = slice.lastIndex(of: "\n"), slice.distance(from: slice.startIndex, to: newline) > maxLength / 2 {
            cutIndex = newline
        } else if let space = slice.lastIndex(where: { $0.isWhitespace }), slice.distance(from: slice.startIndex, to: space) > maxLength / 2 {
            cutIndex = space
        } else {
            cutIndex = slice.endIndex
        }
        let part = String(slice[..<cutIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !part.isEmpty {
            chunks.append(part)
        }
        let advanceCount = slice.distance(from: slice.startIndex, to: cutIndex)
        remaining = String(remaining.dropFirst(max(1, advanceCount))).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return chunks
}

private func ayuParseFloodWaitSeconds(_ errorText: String) -> TimeInterval? {
    let upper = errorText.uppercased()
    guard let range = upper.range(of: "FLOOD_WAIT_") else {
        return nil
    }
    let tail = upper[range.upperBound...]
    let digits = tail.prefix(while: { $0.isNumber })
    if let seconds = Double(digits), seconds > 0.0 {
        return min(seconds, 60.0)
    }
    return nil
}

private func ayuShowStreamToast(context: AccountContext, text: String) {
    DispatchQueue.main.async {
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        context.sharedContext.mainWindow?.present(UndoOverlayController(presentationData: presentationData, content: .info(title: nil, text: text, timeout: nil, customUndoText: nil), elevatedLayout: false, action: { _ in return true }), on: .root)
    }
}

private func ayuGramEditDone(_ signal: Signal<RequestEditMessageResult, RequestEditMessageError>) -> Signal<Bool, RequestEditMessageError> {
    return signal
    |> mapToSignal { result -> Signal<Bool, RequestEditMessageError> in
        switch result {
        case .progress:
            return .complete()
        case let .done(value):
            return .single(value)
        }
    }
    |> take(1)
}

private final class AyuGramChatStreamSession {
    private static var active: [ObjectIdentifier: AyuGramChatStreamSession] = [:]

    private let context: AccountContext
    private let peerId: EnginePeer.Id
    private let threadId: Int64?
    private let replyTo: EngineMessage.Id?
    private let handle: AyuGramAIStream
    private let locale: String

    private var cancelGeneration: (() -> Void)?
    private var simulatedTimer: Foundation.Timer?
    private var flushTimer: Foundation.Timer?
    private var typingTimer: Foundation.Timer?
    private var sendDisposable = MetaDisposable()
    private var resolveDisposable = MetaDisposable()
    private var editDisposable = MetaDisposable()

    private var accumulatedText = ""
    private var committedPrefixLength = 0
    private var lastSentChunkText = ""
    private var currentCloudMessageId: EngineMessage.Id?
    private var currentLocalMessageId: EngineMessage.Id?
    private var isSendingInitial = false
    private var isEditing = false
    private var lastEditTime: CFTimeInterval = 0.0
    private var floodWaitUntil: CFTimeInterval = 0.0
    private var finished = false
    private var cancelled = false
    private var generationCompleted = false
    private var registryToken: Int = 0

    init(context: AccountContext, peerId: EnginePeer.Id, threadId: Int64?, replyTo: EngineMessage.Id?, handle: AyuGramAIStream) {
        self.context = context
        self.peerId = peerId
        self.threadId = threadId
        self.replyTo = replyTo
        self.handle = handle
        self.locale = context.sharedContext.currentPresentationData.with { $0.strings.baseLanguageCode }
    }

    deinit {
        self.cleanupTimers()
        self.sendDisposable.dispose()
        self.resolveDisposable.dispose()
        self.editDisposable.dispose()
    }

    private func cleanupTimers() {
        self.simulatedTimer?.invalidate()
        self.simulatedTimer = nil
        self.flushTimer?.invalidate()
        self.flushTimer = nil
        self.typingTimer?.invalidate()
        self.typingTimer = nil
    }

    private func setTyping(_ active: Bool) {
        if AyuGramSettings.shared.snapshot.suppressTyping {
            return
        }
        let space = PeerActivitySpace(peerId: self.peerId, category: .global)
        self.context.account.updateLocalInputActivity(peerId: space, activity: .typingText, isPresent: active)
    }

    private func startTypingLoop() {
        self.setTyping(true)
        self.typingTimer?.invalidate()
        self.typingTimer = Foundation.Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true, block: { [weak self] _ in
            guard let self, !self.finished else {
                return
            }
            self.setTyping(true)
        })
    }

    func startWithPrompt(_ prompt: String, system: String?) {
        DispatchQueue.main.async {
            self.registerSelf()
            self.startTypingLoop()
            self.sendInitialPlaceholder()
            self.cancelGeneration = ayuGramAssistantStreamCompletion(
                prompt: prompt,
                system: system,
                locale: self.locale,
                onDelta: { [weak self] delta in
                    self?.appendDelta(delta)
                },
                onComplete: { [weak self] fullText, failure in
                    self?.handleGenerationFinished(fullText: fullText, failure: failure)
                }
            )
        }
    }

    func startWithStaticText(_ text: String) {
        DispatchQueue.main.async {
            self.registerSelf()
            self.startTypingLoop()
            self.sendInitialPlaceholder()
            let words = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == " " }).map(String.init)
            var index = 0
            let burst = AyuGramAIStreamSettings.wordsPerBurst
            let interval = AyuGramAIStreamSettings.simulatedStepInterval
            self.simulatedTimer = Foundation.Timer.scheduledTimer(withTimeInterval: interval, repeats: true, block: { [weak self] timer in
                guard let self, !self.finished else {
                    timer.invalidate()
                    return
                }
                let nextEnd = min(words.count, index + burst)
                let slice = words[index ..< nextEnd].joined(separator: " ")
                let prefix = index == 0 ? "" : " "
                index = nextEnd
                self.appendDelta(prefix + slice)
                if index >= words.count {
                    timer.invalidate()
                    self.simulatedTimer = nil
                    self.handleGenerationFinished(fullText: text, failure: nil)
                }
            })
        }
    }

    private func registerSelf() {
        let cancelAction: () -> Void = { [weak self] in
            self?.stopByUser()
        }
        AyuGramChatStreamSession.active[ObjectIdentifier(self)] = self
        self.handle.bindCancel(cancelAction)
        self.registryToken = AyuGramAIStreamRegistry.shared.register(peerId: self.peerId.toInt64(), cancel: cancelAction)
    }

    private func stopByUser() {
        DispatchQueue.main.async {
            if self.finished {
                return
            }
            self.cancelled = true
            self.cancelGeneration?()
            self.cancelGeneration = nil
            self.simulatedTimer?.invalidate()
            self.simulatedTimer = nil
            self.generationCompleted = true
            self.finalizeStream()
        }
    }

    private func appendDelta(_ delta: String) {
        DispatchQueue.main.async {
            if self.finished || delta.isEmpty {
                return
            }
            self.accumulatedText.append(delta)
            self.scheduleFlush()
        }
    }

    private func handleGenerationFinished(fullText: String?, failure: String?) {
        DispatchQueue.main.async {
            if self.finished {
                return
            }
            self.cancelGeneration = nil
            if let fullText, !fullText.isEmpty, self.accumulatedText.isEmpty {
                self.accumulatedText = fullText
            }
            if let failure, self.accumulatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.failStream(reason: failure)
                return
            }
            self.generationCompleted = true
            self.finalizeStream()
        }
    }

    private func sendInitialPlaceholder() {
        if self.isSendingInitial || self.currentLocalMessageId != nil || self.currentCloudMessageId != nil {
            return
        }
        self.isSendingInitial = true
        let initialText = "…"
        var replySubject: EngineMessageReplySubject?
        if let replyTo = self.replyTo {
            replySubject = EngineMessageReplySubject(messageId: replyTo, quote: nil, innerSubject: nil)
        }
        let message: EnqueueMessage = .message(
            text: initialText,
            attributes: [],
            inlineStickers: [:],
            mediaReference: nil,
            threadId: self.threadId,
            replyToMessageId: replySubject,
            replyToStoryId: nil,
            localGroupingKey: nil,
            correlationId: nil,
            bubbleUpEmojiOrStickersets: []
        )
        self.sendDisposable.set((enqueueMessages(account: self.context.account, peerId: self.peerId, messages: [message])
        |> deliverOnMainQueue).startStrict(next: { [weak self] ids in
            guard let self else {
                return
            }
            self.isSendingInitial = false
            guard let localId = ids.first ?? nil else {
                self.failStream(reason: i18n("Ayu.AIError", self.locale))
                return
            }
            self.currentLocalMessageId = localId
            self.lastSentChunkText = initialText
            self.watchForCloudId(localId: localId)
        }))
    }

    private func watchForCloudId(localId: EngineMessage.Id) {
        if localId.namespace == Namespaces.Message.Cloud {
            self.currentCloudMessageId = localId
            self.scheduleFlush()
            return
        }
        let account = self.context.account
        let peerId = self.peerId
        let poll = Signal<EngineMessage.Id?, NoError> { subscriber in
            let disposable = MetaDisposable()
            let stopped = Atomic<Bool>(value: false)
            func check() {
                disposable.set((account.postbox.transaction { transaction -> EngineMessage.Id? in
                    if let local = transaction.getMessage(localId) {
                        if local.id.namespace == Namespaces.Message.Cloud {
                            return local.id
                        }
                        return nil
                    }
                    var found: EngineMessage.Id?
                    transaction.scanTopMessages(peerId: peerId, namespace: Namespaces.Message.Cloud, limit: 6, { message in
                        if !message.flags.contains(.Incoming) && message.text == "…" {
                            found = message.id
                            return false
                        }
                        return true
                    })
                    return found
                }
                |> deliverOnMainQueue).startStrict(next: { found in
                    if let found {
                        subscriber.putNext(found)
                        subscriber.putCompletion()
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: {
                            if !stopped.with({ $0 }) {
                                check()
                            }
                        })
                    }
                }))
            }
            check()
            return ActionDisposable {
                let _ = stopped.swap(true)
                disposable.dispose()
            }
        }
        self.resolveDisposable.set((poll |> deliverOnMainQueue).startStrict(next: { [weak self] cloudId in
            guard let self, let cloudId else {
                return
            }
            self.currentCloudMessageId = cloudId
            if self.generationCompleted {
                self.finalizeStream()
            } else {
                self.scheduleFlush()
            }
        }))
    }

    private func scheduleFlush() {
        if self.finished || self.isEditing || self.currentCloudMessageId == nil {
            return
        }
        let now = CACurrentMediaTime()
        let editInterval: CFTimeInterval = self.peerId.namespace == Namespaces.Peer.CloudUser ? 1.2 : 2.5
        let waitUntil = max(self.lastEditTime + editInterval, self.floodWaitUntil)
        let delay = max(0.0, waitUntil - now)
        self.flushTimer?.invalidate()
        self.flushTimer = Foundation.Timer.scheduledTimer(withTimeInterval: delay, repeats: false, block: { [weak self] _ in
            self?.performStreamingEdit()
        })
    }

    private func performStreamingEdit() {
        guard !self.finished, !self.isEditing, let messageId = self.currentCloudMessageId else {
            return
        }
        let full = self.accumulatedText
        if full.count <= self.committedPrefixLength {
            return
        }
        let activeSlice = String(full.dropFirst(self.committedPrefixLength))
        if activeSlice.count > 4000 {
            let cut = ayuTrimToWordBoundary(activeSlice, limit: 3950)
            self.commitOverflowChunk(messageId: messageId, chunkText: cut)
            return
        }
        let visible = ayuTrimToWordBoundary(activeSlice, limit: activeSlice.count)
        let displayText = visible.isEmpty ? "…" : (visible + " …")
        if displayText == self.lastSentChunkText {
            return
        }
        self.isEditing = true
        self.lastEditTime = CACurrentMediaTime()
        self.editDisposable.set((ayuGramEditDone(self.context.engine.messages.requestEditMessage(
            messageId: messageId,
            text: displayText,
            media: .keep,
            entities: nil,
            richText: nil,
            inlineStickers: [:]
        ))
        |> deliverOnMainQueue).startStrict(next: { [weak self] _ in
            guard let self else {
                return
            }
            self.isEditing = false
            self.lastSentChunkText = displayText
            if self.generationCompleted {
                self.finalizeStream()
            } else {
                self.scheduleFlush()
            }
        }, error: { [weak self] error in
            guard let self else {
                return
            }
            self.isEditing = false
            if let wait = ayuParseFloodWaitSeconds(String(describing: error)) {
                self.floodWaitUntil = CACurrentMediaTime() + wait + 1.0
            } else {
                self.floodWaitUntil = CACurrentMediaTime() + 1.5
            }
            if self.generationCompleted {
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0.5, self.floodWaitUntil - CACurrentMediaTime()), execute: { [weak self] in
                    self?.finalizeStream()
                })
            } else {
                self.scheduleFlush()
            }
        }))
    }

    private func commitOverflowChunk(messageId: EngineMessage.Id, chunkText: String) {
        let parsed = ayuParseMarkdownToTelegram(chunkText)
        let entities = parsed.entities.isEmpty ? nil : TextEntitiesMessageAttribute(entities: parsed.entities)
        self.isEditing = true
        self.lastEditTime = CACurrentMediaTime()
        self.editDisposable.set((ayuGramEditDone(self.context.engine.messages.requestEditMessage(
            messageId: messageId,
            text: parsed.text,
            media: .keep,
            entities: entities,
            richText: nil,
            inlineStickers: [:]
        ))
        |> deliverOnMainQueue).startStrict(next: { [weak self] _ in
            guard let self else {
                return
            }
            self.isEditing = false
            self.committedPrefixLength += chunkText.count
            self.currentCloudMessageId = nil
            self.currentLocalMessageId = nil
            self.lastSentChunkText = ""
            self.sendInitialPlaceholder()
        }, error: { [weak self] error in
            guard let self else {
                return
            }
            self.isEditing = false
            if let wait = ayuParseFloodWaitSeconds(String(describing: error)) {
                self.floodWaitUntil = CACurrentMediaTime() + wait + 1.0
            } else {
                self.floodWaitUntil = CACurrentMediaTime() + 1.5
            }
            self.scheduleFlush()
        }))
    }

    private func finalizeStream() {
        if self.finished {
            return
        }
        guard let messageId = self.currentCloudMessageId else {
            if self.currentLocalMessageId == nil && !self.isSendingInitial {
                self.finishCleanly()
            }
            return
        }
        if self.isEditing {
            return
        }
        let now = CACurrentMediaTime()
        if self.floodWaitUntil > now {
            DispatchQueue.main.asyncAfter(deadline: .now() + (self.floodWaitUntil - now), execute: { [weak self] in
                self?.finalizeStream()
            })
            return
        }

        let remainingRaw = String(self.accumulatedText.dropFirst(min(self.committedPrefixLength, self.accumulatedText.count))).trimmingCharacters(in: .whitespacesAndNewlines)
        if remainingRaw.isEmpty {
            if self.committedPrefixLength == 0 {
                let _ = self.context.engine.messages.deleteMessagesInteractively(messageIds: [messageId], type: .forEveryone).startStandalone()
            }
            self.finishCleanly()
            return
        }

        let withSignature = AyuGramAIStreamSettings.signatureEnabled ? (remainingRaw + "\n\n✨ AyuGram AI") : remainingRaw
        let parts = ayuSplitForTelegram(withSignature, maxLength: 4000)
        guard let firstPart = parts.first else {
            self.finishCleanly()
            return
        }
        let parsedFirst = ayuParseMarkdownToTelegram(firstPart)
        let firstEntities = parsedFirst.entities.isEmpty ? nil : TextEntitiesMessageAttribute(entities: parsedFirst.entities)
        let extraParts = Array(parts.dropFirst())

        self.isEditing = true
        self.editDisposable.set((ayuGramEditDone(self.context.engine.messages.requestEditMessage(
            messageId: messageId,
            text: parsedFirst.text,
            media: .keep,
            entities: firstEntities,
            richText: nil,
            inlineStickers: [:]
        ))
        |> deliverOnMainQueue).startStrict(next: { [weak self] _ in
            guard let self else {
                return
            }
            self.isEditing = false
            if !extraParts.isEmpty {
                var followups: [EnqueueMessage] = []
                for part in extraParts {
                    let parsed = ayuParseMarkdownToTelegram(part)
                    var attrs: [MessageAttribute] = []
                    if !parsed.entities.isEmpty {
                        attrs.append(TextEntitiesMessageAttribute(entities: parsed.entities))
                    }
                    followups.append(.message(
                        text: parsed.text,
                        attributes: attrs,
                        inlineStickers: [:],
                        mediaReference: nil,
                        threadId: self.threadId,
                        replyToMessageId: nil,
                        replyToStoryId: nil,
                        localGroupingKey: nil,
                        correlationId: nil,
                        bubbleUpEmojiOrStickersets: []
                    ))
                }
                let _ = enqueueMessages(account: self.context.account, peerId: self.peerId, messages: followups).startStandalone()
            }
            self.finishCleanly()
        }, error: { [weak self] error in
            guard let self else {
                return
            }
            self.isEditing = false
            if let wait = ayuParseFloodWaitSeconds(String(describing: error)) {
                self.floodWaitUntil = CACurrentMediaTime() + wait + 1.0
                DispatchQueue.main.asyncAfter(deadline: .now() + wait + 1.0, execute: { [weak self] in
                    self?.finalizeStream()
                })
                return
            }
            self.finishCleanly()
        }))
    }

    private func finishCleanly() {
        if self.finished {
            return
        }
        self.finished = true
        self.cleanupTimers()
        self.setTyping(false)
        AyuGramAIStreamRegistry.shared.unregister(peerId: self.peerId.toInt64(), token: self.registryToken)
        self.releaseSelf()
        self.handle.update(.finished)
    }

    private func releaseSelf() {
        let identifier = ObjectIdentifier(self)
        DispatchQueue.main.async {
            AyuGramChatStreamSession.active.removeValue(forKey: identifier)
        }
    }

    private func failStream(reason: String) {
        if self.finished {
            return
        }
        self.finished = true
        self.cleanupTimers()
        self.setTyping(false)
        AyuGramAIStreamRegistry.shared.unregister(peerId: self.peerId.toInt64(), token: self.registryToken)
        self.releaseSelf()
        if let cloudId = self.currentCloudMessageId, self.committedPrefixLength == 0 {
            let _ = self.context.engine.messages.deleteMessagesInteractively(messageIds: [cloudId], type: .forEveryone).startStandalone()
        } else if let localId = self.currentLocalMessageId, self.committedPrefixLength == 0 {
            let _ = self.context.engine.messages.deleteMessagesInteractively(messageIds: [localId], type: .forEveryone).startStandalone()
        }
        ayuShowStreamToast(context: self.context, text: reason)
        self.handle.update(.failed(reason))
    }
}

public func ayuGramStreamAIReply(
    context: AccountContext,
    peerId: EnginePeer.Id,
    threadId: Int64?,
    replyTo: EngineMessage.Id?,
    prompt: String,
    system: String?
) -> AyuGramAIStream {
    let handle = AyuGramAIStream()
    let session = AyuGramChatStreamSession(context: context, peerId: peerId, threadId: threadId, replyTo: replyTo, handle: handle)
    session.startWithPrompt(prompt, system: system)
    return handle
}

public func ayuGramStreamTextToChat(
    context: AccountContext,
    peerId: EnginePeer.Id,
    threadId: Int64?,
    replyTo: EngineMessage.Id?,
    text: String
) -> AyuGramAIStream {
    let handle = AyuGramAIStream()
    let session = AyuGramChatStreamSession(context: context, peerId: peerId, threadId: threadId, replyTo: replyTo, handle: handle)
    session.startWithStaticText(text)
    return handle
}

private struct AyuParsedAICommand {
    let prompt: String
    let includeHistory: Bool
}

private let ayuBuiltinAICommandPrefixes: [String] = [".ai", ".ии", ".ші", ".шi", ".ia", ".ki", ".фш"]

private func ayuParseAICommand(_ text: String, hasReply: Bool) -> AyuParsedAICommand? {
    guard AyuGramAIStreamSettings.chatCommandEnabled else {
        return nil
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var prefixes: [String] = []
    let custom = AyuGramAIStreamSettings.chatCommandPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
    if !custom.isEmpty {
        prefixes.append(custom)
    }
    for item in ayuBuiltinAICommandPrefixes where !prefixes.contains(where: { $0.lowercased() == item }) {
        prefixes.append(item)
    }
    prefixes.sort(by: { $0.count > $1.count })
    for prefix in prefixes {
        if let parsed = ayuParseAICommand(trimmed, prefix: prefix, hasReply: hasReply) {
            return parsed
        }
    }
    return nil
}

private func ayuParseAICommand(_ trimmed: String, prefix: String, hasReply: Bool) -> AyuParsedAICommand? {
    let lowerTrimmed = trimmed.lowercased()
    let lowerPrefix = prefix.lowercased()
    if lowerTrimmed.hasPrefix(lowerPrefix + "+") {
        let rest = String(trimmed.dropFirst(prefix.count + 1))
        if rest.isEmpty {
            return AyuParsedAICommand(prompt: "", includeHistory: true)
        }
        guard rest.first?.isWhitespace == true else {
            return nil
        }
        return AyuParsedAICommand(prompt: rest.trimmingCharacters(in: .whitespacesAndNewlines), includeHistory: true)
    }
    if lowerTrimmed.hasPrefix(lowerPrefix) {
        let rest = String(trimmed.dropFirst(prefix.count))
        if rest.isEmpty {
            return hasReply ? AyuParsedAICommand(prompt: "", includeHistory: false) : nil
        }
        guard rest.first?.isWhitespace == true else {
            return nil
        }
        let question = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        if question.isEmpty && !hasReply {
            return nil
        }
        return AyuParsedAICommand(prompt: question, includeHistory: false)
    }
    return nil
}

public func ayuGramHandleAIChatCommand(
    context: AccountContext,
    peerId: EnginePeer.Id,
    threadId: Int64?,
    replyTo: EngineMessage.Id?,
    text: String
) -> Bool {
    if peerId.namespace == Namespaces.Peer.SecretChat {
        return false
    }
    guard let parsed = ayuParseAICommand(text, hasReply: replyTo != nil) else {
        return false
    }
    let accountPeerId = context.account.peerId
    let contextSignal: Signal<String, NoError>
    if parsed.includeHistory {
        contextSignal = combineLatest(
            context.account.postbox.transaction { transaction -> (String?, Bool) in
                let replyText = replyTo.flatMap { transaction.getMessage($0)?.text }
                let peer = transaction.getPeer(peerId)
                var isGroup = peer is TelegramGroup
                if let channel = peer as? TelegramChannel, case .group = channel.info {
                    isGroup = true
                }
                return (replyText, isGroup)
            },
            context.engine.ayuGramRecentMessages(peerId: peerId, limit: 20)
        )
        |> map { info, messages -> String in
            let transcript = ayuGramCopilotTranscript(messages: messages, accountPeerId: accountPeerId, isGroup: info.1).text
            var sections: [String] = []
            if !transcript.isEmpty {
                sections.append("Recent chat messages:\n" + transcript)
            }
            if let replyText = info.0, !replyText.isEmpty {
                sections.append("Replied message:\n" + replyText)
            }
            if !parsed.prompt.isEmpty {
                sections.append("Request:\n" + parsed.prompt)
            } else {
                sections.append("Request:\nAnswer or summarize based on the conversation above.")
            }
            return sections.joined(separator: "\n\n")
        }
    } else if let replyTo {
        contextSignal = context.account.postbox.transaction { transaction -> String in
            let replyText = transaction.getMessage(replyTo)?.text ?? ""
            if replyText.isEmpty {
                return parsed.prompt
            }
            if parsed.prompt.isEmpty {
                return "Message:\n" + replyText + "\n\nExplain or answer this message."
            }
            return "Message:\n" + replyText + "\n\nQuestion:\n" + parsed.prompt
        }
    } else {
        contextSignal = .single(parsed.prompt)
    }

    let _ = (contextSignal
    |> take(1)
    |> deliverOnMainQueue).startStrict(next: { finalPrompt in
        guard !finalPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let _ = ayuGramStreamAIReply(
            context: context,
            peerId: peerId,
            threadId: threadId,
            replyTo: replyTo,
            prompt: finalPrompt,
            system: nil
        )
    })
    return true
}
