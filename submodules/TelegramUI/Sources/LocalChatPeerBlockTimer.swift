import Foundation
import UIKit
import Display
import AccountContext
import LegacyUI

func localChatPeerBlockTimer(context: AccountContext, contents: LocalChatContents, controller: ViewController) {
    let data = context.sharedContext.currentPresentationData.with { $0 }
    let ru = data.strings.baseLanguageCode.hasPrefix("ru")
    let sheet = ActionSheetController(presentationData: data)
    let schedule: (Date) -> Void = { [weak contents] date in
        contents?.update { chat in
            if date <= Date() { chat.blockedByPeer = true; chat.scheduledPeerBlockAt = nil }
            else { chat.scheduledPeerBlockAt = date }
        }
    }
    let choices: [(TimeInterval, String)] = [(0, ru ? "Заблокировать меня сейчас" : "Block Me Now"), (5, ru ? "Через 5 секунд" : "In 5 seconds"), (30, ru ? "Через 30 секунд" : "In 30 seconds"), (60, ru ? "Через минуту" : "In a minute"), (300, ru ? "Через 5 минут" : "In 5 minutes")]
    var items: [ActionSheetItem] = (contents.chat?.blockedByPeer == true ? [] : choices).map { delay, title in
        ActionSheetButtonItem(title: title, action: { [weak sheet] in sheet?.dismissAnimated(); schedule(Date().addingTimeInterval(delay)) })
    }
    items.append(ActionSheetButtonItem(title: ru ? "Выбрать дату и время" : "Choose Date and Time", action: { [weak controller, weak sheet] in
        sheet?.dismissAnimated(); guard let controller else { return }
        let form = LocalChatDatePicker(date: Date().addingTimeInterval(60), minimum: Date().addingTimeInterval(1), done: schedule)
        let legacy = LegacyController(presentation: .modal(animateIn: true), theme: data.theme)
        form.close = { [weak legacy] in legacy?.dismiss() }
        legacy.bind(controller: UINavigationController(rootViewController: form)); controller.present(legacy, in: .window(.root))
    }))
    if contents.chat?.scheduledPeerBlockAt != nil || contents.chat?.blockedByPeer == true {
        items.insert(ActionSheetButtonItem(title: ru ? "Снять блокировку и отменить таймер" : "Unblock and Cancel Timer", action: { [weak contents, weak sheet] in
            contents?.update { $0.blockedByPeer = false; $0.scheduledPeerBlockAt = nil }; sheet?.dismissAnimated()
        }), at: 0)
    }
    sheet.setItemGroups([ActionSheetItemGroup(items: items), ActionSheetItemGroup(items: [ActionSheetButtonItem(title: data.strings.Common_Cancel, action: { [weak sheet] in sheet?.dismissAnimated() })])])
    controller.present(sheet, in: .window(.root))
}
