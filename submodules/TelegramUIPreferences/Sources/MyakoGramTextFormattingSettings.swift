import Foundation
import TelegramCore

public enum MyakoGramTextStyle: Int, Codable, CaseIterable, Hashable {
    case italic
    case bold
    case underline
    case strikethrough
    case monospace

    public func title(isRussian: Bool) -> String {
        switch self {
        case .italic: return isRussian ? "Курсив" : "Italic"
        case .bold: return isRussian ? "Жирный" : "Bold"
        case .underline: return isRussian ? "Подчёркнутый" : "Underline"
        case .strikethrough: return isRussian ? "Зачёркнутый" : "Strikethrough"
        case .monospace: return isRussian ? "Моноширинный" : "Monospace"
        }
    }

    public var entityType: MessageTextEntityType {
        switch self {
        case .italic: return .Italic
        case .bold: return .Bold
        case .underline: return .Underline
        case .strikethrough: return .Strikethrough
        case .monospace: return .Code
        }
    }
}

public struct MyakoGramTextFormattingSettings: Codable, Equatable {
    public var enabled: Bool
    public var styles: Set<MyakoGramTextStyle>

    public static let defaultSettings = MyakoGramTextFormattingSettings(enabled: false, styles: [.italic])

    public init(enabled: Bool, styles: Set<MyakoGramTextStyle>) {
        self.enabled = enabled
        self.styles = styles
    }

    public var effectiveStyles: [MyakoGramTextStyle] {
        guard self.enabled else { return [] }
        if self.styles.contains(.monospace) { return [.monospace] }
        return MyakoGramTextStyle.allCases.filter { self.styles.contains($0) }
    }

    private static func storageKey(accountId: Int64, peerId: Int64?) -> String {
        let scope = peerId.map { "chat.\($0)" } ?? "global"
        return "MyakoGram.TextFormatting.v1.\(accountId).\(scope)"
    }

    public static func hasOverride(accountId: Int64, peerId: Int64) -> Bool {
        return self.load(accountId: accountId, peerId: peerId) != nil
    }

    private static func load(accountId: Int64, peerId: Int64?) -> MyakoGramTextFormattingSettings? {
        guard let data = UserDefaults.standard.data(forKey: self.storageKey(accountId: accountId, peerId: peerId)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    public static func current(accountId: Int64, peerId: Int64? = nil) -> MyakoGramTextFormattingSettings {
        if let peerId, let value = self.load(accountId: accountId, peerId: peerId) { return value }
        return self.load(accountId: accountId, peerId: nil) ?? self.defaultSettings
    }

    public func save(accountId: Int64, peerId: Int64? = nil) {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey(accountId: accountId, peerId: peerId))
        }
    }

    public static func resetOverride(accountId: Int64, peerId: Int64) {
        UserDefaults.standard.removeObject(forKey: self.storageKey(accountId: accountId, peerId: peerId))
    }
}

/// Adds standard UTF-16 Telegram entities without rewriting text or manual entities.
/// `protectedEntities` can include detected links that the server would otherwise add.
public func myakoGramFormattedEntities(text: String, entities: [MessageTextEntity], settings: MyakoGramTextFormattingSettings, protectedEntities: [MessageTextEntity] = []) -> [MessageTextEntity] {
    let styles = settings.effectiveStyles
    let length = (text as NSString).length
    guard !styles.isEmpty, length > 0 else { return entities }
    guard entities.allSatisfy({ $0.range.lowerBound >= 0 && $0.range.upperBound <= length && !$0.range.isEmpty }) else { return entities }

    let protectedEntities = protectedEntities.filter { $0.range.lowerBound >= 0 && $0.range.upperBound <= length && !$0.range.isEmpty }
    let boundaries = Set(([0, length] + (entities + protectedEntities).flatMap { [$0.range.lowerBound, $0.range.upperBound] })).sorted()
    let string = text as NSString
    var result = entities

    for index in 0 ..< boundaries.count - 1 {
        let range = boundaries[index] ..< boundaries[index + 1]
        let lastCharacter = string.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: .backwards, range: NSRange(location: range.lowerBound, length: range.count))
        guard lastCharacter.location != NSNotFound else { continue }
        let trimmedRange = range.lowerBound ..< NSMaxRange(lastCharacter)
        let covering = entities.filter { $0.range.overlaps(trimmedRange) }

        for style in styles {
            // Bound automatic additions; never discard existing manual formatting.
            guard result.count < 100 else { break }
            if covering.contains(where: { $0.type == style.entityType }) { continue }
            if style == .monospace {
                if !covering.isEmpty || protectedEntities.contains(where: { $0.range.overlaps(trimmedRange) }) { continue }
            } else if covering.contains(where: { entity in
                switch entity.type {
                case .Code, .Pre, .FormattedDate, .Unknown, .Custom: return true
                default: return false
                }
            }) {
                continue
            }
            result.append(MessageTextEntity(range: trimmedRange, type: style.entityType))
        }
    }

    // Keep nested entities ordered and retain the original order for identical ranges.
    return result.enumerated().sorted { lhs, rhs in
        if lhs.element.range.lowerBound != rhs.element.range.lowerBound { return lhs.element.range.lowerBound < rhs.element.range.lowerBound }
        if lhs.element.range.upperBound != rhs.element.range.upperBound { return lhs.element.range.upperBound > rhs.element.range.upperBound }
        return lhs.offset < rhs.offset
    }.map { $0.element }
}
