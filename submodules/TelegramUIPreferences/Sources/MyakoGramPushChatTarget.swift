import Foundation

// URLs carry identifiers only. The caller must match an active account and a
// locally known cloud user before navigating; this is never an authorization.
public struct MyakoGramPushChatTarget: Equatable {
    public let account: Int64
    public let user: Int64
    public let message: Int32?

    public init?(url: URL, scheme: String) {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme == scheme, c.host == "open", c.user == nil, c.password == nil,
              c.port == nil, c.path.isEmpty, c.fragment == nil,
              let items = c.queryItems, (2...3).contains(items.count),
              Set(items.map(\.name)).count == items.count,
              items.allSatisfy({ ["account", "user", "message"].contains($0.name) }) else { return nil }
        func number(_ key: String) -> Int64? {
            guard let text = items.first(where: { $0.name == key })?.value,
                  text.first != "0", !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int64(text), value > 0 else { return nil }
            return value
        }
        // PeerId.Id has a 56-bit positive payload; reject before its assertion.
        guard let account = number("account"), account <= 0x00ffffffffffffff,
              let user = number("user"), user <= 0x00ffffffffffffff else { return nil }
        var message: Int32?
        if items.contains(where: { $0.name == "message" }) {
            guard let value = number("message"), let id = Int32(exactly: value) else { return nil }
            message = id
        }
        self.account = account; self.user = user; self.message = message
    }
}
