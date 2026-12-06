import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import TelegramPresentationData
import ItemListUI
import AccountContext
import LegacyUI
import AlertUI
import PresentationDataUtils

private final class LocalDemoActions {
    var action: (Int) -> Void = { _ in }
    var bubble: ((LocalDemoChat, LocalDemoMessage) -> ListViewItem)?
}
private enum LocalDemoEntry: ItemListNodeEntry {
    case text(Int32, String)
    case action(Int32, String, Int)
    case message(Int32, LocalDemoChat, LocalDemoMessage)
    var stableId: Int32 { switch self { case let .text(id, _), let .action(id, _, _), let .message(id, _, _): return id } }
    var section: ItemListSectionId { return stableId < 10 ? 0 : 1 }
    static func < (a: LocalDemoEntry, b: LocalDemoEntry) -> Bool { a.stableId < b.stableId }
    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let actions = arguments as! LocalDemoActions
        switch self {
        case let .text(_, text): return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: section)
        case let .action(_, title, value): return ItemListDisclosureItem(presentationData: presentationData, title: title, label: "", sectionId: section, style: .blocks, action: { actions.action(value) })
        case let .message(_, chat, message): return actions.bubble!(chat, message)
        }
    }
}

public func myakoGramLocalChatsController(context: AccountContext) -> ViewController {
    let store: LocalDemoStore
    do { store = try LocalDemoStore(directory: URL(fileURLWithPath: context.account.basePath).appendingPathComponent("myakogram-local-chats")) }
    catch {
        let data = context.sharedContext.currentPresentationData.with { $0 }
        return textAlertController(context: context, title: data.strings.baseLanguageCode.hasPrefix("ru") ? "Локальные чаты" : "Local Chats", text: data.strings.baseLanguageCode.hasPrefix("ru") ? "Не удалось открыть локальное хранилище. Существующие данные сохранены." : "Could not open local storage. Existing data was preserved.", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})])
    }
    store.removedFile = { token in
        let resource = LocalFileReferenceMediaResource(localFilePath: "", randomId: LocalDemoStore.resourceNumber(token))
        let _ = context.account.postbox.mediaBox.removeCachedResources([resource.id], force: true).start()
    }
    return localDemoScreen(context: context, store: store, chatId: nil)
}

private func localDemoScreen(context: AccountContext, store: LocalDemoStore, chatId: UUID?, revision: ValuePromise<UUID> = ValuePromise(UUID())) -> ViewController {
    var push: ((ViewController) -> Void)?
    var present: ((ViewController) -> Void)?
    let actions = LocalDemoActions()
    func refresh() { revision.set(UUID()) }
    func failure() {
        let data = context.sharedContext.currentPresentationData.with { $0 }
        present?(textAlertController(context: context, title: nil, text: data.strings.baseLanguageCode.hasPrefix("ru") ? "Не удалось сохранить. Изменения не применены." : "Could not save. Changes were not applied.", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]))
    }
    func update(_ f: (inout [LocalDemoChat]) -> Void) -> Bool {
        do { try store.update(f); refresh(); return true } catch { failure(); return false }
    }
    func edit(chat: LocalDemoChat, message: LocalDemoMessage?) {
        let data = context.sharedContext.currentPresentationData.with { $0 }
        let ru = data.strings.baseLanguageCode.hasPrefix("ru")
        let form = LocalDemoForm(chat: chat, message: message, store: store, ru: ru)
        let legacy = LegacyController(presentation: .modal(animateIn: true), theme: data.theme)
        form.close = { [weak legacy] in legacy?.dismiss() }
        form.save = { chat, message in
            return update { chats in
                if let message {
                    guard let index = chats.firstIndex(where: { $0.id == chat.id }) else { return }
                    if let old = chats[index].messages.firstIndex(where: { $0.id == message.id }) { chats[index].messages[old] = message }
                    else { chats[index].messages.append(message) }
                } else if let index = chats.firstIndex(where: { $0.id == chat.id }) { chats[index] = chat }
                else { chats.append(chat) }
            }
        }
        let nav = UINavigationController(rootViewController: form)
        nav.isModalInPresentation = true
        nav.navigationBar.tintColor = data.theme.list.itemAccentColor
        nav.view.backgroundColor = data.theme.list.blocksBackgroundColor
        nav.overrideUserInterfaceStyle = data.theme.overallDarkAppearance ? .dark : .light
        legacy.bind(controller: nav); present?(legacy)
    }
    actions.action = { value in
        let data = context.sharedContext.currentPresentationData.with { $0 }
        let ru = data.strings.baseLanguageCode.hasPrefix("ru")
        if chatId == nil {
            if value == -1 { edit(chat: LocalDemoChat(), message: nil) }
            else if store.chats.indices.contains(value) { push?(localDemoScreen(context: context, store: store, chatId: store.chats[value].id, revision: revision)) }
            return
        }
        guard let chat = store.chats.first(where: { $0.id == chatId }) else { return }
        switch value {
        case -1: edit(chat: chat, message: nil)
        case -2, -3:
            var message = LocalDemoMessage(); message.outgoing = value == -2
            edit(chat: chat, message: message)
        case -4:
            present?(textAlertController(context: context, title: ru ? "Удалить локальный чат?" : "Delete Local Chat?", text: chat.title, actions: [TextAlertAction(type: .genericAction, title: data.strings.Common_Cancel, action: {}), TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: { _ = update { $0.removeAll { $0.id == chat.id } } })]))
        default:
            guard chat.messages.indices.contains(value) else { return }
            let message = chat.messages[value]
            // A separate native action sheet keeps demo actions out of real chat menus.
            present?(textAlertController(context: context, title: ru ? "Локальное сообщение" : "Local Message", text: String(message.text.prefix(150)), actions: [TextAlertAction(type: .genericAction, title: ru ? "Изменить" : "Edit", action: { edit(chat: chat, message: message) }), TextAlertAction(type: .defaultAction, title: ru ? "Удалить" : "Delete", action: {
                _ = update { chats in
                    guard let index = chats.firstIndex(where: { $0.id == chat.id }) else { return }
                    chats[index].messages.removeAll { $0.id == message.id }
                    for i in chats[index].messages.indices where chats[index].messages[i].replyTo == message.id { chats[index].messages[i].replyTo = nil }
                }
            }), TextAlertAction(type: .genericAction, title: data.strings.Common_Cancel, action: {})]))
        }
    }
    let signal = combineLatest(context.sharedContext.presentationData, revision.get()) |> map { data, _ -> (ItemListControllerState, (ItemListNodeState, LocalDemoActions)) in
        let ru = data.strings.baseLanguageCode.hasPrefix("ru")
        // Invalidate native text/media layouts after a demo edit without writing Message records.
        let renderVersion = UInt32.random(in: 0 ... UInt32.max)
        let chat = store.chats.first(where: { $0.id == chatId })
        var entries: [LocalDemoEntry] = []
        if chatId == nil {
            entries.append(.text(0, ru ? "Демонстрационные переписки хранятся только на этом устройстве и не отправляются в Telegram." : "Demo conversations stay on this device and are never sent to Telegram."))
            entries.append(.action(1, ru ? "Создать фейк-чат" : "Create Demo Chat", -1))
            for (index, chat) in store.chats.enumerated() { entries.append(.action(Int32(10 + index), chat.title, index)) }
        } else if let chat {
            entries.append(.text(0, (ru ? "Локальный чат · " : "Local Chat · ") + chat.title + "\n" + [chat.username, chat.displayId, chat.bio, chat.status].filter { !$0.isEmpty }.joined(separator: " · ")))
            entries.append(.action(1, ru ? "Изменить профиль" : "Edit Profile", -1))
            entries.append(.action(2, ru ? "Добавить исходящее" : "Add Outgoing", -2))
            entries.append(.action(3, ru ? "Добавить входящее" : "Add Incoming", -3))
            entries.append(.action(4, ru ? "Удалить чат" : "Delete Chat", -4))
            let formatter = DateFormatter(); formatter.dateStyle = .medium; formatter.timeStyle = .short
            for (position, pair) in chat.messages.enumerated().sorted(by: { $0.element.date < $1.element.date }).enumerated() {
                let index = pair.offset; let message = pair.element
                // UUIDs are storage identities. Row indices are transient display identifiers.
                entries.append(.message(Int32(10 + position * 3), chat, message))
                entries.append(.action(Int32(11 + position * 3), formatter.string(from: message.date) + (message.read ? " ✓✓" : " ✓"), index))
            }
        } else { entries.append(.text(0, ru ? "Локальный чат удалён" : "Local chat deleted")) }
        actions.bubble = { [weak actions] chat, record in
            let peer = PeerId(namespace: Namespaces.Peer.Empty, id: ._internalFromInt64Value(1))
            let selfPeer = PeerId(namespace: Namespaces.Peer.Empty, id: ._internalFromInt64Value(2))
            func user(_ id: PeerId, name: String) -> TelegramUser { return TelegramUser(id: id, accessHash: nil, firstName: name, lastName: "", username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil) }
            var peers = SimpleDictionary<PeerId, Peer>(); peers[peer] = user(peer, name: chat.title); peers[selfPeer] = user(selfPeer, name: ru ? "Вы" : "You")
            let number = Int32((chat.messages.firstIndex(where: { $0.id == record.id }) ?? 0) + 1)
            var attributes: [MessageAttribute] = []
            var replies = SimpleDictionary<MessageId, Message>()
            func make(_ m: LocalDemoMessage, number: Int32, attrs: [MessageAttribute], media: [Media], replies: SimpleDictionary<MessageId, Message>) -> Message {
                return Message(stableId: UInt32(number), stableVersion: renderVersion, id: MessageId(peerId: peer, namespace: Namespaces.Message.Local, id: number), globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: Int32(clamping: Int64(m.date.timeIntervalSince1970)), flags: m.outgoing ? [] : [.Incoming], tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: nil, author: peers[m.outgoing ? selfPeer : peer], text: m.text, attributes: attrs, media: media, peers: peers, associatedMessages: replies, associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
            }
            if let reply = chat.messages.first(where: { $0.id == record.replyTo }), let idx = chat.messages.firstIndex(where: { $0.id == reply.id }) {
                let value = make(reply, number: Int32(idx + 1), attrs: [], media: [], replies: SimpleDictionary())
                replies[value.id] = value
                attributes.append(ReplyMessageAttribute(messageId: value.id, threadMessageId: nil, quote: nil, isQuote: false, innerSubject: nil))
            }
            if !record.reaction.isEmpty { attributes.append(ReactionsMessageAttribute(canViewList: false, isTags: false, reactions: [MessageReaction(value: .builtin(record.reaction), count: 1, chosenOrder: 0)], recentPeers: [], topPeers: [])) }
            var media: [Media] = []
            if let token = record.attachment, let url = try? store.file(token) {
                let mediaNumber = LocalDemoStore.resourceNumber(token)
                let resource = LocalFileReferenceMediaResource(localFilePath: url.path, randomId: mediaNumber, isUniquelyReferencedTemporaryFile: false)
                let size = PixelDimensions(width: record.width, height: record.height)
                if record.video {
                    media.append(TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: mediaNumber), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "video/quicktime", size: nil, attributes: [.Video(duration: record.duration, size: size, flags: [], preloadSize: nil, coverTime: nil, videoCodec: nil)], alternativeRepresentations: []))
                } else {
                    let rep = TelegramMediaImageRepresentation(dimensions: size, resource: resource, progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)
                    media.append(TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: mediaNumber), representations: [rep], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: []))
                }
            }
            let message = make(record, number: number, attrs: attributes, media: media, replies: replies)
            return context.sharedContext.makeLocalChatMessagePreviewItem(context: context, messages: [message], read: record.read, rotated: false, theme: data.theme, strings: data.strings, wallpaper: data.chatWallpaper, fontSize: data.chatFontSize, chatBubbleCorners: data.chatBubbleCorners, dateTimeFormat: data.dateTimeFormat, nameOrder: data.nameDisplayOrder, forcedResourceStatus: FileMediaResourceStatus(mediaStatus: .fetchStatus(.Local), fetchStatus: .Local), tapMessage: { _ in if let index = chat.messages.firstIndex(where: { $0.id == record.id }) { actions?.action(index) } }, clickThroughMessage: nil, backgroundNode: nil, availableReactions: nil, accountPeer: nil, isCentered: false, isPreview: true, isStandalone: true, rank: nil, rankRole: nil)
        }
        return (ItemListControllerState(presentationData: ItemListPresentationData(data), title: .text(chatId == nil ? (ru ? "Локальные чаты" : "Local Chats") : (ru ? "Локальный чат" : "Local Chat")), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back)), (ItemListNodeState(presentationData: ItemListPresentationData(data), entries: entries, style: .blocks), actions))
    }
    let controller = ItemListController(context: context, state: signal)
    push = { [weak controller] in controller?.push($0) }
    present = { [weak controller] in controller?.present($0, in: .window(.root)) }
    return controller
}
