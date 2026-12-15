import Foundation

public struct MyakoGramSnowSettings: Codable, Equatable {
    public static let updatedNotification = Notification.Name("MyakoGramSnowSettingsUpdated")
    private static let key = "MyakoGramSnowSettings.v1"
    public var enabled = false
    public var count = 35
    public init() {}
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
