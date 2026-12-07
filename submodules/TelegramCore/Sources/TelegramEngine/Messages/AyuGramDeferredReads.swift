import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit
import SGSimpleSettings

private struct AyuGramSeenReactions: Codable {
    var id: Int32
    var keys: [String]
}

/// With read receipts hidden, mentions and reactions you have seen are read only on this
/// device. The server is told when you next send a message in that chat. Mentions whose read
/// state the sender can see (voice, round video, timer media) are never reported. Both lists
/// also stop a later server sync from showing seen ones again.
private struct AyuGramDeferredReads: Codable {
    var mentions: [Int32]
    var reactions: [Int32]
    var seenReactions: [AyuGramSeenReactions]?
    var baselines: [String: Int32]?
}

private func ayuGramBaselineKey(_ key: MessageCounterKey) -> String? {
    let prefix: String
    if key.kind == .mention {
        prefix = "m"
    } else if key.kind == .reaction {
        prefix = "r"
    } else {
        return nil
    }
    return prefix + ":\(key.threadId ?? 0)"
}

private func ayuGramBaselineCounterKey(peerId: PeerId, _ value: String) -> MessageCounterKey? {
    let parts = value.split(separator: ":")
    guard parts.count == 2, let thread = Int64(parts[1]) else {
        return nil
    }
    let kind: MessageCounterKind
    if parts[0] == "m" {
        kind = .mention
    } else if parts[0] == "r" {
        kind = .reaction
    } else {
        return nil
    }
    return MessageCounterKey(peerId: peerId, threadId: thread == 0 ? nil : thread, kind: kind)
}

private let ayuGramDeferredReadsLimit = 500

private func ayuGramDeferredReadsEntryId(_ peerId: PeerId) -> ItemCacheEntryId {
    let key = ValueBoxKey(length: 8)
    key.setInt64(0, value: peerId.toInt64())
    return ItemCacheEntryId(collectionId: 121, key: key)
}

private func ayuGramDeferredReads(transaction: Transaction, peerId: PeerId) -> AyuGramDeferredReads {
    return transaction.retrieveItemCacheEntry(id: ayuGramDeferredReadsEntryId(peerId))?.get(AyuGramDeferredReads.self) ?? AyuGramDeferredReads(mentions: [], reactions: [])
}

private let ayuGramDeferredMentionIds = Atomic<Set<MessageId>>(value: Set())
private let ayuGramDeferredReactionKeys = Atomic<[MessageId: Set<String>]>(value: [:])

private func ayuGramReactionKeys(_ attribute: ReactionsMessageAttribute, unseen: Bool) -> [String] {
    return attribute.recentPeers.filter { $0.isUnseen == unseen }.map { recentPeer in
        let value: String
        switch recentPeer.value {
        case let .builtin(emoji):
            value = "b" + emoji
        case let .custom(fileId):
            value = "c\(fileId)"
        case .stars:
            value = "s"
        }
        return "\(recentPeer.peerId.toInt64()):\(value):\(recentPeer.timestamp ?? 0)"
    }
}

func ayuIsDeferredReactionSeen(id: MessageId, attribute: ReactionsMessageAttribute) -> Bool {
    guard let seen = ayuGramDeferredReactionKeys.with({ $0[id] }) else {
        return false
    }
    return Set(ayuGramReactionKeys(attribute, unseen: true)).isSubset(of: seen)
}

private func ayuGramSyncDeferredReactionKeys(peerId: PeerId, previous: [AyuGramSeenReactions], current: [AyuGramSeenReactions]) {
    let _ = ayuGramDeferredReactionKeys.modify { keys in
        var keys = keys
        for item in previous {
            keys.removeValue(forKey: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: item.id))
        }
        for item in current {
            keys[MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: item.id)] = Set(item.keys)
        }
        return keys
    }
}

func ayuIsDeferredMentionId(_ id: MessageId) -> Bool {
    return ayuGramDeferredMentionIds.with { $0.contains(id) }
}

private func ayuGramSyncDeferredMentionIds(peerId: PeerId, previous: [Int32], current: [Int32]) {
    let _ = ayuGramDeferredMentionIds.modify { ids in
        var ids = ids
        for id in previous {
            ids.remove(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id))
        }
        for id in current {
            ids.insert(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id))
        }
        return ids
    }
}

private func ayuGramUpdateDeferredReads(transaction: Transaction, peerId: PeerId, _ f: (inout AyuGramDeferredReads) -> Void) {
    var reads = ayuGramDeferredReads(transaction: transaction, peerId: peerId)
    let previousMentions = reads.mentions
    let previousSeenReactions = reads.seenReactions ?? []
    f(&reads)
    reads.mentions = Array(reads.mentions.suffix(ayuGramDeferredReadsLimit))
    ayuGramSyncDeferredMentionIds(peerId: peerId, previous: previousMentions, current: reads.mentions)
    reads.reactions = Array(reads.reactions.suffix(ayuGramDeferredReadsLimit))
    let reactionIds = Set(reads.reactions)
    let seenReactions = (reads.seenReactions ?? []).filter { reactionIds.contains($0.id) }
    reads.seenReactions = seenReactions.isEmpty ? nil : seenReactions
    ayuGramSyncDeferredReactionKeys(peerId: peerId, previous: previousSeenReactions, current: seenReactions)
    if let baselines = reads.baselines {
        let kept = baselines.filter { $0.value > 0 }
        reads.baselines = kept.isEmpty ? nil : kept
    }
    if reads.mentions.isEmpty && reads.reactions.isEmpty && reads.baselines == nil {
        transaction.removeItemCacheEntry(id: ayuGramDeferredReadsEntryId(peerId))
    } else if let entry = CodableEntry(reads) {
        transaction.putItemCacheEntry(id: ayuGramDeferredReadsEntryId(peerId), entry: entry)
    }
}

private struct AyuGramDeferredPeers: Codable {
    var peers: [Int64]
}

private func ayuGramDeferredPeersEntryId() -> ItemCacheEntryId {
    let key = ValueBoxKey(length: 8)
    key.setInt64(0, value: 0)
    return ItemCacheEntryId(collectionId: 122, key: key)
}

private func ayuGramDeferredPeers(transaction: Transaction) -> [PeerId] {
    let stored = transaction.retrieveItemCacheEntry(id: ayuGramDeferredPeersEntryId())?.get(AyuGramDeferredPeers.self)
    return (stored?.peers ?? []).map { PeerId($0) }
}

private func ayuGramRememberDeferredPeer(transaction: Transaction, peerId: PeerId) {
    var peers = transaction.retrieveItemCacheEntry(id: ayuGramDeferredPeersEntryId())?.get(AyuGramDeferredPeers.self)?.peers ?? []
    let value = peerId.toInt64()
    if !peers.contains(value) {
        peers.append(value)
        if let entry = CodableEntry(AyuGramDeferredPeers(peers: Array(peers.suffix(2000)))) {
            transaction.putItemCacheEntry(id: ayuGramDeferredPeersEntryId(), entry: entry)
        }
    }
}

func ayuAdjustedMentionCount(transaction: Transaction, key: MessageCounterKey, count: Int32) -> Int32 {
    guard key.kind == .mention || key.kind == .reaction, count > 0 else { return count }
    let reads = ayuGramDeferredReads(transaction: transaction, peerId: key.peerId)
    let baselineKey = ayuGramBaselineKey(key)
    let baseline = baselineKey.flatMap { reads.baselines?[$0] } ?? 0
    let candidates = key.kind == .mention ? reads.mentions : reads.reactions
    if candidates.isEmpty && baseline == 0 {
        return count
    }
    var deferred = 0
    for id in candidates {
        let messageId = MessageId(peerId: key.peerId, namespace: Namespaces.Message.Cloud, id: id)
        if key.kind == .reaction && !ayuIsDeferredReactionRead(transaction: transaction, id: messageId) {
            continue
        }
        if let threadId = key.threadId, transaction.getMessage(messageId)?.threadId != threadId {
            continue
        }
        deferred += 1
    }
    var result = max(0, count - Int32(deferred))
    if baseline > 0, let baselineKey {
        if result < baseline {
            ayuGramUpdateDeferredReads(transaction: transaction, peerId: key.peerId) { reads in
                var baselines = reads.baselines ?? [:]
                baselines[baselineKey] = result
                reads.baselines = baselines
            }
            result = 0
        } else {
            result -= baseline
        }
    }
    return result
}

func ayuDeferReadAll(transaction: Transaction, key: MessageCounterKey, storedIds: Set<MessageId>, countBefore stored: Int32) {
    guard AyuGramSettings.shared.snapshot.suppressRead, let baselineKey = ayuGramBaselineKey(key) else {
        return
    }
    for id in storedIds where id.namespace == Namespaces.Message.Cloud {
        if key.kind == .mention {
            ayuDeferMentionRead(transaction: transaction, id: id)
        } else {
            ayuDeferReactionRead(transaction: transaction, id: id)
        }
    }
    let extra = max(0, stored - Int32(storedIds.count))
    ayuGramRememberDeferredPeer(transaction: transaction, peerId: key.peerId)
    ayuGramUpdateDeferredReads(transaction: transaction, peerId: key.peerId) { reads in
        var baselines = reads.baselines ?? [:]
        baselines[baselineKey] = (baselines[baselineKey] ?? 0) + extra
        reads.baselines = baselines
    }
}

private func ayuGramLoadDeferredMentions(transaction: Transaction) {
    for peerId in ayuGramDeferredPeers(transaction: transaction) {
        let reads = ayuGramDeferredReads(transaction: transaction, peerId: peerId)
        ayuGramSyncDeferredReactionKeys(peerId: peerId, previous: [], current: reads.seenReactions ?? [])
        for id in reads.reactions {
            let messageId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id)
            if ayuIsDeferredReactionRead(transaction: transaction, id: messageId), let attribute = transaction.getMessage(messageId)?.attributes.first(where: { $0 is ReactionsMessageAttribute }) as? ReactionsMessageAttribute, attribute.hasUnseen {
                ayuMarkReactionsSeenLocally(transaction: transaction, id: messageId)
            }
        }
        let mentions = reads.mentions
        if mentions.isEmpty {
            continue
        }
        ayuGramSyncDeferredMentionIds(peerId: peerId, previous: [], current: mentions)
        for id in mentions {
            let messageId = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id)
            if let message = transaction.getMessage(messageId), message.attributes.contains(where: { ($0 as? ConsumablePersonalMentionMessageAttribute)?.consumed == false }) {
                ayuConsumeMentionLocally(transaction: transaction, id: messageId)
            }
        }
    }
}

final class AyuDeferredReadsFlusher {
    private let postbox: Postbox
    private let network: Network
    private let stateManager: AccountStateManager
    private var observer: NSObjectProtocol?
    private var wasSuppressed: Bool
    private let disposable = MetaDisposable()

    init(postbox: Postbox, network: Network, stateManager: AccountStateManager) {
        self.postbox = postbox
        self.network = network
        self.stateManager = stateManager
        self.wasSuppressed = AyuGramSettings.shared.snapshot.suppressRead || AyuGramSettings.shared.snapshot.suppressOnline
        self.observer = NotificationCenter.default.addObserver(forName: AyuGramSettings.didChange, object: nil, queue: nil) { [weak self] _ in
            self?.settingsChanged()
        }
        let _ = (postbox.transaction { transaction -> Void in
            ayuGramLoadDeferredMentions(transaction: transaction)
        }).start()
        if !self.wasSuppressed {
            self.flushAll()
        }
    }

    deinit {
        if let observer = self.observer {
            NotificationCenter.default.removeObserver(observer)
        }
        self.disposable.dispose()
    }

    private func settingsChanged() {
        let suppressed = AyuGramSettings.shared.snapshot.suppressRead || AyuGramSettings.shared.snapshot.suppressOnline
        let shouldFlush = self.wasSuppressed && !suppressed
        self.wasSuppressed = suppressed
        if shouldFlush {
            self.flushAll()
        }
    }

    private func flushAll() {
        let postbox = self.postbox
        let network = self.network
        let stateManager = self.stateManager
        self.disposable.set((postbox.transaction { transaction -> [PeerId] in
            return ayuGramDeferredPeers(transaction: transaction)
        }
        |> mapToSignal { peerIds -> Signal<Void, NoError> in
            let signals = peerIds.map { peerId in
                _internal_ayuFlushDeferredReads(postbox: postbox, network: network, stateManager: stateManager, peerId: peerId, includeVisible: true)
                |> then(ayuGramFlushReadAllBaselines(postbox: postbox, network: network, stateManager: stateManager, peerId: peerId))
            }
            return combineLatest(signals) |> map { _ in Void() }
        }).start())
    }
}

private func ayuGramFlushReadAllBaselines(postbox: Postbox, network: Network, stateManager: AccountStateManager, peerId: PeerId) -> Signal<Void, NoError> {
    return postbox.transaction { transaction -> [Signal<Void, NoError>] in
        let baselines = ayuGramDeferredReads(transaction: transaction, peerId: peerId).baselines ?? [:]
        var signals: [Signal<Void, NoError>] = []
        for name in baselines.keys {
            guard let key = ayuGramBaselineCounterKey(peerId: peerId, name), let request = messageCounterReadAllRequest(transaction: transaction, network: network, key: key) else {
                continue
            }
            signals.append(request
            |> map(Optional.init)
            |> `catch` { _ -> Signal<Api.messages.AffectedHistory?, NoError> in
                return .single(nil)
            }
            |> mapToSignal { result -> Signal<Void, NoError> in
                guard let result else {
                    return .complete()
                }
                if case let .affectedHistory(data) = result {
                    stateManager.addUpdateGroups([messageCounterReadAllPtsGroup(peerId: peerId, pts: data.pts, ptsCount: data.ptsCount)])
                }
                return postbox.transaction { transaction -> Void in
                    ayuGramUpdateDeferredReads(transaction: transaction, peerId: peerId) { reads in
                        reads.baselines?.removeValue(forKey: name)
                    }
                }
            })
        }
        return signals
    }
    |> mapToSignal { signals -> Signal<Void, NoError> in
        return combineLatest(signals) |> map { _ in Void() }
    }
}

func ayuDeferMentionRead(transaction: Transaction, id: MessageId) {
    guard id.namespace == Namespaces.Message.Cloud else { return }
    ayuGramRememberDeferredPeer(transaction: transaction, peerId: id.peerId)
    ayuGramUpdateDeferredReads(transaction: transaction, peerId: id.peerId) { reads in
        if !reads.mentions.contains(id.id) {
            reads.mentions.append(id.id)
        }
    }
}

private func ayuReactionKeys(transaction: Transaction, id: MessageId, unseen: Bool) -> [String] {
    guard let attribute = transaction.getMessage(id)?.attributes.first(where: { $0 is ReactionsMessageAttribute }) as? ReactionsMessageAttribute else {
        return []
    }
    return ayuGramReactionKeys(attribute, unseen: unseen)
}

func ayuDeferReactionRead(transaction: Transaction, id: MessageId) {
    ayuGramRememberDeferredPeer(transaction: transaction, peerId: id.peerId)
    guard id.namespace == Namespaces.Message.Cloud else { return }
    let keys = ayuReactionKeys(transaction: transaction, id: id, unseen: false)
    ayuGramUpdateDeferredReads(transaction: transaction, peerId: id.peerId) { reads in
        if !reads.reactions.contains(id.id) {
            reads.reactions.append(id.id)
        }
        var seenReactions = reads.seenReactions ?? []
        let previous = seenReactions.first(where: { $0.id == id.id })?.keys ?? []
        seenReactions.removeAll(where: { $0.id == id.id })
        seenReactions.append(AyuGramSeenReactions(id: id.id, keys: Array(Set(previous + keys)).sorted()))
        reads.seenReactions = seenReactions
    }
}

func ayuIsDeferredMentionRead(transaction: Transaction, id: MessageId) -> Bool {
    return ayuGramDeferredReads(transaction: transaction, peerId: id.peerId).mentions.contains(id.id)
}

func ayuIsDeferredReactionRead(transaction: Transaction, id: MessageId) -> Bool {
    let reads = ayuGramDeferredReads(transaction: transaction, peerId: id.peerId)
    guard reads.reactions.contains(id.id), let seen = reads.seenReactions?.first(where: { $0.id == id.id }) else {
        return false
    }
    return Set(ayuReactionKeys(transaction: transaction, id: id, unseen: true)).isSubset(of: Set(seen.keys))
}

/// Marks reactions and poll votes seen on this device only.
func ayuMarkReactionsSeenLocally(transaction: Transaction, id: MessageId) {
    transaction.updateMessage(id, update: { currentMessage in
        var attributes = currentMessage.attributes
        for j in 0 ..< attributes.count {
            if let attribute = attributes[j] as? ReactionsMessageAttribute, attribute.hasUnseen {
                attributes[j] = attribute.withAllSeen()
            }
        }
        var media = currentMessage.media
        for j in 0 ..< media.count {
            if let poll = media[j] as? TelegramMediaPoll {
                media[j] = poll.withoutUnreadResults()
            }
        }
        return .update(StoreMessage(id: currentMessage.id, customStableId: nil, globallyUniqueId: currentMessage.globallyUniqueId, groupingKey: currentMessage.groupingKey, threadId: currentMessage.threadId, timestamp: currentMessage.timestamp, flags: StoreMessageFlags(currentMessage.flags), tags: currentMessage.tags, globalTags: currentMessage.globalTags, localTags: currentMessage.localTags, forwardInfo: currentMessage.forwardInfo.flatMap(StoreMessageForwardInfo.init), authorId: currentMessage.author?.id, text: currentMessage.text, attributes: attributes, media: media))
    })
}

/// Reports the mentions and reactions read on this device in a chat you just wrote to.
func _internal_ayuFlushDeferredReads(postbox: Postbox, network: Network, stateManager: AccountStateManager, peerId: PeerId, includeVisible: Bool = false) -> Signal<Void, NoError> {
    return postbox.transaction { transaction -> (Peer?, [Int32]) in
        let reads = ayuGramDeferredReads(transaction: transaction, peerId: peerId)
        let mentions = reads.mentions.filter { id in
            guard let message = transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id)) else { return false }
            return includeVisible || ayuMentionReadIsPrivate(media: message.media, attributes: message.attributes)
        }
        // At most 100 per request; the rest goes with the next message.
        return (transaction.getPeer(peerId), Array(Set(mentions + reads.reactions).sorted().suffix(100)))
    }
    |> mapToSignal { peer, ids -> Signal<Void, NoError> in
        guard let peer, !ids.isEmpty else { return .complete() }
        let request: Signal<Bool, NoError>
        if peerId.namespace == Namespaces.Peer.CloudChannel {
            guard let inputChannel = apiInputChannel(peer) else { return .complete() }
            request = network.request(Api.functions.channels.readMessageContents(channel: inputChannel, id: ids))
            |> map { _ in true }
            |> `catch` { _ in .single(false) }
        } else if peerId.namespace == Namespaces.Peer.CloudUser || peerId.namespace == Namespaces.Peer.CloudGroup {
            request = network.request(Api.functions.messages.readMessageContents(id: ids))
            |> map { result -> Bool in
                if case let .affectedMessages(data) = result {
                    stateManager.addUpdateGroups([.updatePts(pts: data.pts, ptsCount: data.ptsCount)])
                }
                return true
            }
            |> `catch` { _ in .single(false) }
        } else {
            return .complete()
        }
        return request
        |> mapToSignal { success -> Signal<Void, NoError> in
            guard success else { return .complete() }
            return postbox.transaction { transaction -> Void in
                let reported = Set(ids)
                ayuGramUpdateDeferredReads(transaction: transaction, peerId: peerId) { reads in
                    reads.mentions.removeAll(where: { reported.contains($0) })
                    reads.reactions.removeAll(where: { reported.contains($0) })
                }
            }
        }
    }
}
