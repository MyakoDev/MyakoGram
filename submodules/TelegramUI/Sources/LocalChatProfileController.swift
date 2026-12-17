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
    let request = MetaDisposable()
    let catalogRequest = MetaDisposable()
    var importer: LocalChatProfileImport?
    var historyImporter: LocalChatHistoryImport?
    let avatarRequest = MetaDisposable()
    var avatarLoading = false
    var importPercent = 0
    var importProgress = LocalProfileImportProgress(includePublications: false)
    deinit { request.dispose(); catalogRequest.dispose(); avatarRequest.dispose(); historyImporter?.cancel() }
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
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(string: title + ": "), text: value, placeholder: title, type: .regular(capitalization: id != 2 && id != 30, autocorrection: id != 2 && id != 30), clearType: .always, tag: nil, sectionId: section, textUpdated: { actions.changed(id, $0) }, action: {})
        case let .toggle(id, title, value): return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: value, sectionId: section, style: .blocks, updated: { actions.changed(id, $0 ? "1" : "0") })
        case let .action(id, title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: section, style: .blocks, action: { actions.action(id) })
        }
    }
}

func localChatCreateController(context: AccountContext, consent: LocalChatCreationConsent, completed: @escaping (LocalDemoStore, UUID) -> Void) -> ViewController {
    guard consent.consume() else {
        let data = context.sharedContext.currentPresentationData.with { $0 }
        return textAlertController(context: context, title: nil, text: data.strings.baseLanguageCode.hasPrefix("ru") ? "Перед созданием переписки необходимо подтвердить условия использования." : "Please confirm the terms before creating a conversation.", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})])
    }
    do {
        var chat = LocalDemoChat()
        chat.publicationCopyConsentVersion = LocalChatCreationConsent.version
        return localProfileEditor(context: context, store: try localChatStore(context), chat: chat, create: true, completed: completed)
    }
    catch { let data = context.sharedContext.currentPresentationData.with { $0 }; return textAlertController(context: context, title: nil, text: data.strings.baseLanguageCode.hasPrefix("ru") ? "Не удалось открыть хранилище" : "Could not open storage", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]) }
}

private func localProfileEditor(context: AccountContext, store: LocalDemoStore, chat: LocalDemoChat, create: Bool, completed: @escaping (LocalDemoStore, UUID) -> Void) -> ViewController {
    let draft = Atomic(value: chat)
    let value = ValuePromise(chat, ignoreRepeated: true)
    let importStatus = ValuePromise("", ignoreRepeated: true)
    let importBusy = ValuePromise(false, ignoreRepeated: true)
    weak var controller: ItemListController?
    var picker: LocalChatAssetPicker?
    let includePublications = chat.publicationCopyConsentVersion == LocalChatCreationConsent.version
    let actions = LocalProfileActions(context: context, store: store)
    let files = LocalProfileFiles(store: store)
    func showError() {
        let data = context.sharedContext.currentPresentationData.with { $0 }
        controller?.present(textAlertController(context: context, title: nil, text: data.strings.baseLanguageCode.hasPrefix("ru") ? "Не удалось сохранить данные. Проверьте свободное место." : "Could not save data. Check available storage.", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]), in: .window(.root))
    }
    func change(_ f: (inout LocalDemoChat) -> Void) { let updated = draft.modify { current in var next = current; f(&next); return next }; value.set(updated) }
    actions.changed = { id, value in
        let text = String(value.prefix(id == 4 ? 1000 : 256)); change { chat in
        switch id { case 0: chat.firstName = text; case 1: chat.lastName = text; case 2: let username = LocalProfileInput.username(text) ?? text; if chat.username != username { chat.usernames = nil }; chat.username = username; case 3: chat.displayId = text; case 4: chat.bio = text; case 5: chat.status = text; case 6: chat.online = text == "1"; case 7: chat.premium = text == "1"; case 8: chat.verified = text == "1"; case 21: chat.notificationsEnabled = text == "1"; default: break }
    } }
    actions.action = { [weak actions] id in
        guard let controller, let actions else { return }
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
            let selection = EmojiStatusSelectionController(context: context, mode: .customStatusSelection(completion: { file, _ in change { $0.emojiStatusId = file?.fileId.id; $0.emojiStatusData = nil } }), sourceView: source, emojiContent: EmojiPagerContentComponent.emojiInputData(context: context, animationCache: context.animationCache, animationRenderer: context.animationRenderer, isStandalone: false, subject: .channelStatus, hasTrending: false, topReactionItems: [], areUnicodeEmojiEnabled: false, areCustomEmojiEnabled: true, chatPeerId: context.account.peerId, selectedItems: Set(selected.map { [MediaId(namespace: Namespaces.Media.CloudFile, id: $0)] } ?? [])), currentSelection: selected, destinationItemView: { nil })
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
        case 17:
            guard actions.importer == nil, actions.historyImporter == nil, !actions.avatarLoading else { return }
            guard let username = LocalProfileInput.username(draft.with({ $0.username })) else {
                controller.present(textAlertController(context: context, title: nil, text: ru ? "Введите username человека или ссылку t.me в поле Username." : "Enter a person's username or t.me link in the Username field.", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]), in: .window(.root)); return
            }
            importStatus.set(ru ? "Загрузка публичного профиля…" : "Loading public profile…")
            let importer = LocalChatProfileImport(context: context, store: store, keepFile: { files.tokens.append($0) }); actions.importer = importer
            importer.progressUpdated = { [weak actions] progress, stage in
                let percent = progress.percent
                actions?.importProgress = progress; actions?.importPercent = percent
                importStatus.set((ru ? "Импорт профиля: \(percent)% · " : "Profile import: \(percent)% · ") + stage + (ru ? "\nПроцент по завершённым этапам, не по объёму данных." : "\nPercentage of completed stages, not data size."))
            }
            importBusy.set(true)
            importer.start(username: username, includePublications: includePublications) { [weak controller, weak actions] profile, avatar, partial, avatarDone in
                guard controller != nil, let actions else { return }
                actions.importer = nil
                importBusy.set(actions.historyImporter != nil || actions.avatarLoading)
                guard var profile else { importStatus.set(ru ? "Профиль недоступен. Проверьте username и соединение." : "Profile unavailable. Check the username and connection."); return }
                if let avatar {
                    guard let token = try? store.importFile(avatar, ext: "jpg", reserve: true) else { showError(); importStatus.set(ru ? "Не удалось сохранить фото" : "Could not save photo"); return }
                    files.tokens.append(token); profile.avatar = token
                } else if !avatarDone { profile.avatar = draft.with { $0.avatar } }
                change { $0.applyPublicProfile(profile) }
                if !partial { actions.importProgress.complete(.save); actions.importPercent = actions.importProgress.percent }
                var result = partial ? (ru ? "Профиль скопирован не полностью; можно повторить импорт." : "Profile partially copied; you can retry the import.") : (ru ? "Профиль скопирован. Нажмите «Готово», чтобы сохранить." : "Profile copied. Tap Done to save changes.")
                if let report = profile.publicationImportReport { result += "\n" + report.summary(russian: ru) }
                else { result += "\n" + (ru ? "Публикации не запрашивались: условия копирования не подтверждены." : "Publications were not requested: copying terms have not been confirmed.") }
                importStatus.set((ru ? "Импорт профиля: \(actions.importPercent)%\n" : "Profile import: \(actions.importPercent)%\n") + result)
            }
        case 22:
            guard create, actions.importer == nil, actions.historyImporter == nil, !actions.avatarLoading else { return }
            let destination = LocalChatHistoryDestination(store: store, snapshot: { draft.with { $0 } }, transfersReservations: true, save: { values, tokens in
                var next = draft.with { $0 }
                try next.appendImportedMessages(values)
                guard try JSONEncoder().encode(next).count <= 16 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
                files.tokens.append(contentsOf: tokens)
                change { $0 = next }
            })
            localChatImportHistory(context: context, destination: destination, controller: controller, activeChanged: { [weak actions] importer in
                guard let actions else { return }
                actions.historyImporter = importer
                if let importer { importer.changed = { importStatus.set($0) } }
                importBusy.set(importer != nil || actions.importer != nil || actions.avatarLoading)
            }, sourceSelected: { [weak actions] peer in
                guard let actions, case let .user(user) = peer else { return }
                change { chat in
                    if chat.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        chat.firstName = user.firstName ?? ""; chat.lastName = user.lastName ?? ""
                        chat.username = user.addressName ?? ""; chat.displayId = String(user.id.id._internalGetInt64Value())
                    }
                }
                guard draft.with({ $0.avatar == nil }) else { return }
                actions.avatarLoading = true; importBusy.set(true)
                actions.avatarRequest.set(localChatImportAvatar(context: context, user: user).start(next: { [weak actions] url in
                    guard let actions else { return }
                    if let url, draft.with({ $0.avatar == nil }), let token = try? store.importFile(url, ext: "jpg", reserve: true) {
                        files.tokens.append(token); change { $0.avatar = token }
                    }
                    actions.avatarLoading = false
                    importBusy.set(actions.importer != nil || actions.historyImporter != nil)
                }))
            })
        case 18:
            controller.push(localChatGiftPicker(context: context, store: store, selected: { gift in change { $0.addGift(gift) } }))
        case 20:
            do {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("myako-preview-" + UUID().uuidString)
                let preview = try LocalDemoStore(directory: directory)
                var chat = draft.with { $0 }
                if let token = chat.avatar, let url = try? store.file(token) { chat.avatar = try preview.importFile(url, ext: "jpg") }
                if var publications = chat.publications {
                    for index in publications.indices {
                        publications[index].thumbnail = try preview.importFile(store.file(publications[index].thumbnail), ext: "jpg")
                    }
                    chat.publications = publications
                }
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
    let signal = combineLatest(context.sharedContext.presentationData, value.get(), importStatus.get(), importBusy.get()) |> map { data, chat, status, busy -> (ItemListControllerState, (ItemListNodeState, LocalProfileActions)) in
        let ru = data.strings.baseLanguageCode.hasPrefix("ru")
        let done = ItemListNavigationButton(content: .text(create ? (ru ? "Создать" : "Create") : data.strings.Common_Done), style: .bold, enabled: !busy && (chat.username.isEmpty || LocalProfileInput.username(chat.username) != nil) && !chat.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, action: {
            do {
                var saved = false
                try store.update { chats in
                    if let index = chats.firstIndex(where: { $0.id == chat.id }) { var updated = chat; updated.messages = chats[index].messages; updated.blockedByPeer = chats[index].blockedByPeer; updated.scheduledPeerBlockAt = chats[index].scheduledPeerBlockAt; chats[index] = updated; saved = true }
                    else if create { chats.append(chat); saved = true }
                }
                guard saved else { throw CocoaError(.fileNoSuchFile) }
                completed(store, chat.id)
            }
            catch { controller?.present(textAlertController(context: context, title: nil, text: ru ? "Не удалось сохранить переписку" : "Could not save chat", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]), in: .window(.root)) }
        })
        var entries: [LocalProfileEntry] = [.header(chat, true), .text(1, ru ? "Профиль и сообщения хранятся только на этом устройстве." : "The profile and messages stay on this device."), .field(2, "Username", chat.username, false), .field(3, ru ? "ID" : "ID", chat.displayId, false), .field(4, ru ? "Описание" : "About", chat.bio, true), .field(5, ru ? "Статус" : "Status", chat.status, false), .toggle(6, ru ? "В сети" : "Online", chat.online == true), .toggle(7, ru ? "Premium" : "Premium", chat.premium == true), .toggle(8, ru ? "Значок верификации" : "Verified Badge", chat.verified == true), .action(11, ru ? "Emoji-статус" : "Emoji Status", chat.emojiStatusId == nil ? "" : "✓"), .action(12, ru ? "Фон переписки" : "Chat Wallpaper", ""), .action(13, ru ? "Цвет профиля" : "Profile Color", ""), .action(14, ru ? "Последнее посещение" : "Last Seen", chat.lastSeen.map { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .short) } ?? ""), .action(15, ru ? "Фон из галереи" : "Wallpaper from Photos", ""), .action(16, ru ? "Сбросить фон" : "Reset Wallpaper", ""), .action(17, ru ? "Импортировать профиль по username" : "Import Profile by Username", ""), .action(18, ru ? "Добавить подарок" : "Add Gift", "\(chat.gifts?.count ?? 0)"), .text(19, status.isEmpty ? (ru ? "Импорт получает только публичные данные. ID сохраняется как подпись профиля; сообщения остаются на устройстве." : "Import reads public data only. ID is display metadata; messages stay on this device.") : status), .action(20, ru ? "Предварительный просмотр" : "Preview", ""), .toggle(21, ru ? "Уведомления о сообщениях по таймеру" : "Timer Message Notifications", chat.notificationsEnabled == true)] .sorted()
        if create { entries.append(.action(22, ru ? "Импортировать переписку" : "Import Conversation", chat.messages.isEmpty ? "" : "\(chat.messages.count)")); entries.sort() }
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
        case .importHistory:
            localChatImportHistory(context: context, contents: contents, controller: controller)
        case .edit:
            let openEditor: (LocalDemoChat) -> Void = { [weak controller] approvedChat in
                guard let controller else { return }
                let editor = localProfileEditor(context: context, store: contents.store, chat: approvedChat, create: false, completed: { [weak controller] _, _ in
                    let _ = (controller?.navigationController as? NavigationController)?.popViewController(animated: true)
                })
                controller.push(editor)
            }
            if chat.publicationCopyConsentVersion == LocalChatCreationConsent.version { openEditor(chat) }
            else {
                // Older profiles never accepted the expanded author-permission notice.
                requestLocalChatCreationConsent(context: context, from: controller, approved: { consent in
                    guard consent.consume() else { return }
                    var approvedChat = chat
                    approvedChat.publicationCopyConsentVersion = LocalChatCreationConsent.version
                    openEditor(approvedChat)
                })
            }
        case .toggleEditing:
            contents.sendingOutgoing = true
            contents.update { $0.editingHidden = $0.editingHidden != true }
        case .mute:
            contents.update { $0.muted = $0.muted != true }
        case .call:
            let data = context.sharedContext.currentPresentationData.with { $0 }
            controller.present(textAlertController(context: context, title: nil, text: data.strings.baseLanguageCode.hasPrefix("ru") ? "Звонки для созданной переписки недоступны." : "Calls are unavailable for this conversation.", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]), in: .window(.root))
        case .search, .openMessage:
            let screen = localChatController(context: context, store: contents.store, id: contents.id)
            if let screen = screen as? ChatControllerImpl, let target = screen.localChatContents {
                target.observe((screen.ready.get() |> filter { $0 } |> take(1) |> deliverOnMainQueue).start(next: { [weak screen] _ in
                    guard let screen else { return }
                    if case let .openMessage(index) = action, let message = contents.renderedMessages(chat).first(where: { $0.id.id == index }) { screen.navigateToMessage(from: nil, to: .index(message.index), forceInCurrentChat: true) }
                    else { screen.beginMessageSearch("") }
                }))
            }
            controller.push(screen)
        case .contact:
            contents.update { $0.isContact = $0.isContact != true }
        case .peerBlock:
            localChatPeerBlockTimer(context: context, contents: contents, controller: controller)
        case .block:
            let data = context.sharedContext.currentPresentationData.with { $0 }
            let ru = data.strings.baseLanguageCode.hasPrefix("ru")
            if chat.blocked == true { contents.update { $0.setBlocked(false) }; return }
            controller.present(textAlertController(context: context, title: data.strings.Conversation_BlockUser, text: ru ? "Заблокировать собеседника? Новые сообщения и таймеры этой переписки будут отключены." : "Block this person? New messages and timers in this conversation will be disabled.", actions: [TextAlertAction(type: .genericAction, title: data.strings.Common_Cancel, action: {}), TextAlertAction(type: .destructiveAction, title: data.strings.Conversation_BlockUser, action: { contents.update { $0.setBlocked(true) } })]), in: .window(.root))
        case .addGift:
            controller.push(localChatGiftPicker(context: context, store: contents.store, selected: { gift in contents.update { $0.addGift(gift) } }))
        case let .gift(id):
            guard let gift = chat.gifts?.first(where: { $0.id == id }) else { return }
            let data = context.sharedContext.currentPresentationData.with { $0 }
            let ru = data.strings.baseLanguageCode.hasPrefix("ru")
            let sheet = ActionSheetController(presentationData: data)
            var items: [ActionSheetItem] = [ActionSheetTextItem(title: gift.title)]
            if let slug = gift.slug {
                items.append(ActionSheetButtonItem(title: ru ? "Скопировать ссылку" : "Copy Link", action: { [weak sheet] in UIPasteboard.general.string = "https://t.me/nft/" + slug; sheet?.dismissAnimated() }))
            }
if chat.editingHidden != true { items.append(ActionSheetButtonItem(title: data.strings.Common_Delete, color: .destructive, action: { [weak sheet] in contents.update { $0.gifts?.removeAll { $0.id == id } }; sheet?.dismissAnimated() })) }
            sheet.setItemGroups([ActionSheetItemGroup(items: items), ActionSheetItemGroup(items: [ActionSheetButtonItem(title: data.strings.Common_Cancel, action: { [weak sheet] in sheet?.dismissAnimated() })])])
            controller.present(sheet, in: .window(.root))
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

private func localChatGiftPicker(context: AccountContext, store: LocalDemoStore, selected: @escaping (LocalDemoGift) -> Void) -> ViewController {
    let actions = LocalProfileActions(context: context, store: store)
    let gifts = ValuePromise<[LocalDemoGift]>([], ignoreRepeated: true)
    let currentGifts = Atomic<[LocalDemoGift]>(value: [])
    let input = ValuePromise("", ignoreRepeated: true)
    let currentInput = Atomic(value: "")
    let busy = ValuePromise(false, ignoreRepeated: true)
    var isBusy = false
    var requestId = UUID()
    weak var controller: ItemListController?
    actions.changed = { _, value in let _ = currentInput.swap(value); input.set(value) }
    func error() {
        guard let controller else { return }
        let data = context.sharedContext.currentPresentationData.with { $0 }
        controller.present(textAlertController(context: context, title: nil, text: data.strings.baseLanguageCode.hasPrefix("ru") ? "Не удалось загрузить подарок. Проверьте ссылку и соединение." : "Could not load the gift. Check the link and connection.", actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]), in: .window(.root))
    }
    func choose(_ gift: LocalDemoGift) {
        selected(gift)
        let _ = (controller?.navigationController as? NavigationController)?.popViewController(animated: true)
    }
    actions.action = { [weak actions] id in
        guard let actions else { return }
        if id == 32 {
            guard let controller, !currentGifts.with({ $0.isEmpty }) else { error(); return }
            localChatPresentGiftCatalog(context: context, controller: controller, gifts: currentGifts.with({ $0 }), selected: choose)
            return
        }
        guard id == 31, !isBusy, let slug = LocalProfileInput.giftSlug(currentInput.with({ $0 })) else { if id == 31 { error() }; return }
        isBusy = true; busy.set(true)
        let token = UUID(); requestId = token
        actions.request.set((context.engine.payments.getUniqueStarGift(slug: slug) |> deliverOnMainQueue).start(next: { value in
            guard requestId == token else { return }
            requestId = UUID(); isBusy = false; busy.set(false)
            if let gift = localChatGift(.unique(value)) { choose(gift) } else { error() }
        }, error: { _ in
            guard requestId == token else { return }
            requestId = UUID(); isBusy = false; busy.set(false); error()
        }))
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak actions] in
            guard requestId == token, let actions else { return }
            requestId = UUID(); actions.request.set(nil); isBusy = false; busy.set(false); error()
        }
    }
    actions.catalogRequest.set(context.engine.payments.keepStarGiftsUpdated().start())
    actions.request.set((context.engine.payments.cachedStarGifts() |> deliverOnMainQueue).start(next: { values in
        let mapped = Array((values ?? []).prefix(100)).compactMap(localChatGift)
        let _ = currentGifts.swap(mapped); gifts.set(mapped)
    }))
    let signal = combineLatest(context.sharedContext.presentationData, gifts.get(), input.get(), busy.get()) |> map { data, gifts, input, busy -> (ItemListControllerState, (ItemListNodeState, LocalProfileActions)) in
        let ru = data.strings.baseLanguageCode.hasPrefix("ru")
        let entries: [LocalProfileEntry] = [.text(1, ru ? "Выберите подарок или вставьте ссылку на коллекционный подарок. Добавляется изображение и описание; покупки и передачи не происходит." : "Choose a gift or paste a collectible gift link. Only its appearance and description are added; no purchase or transfer occurs."), .field(30, "NFT", input, false), .action(31, busy ? (ru ? "Загрузка…" : "Loading…") : (ru ? "Добавить по ссылке" : "Add from Link"), ""), .action(32, ru ? "Выбрать обычный подарок" : "Choose a Regular Gift", gifts.isEmpty ? (ru ? "Загрузка…" : "Loading…") : "\(gifts.count)")]
        return (ItemListControllerState(presentationData: ItemListPresentationData(data), title: .text(ru ? "Добавить подарок" : "Add Gift"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back)), (ItemListNodeState(presentationData: ItemListPresentationData(data), entries: entries, style: .blocks), actions))
    }
    let result = ItemListController(context: context, state: signal); controller = result
    return result
}
