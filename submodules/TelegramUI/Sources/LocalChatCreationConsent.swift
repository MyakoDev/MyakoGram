import Foundation
import Display
import AccountContext
import AlertUI
import PresentationDataUtils

// A fresh, one-use approval for each creation. No saved preference can skip it.
final class LocalChatCreationConsent {
    static let version = 1
    enum State { case pending, declined, approved, consumed }
    private(set) var state: State = .pending
    fileprivate init() {}
    fileprivate func approve() -> Bool {
        guard state == .pending else { return false }
        state = .approved; return true
    }
    fileprivate func decline() { if state == .pending { state = .declined } }
    func consume() -> Bool {
        guard state == .approved else { return false }
        state = .consumed; return true
    }
    static func notice(russian: Bool) -> String {
        return russian ? "Подтверждаю, что создаю вымышленную переписку только для шутки, макета или личного тестирования. Не буду выдавать её за подлинную и использовать для обмана, мошенничества, травли или причинения вреда. Подтверждаю, что имею разрешение автора на копирование используемых фото и сохранённых публикаций. Импорт будет автоматически получать доступные публикации; защищённые записи копироваться не будут." : "I confirm that this fictional conversation is for jokes, mockups or personal testing only. I will not present it as authentic or use it for deception, fraud, harassment or harm. I confirm that I have the author’s permission to copy the photos and saved publications I use. Import will automatically fetch available publications; protected items will not be copied."
    }
}

func requestLocalChatCreationConsent(context: AccountContext, from controller: ViewController, approved: @escaping (LocalChatCreationConsent) -> Void) {
    let strings = context.sharedContext.currentPresentationData.with { $0.strings }
    let ru = strings.baseLanguageCode.hasPrefix("ru")
    let consent = LocalChatCreationConsent()
    controller.present(textAlertController(context: context, title: ru ? "Перед созданием переписки" : "Before Creating a Chat", text: LocalChatCreationConsent.notice(russian: ru), actions: [
        TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: { consent.decline() }),
        TextAlertAction(type: .defaultAction, title: ru ? "Согласен, продолжить" : "Agree and Continue", action: { [weak controller] in
            guard controller != nil, consent.approve() else { return }
            approved(consent)
        })
    ]), in: .window(.root))
}
