import Foundation
import UIKit
import Postbox
import SwiftSignalKit
import TelegramCore
import AccountContext
import Display
import AlertUI
import PresentationDataUtils
import ChatPresentationInterfaceState
import WallpaperBackgroundNode

final class LocalChatContents: ChatLocalContentsProtocol {
    let context: AccountContext
    let store: LocalDemoStore
    let id: UUID
    let kind: ChatCustomContentsKind = .localChat
    var sendingOutgoing = true
    var pendingMediaOutgoing: Bool?
    var historyImporter: LocalChatHistoryImport?
    var editingControlsHidden: Bool { chat?.editingHidden == true }
    var scheduleIncomingMessage: (() -> Void)?
    var openProfile: (() -> Void)?
    var reportError: (() -> Void)?
    var onDispose: (() -> Void)?
    private let disposables = DisposableSet()
    private var reservedFiles = Set<String>()
    var chat: LocalDemoChat? { store.chats.first { $0.id == id } }
    var localPeer: TelegramUser { store.localPeer(chat ?? LocalDemoChat()) }
    var titlePresence: TelegramUserPresence {
        if chat?.blockedByPeer == true { return TelegramUserPresence(status: .none, lastActivity: 0) }
        if chat?.online == true { return TelegramUserPresence(status: .present(until: Int32.max), lastActivity: 0) }
        if let date = chat?.lastSeen {
            let timestamp = Int32(clamping: Int64(date.timeIntervalSince1970))
            return TelegramUserPresence(status: .present(until: timestamp), lastActivity: timestamp)
        }
        return TelegramUserPresence(status: .recently(isHidden: false), lastActivity: 0)
    }
    var customTitleSubtitle: String? {
        guard let chat, chat.blockedByPeer != true, chat.online != true, chat.lastSeen == nil, !chat.status.isEmpty else { return nil }
        return chat.status
    }
    var localStatusText: String {
        let ru = context.sharedContext.currentPresentationData.with { $0.strings.baseLanguageCode.hasPrefix("ru") }
        guard let chat else { return "" }
        if chat.online == true { return ru ? "в сети" : "online" }
        if let date = chat.lastSeen { return DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short) }
        return chat.status
    }
    var profileUpdates: Signal<Void, NoError> { return store.updates |> map { _ -> Void in } }
    var messageLimit: Int? { nil }
    var hashtagSearchResultsUpdate: ((SearchMessagesResult, SearchMessagesState)) -> Void = { _ in }
    init(context: AccountContext, store: LocalDemoStore, id: UUID) { self.context = context; self.store = store; self.id = id }
    deinit { disposables.dispose(); store.releaseFiles(Array(reservedFiles)); onDispose?() }
    func renderedMessages(_ chat: LocalDemoChat) -> [Message] {
        return store.messages(chat, outgoingName: context.sharedContext.currentPresentationData.with { $0.strings.baseLanguageCode.hasPrefix("ru") ? "Вы" : "You" })
    }
    func message(_ messageId: MessageId) -> Message? { chat.flatMap { renderedMessages($0).first { $0.id == messageId } } }
    func observe(_ disposable: Disposable) { disposables.add(disposable) }
    func openLocalProfile() { openProfile?() }
    func sendIncomingSticker(_ file: TelegramMediaFile) {
        guard !editingControlsHidden else { return }
        sendingOutgoing = false
        enqueueMessages(messages: [.message(text: "", attributes: [], inlineStickers: [:], mediaReference: .standalone(media: file), threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])])
    }
    var historyView: Signal<(MessageHistoryView, ViewUpdateType), NoError> {
        var first = true
        return store.updates |> deliverOnMainQueue |> map { [weak self] _ in
            var entries: [MessageHistoryEntry] = []
            if let self, let chat = self.chat {
                let records = Dictionary(uniqueKeysWithValues: chat.messages.compactMap { record in record.localIndex.map { ($0, record) } })
                for message in self.renderedMessages(chat) {
                    let record = records[message.id.id]
                    entries.append(MessageHistoryEntry(message: message, isRead: record?.read ?? true, location: nil, monthLocation: nil, attributes: MutableMessageHistoryEntryAttributes(authorIsContact: chat.isContact == true)))
                }
            }
            let update: ViewUpdateType = first ? .Initial : .Generic; first = false
            return (MessageHistoryView(tag: nil, namespaces: .just([Namespaces.Message.Local]), entries: entries, holeEarlier: false, holeLater: false, isLoading: false), update)
        }
    }
    @discardableResult
    func update(_ body: (inout LocalDemoChat) -> Void) -> Bool {
        guard chat != nil else { return false }
        do { try store.update { chats in if let index = chats.firstIndex(where: { $0.id == id }) { body(&chats[index]) } }; return true }
        catch { reportError?(); return false }
    }
    func updateMessage(_ messageId: MessageId, _ body: (inout LocalDemoMessage) -> Void) {
        guard messageId.peerId == localDemoPeerId(id), messageId.namespace == Namespaces.Message.Local else { return }
        update { chat in
            guard let index = chat.messages.firstIndex(where: { $0.localIndex == messageId.id }) else { return }
            body(&chat.messages[index]); chat.messages[index].version = (chat.messages[index].version ?? 0) &+ 1
        }
    }
    func enqueueMessages(messages: [EnqueueMessage]) {
        let hasVisualMedia = messages.contains { message in
            guard case let .message(_, _, _, reference, _, _, _, _, _, _) = message else { return false }
            return reference?.media is TelegramMediaImage || (reference?.media as? TelegramMediaFile)?.isVideo == true
        }
        let outgoing = hasVisualMedia ? (pendingMediaOutgoing ?? sendingOutgoing) : sendingOutgoing
        if hasVisualMedia { pendingMediaOutgoing = nil }
        sendingOutgoing = true
        guard chat?.blocked != true else { return }
        for message in messages {
            guard case let .message(text, attributes, inlineStickers, mediaReference, _, replyTo, _, _, _, _) = message else { continue }
            var record = LocalDemoMessage(); record.text = text; record.outgoing = outgoing
            if !outgoing { record.read = store.activeChatId == id }
            if outgoing, chat?.blockedByPeer == true { record.read = false }
            if !outgoing, let schedule = attributes.compactMap({ $0 as? OutgoingScheduleInfoMessageAttribute }).first {
                record.scheduledAt = Date(timeIntervalSince1970: TimeInterval(schedule.scheduleTime))
                record.date = record.scheduledAt!; record.read = false
            }
            if let entities = attributes.first(where: { $0 is TextEntitiesMessageAttribute }) { record.entityData = Self.encode(entities) }
            if let reply = replyTo, let original = chat?.messages.first(where: { $0.localIndex == reply.messageId.id }) { record.replyTo = original.id }
            let append: (LocalDemoMessage) -> Void = { [weak self] value in
                self?.update { chat in
                    if chat.blocked != true { chat.messages.append(value) }
                }
                if let self { self.reservedFiles.subtract(value.attachments ?? []); self.store.releaseFiles(value.attachments ?? []) }
            }
            let finish: (LocalDemoMessage) -> Void = { [weak self] value in
                self?.persistInline(Array(inlineStickers.values), record: value, completion: append)
            }
            if let media = mediaReference?.media {
                persistMedia(media) { media, tokens in
                    var record = record; record.mediaData = [Self.encode(media)]; record.attachments = tokens
                    finish(record)
                }
            } else { finish(record) }
        }
    }
    private static func encode(_ object: PostboxCoding) -> Data {
        let encoder = PostboxEncoder(); encoder.encodeRootObject(object); return encoder.makeData()
    }
    private func persistInline(_ files: [Media], record: LocalDemoMessage, completion: @escaping (LocalDemoMessage) -> Void) {
        guard let first = files.first else { completion(record); return }
        persistMedia(first) { [weak self] media, tokens in
            var record = record
            record.inlineMediaData = (record.inlineMediaData ?? []) + [Self.encode(media)]
            record.attachments = (record.attachments ?? []) + tokens
            self?.persistInline(Array(files.dropFirst()), record: record, completion: completion)
        }
    }
    private func persistMedia(_ media: Media, completion: @escaping (Media, [String]) -> Void) {
        let resource: TelegramMediaResource
        if let image = media as? TelegramMediaImage, let representation = image.representations.max(by: { $0.dimensions.width < $1.dimensions.width }) { resource = representation.resource }
        else if let file = media as? TelegramMediaFile { resource = file.resource }
        else { reportError?(); return }
        // Fetching a user-selected asset is permitted; no message/upload API is used.
        disposables.add(fetchedMediaResource(mediaBox: context.account.postbox.mediaBox, userLocation: .other, userContentType: .other, reference: .standalone(resource: resource)).start())
        disposables.add((context.account.postbox.mediaBox.resourceData(resource) |> filter { $0.complete } |> take(1) |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self else { return }
            do {
                let token = try self.store.importFile(URL(fileURLWithPath: data.path), ext: media is TelegramMediaImage ? "jpg" : "bin", reserve: true)
                self.reservedFiles.insert(token)
                let url = try self.store.file(token)
                let local = LocalFileReferenceMediaResource(localFilePath: url.path, randomId: LocalDemoStore.resourceNumber(token))
                if let file = media as? TelegramMediaFile {
                    var previews: [TelegramMediaImageRepresentation] = []
                    var tokens = [token]
                    for representation in file.previewRepresentations {
                        if let path = self.context.account.postbox.mediaBox.completedResourcePath(representation.resource), let previewToken = try? self.store.importFile(URL(fileURLWithPath: path), ext: "jpg", reserve: true), let url = try? self.store.file(previewToken) {
                            self.reservedFiles.insert(previewToken); tokens.append(previewToken)
                            previews.append(TelegramMediaImageRepresentation(dimensions: representation.dimensions, resource: LocalFileReferenceMediaResource(localFilePath: url.path, randomId: LocalDemoStore.resourceNumber(previewToken)), progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false))
                        }
                    }
                    completion(file.withUpdatedResource(local).withUpdatedPreviewRepresentations(previews), tokens)
                } else if let image = media as? TelegramMediaImage, let representation = image.representations.max(by: { $0.dimensions.width < $1.dimensions.width }) {
                    completion(TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: LocalDemoStore.resourceNumber(token)), representations: [TelegramMediaImageRepresentation(dimensions: representation.dimensions, resource: local, progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)], immediateThumbnailData: image.immediateThumbnailData, reference: nil, partialReference: nil, flags: []), [token])
                }
            } catch { self.reportError?() }
        }))
    }
    func deleteMessages(ids: [EngineMessage.Id]) {
        let allowed = ids.filter { $0.peerId == localDemoPeerId(id) && $0.namespace == Namespaces.Message.Local }
        update { chat in
            let removed = Set(chat.messages.filter { record in allowed.contains { $0.id == record.localIndex } }.map(\.id))
            chat.messages.removeAll { removed.contains($0.id) }
            for i in chat.messages.indices where chat.messages[i].replyTo.map({ removed.contains($0) }) == true {
                chat.messages[i].replyTo = nil; chat.messages[i].version = (chat.messages[i].version ?? 0) &+ 1
            }
        }
    }
    func editMessage(id: EngineMessage.Id, text: String, media: RequestEditMessageMedia, entities: TextEntitiesMessageAttribute?, webpagePreviewAttribute: WebpagePreviewMessageAttribute?, disableUrlPreview: Bool) {
        updateMessage(id) { value in value.text = text; value.entityData = entities.map(Self.encode) }
        if case let .update(reference) = media {
            persistMedia(reference.media) { [weak self] media, tokens in
                self?.updateMessage(id) { $0.mediaData = [Self.encode(media)]; $0.attachments = Array(Set(($0.attachments ?? []) + tokens)); $0.attachment = nil }
                self?.reservedFiles.subtract(tokens); self?.store.releaseFiles(tokens)
            }
        }
    }
    func persistEditedInlineMedia(id: MessageId, files: [Media]) {
        guard !files.isEmpty, let record = chat?.messages.first(where: { $0.localIndex == id.id }) else { return }
        persistInline(files, record: record) { [weak self] value in
            self?.updateMessage(id) {
                $0.inlineMediaData = value.inlineMediaData
                $0.attachments = Array(Set(($0.attachments ?? []) + (value.attachments ?? [])))
            }
            if let self { self.reservedFiles.subtract(value.attachments ?? []); self.store.releaseFiles(value.attachments ?? []) }
        }
    }
    func quickReplyUpdateShortcut(value: String) {}
    func businessLinkUpdate(message: String, entities: [MessageTextEntity], title: String?) {}
    func loadMore() {}
    func hashtagSearchUpdate(query: String) {}
}

// Cache public document metadata from the saved snapshot so NFT models can be
// resolved as emoji without asking getCustomEmojiDocuments for a gift model id.
func localChatCacheProfileMedia(context: AccountContext, chat: LocalDemoChat, completion: @escaping () -> Void = {}) -> Disposable {
    var files: [MediaId: TelegramMediaFile] = [:]
    for gift in chat.gifts ?? [] {
        guard let value = try? JSONDecoder().decode(StarGift.self, from: gift.data), case let .unique(unique) = value else { continue }
        for attribute in unique.attributes {
            switch attribute {
            case let .model(_, file, _, _), let .pattern(_, file, _): files[file.fileId] = file
            default: break
            }
        }
    }
    if let data = chat.profileMusicData, let file = PostboxDecoder(buffer: MemoryBuffer(data: data)).decodeRootObject() as? TelegramMediaFile { files[file.fileId] = file }
    return (context.account.postbox.transaction { transaction in
        for file in files.values { transaction.storeMediaIfNotPresent(media: file) }
    } |> deliverOnMainQueue).start(completed: completion)
}

func localChatStore(_ context: AccountContext) throws -> LocalDemoStore {
    let store = try LocalDemoStore.shared(directory: URL(fileURLWithPath: context.account.basePath).appendingPathComponent("myakogram-local-chats"))
    store.removedFile = { [weak context] token in
        guard let context else { return }
        let resource = LocalFileReferenceMediaResource(localFilePath: "", randomId: LocalDemoStore.resourceNumber(token))
        let _ = context.account.postbox.mediaBox.removeCachedResources([resource.id], force: true).start()
    }
    return store
}

private func localChatWallpaper(store: LocalDemoStore, chat: LocalDemoChat?) -> TelegramWallpaper? {
    guard let data = chat?.wallpaperData, let wallpaper = try? JSONDecoder().decode(TelegramWallpaperNativeCodable.self, from: data).value else { return nil }
    if case let .image(representations, settings) = wallpaper, let token = chat?.wallpaperImage, let url = try? store.file(token) {
        // App containers may move after an update: resolve the token in the current store.
        let resource = LocalFileReferenceMediaResource(localFilePath: url.path, randomId: LocalDemoStore.resourceNumber(token))
        return .image(representations.map { TelegramMediaImageRepresentation(dimensions: $0.dimensions, resource: resource, progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false) }, settings)
    }
    return wallpaper
}

func localChatController(context: AccountContext, store: LocalDemoStore, id: UUID) -> ViewController {
    let contents = LocalChatContents(context: context, store: store, id: id)
    if let chat = contents.chat { contents.observe(localChatCacheProfileMedia(context: context, chat: chat)) }
    if store.removedFile == nil {
        store.removedFile = { [weak context] token in
            guard let context else { return }
            let resource = LocalFileReferenceMediaResource(localFilePath: "", randomId: LocalDemoStore.resourceNumber(token))
            let _ = context.account.postbox.mediaBox.removeCachedResources([resource.id], force: true).start()
        }
    }
    func prepareWallpaper(_ wallpaper: TelegramWallpaper?, chat: LocalDemoChat?) {
        guard case let .image(representations, _)? = wallpaper else { return }
        for representation in representations {
            guard let resource = representation.resource as? LocalFileReferenceMediaResource,
                  context.account.postbox.mediaBox.completedResourcePath(resource) == nil,
                  let token = chat?.wallpaperImage,
                  let url = try? store.file(token), url.path == resource.localFilePath,
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
            context.account.postbox.mediaBox.storeResourceData(resource.id, data: data, synchronous: true)
        }
    }
    let initialWallpaper = localChatWallpaper(store: store, chat: contents.chat)
    prepareWallpaper(initialWallpaper, chat: contents.chat)
    let controller = ChatControllerImpl(context: context, chatLocation: .customChatContents, subject: .customChatContents(contents: contents), params: ChatControllerParams(forcedWallpaper: initialWallpaper))
    let updateAppearance: () -> Void = { [weak controller, weak contents] in
        guard let controller, let contents, let chat = contents.chat else { return }
        let wallpaper = localChatWallpaper(store: store, chat: chat)
        prepareWallpaper(wallpaper, chat: chat)
        controller.forcedWallpaper = wallpaper
        let effectiveWallpaper = wallpaper ?? context.sharedContext.currentPresentationData.with { $0.chatWallpaper }
        guard controller.isNodeLoaded else { return }
        let pinned = chat.messages.filter { $0.pinned == true }.last.flatMap { record in contents.renderedMessages(chat).first { $0.id.id == record.localIndex } }
        controller.updateChatPresentationInterfaceState(animated: true, interactive: true, { state in
            let state = state.updatedPinnedMessage(pinned.map { ChatPinnedMessage(message: $0, index: 0, totalCount: chat.messages.filter { $0.pinned == true }.count, topMessageId: $0.id) })
            return state.updatedChatWallpaper(effectiveWallpaper).updatedPeerIsBlocked(chat.blocked == true)
                .updatedPeer { _ in
                    let peer = contents.localPeer
                    var peers = SimpleDictionary<PeerId, Peer>(); peers[peer.id] = peer
                    return RenderedPeer(peerId: peer.id, peers: peers, associatedMedia: [:])
                }
        })
        controller.chatBackgroundNode.update(wallpaper: effectiveWallpaper, animated: true)
    }
    contents.observe((contents.profileUpdates |> deliverOnMainQueue).start(next: { _ in updateAppearance() }))
    contents.observe((controller.ready.get() |> filter { $0 } |> take(1) |> deliverOnMainQueue).start(next: { _ in updateAppearance() }))
    let background = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak contents] _ in
        if let contents, contents.store.activeChatId == contents.id { contents.store.setActiveChat(nil) }
    }
    let foreground = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak controller, weak contents] _ in
        if let controller, let contents, controller.navigationController?.topViewController === controller { contents.store.setActiveChat(contents.id) }
    }
    contents.observe(ActionDisposable { NotificationCenter.default.removeObserver(background); NotificationCenter.default.removeObserver(foreground) })
    contents.scheduleIncomingMessage = { [weak controller] in if let controller { localChatIncomingTimer(controller) } }
    contents.openProfile = { [weak controller, weak contents] in if let contents { controller?.push(localChatProfileController(context: context, contents: contents)) } }
    contents.reportError = { [weak controller] in
        let data = context.sharedContext.currentPresentationData.with { $0 }
        controller?.present(textAlertController(context: context, title: nil, text: data.strings.baseLanguageCode.hasPrefix("ru") ? "Не удалось сохранить переписку или вложение. Изменения не применены." : "Could not save the chat or attachment. Changes were not applied.", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]), in: .window(.root))
    }
    return controller
}


extension ChatControllerImpl {
    var localChatContents: LocalChatContents? {
        if case let .customChatContents(contents) = self.subject { return contents as? LocalChatContents }
        return nil
    }
}
