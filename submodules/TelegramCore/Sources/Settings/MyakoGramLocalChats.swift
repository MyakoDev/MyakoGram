import Foundation

public struct LocalDemoMessage: Codable, Equatable {
    public init() {}
    public var id = UUID()
    public var text = ""
    public var outgoing = true
    public var date = Date()
    public var read = true
    public var replyTo: UUID?
    public var reaction = ""
    public var attachment: String?
    public var video = false
    public var width: Int32 = 640
    public var height: Int32 = 480
    public var duration: Double = 0
    public var localIndex: Int32?
    public var version: UInt32?
    public var entityData: Data?
    public var mediaData: [Data]?
    public var inlineMediaData: [Data]?
    public var attachments: [String]?
    public var pinned: Bool?
}
public struct LocalDemoChat: Codable, Equatable {
    public init() {}
    public var id = UUID()
    public var createdAt: Date? = Date()
    public var firstName = ""
    public var lastName = ""
    public var username = ""
    public var displayId = ""
    public var bio = ""
    public var status = ""
    public var avatar: String?
    public var online: Bool?
    public var lastSeen: Date?
    public var premium: Bool?
    public var verified: Bool?
    public var emojiStatusId: Int64?
    public var profileColor: Int32?
    public var wallpaperData: Data?
    public var wallpaperImage: String?
    public var messages: [LocalDemoMessage] = []
    public var title: String { [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ") }
}

// Standalone files only. No Postbox peer/message records, engine requests or uploads.
public final class LocalDemoStore: NSObject {
    public static let changed = Notification.Name("MyakoGramLocalChatsChanged")
    private static let registryLock = NSLock()
    private static var registry: [String: LocalDemoStore] = [:]
    public static func shared(directory: URL) throws -> LocalDemoStore {
        registryLock.lock(); defer { registryLock.unlock() }
        if let value = registry[directory.path] { return value }
        let value = try LocalDemoStore(directory: directory)
        registry[directory.path] = value
        return value
    }
    private let lock = NSRecursiveLock()
    private var reservedFiles = Set<String>()
    private struct Document: Codable { var version = 1; var chats: [LocalDemoChat] = [] }
    private var document: Document
    private let directory: URL
    private let fm = FileManager.default
    public var removedFile: ((String) -> Void)?
    public static func resourceNumber(_ token: String) -> Int64 {
        let hex = token.components(separatedBy: ".")[0].replacingOccurrences(of: "-", with: "")
        return Int64(bitPattern: UInt64(hex.prefix(16), radix: 16) ?? 0)
    }
    public static func peerValue(_ uuid: UUID) -> Int64 {
        var hash: UInt64 = 14695981039346656037
        for byte in uuid.uuidString.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return Int64(hash & 0x0000ffffffffffff)
    }
    public var chats: [LocalDemoChat] { lock.lock(); defer { lock.unlock() }; return document.chats }

    public init(directory: URL) throws {
        self.directory = directory
        self.document = Document()
        super.init()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
        var url = directory; try url.setResourceValues(excluded)
        let file = directory.appendingPathComponent("chats.json")
        if fm.fileExists(atPath: file.path) {
            let data = try Data(contentsOf: file)
            guard data.count <= 16 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            document = try JSONDecoder().decode(Document.self, from: data)
            guard document.version == 1, document.chats.count <= 100,
                  Set(document.chats.map(\.id)).count == document.chats.count,
                  Set(document.chats.map { Self.peerValue($0.id) }).count == document.chats.count,
                  document.chats.allSatisfy({ $0.messages.count <= 5000 && Set($0.messages.map(\.id)).count == $0.messages.count }) else { throw CocoaError(.fileReadCorruptFile) }
        } else { document = Document() }
        try Self.assignMessageIndices(&document)
        cleanup()
    }
    private static func assignMessageIndices(_ document: inout Document) throws {
        for i in document.chats.indices {
            let existing = document.chats[i].messages.compactMap(\.localIndex)
            guard existing.allSatisfy({ $0 > 0 }), Set(existing).count == existing.count else { throw CocoaError(.fileReadCorruptFile) }
            var next = existing.max() ?? 0
            for j in document.chats[i].messages.indices where document.chats[i].messages[j].localIndex == nil {
                guard next < Int32.max else { throw CocoaError(.fileWriteOutOfSpace) }
                next += 1
                document.chats[i].messages[j].localIndex = next
            }
        }
    }
    public func file(_ token: String) throws -> URL {
        let parts = token.split(separator: ".")
        guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil,
              ["jpg", "png", "mov", "mp4", "m4a", "ogg", "opus", "webp", "tgs", "gif", "bin"].contains(String(parts[1])) else { throw CocoaError(.fileReadInvalidFileName) }
        return directory.appendingPathComponent(token)
    }
    public func importFile(_ source: URL, ext: String, reserve: Bool = false) throws -> String {
        lock.lock(); defer { lock.unlock() }
        let token = UUID().uuidString + "." + ext
        let target = try file(token)
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 && size <= 200 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        try fm.copyItem(at: source, to: target)
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
        #endif
        if reserve { reservedFiles.insert(token) }
        return token
    }
    public func releaseFiles(_ tokens: [String]) {
        lock.lock(); defer { lock.unlock() }
        reservedFiles.subtract(tokens); cleanup()
    }
    public func update(_ change: (inout [LocalDemoChat]) -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        var next = document
        change(&next.chats)
        guard next.chats.count <= 100, next.chats.allSatisfy({ $0.messages.count <= 5000 }) else { throw CocoaError(.fileWriteOutOfSpace) }
        guard Set(next.chats.map(\.id)).count == next.chats.count,
              Set(next.chats.map { Self.peerValue($0.id) }).count == next.chats.count,
              next.chats.allSatisfy({ Set($0.messages.map(\.id)).count == $0.messages.count }) else { throw CocoaError(.fileWriteInvalidFileName) }
        try Self.assignMessageIndices(&next)
        let data = try JSONEncoder().encode(next)
        guard data.count <= 16 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        #if os(iOS)
        try data.write(to: directory.appendingPathComponent("chats.json"), options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: directory.appendingPathComponent("chats.json"), options: .atomic)
        #endif
        document = next
        cleanup()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
    public func cleanup() {
        lock.lock(); defer { lock.unlock() }
        var referenced = Set(document.chats.compactMap(\.avatar))
        referenced.formUnion(reservedFiles)
        referenced.formUnion(document.chats.compactMap(\.wallpaperImage))
        for chat in document.chats {
            referenced.formUnion(chat.messages.compactMap(\.attachment))
            for message in chat.messages { referenced.formUnion(message.attachments ?? []) }
        }
        for url in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            if url.lastPathComponent != "chats.json", (try? file(url.lastPathComponent)) != nil, !referenced.contains(url.lastPathComponent) { removedFile?(url.lastPathComponent); try? fm.removeItem(at: url) }
        }
    }
}
