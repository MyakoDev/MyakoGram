import Foundation
import UIKit
import Display
import Postbox
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import ContextUI
import SettingsUI
import TextFormat

extension ChatControllerImpl {
    func myakoGramFormatMessage(_ message: EnqueueMessage, settings: MyakoGramTextFormattingSettings) -> EnqueueMessage {
        guard !settings.effectiveStyles.isEmpty, case let .message(text, attributes, _, _, _, _, _, _, _, _) = message, !text.isEmpty else {
            return message
        }
        let entities = attributes.compactMap { $0 as? TextEntitiesMessageAttribute }.flatMap { $0.entities }
        // Keep links, mentions and commands clickable even in monospace mode.
        let protectedEntities = settings.styles.contains(.monospace) ? generateTextEntities(text, enabledTypes: .all, currentEntities: entities) : []
        let formatted = myakoGramFormattedEntities(text: text, entities: entities, settings: settings, protectedEntities: protectedEntities)
        guard formatted != entities else { return message }
        return message.withUpdatedAttributes { attributes in
            var attributes = attributes.filter { !($0 is TextEntitiesMessageAttribute) }
            attributes.append(TextEntitiesMessageAttribute(entities: formatted))
            return attributes
        }
    }

    func myakoGramFormattingMenuItems() -> [ContextMenuItem] {
        guard let peerId = self.chatLocation.peerId else { return [] }
        let accountId = self.context.account.peerId.toInt64()
        var settings = MyakoGramTextFormattingSettings.current(accountId: accountId, peerId: peerId.toInt64())
        let isActive = !settings.effectiveStyles.isEmpty
        let strings = self.presentationData.strings
        let language = strings.primaryComponent.languageCode.lowercased()
        let ru = language.hasPrefix("ru") || (!language.hasPrefix("en") && strings.baseLanguageCode.lowercased().hasPrefix("ru"))
        let toggleTitle = isActive ? (ru ? "Выключить автоформатирование" : "Disable Automatic Formatting") : (ru ? "Включить автоформатирование" : "Enable Automatic Formatting")
        return [
            .action(ContextMenuActionItem(text: toggleTitle, icon: { theme in
                return generateTintedImage(image: UIImage(systemName: "textformat"), color: theme.actionSheet.primaryTextColor)
            }, action: { _, complete in
                settings.enabled = !isActive
                if settings.enabled && settings.styles.isEmpty { settings.styles = [.italic] }
                settings.save(accountId: accountId, peerId: peerId.toInt64())
                complete(.dismissWithoutContent)
            })),
            .action(ContextMenuActionItem(text: ru ? "Оформление в этом чате" : "Formatting in This Chat", icon: { theme in
                return generateTintedImage(image: UIImage(systemName: "textformat.size"), color: theme.actionSheet.primaryTextColor)
            }, action: { [weak self] _, complete in
                complete(.dismissWithoutContent)
                guard let self else { return }
                self.push(myakoGramTextFormattingController(context: self.context, peerId: peerId))
            }))
        ]
    }
}
