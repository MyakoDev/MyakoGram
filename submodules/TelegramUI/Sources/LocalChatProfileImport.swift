import Foundation
import TelegramCore
import Postbox
import SwiftSignalKit
import AccountContext
import UIKit
import ImageIO

func localChatGift(_ gift: StarGift) -> LocalDemoGift? {
    guard let data = try? JSONEncoder().encode(gift) else { return nil }
    switch gift {
    case let .generic(value): return LocalDemoGift(title: value.title ?? "🎁", slug: nil, data: data)
    case let .unique(value): return LocalDemoGift(title: "\(value.title) #\(value.number)", slug: value.slug, data: data)
    }
}

// Read-only public snapshots. Never reuse the source peer id for the synthetic chat.
final class LocalChatProfileImport {
    private let context: AccountContext
    private let disposables = DisposableSet()
    private var giftsContext: ProfileGiftsContext?
    private var collectionsContext: ProfileGiftsCollectionsContext?
    private var collectionsDone = false
    private let store: LocalDemoStore
    private let keepFile: (String) -> Void
    private var storiesContext: PeerStoryListContext?
    private var storiesDone = true
    private var completion: ((LocalDemoChat?, URL?, Bool, Bool) -> Void)?
    private var profile: LocalDemoChat?
    private var avatar: URL?
    private var avatarDone = false
    private var giftsDone = false
    private var partial = false
    init(context: AccountContext, store: LocalDemoStore, keepFile: @escaping (String) -> Void) {
        self.context = context; self.store = store; self.keepFile = keepFile
    }
    deinit { disposables.dispose() }
    private func finish(force: Bool = false) {
        guard force || (avatarDone && giftsDone && collectionsDone && storiesDone), let completion else { return }
        if force && !storiesDone && profile?.publications?.isEmpty == true { profile?.publications = nil }
        self.completion = nil
        disposables.dispose()
        giftsContext = nil; collectionsContext = nil
        storiesContext = nil
        completion(profile, avatar, partial || force, avatarDone)
    }
    func start(username: String, includePublications: Bool, completion: @escaping (LocalDemoChat?, URL?, Bool, Bool) -> Void) {
        storiesDone = !includePublications
        self.completion = completion
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.finish(force: true) }
        disposables.add((context.engine.peers.resolvePeerByName(name: username, referrer: nil)
        |> filter { if case .result = $0 { return true }; return false }
        |> take(1) |> deliverOnMainQueue).start(next: { [weak self] result in
            guard let self, self.completion != nil else { return }
            guard case let .result(peer) = result, case let .user(user)? = peer else { self.finish(force: true); return }
            self.load(user)
        }))
    }
    private func load(_ user: TelegramUser) {
        disposables.add((context.engine.peers.fetchAndUpdateCachedPeerData(peerId: user.id) |> take(1)
        |> mapToSignal { [context] _ in context.account.postbox.peerView(id: user.id) |> take(1) }
        |> deliverOnMainQueue).start(next: { [weak self] view in
            guard let self, self.completion != nil else { return }
            let user = view.peers[user.id] as? TelegramUser ?? user
            var chat = LocalDemoChat()
            chat.firstName = user.firstName ?? ""; chat.lastName = user.lastName ?? ""
            chat.username = user.username ?? ""; chat.displayId = String(user.id.id._internalGetInt64Value())
            chat.bio = (view.cachedData as? CachedUserData)?.about ?? ""
            chat.birthdayData = (view.cachedData as? CachedUserData)?.birthday.flatMap { try? JSONEncoder().encode($0) }
            chat.premium = user.flags.contains(.isPremium); chat.verified = user.flags.contains(.isVerified)
            chat.emojiStatusId = user.emojiStatus?.fileId; chat.profileColor = user.profileColor?.rawValue
            chat.emojiStatusData = user.emojiStatus.flatMap { try? JSONEncoder().encode($0) }
            if let color = user.nameColor {
                switch color {
                case let .preset(value): chat.nameColor = value.rawValue
                case let .collectible(value): chat.collectibleColorData = try? JSONEncoder().encode(value)
                }
            }
            chat.backgroundEmojiId = user.backgroundEmojiId
            chat.profileBackgroundEmojiId = user.profileBackgroundEmojiId
            chat.publicationsFirst = (view.cachedData as? CachedUserData)?.mainProfileTab == .posts
            if let presence = view.peerPresences[user.id] as? TelegramUserPresence, case let .present(until) = presence.status {
                chat.online = TimeInterval(until) > Date().timeIntervalSince1970
                if chat.online != true { chat.lastSeen = Date(timeIntervalSince1970: TimeInterval(until)) }
            }
            self.profile = chat
            self.loadAvatar(user)
            self.loadGifts(user.id)
            if !self.storiesDone { self.loadPublications(user) }
        }))
    }
    private func loadPublications(_ user: TelegramUser) {
        guard let peer = PeerReference(user) else { storiesDone = true; partial = true; finish(); return }
        // Saved profile publications only. Never fetch the active/expiring story feed.
        let source = PeerStoryListContext(account: context.account, peerId: user.id, isArchived: false, folderId: nil)
        storiesContext = source
        disposables.add((source.state |> filter { !$0.isCached && !$0.isLoading } |> take(1) |> deliverOnMainQueue).start(next: { [weak self] state in
            guard let self, self.completion != nil else { return }
            let items = Array(state.items.map(\.storyItem).filter { $0.isPinned && $0.isPublic && !$0.isForwardingDisabled && !$0.isPending }.prefix(60))
            self.partial = self.partial || state.loadMoreToken != nil || state.items.count > 60
            self.profile?.publications = []
            var pending = items.count
            guard pending > 0 else { self.storiesDone = true; self.finish(); return }
            for item in items {
                let media = item.media._asMedia()
                let representations: [TelegramMediaImageRepresentation]
                var duration: Double?
                if let image = media as? TelegramMediaImage { representations = image.representations }
                else if let file = media as? TelegramMediaFile {
                    representations = file.previewRepresentations
                    for attribute in file.attributes { if case let .Video(value, _, _, _, _, _) = attribute { duration = value } }
                } else { representations = [] }
                let done: () -> Void = { [weak self] in
                    pending -= 1
                    if pending == 0 { self?.storiesDone = true; self?.finish() }
                }
                guard let representation = representations.sorted(by: { $0.dimensions.width < $1.dimensions.width }).first(where: { $0.dimensions.width >= 320 }) ?? representations.last else { self.partial = true; done(); continue }
                let resource = representation.resource
                self.disposables.add(fetchedMediaResource(mediaBox: self.context.account.postbox.mediaBox, userLocation: .peer(user.id), userContentType: .other, reference: .media(media: .story(peer: peer, id: item.id, media: media), resource: resource)).start())
                self.disposables.add((self.context.account.postbox.mediaBox.resourceData(resource) |> filter { $0.complete } |> take(1) |> deliverOnMainQueue).start(next: { [weak self] data in
                    guard let self, self.completion != nil else { return }
                    defer { done() }
                    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: data.path) as CFURL, nil),
                          let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 640, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary),
                          let jpeg = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.8) else { self.partial = true; return }
                    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    do {
                        try jpeg.write(to: temporary, options: [.atomic, .completeFileProtection])
                        let token = try self.store.importFile(temporary, ext: "jpg", reserve: true)
                        self.keepFile(token)
                        self.profile?.publications?.append(LocalDemoPublication(id: item.id, thumbnail: token, timestamp: item.timestamp, videoDuration: duration))
                        self.profile?.publications?.sort { $0.timestamp > $1.timestamp }
                    } catch { self.partial = true }
                }))
            }
        }))
    }
    private func loadAvatar(_ user: TelegramUser) {
        guard let representation = user.photo.last, let reference = PeerReference(user) else { avatarDone = true; finish(); return }
        let resource = representation.resource
        disposables.add(fetchedMediaResource(mediaBox: context.account.postbox.mediaBox, userLocation: .peer(user.id), userContentType: .avatar, reference: .avatar(peer: reference, resource: resource)).start())
        disposables.add((context.account.postbox.mediaBox.resourceData(resource) |> filter { $0.complete } |> take(1) |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self, self.completion != nil else { return }
            self.avatar = URL(fileURLWithPath: data.path); self.avatarDone = true; self.finish()
        }))
    }
    private func loadGifts(_ peerId: PeerId) {
        let source = ProfileGiftsContext(account: context.account, peerId: peerId, limit: 100)
        giftsContext = source
        let collections = ProfileGiftsCollectionsContext(account: context.account, peerId: peerId, allGiftsContext: source)
        collectionsContext = collections
        disposables.add((collections.state |> filter { !$0.isLoading } |> take(1) |> deliverOnMainQueue).start(next: { [weak self] state in
            guard let self, self.completion != nil else { return }
            self.profile?.giftCollections = state.collections.map { collection in
                var result = LocalDemoGiftCollection(id: collection.id, title: collection.title)
                if let icon = collection.icon {
                    let encoder = PostboxEncoder(); encoder.encodeRootObject(icon); result.iconData = encoder.makeData()
                }
                return result
            }
            self.collectionsDone = true; self.finish()
        }))
        disposables.add((source.state |> deliverOnMainQueue).start(next: { [weak self, weak source] state in
            guard let self, self.completion != nil, case let .ready(more, _) = state.dataState else { return }
            self.profile?.gifts = Array(state.gifts.filter { $0.savedToProfile }.prefix(200)).compactMap { value in
                guard var gift = localChatGift(value.gift) else { return nil }
                gift.profileData = try? JSONEncoder().encode(value)
                if !value.nameHidden, let sender = value.fromPeer {
                    let encoder = PostboxEncoder(); encoder.encodeRootObject(sender._asPeer()); gift.senderData = encoder.makeData()
                }
                return gift
            }
            if more && state.gifts.count < 200 { source?.loadMore(); return }
            self.partial = self.partial || more; self.giftsDone = true; self.finish()
        }))
    }
}
