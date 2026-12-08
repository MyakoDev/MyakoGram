import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import TelegramPresentationData
import ItemListUI
import ItemListAvatarAndNameInfoItem
import AccountContext
import PresentationDataUtils
import AlertUI
import LegacyUI
import EntityKeyboard
import EmojiStatusSelectionComponent
import WallpaperGalleryScreen
import PeerInfoScreen

private final class LocalProfileActions {
    let context: AccountContext
    let store: LocalDemoStore
    var changed: (Int32, String) -> Void = { _, _ in }
    var action: (Int32) -> Void = { _ in }
    init(context: AccountContext, store: LocalDemoStore) { self.context = context; self.store = store }
}
private final class LocalProfileFiles {
    let store: LocalDemoStore
    var tokens: [String] = []
    init(store: LocalDemoStore) { self.store = store }
    deinit { store.releaseFiles(tokens) }
}
private enum LocalProfileEntry: ItemListNodeEntry {
    case header(LocalDemoChat, Bool)
    case text(Int32, String)
    case field(Int32, String, String, Bool)
    case toggle(Int32, String, Bool)
    case action(Int32, String, String)
    var stableId: Int32 { switch self { case .header: return 0; case let .text(id, _), let .field(id, _, _, _), let .toggle(id, _, _), let .action(id, _, _): return id } }
    var section: ItemListSectionId { stableId < 2 ? 0 : (stableId < 20 ? 1 : 2) }
    static func < (a: LocalProfileEntry, b: LocalProfileEntry) -> Bool { a.stableId < b.stableId }
    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let actions = arguments as! LocalProfileActions
        switch self {
        case let .header(chat, editing):
            let data = actions.context.sharedContext.currentPresentationData.with { $0 }
            return ItemListAvatarAndNameInfoItem(itemContext: .accountContext(actions.context), presentationData: presentationData, systemStyle: .glass, dateTimeFormat: data.dateTimeFormat, mode: editing ? .editSettings : .generic, peer: EnginePeer(actions.store.localPeer(chat)), presence: nil, label: chat.status, memberCount: nil, state: ItemListAvatarAndNameInfoItemState(editingName: editing ? .personName(firstName: chat.firstName, lastName: chat.lastName, phone: "") : nil), sectionId: section, style: .blocks(withTopInset: false, withExtendedBottomInset: false), editingNameUpdated: { value in if case let .personName(first, last, _) = value { actions.changed(0, first); actions.changed(1, last) } }, avatarTapped: { actions.action(10) })
        case let .text(_, text): return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: section)
        case let .field(id, title, value, multiline):
            if multiline { return ItemListMultilineInputItem(presentationData: presentationData, systemStyle: .glass, text: value, placeholder: title, maxLength: ItemListMultilineInputItemTextLimit(value: 1000, display: true), sectionId: section, style: .blocks, textUpdated: { actions.changed(id, $0) }) }
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(string: title + ": "), text: value, placeholder: title, type: id == 2 ? .username : .regular(capitalization: true, autocorrection: true), clearType: .always, tag: nil, sectionId: section, textUpdated: { actions.changed(id, $0) }, action: {})
        case let .toggle(id, title, value): return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: value, sectionId: section, style: .blocks, updated: { actions.changed(id, $0 ? "1" : "0") })
        case let .action(id, title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: section, style: .blocks, action: { actions.action(id) })
        }
    }
}

func localChatCreateController(context: AccountContext, completed: @escaping (LocalDemoStore, UUID) -> Void) -> ViewController {
    do { return localProfileEditor(context: context, store: try localChatStore(context), chat: LocalDemoChat(), create: true, completed: completed) }
    catch { let data = context.sharedContext.currentPresentationData.with { $0 }; return textAlertController(context: context, title: nil, text: data.strings.baseLanguageCode.hasPrefix("ru") ? "Не удалось открыть хранилище" : "Could not open storage", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]) }
}

private func localProfileEditor(context: AccountContext, store: LocalDemoStore, chat: LocalDemoChat, create: Bool, completed: @escaping (LocalDemoStore, UUID) -> Void) -> ViewController {
    let draft = Atomic(value: chat)
    let value = ValuePromise(chat, ignoreRepeated: true)
    weak var controller: ItemListController?
    var picker: LocalChatAssetPicker?
    let actions = LocalProfileActions(context: context, store: store)
    let files = LocalProfileFiles(store: store)
    func showError() {
        let data = context.sharedContext.currentPresentationData.with { $0 }
        controller?.present(textAlertController(context: context, title: nil, text: data.strings.baseLanguageCode.hasPrefix("ru") ? "Не удалось сохранить данные. Проверьте свободное место." : "Could not save data. Check available storage.", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]), in: .window(.root))
    }
    func change(_ f: (inout LocalDemoChat) -> Void) { let updated = draft.modify { current in var next = current; f(&next); return next }; value.set(updated) }
    actions.changed = { id, value in let text = String(value.prefix(id == 4 ? 1000 : 256)); change { chat in
        switch id { case 0: chat.firstName = text; case 1: chat.lastName = text; case 2: chat.username = text; case 3: chat.displayId = text; case 4: chat.bio = text; case 5: chat.status = text; case 6: chat.online = text == "1"; case 7: chat.premium = text == "1"; case 8: chat.verified = text == "1"; default: break }
    } }
    actions.action = { id in
        guard let controller else { return }
        let data = context.sharedContext.currentPresentationData.with { $0 }; let ru = data.strings.baseLanguageCode.hasPrefix("ru")
        switch id {
        case 10, 15:
            picker = LocalChatAssetPicker { url in
                guard let url else { return }
                defer { try? FileManager.default.removeItem(at: url) }
                guard let token = try? store.importFile(url, ext: "jpg", reserve: true) else { showError(); return }
                files.tokens.append(token)
                change { chat in
                    if id == 10 { chat.avatar = token }
                    else if let url = try? store.file(token) {
                        chat.wallpaperImage = token
                        let imageSize = UIImage(contentsOfFile: url.path)?.size ?? CGSize(width: 1080, height: 1920)
                        let rep = TelegramMediaImageRepresentation(dimensions: PixelDimensions(width: Int32(min(16000, imageSize.width)), height: Int32(min(16000, imageSize.height))), resource: LocalFileReferenceMediaResource(localFilePath: url.path, randomId: LocalDemoStore.resourceNumber(token)), progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)
                        chat.wallpaperData = try? JSONEncoder().encode(TelegramWallpaperNativeCodable(.image([rep], WallpaperSettings())))
                    }
                }
            }
            if let picker {
                let legacy = LegacyController(presentation: .modal(animateIn: true), theme: data.theme)
                picker.close = { [weak legacy] in legacy?.dismiss() }
                legacy.bind(controller: picker.controller); controller.present(legacy, in: .window(.root))
            }
        case 11:
            let selected = draft.with { $0.emojiStatusId }
            let source = controller.navigationBar?.view ?? controller.displayNode.view
            let selection = EmojiStatusSelectionController(context: context, mode: .customStatusSelection(completion: { file, _ in change { $0.emojiStatusId = file?.fileId.id } }), sourceView: source, emojiContent: EmojiPagerContentComponent.emojiInputData(context: context, animationCache: context.animationCache, animationRenderer: context.animationRenderer, isStandalone: false, subject: .channelStatus, hasTrending: false, topReactionItems: [], areUnicodeEmojiEnabled: false, areCustomEmojiEnabled: true, chatPeerId: context.account.peerId, selectedItems: Set(selected.map { [MediaId(namespace: Namespaces.Media.CloudFile, id: $0)] } ?? [])), currentSelection: selected, destinationItemView: { nil })
            controller.present(selection, in: .window(.root))
        case 12:
            let colors: [UInt32] = [0xA855F7, 0xDCEBFE, 0x1D223F, 0xDCEB92, 0xFFD8E1, 0x1F361F]
            let wallpapers = colors.map(TelegramWallpaper.color)
            let gallery = WallpaperGalleryController(context: context, source: .list(wallpapers: wallpapers, central: wallpapers[0], type: .colors))
            gallery.localOnly = true
            gallery.apply = { [weak gallery] entry, _, _, _, _, _ in if case let .wallpaper(wallpaper, _) = entry { change { $0.wallpaperData = try? JSONEncoder().encode(TelegramWallpaperNativeCodable(wallpaper)); $0.wallpaperImage = nil } }; gallery?.dismiss() }
            controller.push(gallery)
        case 13:
            let titles = ru ? ["Красный", "Оранжевый", "Фиолетовый", "Зелёный", "Голубой", "Синий", "Розовый"] : ["Red", "Orange", "Purple", "Green", "Cyan", "Blue", "Pink"]
            let alert = ActionSheetController(presentationData: data)
            alert.setItemGroups([ActionSheetItemGroup(items: titles.enumerated().map { index, title in ActionSheetButtonItem(title: title, color: .accent, action: { [weak alert] in change { $0.profileColor = Int32(index) }; alert?.dismissAnimated() }) }), ActionSheetItemGroup(items: [ActionSheetButtonItem(title: data.strings.Common_Cancel, color: .accent, action: { [weak alert] in alert?.dismissAnimated() })])])
            controller.present(alert, in: .window(.root))
        case 14:
            let form = LocalChatDatePicker(date: draft.with { $0.lastSeen ?? Date() }, done: { date in change { $0.lastSeen = date; $0.online = false } })
            let legacy = LegacyController(presentation: .modal(animateIn: true), theme: data.theme); form.close = { [weak legacy] in legacy?.dismiss() }; legacy.bind(controller: UINavigationController(rootViewController: form)); controller.present(legacy, in: .window(.root))
        case 16:
            change { $0.wallpaperData = nil; $0.wallpaperImage = nil }
        case 20:
            do {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("myako-preview-" + UUID().uuidString)
                let preview = try LocalDemoStore(directory: directory)
                var chat = draft.with { $0 }
                if let token = chat.avatar, let url = try? store.file(token) { chat.avatar = try preview.importFile(url, ext: "jpg") }
                if let token = chat.wallpaperImage, let url = try? store.file(token) {
                    let copied = try preview.importFile(url, ext: "jpg")
                    let copiedUrl = try preview.file(copied)
                    let imageSize = UIImage(contentsOfFile: copiedUrl.path)?.size ?? CGSize(width: 1080, height: 1920)
                    let rep = TelegramMediaImageRepresentation(dimensions: PixelDimensions(width: Int32(min(16000, imageSize.width)), height: Int32(min(16000, imageSize.height))), resource: LocalFileReferenceMediaResource(localFilePath: copiedUrl.path, randomId: LocalDemoStore.resourceNumber(copied)), progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)
                    chat.wallpaperImage = copied
                    chat.wallpaperData = try JSONEncoder().encode(TelegramWallpaperNativeCodable(.image([rep], WallpaperSettings())))
                }
                if chat.messages.isEmpty { var a = LocalDemoMessage(); a.text = ru ? "Привет!" : "Hello!"; a.outgoing = false; a.localIndex = 1; var b = LocalDemoMessage(); b.text = ru ? "Привет 👋" : "Hello 👋"; b.localIndex = 2; chat.messages = [a, b] }
                try preview.update { $0 = [chat] }
                let screen = localChatController(context: context, store: preview, id: chat.id)
                if let chatController = screen as? ChatControllerImpl { chatController.localChatContents?.onDispose = { try? preview.update { $0.removeAll() }; try? FileManager.default.removeItem(at: directory) } }
                controller.push(screen)
            } catch { showError() }
        default: break
        }
    }
    let signal = combineLatest(context.sharedContext.presentationData, value.get()) |> map { data, chat -> (ItemListControllerState, (ItemListNodeState, LocalProfileActions)) in
        let ru = data.strings.baseLanguageCode.hasPrefix("ru")
        let done = ItemListNavigationButton(content: .text(create ? (ru ? "Создать" : "Create") : data.strings.Common_Done), style: .bold, enabled: !chat.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, action: {
            do { try store.update { chats in if let index = chats.firstIndex(where: { $0.id == chat.id }) { var updated = chat; updated.messages = chats[index].messages; chats[index] = updated } else { chats.append(chat) } }; completed(store, chat.id) }
            catch { controller?.present(textAlertController(context: context, title: nil, text: ru ? "Не удалось сохранить переписку" : "Could not save chat", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]), in: .window(.root)) }
        })
        let entries: [LocalProfileEntry] = [.header(chat, true), .text(1, ru ? "Профиль и сообщения хранятся только на этом устройстве." : "The profile and messages stay on this device."), .field(2, "Username", chat.username, false), .field(3, ru ? "ID" : "ID", chat.displayId, false), .field(4, ru ? "Описание" : "About", chat.bio, true), .field(5, ru ? "Статус" : "Status", chat.status, false), .toggle(6, ru ? "В сети" : "Online", chat.online == true), .toggle(7, ru ? "Premium" : "Premium", chat.premium == true), .toggle(8, ru ? "Значок верификации" : "Verified Badge", chat.verified == true), .action(11, ru ? "Emoji-статус" : "Emoji Status", chat.emojiStatusId == nil ? "" : "✓"), .action(12, ru ? "Фон переписки" : "Chat Wallpaper", ""), .action(13, ru ? "Цвет профиля" : "Profile Color", ""), .action(14, ru ? "Последнее посещение" : "Last Seen", chat.lastSeen.map { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .short) } ?? ""), .action(15, ru ? "Фон из галереи" : "Wallpaper from Photos", ""), .action(16, ru ? "Сбросить фон" : "Reset Wallpaper", ""), .action(20, ru ? "Предварительный просмотр" : "Preview", "")]
        return (ItemListControllerState(presentationData: ItemListPresentationData(data), title: .text(create ? (ru ? "Новая переписка" : "New Conversation") : (ru ? "Редактировать профиль" : "Edit Profile")), leftNavigationButton: nil, rightNavigationButton: done, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back)), (ItemListNodeState(presentationData: ItemListPresentationData(data), entries: entries, style: .blocks), actions))
    }
    let result = ItemListController(context: context, state: signal)
    controller = result
    return result
}

func localChatProfileController(context: AccountContext, contents: LocalChatContents) -> ViewController {
    let localProfile = LocalPeerInfoProfile(store: contents.store, id: contents.id, action: { controller, action in
        guard let chat = contents.chat else { return }
        switch action {
        case .edit:
            let editor = localProfileEditor(context: context, store: contents.store, chat: chat, create: false, completed: { [weak controller] _, _ in
                let _ = (controller?.navigationController as? NavigationController)?.popViewController(animated: true)
            })
            controller.push(editor)
        case .delete:
            let data = context.sharedContext.currentPresentationData.with { $0 }
            let ru = data.strings.baseLanguageCode.hasPrefix("ru")
            controller.present(textAlertController(context: context, title: ru ? "Удалить переписку?" : "Delete Chat?", text: ru ? "Профиль, сообщения и вложения будут удалены с этого устройства." : "The profile, messages and attachments will be deleted from this device.", actions: [
                TextAlertAction(type: .genericAction, title: data.strings.Common_Cancel, action: {}),
                TextAlertAction(type: .destructiveAction, title: data.strings.Common_Delete, action: { [weak controller] in
                    do {
                        try contents.store.update { $0.removeAll { $0.id == contents.id } }
                        if let navigation = controller?.navigationController as? NavigationController, let root = navigation.viewControllers.first { navigation.setViewControllers([root], animated: true) }
                    } catch { contents.reportError?() }
                })
            ]), in: .window(.root))
        }
    })
    return PeerInfoScreenImpl(context: context, updatedPresentationData: nil, peerId: localDemoPeerId(contents.id), avatarInitiallyExpanded: false, isOpenedFromChat: true, nearbyPeerDistance: nil, reactionSourceMessageId: nil, callMessages: [], localProfile: localProfile)
}
