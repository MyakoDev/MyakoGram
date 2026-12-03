import Foundation
import Security
import CryptoKit
import Postbox
import SwiftSignalKit

public struct MyakoGramArchiveVersion: Codable, Equatable {
    public var text: String
    public var observedAt: Double
}

public struct MyakoGramArchiveRecord: Codable, Equatable {
    public var peerId: Int64
    public var messageId: Int32
    public var sender: String
    public var chat: String
    public var sentAt: Int32
    public var threadId: Int64?
    public var versions: [MyakoGramArchiveVersion]
    public var deletedAt: Double?
}

public struct MyakoGramArchiveState: Codable, Equatable {
    public var enabled = true
    public var chats: [String: String] = [:]
    public var records: [MyakoGramArchiveRecord] = []
    public init() {}
}

private struct ArchiveEnvelope: Codable {
    var installation: String
    var sealed: Data
    var enabled: Bool
}

private let archiveKey = ValueBoxKey("MyakoGram.MessageArchive.v1")

// The archive is encrypted independently of the already encrypted account DB.
// Keys are device-only, available after first unlock for background updates.
// No archive data is included in API requests, logs or account backup objects.
private func archiveSecret(accountId: Int64, installation: String, create: Bool) -> SymmetricKey? {
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "MyakoGram.MessageArchive.v1",
        kSecAttrAccount as String: "\(accountId).\(installation)"]
    var result: CFTypeRef?
    let status = SecItemCopyMatching((query.merging([kSecReturnData as String: true], uniquingKeysWith: { _, rhs in rhs })) as CFDictionary, &result)
    if status == errSecSuccess, let data = result as? Data, data.count == 32 { return SymmetricKey(data: data) }
    guard create, status == errSecItemNotFound else { return nil }
    var data = Data(count: 32)
    let randomStatus = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
    guard randomStatus == errSecSuccess else { return nil }
    let insert = query.merging([kSecValueData as String: data,
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly], uniquingKeysWith: { _, rhs in rhs })
    guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { return nil }
    return SymmetricKey(data: data)
}

public func myakoGramArchiveRead(transaction: Transaction, accountId: Int64) -> MyakoGramArchiveState? {
    guard let entry = transaction.getPreferencesEntry(key: archiveKey) else { return MyakoGramArchiveState() }
    guard let envelope = entry.get(ArchiveEnvelope.self),
          let key = archiveSecret(accountId: accountId, installation: envelope.installation, create: false),
          let box = try? AES.GCM.SealedBox(combined: envelope.sealed),
          let data = try? AES.GCM.open(box, using: key),
          let state = try? JSONDecoder().decode(MyakoGramArchiveState.self, from: data) else { return nil }
    return state
}

@discardableResult
public func myakoGramArchiveWrite(transaction: Transaction, accountId: Int64, state: MyakoGramArchiveState) -> Bool {
    let previousEntry = transaction.getPreferencesEntry(key: archiveKey)
    let existing = previousEntry?.get(ArchiveEnvelope.self)
    guard previousEntry == nil || existing != nil else { return false }
    let installation = existing?.installation ?? UUID().uuidString
    guard let key = archiveSecret(accountId: accountId, installation: installation, create: existing == nil),
          let data = try? JSONEncoder().encode(state),
          let sealed = try? AES.GCM.seal(data, using: key).combined,
          let entry = PreferencesEntry(ArchiveEnvelope(installation: installation, sealed: sealed, enabled: state.enabled)) else { return false }
    transaction.setPreferencesEntry(key: archiveKey, value: entry)
    return true
}

// Destroying the device-only key also makes old database/WAL copies unreadable.
@discardableResult
public func myakoGramArchiveClear(transaction: Transaction, accountId: Int64) -> Bool {
    if let envelope = transaction.getPreferencesEntry(key: archiveKey)?.get(ArchiveEnvelope.self) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "MyakoGram.MessageArchive.v1",
            kSecAttrAccount as String: "\(accountId).\(envelope.installation)"]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { return false }
    }
    transaction.setPreferencesEntry(key: archiveKey, value: nil)
    var empty = MyakoGramArchiveState()
    empty.enabled = false
    return myakoGramArchiveWrite(transaction: transaction, accountId: accountId, state: empty)
}

// Called inside the same transaction that applies Telegram's normal updates.
// It never changes or cancels an edit/delete in Telegram's message history.
final class MyakoGramArchiveBatch {
    private let transaction: Transaction
    private let accountId: Int64
    private var state: MyakoGramArchiveState?
    private var changed = false
    init(transaction: Transaction, accountId: Int64) {
        self.transaction = transaction
        self.accountId = accountId
        if transaction.getPreferencesEntry(key: archiveKey)?.get(ArchiveEnvelope.self)?.enabled == true {
            self.state = myakoGramArchiveRead(transaction: transaction, accountId: accountId)
        } else {
            self.state = nil
        }
    }
    func capture(_ message: StoreMessage) {
        guard var state = self.state, state.enabled, case let .Id(id) = message.id,
              id.namespace == Namespaces.Message.Cloud,
              id.peerId.namespace == Namespaces.Peer.CloudUser || id.peerId.namespace == Namespaces.Peer.CloudGroup || id.peerId.namespace == Namespaces.Peer.CloudChannel,
              let chat = state.chats[String(id.peerId.toInt64())] else { return }
        let forbidden = message.attributes.contains { $0 is AutoremoveTimeoutMessageAttribute || $0 is AutoclearTimeoutMessageAttribute }
        let peer = self.transaction.getPeer(id.peerId)
        let protectedPeer = (peer as? TelegramGroup)?.flags.contains(.copyProtectionEnabled) == true || (peer as? TelegramChannel)?.flags.contains(.copyProtectionEnabled) == true
        let index = state.records.firstIndex { $0.peerId == id.peerId.toInt64() && $0.messageId == id.id }
        if forbidden || message.flags.contains(.CopyProtected) || protectedPeer {
            if let index { state.records.remove(at: index); self.state = state; self.changed = true }
            return
        }
        let wasIncoming = self.transaction.getMessage(id)?.flags.contains(.Incoming) == true
        guard (message.flags.contains(.Incoming) || wasIncoming), !message.text.isEmpty,
              !message.media.contains(where: { $0 is TelegramMediaAction }) else { return }
        let version = MyakoGramArchiveVersion(text: message.text, observedAt: Date().timeIntervalSince1970)
        if let index {
            if state.records[index].versions.last?.text != message.text {
                state.records[index].versions.append(version)
                self.changed = true
            }
        } else {
            let sender = message.authorId.flatMap { self.transaction.getPeer($0)?.debugDisplayTitle } ?? "—"
            state.records.append(MyakoGramArchiveRecord(peerId: id.peerId.toInt64(), messageId: id.id, sender: sender, chat: peer?.debugDisplayTitle ?? chat, sentAt: message.timestamp, threadId: message.threadId, versions: [version], deletedAt: nil))
            self.changed = true
        }
        self.state = state
    }
    func delete(_ ids: [MessageId]) {
        guard var state = self.state, state.enabled else { return }
        let now = Date().timeIntervalSince1970
        for index in state.records.indices where state.records[index].deletedAt == nil {
            let record = state.records[index]
            if state.chats[String(record.peerId)] != nil && ids.contains(where: { $0.peerId.toInt64() == record.peerId && $0.namespace == Namespaces.Message.Cloud && $0.id == record.messageId }) {
                state.records[index].deletedAt = now
                self.changed = true
            }
        }
        self.state = state
    }
    // Cloud private/basic group message IDs are global within an account.
    func deleteGlobal(_ ids: [Int32]) {
        guard let state = self.state else { return }
        let messages = state.records.compactMap { record -> MessageId? in
            let peerId = PeerId(record.peerId)
            guard peerId.namespace != Namespaces.Peer.CloudChannel, ids.contains(record.messageId) else { return nil }
            return MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: record.messageId)
        }
        self.delete(messages)
    }
    func flush() {
        if self.changed, let state { _ = myakoGramArchiveWrite(transaction: self.transaction, accountId: self.accountId, state: state) }
    }
}


// A live local projection. It does not insert messages back into Telegram's DB.
public func myakoGramArchiveDeletedRecords(postbox: Postbox, accountId: Int64, peerId: PeerId) -> Signal<[MyakoGramArchiveRecord], NoError> {
    return postbox.preferencesView(keys: [archiveKey])
    |> mapToSignal { _ in
        return postbox.transaction { transaction -> [MyakoGramArchiveRecord] in
            guard let state = myakoGramArchiveRead(transaction: transaction, accountId: accountId),
                  state.chats[String(peerId.toInt64())] != nil else { return [] }
            return state.records.filter { $0.peerId == peerId.toInt64() && $0.deletedAt != nil }
        }
    }
    |> distinctUntilChanged
}
