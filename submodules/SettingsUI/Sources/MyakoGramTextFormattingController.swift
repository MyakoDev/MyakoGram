import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import ItemListUI
import AccountContext

private func formattingIsRussian(_ strings: PresentationStrings) -> Bool {
    let language = strings.primaryComponent.languageCode.lowercased()
    return language.hasPrefix("ru") || (!language.hasPrefix("en") && strings.baseLanguageCode.lowercased().hasPrefix("ru"))
}

private struct FormattingState: Equatable {
    var settings: MyakoGramTextFormattingSettings
    var useGlobal: Bool
}

private final class FormattingArguments {
    let context: AccountContext
    let update: ((inout MyakoGramTextFormattingSettings) -> Void) -> Void
    let setUseGlobal: (Bool) -> Void

    init(context: AccountContext, update: @escaping ((inout MyakoGramTextFormattingSettings) -> Void) -> Void, setUseGlobal: @escaping (Bool) -> Void) {
        self.context = context
        self.update = update
        self.setUseGlobal = setUseGlobal
    }
}

private enum FormattingEntry: ItemListNodeEntry {
    case useGlobal(Bool)
    case enabled(FormattingState)
    case stylesHeader
    case style(MyakoGramTextStyle, FormattingState)
    case info
    case previewHeader
    case preview(MyakoGramTextFormattingSettings)

    var section: ItemListSectionId {
        switch self {
        case .useGlobal, .enabled: return 0
        case .stylesHeader, .style, .info: return 1
        case .previewHeader, .preview: return 2
        }
    }

    var stableId: Int32 {
        switch self {
        case .useGlobal: return 0
        case .enabled: return 1
        case .stylesHeader: return 2
        case let .style(style, _): return 3 + Int32(style.rawValue)
        case .info: return 8
        case .previewHeader: return 9
        case .preview: return 10
        }
    }

    static func < (lhs: FormattingEntry, rhs: FormattingEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! FormattingArguments
        let ru = formattingIsRussian(presentationData.strings)
        switch self {
        case let .useGlobal(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: ru ? "Как в общих настройках" : "Use Global Settings", value: value, sectionId: self.section, style: .blocks, updated: arguments.setUseGlobal)
        case let .enabled(state):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: ru ? "Автоформатирование" : "Automatic Formatting", value: state.settings.enabled, enableInteractiveChanges: !state.useGlobal, enabled: !state.useGlobal, sectionId: self.section, style: .blocks, updated: { value in
                arguments.update { settings in
                    settings.enabled = value
                    if value && settings.styles.isEmpty { settings.styles = [.italic] }
                }
            })
        case .stylesHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: ru ? "ОФОРМЛЕНИЕ" : "STYLES", sectionId: self.section)
        case let .style(style, state):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: style.title(isRussian: ru), style: .left, checked: state.settings.styles.contains(style), enabled: !state.useGlobal, zeroSeparatorInsets: false, sectionId: self.section, action: {
                guard !state.useGlobal else { return }
                arguments.update { settings in
                    if settings.styles.contains(style) {
                        settings.styles.remove(style)
                    } else if style == .monospace {
                        settings.styles = [.monospace]
                    } else {
                        settings.styles.remove(.monospace)
                        settings.styles.insert(style)
                    }
                    settings.enabled = !settings.styles.isEmpty
                }
            })
        case .info:
            return ItemListTextItem(presentationData: presentationData, text: .plain(ru ? "При выключении отправляется обычный текст с вашим ручным оформлением. Жирный, курсив, подчёркивание и зачёркивание можно сочетать. Моноширинный режим применяется отдельно и сохраняет ссылки и ручное оформление. Удерживайте аватар в чате, чтобы быстро изменить настройки этого чата." : "When disabled, messages keep only your manual formatting. Bold, italic, underline and strikethrough can be combined. Monospace is separate and preserves links and manual formatting. Hold the chat avatar to quickly change this chat's settings."), sectionId: self.section)
        case .previewHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: ru ? "ПРЕДПРОСМОТР" : "PREVIEW", sectionId: self.section)
        case let .preview(settings):
            let text = ru ? "Привет, MyakoGram! 👋 Hello!" : "Hello, MyakoGram! 👋 Привет!"
            let preview = NSMutableAttributedString(string: text, attributes: [.font: Font.regular(17.0), .foregroundColor: presentationData.theme.list.itemPrimaryTextColor])
            let entities = myakoGramFormattedEntities(text: text, entities: [], settings: settings)
            let styles = Set(settings.effectiveStyles)
            var traits: UIFontDescriptor.SymbolicTraits = []
            if styles.contains(.bold) { traits.insert(.traitBold) }
            if styles.contains(.italic) { traits.insert(.traitItalic) }
            let font = UIFont.systemFont(ofSize: 17.0)
            let styledFont = font.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: 17.0) } ?? font
            for entity in entities {
                let range = NSRange(location: entity.range.lowerBound, length: entity.range.count)
                switch entity.type {
                case .Bold, .Italic: preview.addAttribute(.font, value: styledFont, range: range)
                case .Underline: preview.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
                case .Strikethrough: preview.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
                case .Code: preview.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: 17.0, weight: .regular), range: range)
                default: break
                }
            }
            return ItemListTextItem(presentationData: presentationData, text: .custom(context: arguments.context, string: preview), sectionId: self.section, textSize: .larger)
        }
    }
}

public func myakoGramTextFormattingController(context: AccountContext, peerId: PeerId? = nil) -> ViewController {
    let accountId = context.account.peerId.toInt64()
    let chatId = peerId?.toInt64()
    let initialState = FormattingState(settings: MyakoGramTextFormattingSettings.current(accountId: accountId, peerId: chatId), useGlobal: chatId.map { !MyakoGramTextFormattingSettings.hasOverride(accountId: accountId, peerId: $0) } ?? false)
    let stateValue = Atomic(value: initialState)
    let statePromise = ValuePromise(initialState, ignoreRepeated: true)
    let arguments = FormattingArguments(context: context, update: { f in
        let state = stateValue.modify { state in
            var state = state
            guard !state.useGlobal else { return state }
            f(&state.settings)
            state.settings.save(accountId: accountId, peerId: chatId)
            return state
        }
        statePromise.set(state)
    }, setUseGlobal: { value in
        guard let chatId else { return }
        let state = stateValue.modify { state in
            var state = state
            state.useGlobal = value
            if value {
                MyakoGramTextFormattingSettings.resetOverride(accountId: accountId, peerId: chatId)
                state.settings = MyakoGramTextFormattingSettings.current(accountId: accountId)
            } else {
                state.settings.save(accountId: accountId, peerId: chatId)
            }
            return state
        }
        statePromise.set(state)
    })
    let signal = combineLatest(context.sharedContext.presentationData, statePromise.get())
    |> deliverOnMainQueue
    |> map { presentationData, state -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let ru = formattingIsRussian(presentationData.strings)
        var entries: [FormattingEntry] = []
        if chatId != nil { entries.append(.useGlobal(state.useGlobal)) }
        entries.append(.enabled(state))
        entries.append(.stylesHeader)
        entries.append(contentsOf: MyakoGramTextStyle.allCases.map { .style($0, state) })
        entries.append(contentsOf: [.info, .previewHeader, .preview(state.settings)])
        return (ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(ru ? "Оформление сообщений" : "Message Formatting"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back), animateChanges: false), (ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: false), arguments))
    }
    return ItemListController(context: context, state: signal)
}
