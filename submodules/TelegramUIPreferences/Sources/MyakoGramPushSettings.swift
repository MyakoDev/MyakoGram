import Foundation
import Security

public struct MyakoGramPushSettings: Codable, Equatable {
    public static let defaultOrigin = "https://myakopush.abuzzjasmine9.chatgpt.site"
    private static let key = "MyakoGramPushSettings.v1"
    public var siteOrigin: String
    public init(siteOrigin: String = MyakoGramPushSettings.defaultOrigin) {
        self.siteOrigin = Self.normalizedOrigin(siteOrigin) ?? Self.defaultOrigin
    }
    public static func normalizedOrigin(_ input: String) -> String? {
        guard var value = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              value.scheme?.lowercased() == "https", let host = value.host, !host.isEmpty,
              value.user == nil, value.password == nil, value.query == nil, value.fragment == nil,
              value.path.isEmpty || value.path == "/" else { return nil }
        if let port = value.port, !(1...65535).contains(port) { return nil }
        value.scheme = "https"; value.host = host.lowercased(); value.path = ""
        return value.url?.absoluteString
    }
    public static var current: Self {
        guard let data = UserDefaults.standard.data(forKey: key), let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return Self(siteOrigin: value.siteOrigin)
    }
    public func save() {
        guard let data = try? JSONEncoder().encode(Self(siteOrigin: siteOrigin)) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}

public enum MyakoGramPushCodeError: Error { case invalidCode; case storage(Int32) }

public enum MyakoGramPushCodeStore {
    // Code is never embedded, synced via preferences, logged or put in a URL.
    private static var query: [String: Any] {
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "MyakoGram.MyakoPush.v1",
                kSecAttrAccount as String: "pairing-code",
                kSecAttrSynchronizable as String: false]
    }
    public static func normalizedCode(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: "^[A-Za-z0-9_-]{24,200}$", options: .regularExpression) != nil else { return nil }
        return value
    }
    public static var hasCode: Bool {
        var attributes = query
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        attributes[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        return SecItemCopyMatching(attributes as CFDictionary, &result) == errSecSuccess
    }
    public static func load() throws -> String? {
        var attributes = query
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw MyakoGramPushCodeError.storage(status) }
        guard let data = result as? Data, let text = String(data: data, encoding: .utf8), let code = normalizedCode(text) else { throw MyakoGramPushCodeError.invalidCode }
        return code
    }
    public static func save(_ input: String) throws {
        guard let code = normalizedCode(input) else { throw MyakoGramPushCodeError.invalidCode }
        let attributes: [String: Any] = [kSecValueData as String: Data(code.utf8), kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            for (key, value) in attributes { item[key] = value }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw MyakoGramPushCodeError.storage(status) }
    }
    public static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MyakoGramPushCodeError.storage(status) }
    }
}
