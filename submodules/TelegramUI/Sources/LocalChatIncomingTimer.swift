import Foundation
import Display
import TelegramCore
import LegacyUI
import UIKit

func localChatIncomingTimer(_ controller: ChatControllerImpl) {
    guard let contents = controller.localChatContents, contents.chat?.blocked != true,
          controller.presentationInterfaceState.interfaceState.editMessage == nil else { return }
    let data = controller.context.sharedContext.currentPresentationData.with { $0 }
    let ru = data.strings.baseLanguageCode.hasPrefix("ru")
    let sheet = ActionSheetController(presentationData: data)
    let send: (Date) -> Void = { [weak controller, weak contents] date in
        guard let controller, let contents, contents.chat?.blocked != true else { return }
        contents.sendingOutgoing = false
        localChatEnableNotifications(contents)
        controller.chatDisplayNode.sendCurrentMessage(scheduleTime: Int32(clamping: Int64(max(Date().addingTimeInterval(1).timeIntervalSince1970, date.timeIntervalSince1970))))
    }
    let choices: [(TimeInterval, String)] = [(5, ru ? "Через 5 секунд" : "In 5 seconds"), (30, ru ? "Через 30 секунд" : "In 30 seconds"), (60, ru ? "Через минуту" : "In a minute"), (300, ru ? "Через 5 минут" : "In 5 minutes")]
    var items: [ActionSheetItem] = [ActionSheetTextItem(title: ru ? "Когда собеседник напишет? Таймер сохраняется на устройстве. В фоне сообщение может появиться при возвращении в приложение." : "When should they reply? The timer stays on this device. While in the background, delivery may wait until you reopen the app.")]
    items += choices.map { delay, title in ActionSheetButtonItem(title: title, action: { [weak sheet] in sheet?.dismissAnimated(); send(Date().addingTimeInterval(delay)) }) }
    items.append(ActionSheetButtonItem(title: ru ? "Выбрать дату и время" : "Choose Date and Time", action: { [weak controller, weak sheet] in
        sheet?.dismissAnimated()
        guard let controller else { return }
        let form = LocalChatDatePicker(date: Date().addingTimeInterval(60), minimum: Date().addingTimeInterval(1), done: send)
        let legacy = LegacyController(presentation: .modal(animateIn: true), theme: data.theme)
        form.close = { [weak legacy] in legacy?.dismiss() }
        legacy.bind(controller: UINavigationController(rootViewController: form))
        controller.present(legacy, in: .window(.root))
    }))
    let pending = contents.chat?.messages.filter { $0.scheduledAt != nil } ?? []
    if !pending.isEmpty {
        items.append(ActionSheetButtonItem(title: ru ? "Отменить таймеры (\(pending.count))" : "Cancel Timers (\(pending.count))", color: .destructive, action: { [weak sheet, weak contents] in
            sheet?.dismissAnimated(); contents?.update { $0.messages.removeAll { $0.scheduledAt != nil } }
        }))
    }
    sheet.setItemGroups([ActionSheetItemGroup(items: items), ActionSheetItemGroup(items: [ActionSheetButtonItem(title: data.strings.Common_Cancel, action: { [weak sheet] in sheet?.dismissAnimated() })])])
    controller.present(sheet, in: .window(.root))
}
