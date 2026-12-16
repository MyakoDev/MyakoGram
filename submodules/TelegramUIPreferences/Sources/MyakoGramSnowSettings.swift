import Foundation

public struct MyakoGramSnowSettings: Codable, Equatable {
    public static let updatedNotification = Notification.Name("MyakoGramSnowSettingsUpdated")
    private static let key = "MyakoGramSnowSettings.v1"
    public var enabled = false
    public var count = 35
    public var fullWidth = false
    public var brandColor = false
    public init() {}
    private enum CodingKeys: String, CodingKey { case enabled, count, fullWidth, brandColor }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        count = try values.decodeIfPresent(Int.self, forKey: .count) ?? 35
        fullWidth = try values.decodeIfPresent(Bool.self, forKey: .fullWidth) ?? false
        brandColor = try values.decodeIfPresent(Bool.self, forKey: .brandColor) ?? false
    }
    public var effectiveCount: Int { min(100, max(0, count)) }
    public static var current: Self {
        guard let data = UserDefaults.standard.data(forKey: key), let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
    public func save() {
        var value = self; value.count = effectiveCount
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
        NotificationCenter.default.post(name: Self.updatedNotification, object: nil)
    }
}
