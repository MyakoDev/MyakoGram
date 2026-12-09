import Foundation
import UIKit
import UserNotifications
import SwiftSignalKit
import TelegramCore
import AccountContext

// Device-only requests. No remote push, reply action or cloud peer identifier.
final class LocalChatNotifications {
    private let store: LocalDemoStore
    private let accountId: Int64
    private let prefix: String
    private var changed: Disposable?
    private var generation = 0
    private var signatures: [String: Date] = [:]

    init(context: AccountContext, store: LocalDemoStore) {
        self.store = store; self.accountId = context.account.id.int64
        self.prefix = "myako-local-\(context.account.id.int64)-"
        changed = (store.updates |> deliverOnMainQueue).start(next: { [weak self] _ in self?.refresh() })
    }
    deinit { changed?.dispose() }

    private func refresh() {
        generation += 1
        let currentGeneration = generation
        let chats = store.chats
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { [weak self] pending in
            DispatchQueue.main.async {
                guard let self, self.generation == currentGeneration else { return }
                let now = Date()
                var wanted = Set<String>()
                var future: [(String, UUID, Date)] = []
                for chat in chats where chat.notificationsEnabled == true && chat.muted != true && chat.blocked != true {
                    for message in chat.messages where !message.outgoing {
                        let identifier = self.prefix + chat.id.uuidString + "-" + message.id.uuidString
                        if let date = message.scheduledAt {
                            wanted.insert(identifier)
                            future.append((identifier, chat.id, date))
                        } else if !message.read { wanted.insert(identifier) }
                    }
                }
                let removed = pending.map(\.identifier).filter { $0.hasPrefix(self.prefix) && !wanted.contains($0) }
                center.removePendingNotificationRequests(withIdentifiers: removed)
                self.signatures = self.signatures.filter { wanted.contains($0.key) }
                // Leave room for Telegram's own notifications under iOS's request limit.
                for (identifier, chatId, date) in future.sorted(by: { $0.2 < $1.2 }).prefix(32) {
                    guard self.signatures[identifier] != date else { continue }
                    let content = UNMutableNotificationContent()
                    content.title = "MyakoGram"
                    // Keep message contents and names out of the system notification store.
                    content.body = Locale.preferredLanguages.first?.hasPrefix("ru") == true ? "Новое сообщение" : "New message"
                    content.sound = .default
                    content.threadIdentifier = self.prefix + chatId.uuidString
                    content.userInfo = ["myakoLocalChat": chatId.uuidString, "myakoAccount": String(self.accountId)]
                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSince(now)), repeats: false)
                    self.signatures[identifier] = date
                    center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)) { [weak self] error in
                        if error != nil { DispatchQueue.main.async { self?.signatures.removeValue(forKey: identifier) } }
                    }
                }
                center.getDeliveredNotifications { delivered in
                    let obsolete = delivered.map { $0.request.identifier }.filter { $0.hasPrefix(self.prefix) && !wanted.contains($0) }
                    center.removeDeliveredNotifications(withIdentifiers: obsolete)
                }
            }
        }
    }
}

func localChatEnableNotifications(_ contents: LocalChatContents) {
    contents.update { $0.notificationsEnabled = true }
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
}
