import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import TelegramPresentationData
import ItemListUI
import AccountContext
import AlertUI
import PresentationDataUtils

private struct ArchiveScreenState: Equatable {
    var archive: MyakoGramArchiveState?
    var query = ""
    var limit = 50
}
private final class ArchiveArguments {
    var toggle: (Bool) -> Void = { _ in }
    var toggleAll: (Bool) -> Void = { _ in }
    var select: () -> Void = {}
    var exclude: () -> Void = {}
    var include: (String) -> Void = { _ in }
    var remove: (String) -> Void = { _ in }
    var clear: () -> Void = {}
    var search: (String) -> Void = { _ in }
    var more: () -> Void = {}
    var open: (MyakoGramArchiveRecord) -> Void = { _ in }
}
private enum ArchiveEntry: ItemListNodeEntry {
    case enabled(Bool)
    case info(String)
    case allChats(Bool)
    case exclude(String)
    case excluded(Int, String, String)
    case add(String)
    case chat(Int, String, String)
    case search(String, String)
    case record(Int, MyakoGramArchiveRecord, String)
    case more(String)
    case clear(String)
    var section: ItemListSectionId {
        switch self { case .enabled, .info, .allChats: return 0; case .add, .chat, .exclude, .excluded: return 1; case .search, .record, .more: return 2; case .clear: return 3 }
    }
    var stableId: Int32 {
        switch self {
        case .enabled: return 0
        case .info: return 1
        case .allChats: return 2
        case .add: return 3
        case let .chat(index, _, _): return 4 + Int32(index)
        case .exclude: return 50000
        case let .excluded(index, _, _): return 50001 + Int32(index)
        case .search: return 100000
        case let .record(index, _, _): return 100001 + Int32(index)
        case .more: return 2000000000
        case .clear: return 2000000001
        }
    }
    static func < (lhs: ArchiveEntry, rhs: ArchiveEntry) -> Bool { return lhs.stableId < rhs.stableId }
    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let a = arguments as! ArchiveArguments
        switch self {
        case let .enabled(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: archiveRussian(presentationData.strings) ? "Архивирование" : "Archiving", value: value, sectionId: self.section, style: .blocks, updated: a.toggle)
        case let .info(text): return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .allChats(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: archiveRussian(presentationData.strings) ? "Все обычные чаты" : "All Regular Chats", value: value, sectionId: self.section, style: .blocks, updated: a.toggleAll)
        case let .exclude(title): return ItemListDisclosureItem(presentationData: presentationData, title: title, label: "", sectionId: self.section, style: .blocks, action: a.exclude)
        case let .excluded(_, id, title): return ItemListDisclosureItem(presentationData: presentationData, title: title, label: "−", sectionId: self.section, style: .blocks, action: { a.include(id) })
        case let .add(title): return ItemListDisclosureItem(presentationData: presentationData, title: title, label: "", sectionId: self.section, style: .blocks, action: a.select)
        case let .chat(_, id, title): return ItemListDisclosureItem(presentationData: presentationData, title: title, label: "✓", sectionId: self.section, style: .blocks, action: { a.remove(id) })
        case let .search(query, placeholder):
            return ItemListSingleLineInputItem(presentationData: presentationData, title: NSAttributedString(string: ""), text: query, placeholder: placeholder, sectionId: self.section, textUpdated: a.search, action: {})
        case let .record(_, record, label):
            return ItemListDisclosureItem(presentationData: presentationData, title: String((record.versions.last?.text ?? "").prefix(100)), label: label, sectionId: self.section, style: .blocks, action: { a.open(record) })
        case let .more(title): return ItemListDisclosureItem(presentationData: presentationData, title: title, label: "", sectionId: self.section, style: .blocks, action: a.more)
        case let .clear(title): return ItemListDisclosureItem(presentationData: presentationData, title: title, label: "", sectionId: self.section, style: .blocks, action: a.clear)
        }
    }
}
private func archiveDiagnosticText(_ diagnostics: MyakoGramArchiveDiagnostics, archive: MyakoGramArchiveState, ru: Bool) -> String {
    if !archive.enabled { return ru ? "Запись выключена. Добавление чата с согласием включает запись." : "Recording is disabled. Adding a chat with consent enables recording." }
    if !archive.allChats && archive.chats.isEmpty { return ru ? "Чаты ещё не выбраны. Сначала добавьте чат с согласием участников." : "No chats selected. Add a chat with participant consent first." }
    let outcome: String
    switch diagnostics.lastOutcome {
    case "saved": outcome = ru ? "Изменения сохранены." : "Changes saved."
    case "write-failed": outcome = ru ? "ОШИБКА: автоматическое сохранение не удалось. Архив мог пропустить последнее обновление." : "ERROR: automatic save failed. The latest update may be missing."
    case "read-failed": outcome = ru ? "ОШИБКА: обработчик сообщений не смог открыть архив." : "ERROR: the message handler could not open the archive."
    case "ephemeral": outcome = ru ? "Сообщение с таймером не архивируется." : "Messages with a self-destruct timer are excluded."
    case "protected": outcome = ru ? "Защищённое сообщение не архивируется." : "Protected messages are excluded."
    case "outgoing": outcome = ru ? "Исходящие сообщения не архивируются." : "Outgoing messages are excluded."
    case "empty-text": outcome = ru ? "В сообщении нет текста для архива." : "No text to archive in the message."
    case "service": outcome = ru ? "Служебное сообщение не архивируется." : "Service messages are excluded."
    case "unchanged": outcome = ru ? "Эта версия текста уже сохранена." : "This version was already saved."
    default: outcome = ru ? "Входящие обновления выбранных чатов ещё не обработаны." : "No incoming updates from selected chats processed yet."
    }
    return (ru ? "Входящих обновлений: \(diagnostics.incomingUpdates). Сохранённых изменений: \(diagnostics.savedChanges).\n" : "Incoming updates: \(diagnostics.incomingUpdates). Saved changes: \(diagnostics.savedChanges).\n") + outcome
}

private func archiveRussian(_ strings: PresentationStrings) -> Bool { return strings.primaryComponent.languageCode.lowercased().hasPrefix("ru") }

public func myakoGramMessageArchiveController(context: AccountContext) -> ViewController {
    let accountId = context.account.peerId.toInt64()
    let value = Atomic(value: ArchiveScreenState(archive: nil))
    let promise = ValuePromise(ArchiveScreenState(archive: nil), ignoreRepeated: true)
    var present: ((ViewController) -> Void)?
    var push: ((ViewController) -> Void)?
    func refresh() {
        let _ = (context.account.postbox.transaction { transaction -> MyakoGramArchiveState? in
            return myakoGramArchiveRead(transaction: transaction, accountId: accountId)
        }
        |> deliverOnMainQueue).start(next: { state in
            promise.set(value.modify { current in var current = current; current.archive = state; return current })
        })
    }
    func update(_ f: @escaping (inout MyakoGramArchiveState) -> Void) {
        let _ = (context.account.postbox.transaction { transaction -> Bool in
            guard var state = myakoGramArchiveRead(transaction: transaction, accountId: accountId) else { return false }
            f(&state)
            return myakoGramArchiveWrite(transaction: transaction, accountId: accountId, state: state)
        } |> deliverOnMainQueue).start(next: { success in
            if !success {
                let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
                present?(textAlertController(context: context, title: nil, text: archiveRussian(strings) ? "Не удалось открыть или сохранить защищённый архив. Данные не перезаписаны." : "Could not open or save the protected archive. Existing data was preserved.", actions: [TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})]))
            }
            refresh()
        })
    }
    func confirm(_ text: String, action: @escaping () -> Void) {
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        present?(textAlertController(context: context, title: archiveRussian(strings) ? "Архив сообщений" : "Message Archive", text: text, actions: [TextAlertAction(type: .genericAction, title: strings.Common_Cancel, action: {}), TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: action)]))
    }
    let a = ArchiveArguments()
    a.toggle = { enabled in update { $0.enabled = enabled } }
    a.toggleAll = { enabled in
        if enabled {
            let ru = archiveRussian(context.sharedContext.currentPresentationData.with { $0 }.strings)
            confirm(ru ? "Включить локальный архив новых входящих текстов во всех обычных чатах, включая каналы и ботов? Подтверждаю необходимые согласия и право сохранять эти сообщения. Исключения, секретные чаты, автоудаление и защита контента сохраняются. Можно исключить отдельные чаты ниже." : "Archive new incoming text in all regular chats, including channels and bots? I confirm the required consent and permission to retain these messages. Exceptions, secret chats, auto-delete and content protection remain enforced. You can exclude individual chats below.", action: { update { $0.allChats = true; $0.enabled = true } })
        } else { update { $0.allChats = false } }
    }
    a.select = {
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        let selector = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(context: context, filter: [.excludeSecretChats, .excludeSavedMessages, .doNotSearchMessages], hasContactSelector: false, title: archiveRussian(strings) ? "Выберите чат" : "Choose Chat"))
        selector.peerSelected = { [weak selector] peer, _ in
            selector?.dismiss()
            guard peer.id.namespace != Namespaces.Peer.SecretChat else { return }
            confirm(archiveRussian(strings) ? "Подтверждаю согласие участников этого чата на локальное сохранение полученных текстов и предыдущих версий после правок или удаления. Архивирование начнётся только с новых обновлений. Нажмите на добавленный чат, чтобы отозвать согласие и удалить его архив." : "I confirm that participants consent to keeping received text and earlier versions locally after edits or deletion. Only new updates will be archived. Tap the selected chat to revoke consent and remove its archive.", action: {
                update { state in
                    state.chats[String(peer.id.toInt64())] = peer.debugDisplayTitle
                    state.excludedChats.removeValue(forKey: String(peer.id.toInt64()))
                    state.enabled = true
                }
            })
        }
        push?(selector)
    }
    a.remove = { id in update { state in
        if state.allChats { state.excludedChats[id] = state.chats[id] ?? "—" }
        state.chats.removeValue(forKey: id)
        state.records.removeAll { String($0.peerId) == id }
    } }
    a.exclude = {
        let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
        let selector = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(context: context, filter: [.excludeSecretChats, .excludeSavedMessages, .doNotSearchMessages], hasContactSelector: false, title: archiveRussian(strings) ? "Исключить чат" : "Exclude Chat"))
        selector.peerSelected = { [weak selector] peer, _ in
            selector?.dismiss()
            update { state in
                let id = String(peer.id.toInt64())
                state.excludedChats[id] = peer.debugDisplayTitle
                state.chats.removeValue(forKey: id)
                state.records.removeAll { String($0.peerId) == id }
            }
        }
        push?(selector)
    }
    a.include = { id in update { $0.excludedChats.removeValue(forKey: id) } }
    a.clear = {
        let ru = archiveRussian(context.sharedContext.currentPresentationData.with { $0 }.strings)
        confirm(ru ? "Полностью очистить архив, отключить запись и удалить согласия чатов? Это действие нельзя отменить." : "Clear all archived text, disable recording and remove chat consent? This cannot be undone.", action: {
            let _ = (context.account.postbox.transaction { transaction -> Bool in
                return myakoGramArchiveClear(transaction: transaction, accountId: accountId)
            } |> deliverOnMainQueue).start(next: { success in
                if !success {
                    let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
                    present?(textAlertController(context: context, title: nil, text: ru ? "Не удалось очистить защищённый архив. Повторите после разблокировки устройства." : "Could not clear the protected archive. Unlock the device and try again.", actions: [TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})]))
                }
                refresh()
            })
        })
    }
    a.search = { query in promise.set(value.modify { state in var state = state; state.query = query; state.limit = 50; return state }) }
    a.more = { promise.set(value.modify { state in var state = state; state.limit += 50; return state }) }
    a.open = { record in
        push?(myakoGramArchiveRecordController(context: context, record: record))
    }
    refresh()
    let signal = combineLatest(context.sharedContext.presentationData, promise.get(), myakoGramArchiveScreenData(postbox: context.account.postbox, accountId: accountId)) |> deliverOnMainQueue
    |> map { data, state, screenData -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let ru = archiveRussian(data.strings)
        let archive = screenData.0 ?? MyakoGramArchiveState()
        var entries: [ArchiveEntry] = [.enabled(archive.enabled), .info(ru ? "Только полученные обычные тексты из выбранных чатов с согласием участников. Секретные, временные и защищённые сообщения исключены. Хранение зашифровано на устройстве; ключ не переносится на другое устройство. Если сообщение удалено до получения клиентом его содержимого, восстановить его нельзя. Время правки и удаления — время получения обновления клиентом. Выключение останавливает запись, старые записи доступны до очистки." : "Received ordinary text from selected chats with participant consent only. Secret, disappearing and protected messages are excluded. Encrypted on this device; the key cannot migrate to another device. Messages deleted before this client received their content cannot be recovered. Edit/deletion times indicate when this client received an update. Disabling stops recording; existing entries remain until cleared."), .add(ru ? "Добавить чат с согласием" : "Add Chat with Consent")]
        if case let .info(explanation) = entries[1] {
            let status = archiveDiagnosticText(screenData.1, archive: archive, ru: ru)
            entries[1] = .info(explanation + "\n\n" + status)
        }
        entries.append(.allChats(archive.allChats))
        entries.append(.exclude(ru ? "Исключить чат и удалить его архив" : "Exclude Chat and Remove Its Archive"))
        for (index, chat) in archive.excludedChats.sorted(by: { $0.value < $1.value }).enumerated() { entries.append(.excluded(index, chat.key, chat.value)) }
        if screenData.0 == nil { entries[1] = .info(ru ? "Архив загружается или недоступен. Разблокируйте устройство и откройте раздел снова." : "Archive is loading or unavailable. Unlock the device and reopen this screen.") }
        for (index, chat) in archive.chats.sorted(by: { $0.value < $1.value }).enumerated() { entries.append(.chat(index, chat.key, chat.value)) }
        entries.append(.search(state.query, ru ? "Поиск по тексту, имени и чату" : "Search text, sender and chat"))
        let records = archive.records.filter { record in state.query.isEmpty || ([record.sender, record.chat] + record.versions.map { $0.text }).contains { $0.localizedCaseInsensitiveContains(state.query) } }.sorted { ($0.deletedAt ?? $0.versions.last?.observedAt ?? 0) > ($1.deletedAt ?? $1.versions.last?.observedAt ?? 0) }
        for (index, record) in records.prefix(state.limit).enumerated() { entries.append(.record(index, record, record.chat)) }
        if records.count > state.limit { entries.append(.more(ru ? "Показать ещё" : "Show More")) }
        entries.append(.clear(ru ? "Полностью очистить архив" : "Clear Entire Archive"))
        entries.sort()
        return (ItemListControllerState(presentationData: ItemListPresentationData(data), title: .text(ru ? "Архив сообщений" : "Message Archive"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back), animateChanges: false), (ItemListNodeState(presentationData: ItemListPresentationData(data), entries: entries, style: .blocks, animateChanges: false), a))
    }
    let controller = ItemListController(context: context, state: signal)
    present = { [weak controller] in controller?.present($0, in: .window(.root)) }
    push = { [weak controller] in controller?.push($0) }
    return controller
}

private func myakoGramArchiveRecordController(context: AccountContext, record: MyakoGramArchiveRecord) -> ViewController {
    let signal = context.sharedContext.presentationData |> map { data -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let ru = archiveRussian(data.strings)
        let formatter = DateFormatter(); formatter.dateStyle = .medium; formatter.timeStyle = .medium
        var texts = ["\(record.sender) · \(record.chat)", (ru ? "Отправлено: " : "Sent: ") + formatter.string(from: Date(timeIntervalSince1970: Double(record.sentAt)))]
        if let deleted = record.deletedAt { texts.append((ru ? "Удаление замечено: " : "Deletion observed: ") + formatter.string(from: Date(timeIntervalSince1970: deleted))) }
        texts.append(contentsOf: record.versions.map { formatter.string(from: Date(timeIntervalSince1970: $0.observedAt)) + "\n" + $0.text })
        let entries = texts.enumerated().map { ArchiveDetailEntry(index: Int32($0.offset), text: $0.element) }
        return (ItemListControllerState(presentationData: ItemListPresentationData(data), title: .text(ru ? "История сообщения" : "Message History"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back)), (ItemListNodeState(presentationData: ItemListPresentationData(data), entries: entries, style: .blocks), ArchiveArguments()))
    }
    return ItemListController(context: context, state: signal)
}
private struct ArchiveDetailEntry: ItemListNodeEntry {
    let index: Int32
    let text: String
    var stableId: Int32 { return index }
    var section: ItemListSectionId { return index }
    static func < (lhs: Self, rhs: Self) -> Bool { return lhs.index < rhs.index }
    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem { return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: section) }
}
