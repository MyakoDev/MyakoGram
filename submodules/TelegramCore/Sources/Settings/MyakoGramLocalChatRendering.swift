import Foundation
import Postbox
import SwiftSignalKit

public extension LocalDemoStore {
    var updates: Signal<[LocalDemoChat], NoError> {
        return Signal { [weak self] subscriber in
            guard let self else { subscriber.putCompletion(); return EmptyDisposable }
            let observer = NotificationCenter.default.addObserver(forName: Self.changed, object: self, queue: nil) { [weak self] _ in
                if let self { subscriber.putNext(self.chats) }
            }
            subscriber.putNext(self.chats)
            return ActionDisposable { NotificationCenter.default.removeObserver(observer) }
        }
    }

    func chat(peerId: PeerId) -> LocalDemoChat? {
        guard peerId.namespace == Namespaces.Peer.Empty else { return nil }
        return chats.first { localDemoPeerId($0.id) == peerId }
    }

    func localPeer(_ chat: LocalDemoChat) -> TelegramUser {
        var photo: [TelegramMediaImageRepresentation] = []
        if chat.blockedByPeer != true, let token = chat.avatar, let url = try? file(token) {
            photo = [TelegramMediaImageRepresentation(dimensions: PixelDimensions(width: 640, height: 640), resource: LocalFileReferenceMediaResource(localFilePath: url.path, randomId: Self.resourceNumber(token)), progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)]
        }
        var flags: UserInfoFlags = []
        if chat.premium == true { flags.insert(.isPremium) }
        if chat.verified == true { flags.insert(.isVerified) }
        let status = chat.emojiStatusData.flatMap { try? JSONDecoder().decode(PeerEmojiStatus.self, from: $0) }
            ?? chat.emojiStatusId.map { PeerEmojiStatus(content: .emoji(fileId: $0), expirationDate: nil) }
        let nameColor: PeerColor? = chat.collectibleColorData.flatMap { try? JSONDecoder().decode(PeerCollectibleColor.self, from: $0) }.map(PeerColor.collectible)
            ?? (chat.nameColor ?? chat.profileColor).map { .preset(PeerNameColor(rawValue: $0)) }
        let usernames = (chat.usernames ?? []).map { TelegramPeerUsername(flags: TelegramPeerUsername.Flags(rawValue: $0.flags), username: $0.username) }
        return TelegramUser(id: localDemoPeerId(chat.id), accessHash: nil, firstName: chat.firstName, lastName: chat.lastName, username: chat.username.isEmpty ? nil : chat.username, phone: nil, photo: photo, botInfo: nil, restrictionInfo: nil, flags: flags, emojiStatus: status, usernames: usernames, storiesHidden: nil, nameColor: nameColor, backgroundEmojiId: chat.backgroundEmojiId, profileColor: chat.profileColor.map(PeerNameColor.init(rawValue:)), profileBackgroundEmojiId: chat.profileBackgroundEmojiId, subscriberCount: nil, verificationIconFileId: nil)
    }

    func messages(_ chat: LocalDemoChat, outgoingName: String = "You") -> [Message] {
        let peer = localPeer(chat)
        let selfPeer = TelegramUser(id: PeerId(namespace: Namespaces.Peer.Empty, id: ._internalFromInt64Value(-1)), accessHash: nil, firstName: outgoingName, lastName: "", username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
        var peers = SimpleDictionary<PeerId, Peer>(); peers[peer.id] = peer; peers[selfPeer.id] = selfPeer
        let recordIndices = Dictionary(uniqueKeysWithValues: chat.messages.enumerated().map { ($0.element.id, $0.offset) })
        var result: [Message] = []
        for (index, record) in chat.visibleMessages.enumerated() {
            var attributes: [MessageAttribute] = []
            if let data = record.entityData, let value = PostboxDecoder(buffer: MemoryBuffer(data: data)).decodeRootObject() as? TextEntitiesMessageAttribute { attributes.append(value) }
            let reactionFile = record.reactionFileData.flatMap { PostboxDecoder(buffer: MemoryBuffer(data: $0)).decodeRootObject() as? TelegramMediaFile }
            if reactionFile != nil || !record.reaction.isEmpty {
                let reaction: MessageReaction.Reaction = reactionFile.map { .custom($0.fileId.id) } ?? .builtin(record.reaction)
                attributes.append(localChatReactionAttribute(value: reaction, outgoing: record.outgoing, peerId: peer.id, ownPeerId: selfPeer.id))
            }
            if let replyId = record.replyTo, let replyIndex = recordIndices[replyId], chat.messages[replyIndex].scheduledAt == nil {
                let reply = chat.messages[replyIndex]
                attributes.append(ReplyMessageAttribute(messageId: MessageId(peerId: peer.id, namespace: Namespaces.Message.Local, id: reply.localIndex ?? Int32(replyIndex + 1)), threadMessageId: nil, quote: nil, isQuote: false, innerSubject: nil))
            }
            var media = (record.mediaData ?? []).compactMap { PostboxDecoder(buffer: MemoryBuffer(data: $0)).decodeRootObject() as? Media }
            if media.isEmpty, let token = record.attachment, let url = try? file(token) {
                let resource = LocalFileReferenceMediaResource(localFilePath: url.path, randomId: Self.resourceNumber(token))
                let size = PixelDimensions(width: record.width, height: record.height)
                if record.video {
                    media.append(TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: Self.resourceNumber(token)), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "video/quicktime", size: nil, attributes: [.Video(duration: record.duration, size: size, flags: [], preloadSize: nil, coverTime: nil, videoCodec: nil)], alternativeRepresentations: []))
                } else {
                    media.append(TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: Self.resourceNumber(token)), representations: [TelegramMediaImageRepresentation(dimensions: size, resource: resource, progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: []))
                }
            }
            let number = record.localIndex ?? Int32(index + 1)
            var inlineMedia: [MediaId: Media] = [:]
            if let reactionFile { inlineMedia[reactionFile.fileId] = reactionFile }
            for data in record.inlineMediaData ?? [] {
                if let item = PostboxDecoder(buffer: MemoryBuffer(data: data)).decodeRootObject() as? Media, let id = item.id { inlineMedia[id] = item }
            }
            result.append(Message(stableId: UInt32(bitPattern: number), stableVersion: record.version ?? 0, id: MessageId(peerId: peer.id, namespace: Namespaces.Message.Local, id: number), globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: Int32(clamping: Int64(record.date.timeIntervalSince1970)), flags: record.outgoing ? [] : [.Incoming], tags: record.pinned == true ? [.pinned] : [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: record.outgoing ? selfPeer : peer, text: record.text, attributes: attributes, media: media, peers: peers, associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: inlineMedia, associatedThreadInfo: nil, associatedStories: [:]))
        }
        let byId = Dictionary(uniqueKeysWithValues: result.map { ($0.id, $0) })
        return result.map { message in
            var associated = SimpleDictionary<MessageId, Message>()
            for attribute in message.attributes {
                if let reply = attribute as? ReplyMessageAttribute, let original = byId[reply.messageId] { associated[original.id] = original }
            }
            return message.withUpdatedAssociatedMessages(associated)
        }.sorted { $0.index < $1.index }
    }
}

public func localDemoPeerId(_ uuid: UUID) -> PeerId {
    return PeerId(namespace: Namespaces.Peer.Empty, id: ._internalFromInt64Value(LocalDemoStore.peerValue(uuid)))
}

private func localChatReactionAttribute(value: MessageReaction.Reaction, outgoing: Bool, peerId: PeerId, ownPeerId: PeerId) -> ReactionsMessageAttribute {
    let isMy = !outgoing
    let recent = ReactionsMessageAttribute.RecentPeer(value: value, isLarge: false, isUnseen: false, isMy: isMy, peerId: outgoing ? peerId : ownPeerId, timestamp: nil)
    return ReactionsMessageAttribute(canViewList: false, isTags: false, reactions: [MessageReaction(value: value, count: 1, chosenOrder: isMy ? 0 : nil)], recentPeers: [recent], topPeers: [])
}
