import Foundation
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import TelegramPresentationData
import ItemListUI
import AccountContext

private struct LocalProxyArguments {
    let update: (Int32, Bool) -> Void
    let license: () -> Void
}

private enum LocalProxyEntry: ItemListNodeEntry {
    case toggle(Int32, String, Bool)
    case info(Int32, String)
    case license(String)
    var stableId: Int32 {
        switch self { case let .toggle(id, _, _), let .info(id, _): return id; case .license: return 5 }
    }
    var section: ItemListSectionId { return self.stableId < 4 ? 0 : 1 }
    static func < (lhs: LocalProxyEntry, rhs: LocalProxyEntry) -> Bool { return lhs.stableId < rhs.stableId }
    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        switch self {
        case let .toggle(id, title, enabled):
            let arguments = arguments as! LocalProxyArguments
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: enabled, sectionId: self.section, style: .blocks, updated: { arguments.update(id, $0) })
        case let .info(_, text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .license(title):
            let arguments = arguments as! LocalProxyArguments
            return ItemListDisclosureItem(presentationData: presentationData, title: title, label: "", sectionId: self.section, style: .blocks, action: arguments.license)
        }
    }
}

private func localProxySettingsUpdated(_ previous: ProxySettings, id: Int32, enabled: Bool) -> ProxySettings {
    var value = previous
    switch id {
    case 0:
        value.localWebSocketEnabled = enabled
        if enabled {
            value.enabled = true
            value.autoConnectOnLaunch = true
            if value.localWebSocketServer == nil || value.activeServer != value.localWebSocketServer { value.localWebSocketPreviousServer = value.activeServer }
            if !value.localWebSocketAutomatic || !value.localWebSocketFallback { value.activeServer = nil }
        } else {
            if let local = value.localWebSocketServer {
                value.servers.removeAll { $0 == local }
                if value.activeServer == local {
                    if let previous = value.localWebSocketPreviousServer, value.servers.contains(previous) {
                        value.activeServer = previous
                    } else { value.activeServer = nil }
                }
            }
            value.localWebSocketServer = nil
            value.localWebSocketPreviousServer = nil
            if value.activeServer == nil { value.enabled = false }
        }
    case 1:
        value.localWebSocketAutomatic = enabled
        if !enabled && value.localWebSocketEnabled { value.activeServer = value.localWebSocketServer }
    case 2:
        value.localWebSocketFallback = enabled
        if !enabled && value.localWebSocketEnabled { value.activeServer = value.localWebSocketServer }
    default: break
    }
    return value
}

public func myakoGramWebSocketProxyController(context: AccountContext) -> ViewController {
    var push: ((ViewController) -> Void)?
    let settings = context.sharedContext.accountManager.sharedData(keys: [SharedDataKeys.proxySettings]) |> map { view in
        return view.entries[SharedDataKeys.proxySettings]?.get(ProxySettings.self) ?? .defaultSettings
    }
    let arguments = LocalProxyArguments(update: { id, enabled in
        let _ = updateProxySettingsInteractively(accountManager: context.sharedContext.accountManager, { previous in
            return localProxySettingsUpdated(previous, id: id, enabled: enabled)
        }).start()
    }, license: { push?(localProxyLicenseController(context: context)) })
    let signal = combineLatest(context.sharedContext.presentationData, settings, myakoGramLocalProxyStatus(), context.account.network.connectionStatus)
    |> deliverOnMainQueue
    |> map { data, settings, status, connection -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let ru = data.strings.primaryComponent.languageCode.lowercased().hasPrefix("ru")
        let phase: String
        switch status.phase {
        case "starting": phase = ru ? "Запускается" : "Starting"
        case "listening": phase = ru ? "Запущен, ожидает подключения" : "Listening"
        case "connected": phase = ru ? "WebSocket подключён" : "WebSocket connected"
        case "suspended": phase = ru ? "Приостановлен в фоне" : "Suspended in background"
        case "failed": phase = ru ? "Ошибка запуска, повтор через 15 с" : "Start failed, retry in 15 s"
        default: phase = ru ? "Остановлен" : "Stopped"
        }
        let online: Bool
        switch connection { case .online, .updating: online = true; default: online = false }
        let latency = status.handshakeMilliseconds.map { " · TLS/WSS: \($0) ms" } ?? ""
        let connectionText = ru ? (online ? "Telegram: подключён" : "Telegram: нет соединения") : (online ? "Telegram: connected" : "Telegram: disconnected")
        let route: String
        if let active = settings.effectiveActiveServer {
            route = active == status.server ? (ru ? "Маршрут: встроенный прокси" : "Route: built-in proxy") : (ru ? "Маршрут: другой прокси" : "Route: another proxy")
        } else { route = ru ? "Маршрут: прямое соединение" : "Route: direct connection" }
        var entries: [LocalProxyEntry] = [
            .toggle(0, ru ? "Встроенный WebSocket-прокси" : "Built-in WebSocket Proxy", settings.localWebSocketEnabled && settings.enabled),
            .toggle(1, ru ? "Подключать при необходимости" : "Connect When Needed", settings.localWebSocketAutomatic),
            .toggle(2, ru ? "Резервные MTProto-прокси" : "MTProto Proxy Fallback", settings.localWebSocketFallback),
            .info(3, phase + latency + "\n" + connectionText + "\n" + route),
            .info(4, ru ? "Работает внутри MyakoGram через 127.0.0.1 и защищённый WebSocket Telegram. Сертификаты проверяет iOS. Задержка TLS/WSS — время установления соединения, не ping Telegram. Если автоматический режим выключен, встроенный прокси выбирается сразу.\n\niOS приостанавливает прокси в фоне; он перезапускается при возвращении. Постоянные фоновые push эта функция не добавляет. Прокси переносит соединение Telegram, но не медиатрафик звонков. Доступность зависит от сети." : "Runs inside MyakoGram through 127.0.0.1 and Telegram's secure WebSocket. iOS validates certificates. TLS/WSS latency measures connection setup, not Telegram ping. Turning automatic mode off selects the built-in proxy immediately.\n\niOS suspends the proxy in the background; it restarts on return. This does not enable background push or proxy call media. Availability depends on your network.")
        ]
        entries.append(.license(ru ? "Лицензия MIT и авторы" : "MIT License and Credits"))
        return (ItemListControllerState(presentationData: ItemListPresentationData(data), title: .text(ru ? "Встроенный прокси" : "Built-in Proxy"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back)), (ItemListNodeState(presentationData: ItemListPresentationData(data), entries: entries, style: .blocks), arguments))
    }
    let controller = ItemListController(context: context, state: signal)
    push = { [weak controller] in controller?.push($0) }
    return controller
}

private func localProxyLicenseController(context: AccountContext) -> ViewController {
    let signal = context.sharedContext.presentationData |> map { data -> (ItemListControllerState, (ItemListNodeState, Any)) in
        return (ItemListControllerState(presentationData: ItemListPresentationData(data), title: .text("MIT"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back)), (ItemListNodeState(presentationData: ItemListPresentationData(data), entries: [LocalProxyEntry.info(4, myakoGramLocalProxyLicense)], style: .blocks), LocalProxyArguments(update: { _, _ in }, license: {})))
    }
    return ItemListController(context: context, state: signal)
}
