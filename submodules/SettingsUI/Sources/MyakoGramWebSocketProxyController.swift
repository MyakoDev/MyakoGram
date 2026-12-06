import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import TelegramPresentationData
import ItemListUI
import AccountContext
import MyakoGramWebSocketProxy
import MtProtoKit

private struct LocalProxyArguments {
    let update: (Int32, Bool) -> Void
    let license: () -> Void
    let action: (Int32) -> Void
}

private enum LocalProxyEntry: ItemListNodeEntry {
    case toggle(Int32, String, Bool)
    case info(Int32, String)
    case license(String)
    case action(Int32, String)
    var stableId: Int32 {
        switch self { case let .toggle(id, _, _), let .info(id, _), let .action(id, _): return id; case .license: return 5 }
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
        case let .action(id, title):
            let arguments = arguments as! LocalProxyArguments
            return ItemListDisclosureItem(presentationData: presentationData, title: title, label: "", sectionId: self.section, style: .blocks, action: { arguments.action(id) })
        }
    }
}

private func localProxySettingsUpdated(_ previous: ProxySettings, id: Int32, enabled: Bool) -> ProxySettings {
    var value = previous
    switch id {
    case 0:
        value.localWebSocketEnabled = enabled
        if enabled {
            value.localWebSocketAutomatic = false
            value.localWebSocketFallback = false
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
    case 7:
        value.localWebSocketAutoConnectOnLaunch = enabled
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
    }, license: { push?(localProxyLicenseController(context: context)) }, action: { id in
        if id == 6 { push?(localProxyDiagnosticsController(context: context)) }
        if id == 9 { myakoGramLocalProxyRestart() }
    })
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
        var route: String
        if settings.effectiveActiveServer != nil {
            route = localSelected ? (ru ? "Маршрут: встроенный прокси" : "Route: built-in proxy") : (ru ? "Маршрут: другой прокси" : "Route: another proxy")
        } else { route = ru ? "Маршрут: прямое соединение" : "Route: direct connection" }
        if localSelected {
            route += "\n" + (status.routes.isEmpty ? (ru ? "Нет открытых внешних каналов" : "No open external channels") : status.routes.joined(separator: "\n"))
        }
        let sent = ByteCountFormatter.string(fromByteCount: status.sentBytes, countStyle: .binary)
        let received = ByteCountFormatter.string(fromByteCount: status.receivedBytes, countStyle: .binary)
        let traffic = (ru ? "Данные: " : "Data: ") + "↑ \(sent) · ↓ \(received)"
        let failure: String
        switch status.lastFailure {
        case "localHandshakeTimeout": failure = ru ? "Клиент не передал локальный handshake за 15 с" : "Client did not send local handshake within 15 s"
        case "webSocketTimeout": failure = ru ? "WebSocket не открылся за 5 с" : "WebSocket did not open within 5 s"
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
            .toggle(0, ru ? "Подключить локальный прокси" : "Connect Local Proxy", settings.localWebSocketEnabled && settings.enabled),
            .toggle(1, ru ? "Подключать при необходимости" : "Connect When Needed", settings.localWebSocketAutomatic),
            .toggle(2, ru ? "Резервные MTProto-прокси" : "MTProto Proxy Fallback", settings.localWebSocketFallback),
            .info(3, phase + latency + "\n" + connectionText + "\n" + route + diagnostics),
            .info(4, ru ? "Работает внутри MyakoGram через 127.0.0.1 и защищённый WebSocket Telegram. Сертификаты проверяет iOS. Задержка TLS/WSS — время установления соединения, не ping Telegram. Если автоматический режим выключен, встроенный прокси выбирается сразу. Счётчики включают служебные проверки; последний сбой может относиться к уже закрытому соединению. Они сбрасываются при перезапуске прокси.\n\niOS приостанавливает прокси в фоне; он перезапускается при возвращении. Постоянные фоновые push эта функция не добавляет. Прокси переносит соединение Telegram, но не медиатрафик звонков. Если сеть блокирует доступ к WebSocket Telegram, потребуется доступный внешний прокси или VPN." : "Runs inside MyakoGram through 127.0.0.1 and Telegram's secure WebSocket. iOS validates certificates. TLS/WSS latency measures connection setup, not Telegram ping. Turning automatic mode off selects the built-in proxy immediately. Counters include connectivity probes; the last failure may refer to a closed connection. They reset when the proxy restarts.\n\niOS suspends the proxy in the background; it restarts on return. This does not enable background push or proxy call media. A network blocking Telegram WebSocket access requires a reachable external proxy or VPN.")
        ]
        entries.append(.toggle(7, ru ? "Автоподключение при входе" : "Auto-connect on Launch", settings.localWebSocketAutoConnectOnLaunch))
        entries.append(.action(9, ru ? "Перезапустить локальный прокси" : "Restart Local Proxy"))
        entries.append(.license(ru ? "Лицензия MIT и авторы" : "MIT License and Credits"))
        entries.append(.action(6, ru ? "Диагностика подключения" : "Connection Diagnostics"))
        entries.sort()
        return (ItemListControllerState(presentationData: ItemListPresentationData(data), title: .text(ru ? "Встроенный прокси" : "Built-in Proxy"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back)), (ItemListNodeState(presentationData: ItemListPresentationData(data), entries: entries, style: .blocks), arguments))
    }
    let controller = ItemListController(context: context, state: signal)
    push = { [weak controller] in controller?.push($0) }
    return controller
}

private func localProxyDiagnosticDatacenterIPs(_ context: MTContext) -> [Int: [String]] {
    var ips: [Int: [String]] = [:]
    context.enumerateAddressSets(forDatacenters: { dc, set, _ in
        guard (1...5).contains(dc) else { return }
        let addresses = set.addressList as? [MTDatacenterAddress] ?? []
        ips[dc] = addresses.filter { $0.port == 443 && !$0.cdn && $0.secret == nil }.compactMap { $0.ip }.filter { !$0.contains(":") }
    })
    return ips
}

private func localProxyLicenseController(context: AccountContext) -> ViewController {
    let signal = context.sharedContext.presentationData |> map { data -> (ItemListControllerState, (ItemListNodeState, Any)) in
        return (ItemListControllerState(presentationData: ItemListPresentationData(data), title: .text("MIT"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back)), (ItemListNodeState(presentationData: ItemListPresentationData(data), entries: [LocalProxyEntry.info(4, myakoGramLocalProxyLicense)], style: .blocks), LocalProxyArguments(update: { _, _ in }, license: {}, action: { _ in })))
    }
    return ItemListController(context: context, state: signal)
}

private func localProxyDiagnosticsController(context: AccountContext) -> ViewController {
    let ru = context.sharedContext.currentPresentationData.with { $0.strings.primaryComponent.languageCode.lowercased().hasPrefix("ru") }
    let report = Promise<String>("")
    let refresh: (Bool) -> Void = { start in
        let completion: (String) -> Void = { value in report.set(.single(value)) }
        if start {
            let ips = localProxyDiagnosticDatacenterIPs(context.account.network.context)
            LocalWebSocketProxy.shared.beginDiagnostics(russian: ru, datacenterId: context.account.network.datacenterId, datacenterIPs: ips, testing: context.account.network.context.isTestingEnvironment, completion: completion)
        }
        else { LocalWebSocketProxy.shared.diagnosticReport(russian: ru, completion: completion) }
    }
    let arguments = LocalProxyArguments(update: { _, _ in }, license: {}, action: { id in
        if id == 7 { refresh(true) }
        else if id == 8 { refresh(false) }
        else if id == 9 { LocalWebSocketProxy.shared.clearDiagnostics(); refresh(false) }
    })
    let settings = context.sharedContext.accountManager.sharedData(keys: [SharedDataKeys.proxySettings]) |> map { view in
        return view.entries[SharedDataKeys.proxySettings]?.get(ProxySettings.self) ?? .defaultSettings
    }
    let signal = combineLatest(context.sharedContext.presentationData, report.get(), settings, context.account.network.connectionStatus)
    |> deliverOnMainQueue
    |> map { data, report, settings, connection -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let route: String
        if let active = settings.effectiveActiveServer { route = active == settings.localWebSocketServer ? "local" : "other" }
        else { route = "direct" }
        let connectionState: String
        switch connection { case .online: connectionState = "online"; case .updating: connectionState = "updating"; case .connecting: connectionState = "connecting"; case .waitingForNetwork: connectionState = "waitingForNetwork" }
        let metadata = "app=\(version) build=\(build) iOS=\(UIDevice.current.systemVersion)\nselected_route=\(route) core_tcp_status=\(connectionState) vpn=user_must_specify\nproxy_enabled=\(settings.enabled) local_enabled=\(settings.localWebSocketEnabled) automatic=\(settings.localWebSocketAutomatic) fallback=\(settings.localWebSocketFallback)\n"
        let copy = ItemListNavigationButton(content: .text(ru ? "Копировать" : "Copy"), style: .regular, enabled: !report.isEmpty, action: {
            LocalWebSocketProxy.shared.diagnosticReport(russian: ru) { latest in
                Queue.mainQueue().async {
                    // Copy only at the user's request; no upload or auto-sharing.
                    UIPasteboard.general.setItems([["public.utf8-plain-text": metadata + latest]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(900)])
                }
            }
        })
        let instructions = ru ? "Запись выключена по умолчанию. Сначала выключите VPN и включите встроенный прокси. Нажмите «Новая проверка», вернитесь в чат и отправьте сообщение. Через 40–45 с откройте этот экран, обновите и скопируйте отчёт. Для сравнения с VPN сделайте отдельную запись.\n\nЖурнал хранится только в памяти: до 256 последних событий и 64 ключевых результатов, максимум 5 минут, до закрытия приложения или очистки. Уход в фон останавливает запись. Переписка, ключи, IP устройства, имена и аккаунты не записываются. Отчёт никуда не отправляется автоматически.\n\nПри появлении целевого адреса отдельно проверяются DNS, TCP, TLS и два адреса WSS с ожиданием до 30 с. Добавлены контроль www.apple.com и проверка публичного адреса из конфигурации Telegram без DNS. Пробы не используют аккаунт или MTProto-пакеты и не подтверждают доставку сообщения. Проверка TLS остаётся системной." : "Recording is off by default. Turn VPN off and enable the built-in proxy first. Tap New Check, return to a chat and send a message. After 40–45 s, return here, refresh and copy the report. Record a separate check with VPN for comparison.\n\nThe memory-only journal holds up to 256 recent events and 64 retained results for at most 5 minutes, until the app exits or you clear it. Backgrounding stops recording. It excludes messages, keys, device IPs, names and accounts. Nothing is uploaded automatically.\n\nOnce a target is known, independent probes check DNS, TCP, TLS and both WSS hosts with a 30 s deadline. Checks also include www.apple.com and a public address from Telegram configuration without DNS. They use no account data or MTProto packets and do not confirm message delivery. System TLS validation remains enabled."
        let entries: [LocalProxyEntry] = [
            .info(4, instructions),
            .action(7, ru ? "Новая проверка (5 минут)" : "New Check (5 minutes)"),
            .action(8, ru ? "Обновить отчёт" : "Refresh Report"),
            .action(9, ru ? "Остановить и очистить" : "Stop and Clear"),
            .info(10, metadata + report)
        ]
        return (ItemListControllerState(presentationData: ItemListPresentationData(data), title: .text(ru ? "Диагностика прокси" : "Proxy Diagnostics"), leftNavigationButton: nil, rightNavigationButton: copy, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back)), (ItemListNodeState(presentationData: ItemListPresentationData(data), entries: entries, style: .blocks), arguments))
    }
    refresh(false)
    return ItemListController(context: context, state: signal)
}
