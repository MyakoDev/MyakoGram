import Foundation
import UIKit
import Postbox
import SwiftSignalKit
import TelegramCore
import AccountContext
import Display
import ContextUI
import LegacyUI
import TelegramPresentationData
import ChatControllerInteraction
import ChatPresentationInterfaceState
import AppBundle
import EntityKeyboard
import EmojiStatusSelectionComponent

func localChatMessageMenu(contents: LocalChatContents, message: Message, interaction: ChatControllerInteraction, interface: ChatPanelInterfaceInteraction) -> ContextController.Items {
    let data = contents.context.sharedContext.currentPresentationData.with { $0 }
    let ru = data.strings.baseLanguageCode.hasPrefix("ru")
    let record = contents.chat?.messages.first { $0.localIndex == message.id.id }
    var items: [ContextMenuItem] = []
    func action(_ title: String, icon: String? = nil, _ f: @escaping () -> Void) {
        items.append(.action(ContextMenuActionItem(text: title, icon: { theme in icon.flatMap { generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/" + $0), color: theme.contextMenu.primaryColor) } }, action: { _, done in done(.default); f() })))
    }
    action(ru ? "Ответить" : "Reply", icon: "Reply") { interface.setupReplyMessage(message.id, nil, { _, completion in completion() }) }
    if !contents.editingControlsHidden || record?.outgoing == true {
        action(data.strings.Conversation_MessageDialogEdit, icon: "Edit") { interface.setupEditMessage(message.id, { _ in }) }
    }
    if !contents.editingControlsHidden { action(record?.outgoing == false ? (ru ? "Сделать исходящим" : "Make Outgoing") : (ru ? "Сделать входящим" : "Make Incoming")) { contents.updateMessage(message.id) { $0.outgoing.toggle() } } }
    action(data.strings.Conversation_ContextMenuCopy, icon: "Copy") { UIPasteboard.general.setItems([["public.utf8-plain-text": message.text]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(900)]) }
    if !contents.editingControlsHidden {
    action(ru ? "Дата и время" : "Date and Time") {
        let picker = LocalChatDatePicker(date: record?.date ?? Date(), done: { date in contents.updateMessage(message.id) { $0.date = date } })
        let legacy = LegacyController(presentation: .modal(animateIn: true), theme: data.theme)
        picker.close = { [weak legacy] in legacy?.dismiss() }; legacy.bind(controller: UINavigationController(rootViewController: picker))
        interaction.presentController(legacy, nil)
    }
    action(record?.read == false ? (ru ? "Отметить прочитанным" : "Mark Read") : (ru ? "Отметить непрочитанным" : "Mark Unread")) { contents.updateMessage(message.id) { $0.read.toggle() } }
    }
    action(ru ? "Реакции" : "Reactions", icon: "Smile") {
        interaction.presentController(localChatReactionSheet(contents: contents, messageId: message.id), nil)
    }
    action(record?.pinned == true ? (ru ? "Открепить" : "Unpin") : (ru ? "Закрепить" : "Pin"), icon: "Pin") { contents.updateMessage(message.id) { $0.pinned = !($0.pinned ?? false) } }
    items.append(.separator)
    items.append(.action(ContextMenuActionItem(text: data.strings.Conversation_ContextMenuDelete, textColor: .destructive, icon: { theme in generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Delete"), color: theme.contextMenu.destructiveColor) }, action: { _, done in done(.dismissWithoutContent); contents.deleteMessages(ids: [message.id]) })))
    return ContextController.Items(content: .list(items))
}

func localChatReactionSheet(contents: LocalChatContents, messageId: MessageId) -> ActionSheetController {
    let data = contents.context.sharedContext.currentPresentationData.with { $0 }
    let ru = data.strings.baseLanguageCode.hasPrefix("ru")
    let sheet = ActionSheetController(presentationData: data)
    let buttons = ["👍", "❤️", "🔥", "👏", "😁", "👎", ""].map { emoji in
        ActionSheetButtonItem(title: emoji.isEmpty ? (ru ? "Убрать реакцию" : "Remove Reaction") : emoji, color: .accent, action: { [weak sheet] in contents.updateMessage(messageId) { $0.reaction = emoji; $0.reactionFileData = nil }; sheet?.dismissAnimated() })
    }
    let premium = ActionSheetButtonItem(title: ru ? "Premium-реакции" : "Premium Reactions", action: { [weak sheet, weak contents] in
        guard let contents, let window = contents.context.sharedContext.mainWindow, let source = window.viewController?.view else { return }
        let context = contents.context
        let picker = EmojiStatusSelectionController(context: context, mode: .customStatusSelection(completion: { [weak contents] file, _ in
            guard let contents else { return }
            let apply = {
                contents.updateMessage(messageId) { record in
                    record.reaction = file.flatMap { TelegramMediaFile.Accessor($0).customEmojiAlt } ?? ""
                    record.reactionFileData = file.map { value in let encoder = PostboxEncoder(); encoder.encodeRootObject(value); return encoder.makeData() }
                }
            }
            if let file {
                contents.observe((context.account.postbox.transaction { transaction in transaction.storeMediaIfNotPresent(media: file) } |> deliverOnMainQueue).start(completed: apply))
            } else { apply() }
        }), sourceView: source, emojiContent: EmojiPagerContentComponent.emojiInputData(context: context, animationCache: context.animationCache, animationRenderer: context.animationRenderer, isStandalone: false, subject: .channelStatus, hasTrending: false, topReactionItems: [], areUnicodeEmojiEnabled: false, areCustomEmojiEnabled: true, chatPeerId: context.account.peerId, selectedItems: [], forceHasPremium: true), currentSelection: nil, destinationItemView: { nil })
        sheet?.dismissAnimated()
        window.present(picker, on: .root)
    })
    sheet.setItemGroups([ActionSheetItemGroup(items: buttons + [premium]), ActionSheetItemGroup(items: [ActionSheetButtonItem(title: data.strings.Common_Cancel, color: .accent, action: { [weak sheet] in sheet?.dismissAnimated() })])])
    return sheet
}
