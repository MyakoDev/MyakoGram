import Foundation
import TelegramCore
import Postbox
import SwiftSignalKit
import AccountContext
import UIKit
import ImageIO
import TinyThumbnail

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
    private let publicationDisposables = DisposableSet()
    private var publicationReport: LocalDemoPublicationImportReport?
    private var publicationJobs: [Stories.Item] = []
    private var publicationJobsInFlight = 0
    private var baseDeadlineReached = false
    private var storiesDone = true
    private var completion: ((LocalDemoChat?, URL?, Bool, Bool) -> Void)?
    private var profile: LocalDemoChat?
    private var avatar: URL?
    private var avatarDone = false
    private var giftsDone = false
    private var giftsFinalizing = false
    private var partial = false
    private var progress = LocalProfileImportProgress(includePublications: false)
    var progressUpdated: ((LocalProfileImportProgress, String) -> Void)?
    private func completedStage(_ stage: LocalProfileImportProgress.Stage, ru: String, en: String) {
        progress.complete(stage)
        progressUpdated?(progress, context.sharedContext.currentPresentationData.with { $0.strings.baseLanguageCode.hasPrefix("ru") } ? ru : en)
    }
    init(context: AccountContext, store: LocalDemoStore, keepFile: @escaping (String) -> Void) {
        self.context = context; self.store = store; self.keepFile = keepFile
    }
    deinit { disposables.dispose(); publicationDisposables.dispose() }
    private func finish(force: Bool = false) {
        guard force || ((baseDeadlineReached || (avatarDone && giftsDone && collectionsDone)) && storiesDone), let completion else { return }
        if force && !storiesDone { publicationReport?.state = .timedOut }
        profile?.publicationImportReport = publicationReport
        if profile?.publications?.isEmpty == true, publicationReport?.state != .complete { profile?.publications = nil }
        self.completion = nil
        disposables.dispose()
        giftsContext = nil; collectionsContext = nil
        publicationDisposables.dispose(); publicationJobs.removeAll()
        completion(profile, avatar, partial || force, avatarDone)
    }
    func start(username: String, includePublications: Bool, completion: @escaping (LocalDemoChat?, URL?, Bool, Bool) -> Void) {
        progress = LocalProfileImportProgress(includePublications: includePublications)
        progressUpdated?(progress, context.sharedContext.currentPresentationData.with { $0.strings.baseLanguageCode.hasPrefix("ru") } ? "Поиск профиля" : "Finding profile")
        storiesDone = !includePublications
        publicationReport = includePublications ? LocalDemoPublicationImportReport() : nil
        self.completion = completion
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.completion != nil else { return }
            guard self.profile != nil else { self.finish(force: true); return }
            self.baseDeadlineReached = true
            if !self.avatarDone || !self.giftsDone || !self.collectionsDone { self.partial = true }
            self.finish()
        }
        disposables.add((context.engine.peers.resolvePeerByName(name: username, referrer: nil)
        |> filter { if case .result = $0 { return true }; return false }
        |> take(1) |> deliverOnMainQueue).start(next: { [weak self] result in
            guard let self, self.completion != nil else { return }
            guard case let .result(peer) = result, case let .user(user)? = peer else { self.finish(force: true); return }
            self.completedStage(.resolve, ru: "Профиль найден", en: "Profile found")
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
            chat.username = user.addressName ?? ""
            chat.usernames = user.usernames.map { LocalDemoUsername(username: $0.username, flags: $0.flags.rawValue) }
            chat.displayId = String(user.id.id._internalGetInt64Value())
            chat.bio = (view.cachedData as? CachedUserData)?.about ?? ""
            if let music = (view.cachedData as? CachedUserData)?.savedMusic {
                let encoder = PostboxEncoder(); encoder.encodeRootObject(music); chat.profileMusicData = encoder.makeData()
            }
            chat.sendPaidMessageStars = (view.cachedData as? CachedUserData)?.sendPaidMessageStars.map { min(1_000_000, max(0, $0.value)) }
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
            // Native profiles put posts first when the owner has not chosen a main tab.
            let mainTab = (view.cachedData as? CachedUserData)?.mainProfileTab ?? .posts
            chat.mainProfileTab = mainTab.rawValue
            chat.publicationsFirst = mainTab == .posts
            if let presence = view.peerPresences[user.id] as? TelegramUserPresence, case let .present(until) = presence.status {
                chat.online = TimeInterval(until) > Date().timeIntervalSince1970
                if chat.online != true { chat.lastSeen = Date(timeIntervalSince1970: TimeInterval(until)) }
            }
            self.profile = chat
            self.completedStage(.details, ru: "Данные профиля обработаны", en: "Profile details processed")
            self.loadAvatar(user)
            self.loadGifts(user.id)
            if !self.storiesDone { self.loadPublications(user) }
        }))
    }
    private func loadPublications(_ user: TelegramUser) {
        guard let peer = PeerReference(user) else {
            publicationReport?.state = .failed; storiesDone = true; partial = true; finish(); return
        }
        // This timeout starts after the profile resolves, independently of avatar/gifts.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.completion != nil, !self.storiesDone else { return }
            self.publicationReport?.state = .timedOut
            if let report = self.publicationReport {
                self.publicationReport?.failedPreviews = max(report.failedPreviews, report.eligible - report.imported - report.unavailablePreview)
            }
            self.publicationDisposables.dispose(); self.publicationJobs.removeAll()
            self.storiesDone = true; self.partial = true; self.finish()
        }
        publicationDisposables.add((requestLocalProfilePublications(account: context.account, peerId: user.id)
        |> deliverOnMainQueue).start(next: { [weak self] page in
            guard let self, self.completion != nil, !self.storiesDone else { return }
            self.publicationReport?.received = page.receivedCount
            self.publicationReport?.limited = page.totalCount > page.receivedCount
            self.publicationReport?.protectedCount = page.items.filter { $0.isForwardingDisabled }.count
            // Audience (isPublic) is not a copy restriction: the account may see
            // a saved contact-only publication. Author permission is required
            // before this request; forward-protected items are always excluded.
            self.publicationJobs = Array(page.items.filter { !$0.isForwardingDisabled }.prefix(60))
            self.publicationReport?.eligible = self.publicationJobs.count
            self.publicationReport?.unavailablePreview = max(0, page.receivedCount - page.items.count)
            self.profile?.publications = []
            for _ in 0..<4 { self.loadNextPublication(peer: peer) }
        }, error: { [weak self] error in
            guard let self, self.completion != nil, !self.storiesDone else { return }
            self.publicationReport?.state = .failed
            if case let .requestFailed(code) = error { self.publicationReport?.rpcCode = code }
            self.storiesDone = true; self.partial = true; self.finish()
        }))
    }
    private func loadNextPublication(peer: PeerReference) {
        guard completion != nil, !storiesDone else { return }
        guard !publicationJobs.isEmpty else {
            if publicationJobsInFlight == 0 {
                publicationReport?.state = .complete
                if let report = publicationReport, report.failedPreviews + report.unavailablePreview > 0 {
                    partial = true
                    if report.imported == 0 { profile?.publications = nil }
                }
                storiesDone = true
                completedStage(.publications, ru: "Публикации обработаны", en: "Publications processed")
                finish()
            }
            return
        }
        let item = publicationJobs.removeFirst()
        publicationJobsInFlight += 1
        let media = item.media
        let representations: [TelegramMediaImageRepresentation]
        let tiny: Data?
        var duration: Double?
        if let image = media as? TelegramMediaImage {
            representations = image.representations; tiny = image.immediateThumbnailData
        } else if let file = media as? TelegramMediaFile {
            let cover = file.videoCover?.representations ?? []
            representations = cover.isEmpty ? file.previewRepresentations : cover
            tiny = file.videoCover?.immediateThumbnailData ?? file.immediateThumbnailData
            for attribute in file.attributes { if case let .Video(value, _, _, _, _, _) = attribute { duration = value } }
        } else { representations = []; tiny = nil }
        let fallback = tiny.flatMap { decodeTinyThumbnail(data: $0) }.flatMap { UIImage(data: $0) }
        var completed = false
        let done: (UIImage?, Bool) -> Void = { [weak self] image, unavailable in
            guard let self, self.completion != nil, !self.storiesDone, !completed else { return }
            completed = true
            defer { self.publicationJobsInFlight -= 1; self.loadNextPublication(peer: peer) }
            guard let image, let jpeg = image.jpegData(compressionQuality: 0.8) else {
                if unavailable { self.publicationReport?.unavailablePreview += 1 }
                else { self.publicationReport?.failedPreviews += 1 }
                return
            }
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
            defer { try? FileManager.default.removeItem(at: temporary) }
            do {
                try jpeg.write(to: temporary, options: [.atomic, .completeFileProtection])
                let token = try self.store.importFile(temporary, ext: "jpg", reserve: true)
                self.keepFile(token)
                self.profile?.publications?.append(LocalDemoPublication(id: item.id, thumbnail: token, timestamp: item.timestamp, videoDuration: duration))
                self.profile?.publications?.sort { $0.timestamp > $1.timestamp }
                self.publicationReport?.imported += 1
            } catch { self.publicationReport?.failedPreviews += 1 }
        }
        guard let representation = representations.sorted(by: { $0.dimensions.width < $1.dimensions.width }).first(where: { $0.dimensions.width >= 320 }) ?? representations.last,
              let media else { done(fallback, true); return }
        let resource = representation.resource
        publicationDisposables.add((fetchedMediaResource(mediaBox: context.account.postbox.mediaBox, userLocation: .other, userContentType: .other, reference: .media(media: .story(peer: peer, id: item.id, media: media), resource: resource))
        |> deliverOnMainQueue).start(error: { _ in done(fallback, false) }))
        publicationDisposables.add((context.account.postbox.mediaBox.resourceData(resource) |> filter { $0.complete } |> take(1) |> deliverOnMainQueue).start(next: { data in
            let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: data.path) as CFURL, nil)
            let image = source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 640, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) }.map { UIImage(cgImage: $0) }
            done(image ?? fallback, false)
        }))
    }
    private func loadAvatar(_ user: TelegramUser) {
        disposables.add(localChatImportAvatar(context: context, user: user).start(next: { [weak self] url in
            guard let self, self.completion != nil else { return }
            self.avatar = url; self.avatarDone = url != nil || user.photo.isEmpty
            if !self.avatarDone { self.partial = true }
            else { self.completedStage(.avatar, ru: "Фото профиля обработано", en: "Profile photo processed") }
            self.finish()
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
            self.collectionsDone = true
            self.completedStage(.collections, ru: "Коллекции подарков обработаны", en: "Gift collections processed")
            self.finish()
        }))
        disposables.add((source.state |> deliverOnMainQueue).start(next: { [weak self, weak source] state in
            guard let self, self.completion != nil, !self.giftsFinalizing, case let .ready(more, _) = state.dataState else { return }
            self.profile?.gifts = Array(state.gifts.filter { $0.savedToProfile }.prefix(200)).compactMap { value in
                guard var gift = localChatGift(value.gift) else { return nil }
                gift.profileData = try? JSONEncoder().encode(value)
                if !value.nameHidden, let sender = value.fromPeer {
                    let encoder = PostboxEncoder(); encoder.encodeRootObject(sender._asPeer()); gift.senderData = encoder.makeData()
                }
                return gift
            }
            if more && state.gifts.count < 200 { source?.loadMore(); return }
            self.partial = self.partial || more; self.giftsFinalizing = true
            self.completedStage(.gifts, ru: "Список подарков обработан", en: "Gift list processed")
            guard let chat = self.profile else { self.giftsDone = true; self.finish(); return }
            self.disposables.add(localChatCacheProfileMedia(context: self.context, chat: chat, completion: { [weak self] in
                guard let self, self.completion != nil else { return }
                self.giftsDone = true
                self.completedStage(.assets, ru: "Оформление профиля обработано", en: "Profile artwork processed")
                self.finish()
            }))
        }))
    }
}
