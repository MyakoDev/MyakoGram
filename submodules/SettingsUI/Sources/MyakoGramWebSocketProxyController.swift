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

private func localProxyConnectionText(_ connection: ConnectionStatus, localSelected: Bool, webSocketConnected: Bool, ru: Bool) -> String {
    let text: String
    if localSelected && !webSocketConnected {
        if case .waitingForNetwork = connection {
            text = ru ? "ожидание сети" : "waiting for network"
        } else {
            // MTProto reports a connected TCP socket to 127.0.0.1 before
            // the bridge establishes its external WebSocket connection.
            text = ru ? "нет соединения через встроенный прокси" : "no connection through built-in proxy"
        }
    } else {
        switch connection {
        case let .online(proxyAddress):
            if localSelected {
                // An open transport is not proof of message delivery.
                text = proxyAddress == "127.0.0.1" ? (ru ? "WebSocket открыт" : "WebSocket open") : (ru ? "переключение на встроенный прокси" : "switching to built-in proxy")
            } else {
                text = ru ? "подключён" : "connected"
            }
        case .updating: text = ru ? "синхронизация" : "updating"
        case .connecting: text = ru ? "подключение" : "connecting"
        case .waitingForNetwork: text = ru ? "ожидание сети" : "waiting for network"
        }
    }
    return "Telegram: " + text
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
        case "listening": phase = ru ? "Запущен, WebSocket не подключён" : "Running, WebSocket disconnected"
        case "connected": phase = ru ? "WebSocket подключён" : "WebSocket connected"
        case "suspended": phase = ru ? "Приостановлен в фоне" : "Suspended in background"
        case "failed": phase = ru ? "Ошибка запуска, повтор через 15 с" : "Start failed, retry in 15 s"
        default: phase = ru ? "Остановлен" : "Stopped"
        }
        let localSelected: Bool
        if let active = settings.effectiveActiveServer, let local = settings.localWebSocketServer {
            localSelected = active == local
        } else { localSelected = false }
        let webSocketConnected = status.phase == "connected" && settings.effectiveActiveServer == status.server
        let latency = status.handshakeMilliseconds.map { " · TLS/WSS: \($0) ms" } ?? ""
        let connectionText = localProxyConnectionText(connection, localSelected: localSelected, webSocketConnected: webSocketConnected, ru: ru)
        let route: String
        if settings.effectiveActiveServer != nil {
            route = localSelected ? (ru ? "Маршрут: встроенный прокси" : "Route: built-in proxy") : (ru ? "Маршрут: другой прокси" : "Route: another proxy")
        } else { route = ru ? "Маршрут: прямое соединение" : "Route: direct connection" }
        let sent = ByteCountFormatter.string(fromByteCount: status.sentBytes, countStyle: .binary)
        let received = ByteCountFormatter.string(fromByteCount: status.receivedBytes, countStyle: .binary)
        let traffic = (ru ? "Данные: " : "Data: ") + "↑ \(sent) · ↓ \(received)"
        let failure: String
        switch status.lastFailure {
        case "timeout": failure = ru ? "Истекло время подключения" : "Connection timed out"
        case "dns": failure = ru ? "Не удалось найти сервер (DNS)" : "Server lookup failed (DNS)"
        case "tls": failure = ru ? "Проверка защищённого соединения (TLS)" : "Secure connection validation (TLS)"
        case "network": failure = ru ? "Сервер недоступен или соединение прервано" : "Server unreachable or connection interrupted"
        case "upgrade": failure = ru ? "Сервер не открыл WebSocket" : "Server did not open a WebSocket"
        case "handshake": failure = ru ? "Локальное согласование MTProto" : "Local MTProto handshake"
        case "datacenter": failure = ru ? "Неподдерживаемый дата-центр" : "Unsupported data center"
        case "packet", "crypto": failure = ru ? "Обработка транспортного пакета" : "Transport packet processing"
        case "localRead", "localWrite": failure = ru ? "Локальное соединение с клиентом" : "Local client connection"
        case "closed": failure = ru ? "WebSocket закрыт сервером" : "WebSocket closed by server"
        case "webSocketRead", "webSocketWrite": failure = ru ? "Передача через WebSocket" : "WebSocket transfer"
        default: failure = ""
        }
        let diagnostics = "\n" + traffic + (failure.isEmpty ? "" : "\n" + (ru ? "Последний сбой: " : "Last failure: ") + failure)
        var entries: [LocalProxyEntry] = [
            .toggle(0, ru ? "Встроенный WebSocket-прокси" : "Built-in WebSocket Proxy", settings.localWebSocketEnabled && settings.enabled),
            .toggle(1, ru ? "Подключать при необходимости" : "Connect When Needed", settings.localWebSocketAutomatic),
            .toggle(2, ru ? "Резервные MTProto-прокси" : "MTProto Proxy Fallback", settings.localWebSocketFallback),
            .info(3, phase + latency + "\n" + connectionText + "\n" + route + diagnostics),
            .info(4, ru ? "Работает внутри MyakoGram через 127.0.0.1 и защищённый WebSocket Telegram. Сертификаты проверяет iOS. Задержка TLS/WSS — время установления соединения, не ping Telegram. Если автоматический режим выключен, встроенный прокси выбирается сразу. Счётчики включают служебные проверки; последний сбой может относиться к уже закрытому соединению. Они сбрасываются при перезапуске прокси.\n\niOS приостанавливает прокси в фоне; он перезапускается при возвращении. Постоянные фоновые push эта функция не добавляет. Прокси переносит соединение Telegram, но не медиатрафик звонков. Если сеть блокирует доступ к WebSocket Telegram, потребуется доступный внешний прокси или VPN." : "Runs inside MyakoGram through 127.0.0.1 and Telegram's secure WebSocket. iOS validates certificates. TLS/WSS latency measures connection setup, not Telegram ping. Turning automatic mode off selects the built-in proxy immediately. Counters include connectivity probes; the last failure may refer to a closed connection. They reset when the proxy restarts.\n\niOS suspends the proxy in the background; it restarts on return. This does not enable background push or proxy call media. A network blocking Telegram WebSocket access requires a reachable external proxy or VPN.")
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
