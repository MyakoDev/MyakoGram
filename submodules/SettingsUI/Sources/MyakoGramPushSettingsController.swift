import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import ItemListUI
import AccountContext

private struct MyakoPushScreenState: Equatable {
    var settings = MyakoGramPushSettings.current
    var hasCode = MyakoGramPushCodeStore.hasCode
    var feedback: String = ""
}
private struct MyakoPushArguments { let action: (Int32) -> Void }
private enum MyakoPushEntry: ItemListNodeEntry {
    case info(Int32, Int32, String)
    case action(Int32, Int32, String, String)
    var stableId: Int32 { switch self { case let .info(id, _, _), let .action(id, _, _, _): return id } }
    var section: ItemListSectionId { switch self { case let .info(_, section, _), let .action(_, section, _, _): return section } }
    static func < (lhs: Self, rhs: Self) -> Bool { return lhs.stableId < rhs.stableId }
    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        switch self {
        case let .info(_, _, text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: section)
        case let .action(id, _, title, label):
            let arguments = arguments as! MyakoPushArguments
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: section, style: .blocks, action: { arguments.action(id) })
        }
    }
}

public func myakoGramPushSettingsController(context: AccountContext) -> ViewController {
    let initialState = MyakoPushScreenState()
    let state = Atomic(value: initialState)
    let promise = ValuePromise(initialState, ignoreRepeated: true)
    let update: ((inout MyakoPushScreenState) -> Void) -> Void = { change in
        let value = state.modify { previous in var value = previous; change(&value); return value }
        promise.set(value)
    }
    let text: (String, String) -> String = { ru, en in
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        let language = strings.primaryComponent.languageCode.lowercased()
        return (language.hasPrefix("ru") || (!language.hasPrefix("en") && strings.baseLanguageCode.lowercased().hasPrefix("ru"))) ? ru : en
    }
    let message: (String) -> Void = { value in update { $0.feedback = value } }
    let storageError: (Error) -> Void = { error in
        if let codeError = error as? MyakoGramPushCodeError, case .invalidCode = codeError {
            message(text("Вставьте только код: 24–200 латинских букв, цифр, символов _ и -. Без PAIRING_CODE= и без содержимого файла.", "Paste the code only: 24–200 ASCII letters, digits, _ or -. Do not include PAIRING_CODE= or the file contents."))
        } else {
            message(text("Не удалось открыть защищённое хранилище. Разблокируйте iPhone и повторите.", "Secure storage is unavailable. Unlock your iPhone and try again."))
        }
    }
    let copyCode: () -> Bool = {
        do {
            guard let code = try MyakoGramPushCodeStore.load() else {
                message(text("Сначала сохраните код подключения в этом разделе.", "Save a connection code in this section first.")); return false
            }
            UIPasteboard.general.setItems([["public.utf8-plain-text": code]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
            message(text("Код скопирован на 2 минуты. Вставьте его в установленный MyakoPush.", "Code copied for 2 minutes. Paste it into the installed MyakoPush."))
            return true
        } catch { storageError(error); return false }
    }
    let openSite: () -> Void = {
        let settings = state.with { $0.settings }
        guard let origin = MyakoGramPushSettings.normalizedOrigin(settings.siteOrigin) else { return }
        context.sharedContext.applicationBindings.openUrl(origin)
    }
    let presentHelp: (Int32) -> Void = { id in
        let body: String
        switch id {
        case 7:
            body = text("Откройте MyakoPush с иконки на экране «Домой» и нажмите «Отправить тестовое уведомление». Для проверки в фоне включите 15 секунд, сверните сайт и заблокируйте iPhone. MyakoGram не отправляет этот тест сам.", "Open MyakoPush from its Home Screen icon and tap Send Test Notification. For a background test, enable the 15-second delay, leave the app and lock your iPhone. MyakoGram does not submit this test itself.")
        case 8:
            body = text("Разрешение iOS, активную подписку и результат доставки смотрите в MyakoPush. MyakoGram не может прочитать разрешение другого веб-приложения. Сохранённый код не подтверждает доставку.", "Check the iOS permission, subscription and delivery result in MyakoPush. MyakoGram cannot read another web app's permission. A saved code does not confirm delivery.")
        case 9:
            body = text("Откройте установленный MyakoPush и нажмите «Отключить и удалить подписку». Разрешение также можно отозвать в настройках уведомлений iPhone. Удаление кода из MyakoGram не отключает веб-подписку.", "Open the installed MyakoPush and tap Disable and Delete Subscription. You can also revoke permission in iPhone notification settings. Removing the code from MyakoGram does not disable the web subscription.")
        default:
            body = text("1. Откройте сайт в Safari.\n2. «Поделиться» → «На экран “Домой”».\n3. Запустите MyakoPush с новой иконки.\n4. Скопируйте сохранённый код из MyakoGram и вставьте в MyakoPush.\n5. Разрешите уведомления и отправьте тест.\n\nКод выдаёт ваш сервер MyakoPush. Сохраните его здесь один раз. Не копируйте весь файл с ключами. Личные сообщения Telegram пока не подключены.", "1. Open the website in Safari.\n2. Share → Add to Home Screen.\n3. Launch MyakoPush from its new icon.\n4. Copy your saved code from MyakoGram and paste it into MyakoPush.\n5. Allow notifications and send a test.\n\nYour MyakoPush server provides the code. Save it here once; do not copy the whole key file. Telegram messages are not connected yet.")
        }
        let alert = UIAlertController(title: "MyakoPush", message: body, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: text("ОК", "OK"), style: .cancel))
        alert.addAction(UIAlertAction(title: text("Открыть сайт", "Open Website"), style: .default, handler: { _ in openSite() }))
        context.sharedContext.applicationBindings.presentNativeController(alert)
    }
    let arguments = MyakoPushArguments(action: { id in
        switch id {
        case 1: openSite()
        case 2:
            UIPasteboard.general.setItems([["public.utf8-plain-text": state.with { $0.settings.siteOrigin }]], options: [.localOnly: true])
            message(text("Адрес сайта скопирован.", "Website address copied."))
        case 3: presentHelp(id)
        case 4, 13:
            let editingCode = id == 4
            let alert = UIAlertController(title: editingCode ? text("Код подключения", "Connection Code") : text("Сайт MyakoPush", "MyakoPush Website"), message: editingCode ? text("Вставьте только PAIRING_CODE. Он сохранится в Keychain этого iPhone.", "Paste only your PAIRING_CODE. It will be saved in this iPhone's Keychain.") : text("HTTPS-адрес сервера без пути, параметров и кода подключения. При смене сервера сохранённый код будет удалён с этого iPhone.", "The server's HTTPS origin, without a path, query or connection code. Changing the server removes the saved code from this iPhone."), preferredStyle: .alert)
            let currentCode: String?
            do {
                if editingCode { currentCode = try MyakoGramPushCodeStore.load() } else { currentCode = nil }
            } catch { storageError(error); return }
            alert.addTextField { field in
                field.text = editingCode ? currentCode : state.with { $0.settings.siteOrigin }
                field.isSecureTextEntry = editingCode
                field.textContentType = nil
                field.autocapitalizationType = .none; field.autocorrectionType = .no; field.spellCheckingType = .no
                field.keyboardType = editingCode ? .asciiCapable : .URL
                field.placeholder = editingCode ? "PAIRING_CODE" : "https://example.com"
            }
            alert.addAction(UIAlertAction(title: text("Отмена", "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: text("Сохранить", "Save"), style: .default, handler: { [weak alert] _ in
                let value = alert?.textFields?.first?.text ?? ""
                if editingCode {
                    do {
                        try MyakoGramPushCodeStore.save(value)
                        update { $0.hasCode = true; $0.feedback = text("Код сохранён на этом iPhone.", "Code saved on this iPhone.") }
                    } catch { storageError(error) }
                } else {
                    guard let origin = MyakoGramPushSettings.normalizedOrigin(value) else {
                        message(text("Нужен корректный HTTPS-адрес без логина, пароля, пути и параметров.", "Enter a valid HTTPS origin without credentials, a path or query.")); return
                    }
                    let changed = state.with { $0.settings.siteOrigin != origin }
                    if changed {
                        do { try MyakoGramPushCodeStore.remove() } catch { storageError(error); return }
                    }
                    update {
                        $0.settings.siteOrigin = origin; $0.settings.save()
                        if changed { $0.hasCode = false }
                        $0.feedback = changed ? text("Адрес сохранён. Введите код нового сервера.", "Address saved. Enter the new server's code.") : text("Адрес сохранён.", "Address saved.")
                    }
                }
            }))
            context.sharedContext.applicationBindings.presentNativeController(alert)
        case 5: _ = copyCode()
        case 6: if copyCode() { openSite() }
        case 7, 8, 9: presentHelp(id)
        case 11:
            let value = state.with { $0 }
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            let schemes = (Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
            let report = "MyakoPush native settings\napp=\(version) build=\(build) iOS=\(UIDevice.current.systemVersion)\nsite=\(value.settings.siteOrigin)\ncode_stored=\(value.hasCode)\nmyakogram_scheme_registered=\(schemes.contains("myakogram"))\npwa_permission=check_in_pwa\ntelegram_messages=not_connected\n"
            UIPasteboard.general.setItems([["public.utf8-plain-text": report]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(900)])
            message(text("Диагностика скопирована без кода и ключей.", "Diagnostics copied without codes or keys."))
        case 12:
            let alert = UIAlertController(title: text("Удалить сохранённый код?", "Delete Saved Code?"), message: text("Код удалится только из MyakoGram. Для отключения доставки удалите подписку в MyakoPush.", "This removes the code from MyakoGram only. Delete the subscription in MyakoPush to stop delivery."), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: text("Отмена", "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: text("Удалить", "Delete"), style: .destructive, handler: { _ in
                do { try MyakoGramPushCodeStore.remove(); update { $0.hasCode = false; $0.feedback = text("Код удалён с этого iPhone.", "Code removed from this iPhone.") } } catch { storageError(error) }
            }))
            context.sharedContext.applicationBindings.presentNativeController(alert)
        default: break
        }
    })
    let signal = combineLatest(context.sharedContext.presentationData, promise.get())
    |> deliverOnMainQueue
    |> map { data, value -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let tr: (String, String) -> String = { ru, en in
            let language = data.strings.primaryComponent.languageCode.lowercased()
            return (language.hasPrefix("ru") || (!language.hasPrefix("en") && data.strings.baseLanguageCode.lowercased().hasPrefix("ru"))) ? ru : en
        }
        var entries: [MyakoPushEntry] = [
            .info(0, 0, tr("MyakoPush — веб-уведомления через приложение на экране «Домой», требуется iOS 16.4 или новее. Сейчас доступны тестовые уведомления; личные сообщения Telegram пока не подключены.", "MyakoPush uses a Home Screen web app for notifications and requires iOS 16.4 or newer. Test notifications are available; Telegram messages are not connected yet.")),
            .action(1, 0, tr("Открыть сайт MyakoPush", "Open MyakoPush Website"), ""),
            .action(2, 0, tr("Скопировать адрес сайта", "Copy Website Address"), ""),
            .action(3, 0, tr("Как подключить уведомления", "How to Connect Notifications"), ""),
            .action(4, 1, tr("Код подключения", "Connection Code"), value.hasCode ? tr("Сохранён", "Saved") : tr("Не задан", "Not Set")),
            .action(5, 1, tr("Скопировать код", "Copy Code"), ""),
            .action(6, 1, tr("Скопировать код и открыть сайт", "Copy Code and Open Website"), ""),
            .action(7, 2, tr("Тестовое уведомление", "Test Notification"), ""),
            .action(8, 2, tr("Проверить состояние в MyakoPush", "Check Status in MyakoPush"), ""),
            .action(9, 2, tr("Отключить веб-уведомления", "Disable Web Notifications"), ""),
            .info(10, 2, tr("Разрешение и подписка принадлежат MyakoPush. Их состояние проверяется с иконки «Домой». Сайт из браузера может открыться отдельно от установленного веб-приложения.", "Permission and subscription belong to MyakoPush. Check them from its Home Screen icon. A browser link may open separately from the installed web app.")),
            .action(11, 3, tr("Скопировать диагностику", "Copy Diagnostics"), ""),
            .action(12, 3, tr("Удалить сохранённый код", "Delete Saved Code"), ""),
            .action(13, 3, tr("Адрес сервера", "Server Address"), URL(string: value.settings.siteOrigin)?.host ?? "")
        ]
        if !value.feedback.isEmpty { entries.append(.info(14, 3, value.feedback)) }
        return (ItemListControllerState(presentationData: ItemListPresentationData(data), title: .text(tr("Уведомления · MyakoPush", "Notifications · MyakoPush")), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back)), (ItemListNodeState(presentationData: ItemListPresentationData(data), entries: entries, style: .blocks), arguments))
    }
    return ItemListController(context: context, state: signal)
}
