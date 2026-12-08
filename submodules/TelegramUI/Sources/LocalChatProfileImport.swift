import Foundation
import TelegramCore
import Postbox
import SwiftSignalKit
import AccountContext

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
    private var completion: ((LocalDemoChat?, URL?, Bool, Bool) -> Void)?
    private var profile: LocalDemoChat?
    private var avatar: URL?
    private var avatarDone = false
    private var giftsDone = false
    private var partial = false
    init(context: AccountContext) { self.context = context }
    deinit { disposables.dispose() }
    private func finish(force: Bool = false) {
        guard force || (avatarDone && giftsDone && collectionsDone), let completion else { return }
        self.completion = nil
        disposables.dispose()
        giftsContext = nil; collectionsContext = nil
        completion(profile, avatar, partial || force, avatarDone)
    }
    func start(username: String, completion: @escaping (LocalDemoChat?, URL?, Bool, Bool) -> Void) {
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
            if let presence = view.peerPresences[user.id] as? TelegramUserPresence, case let .present(until) = presence.status {
                chat.online = TimeInterval(until) > Date().timeIntervalSince1970
                if chat.online != true { chat.lastSeen = Date(timeIntervalSince1970: TimeInterval(until)) }
            }
            self.profile = chat
            self.loadAvatar(user)
            self.loadGifts(user.id)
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
            self.profile?.giftCollections = state.collections.map { LocalDemoGiftCollection(id: $0.id, title: $0.title) }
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
            self.partial = more; self.giftsDone = true; self.finish()
        }))
    }
}
