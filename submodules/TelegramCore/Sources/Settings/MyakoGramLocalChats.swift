import Foundation
import Dispatch

public struct LocalDemoMessage: Codable, Equatable {
    public init() {}
    public var id = UUID()
    public var text = ""
    public var outgoing = true
    public var date = Date()
    public var read = true
    public var replyTo: UUID?
    public var reaction = ""
    public var reactionFileData: Data?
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
    public var scheduledAt: Date?
    // Display snapshots have fresh UUIDs. These are dedupe metadata only, never
    // identifiers used for local-peer routing or Telegram send operations.
    public var importedPeer: Int64?
    public var importedMessage: Int32?
    public var lightweightMedia: Bool?
}
public struct LocalDemoGift: Codable, Equatable {
    public var id = UUID()
    public var title: String
    public var slug: String?
    public var profileData: Data?
    public var senderData: Data?
    public var data: Data
    public init(title: String, slug: String?, data: Data) { self.title = title; self.slug = slug; self.data = data }
}

// Only display metadata is copied. UUID, messages and account routing stay untouched.
public enum LocalProfileInput {
    public static func username(_ input: String) -> String? {
        var name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("https://") || name.hasPrefix("http://") || name.hasPrefix("t.me/") {
            if name.hasPrefix("t.me/") { name = "https://" + name }
            guard let url = URLComponents(string: name), url.host?.lowercased() == "t.me", url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil else { return nil }
            name = String(url.path.dropFirst())
        } else if name.hasPrefix("@") { name.removeFirst() }
        guard !name.isEmpty, name.count <= 32, name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) else { return nil }
        return name
    }
    public static func giftSlug(_ input: String) -> String? {
        guard let url = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https", url.percentEncodedPath == url.path, url.host?.lowercased() == "t.me", url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].isEmpty, parts[1] == "nft" else { return nil }
        let slug = String(parts[2])
        guard !slug.isEmpty, slug.count <= 128, slug.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { return nil }
        return slug
    }
}

public struct LocalDemoGiftCollection: Codable, Equatable {
    public var id: Int32
    public var title: String
    public var iconData: Data?
    public init(id: Int32, title: String) { self.id = id; self.title = title }
}
public struct LocalDemoPublication: Codable, Equatable {
    public var id: Int32
    public var thumbnail: String
    public var timestamp: Int32
    public var videoDuration: Double?
    public init(id: Int32, thumbnail: String, timestamp: Int32, videoDuration: Double?) {
        self.id = id; self.thumbnail = thumbnail; self.timestamp = timestamp; self.videoDuration = videoDuration
    }
}
public struct LocalDemoUsername: Codable, Equatable {
    public var username: String
    public var flags: Int32
    public init(username: String, flags: Int32) { self.username = username; self.flags = flags }
}
public struct LocalDemoPublicationImportReport: Codable, Equatable {
    public enum State: String, Codable { case loading, complete, failed, timedOut }
    public var state: State = .loading
    public var received = 0
    public var eligible = 0
    public var imported = 0
    public var protectedCount = 0
    public var unavailablePreview = 0
    public var failedPreviews = 0
    public var limited = false
    public var rpcCode: Int32?
    public init() {}
    public func summary(russian: Bool) -> String {
        var lines: [String] = []
        switch state {
        case .loading: lines.append(russian ? "Публикации загружаются…" : "Loading publications…")
        case .complete:
            if received == 0 { lines.append(russian ? "У профиля нет сохранённых публикаций." : "This profile has no saved publications.") }
            else { lines.append(russian ? "Публикации: сохранено \(imported) из \(received)." : "Publications: saved \(imported) of \(received).") }
        case .failed:
            lines.append(russian ? "Не удалось получить публикации. Повторите импорт." : "Could not fetch publications. Retry the import.")
            if let code = rpcCode { lines.append(russian ? "Код ответа Telegram: \(code)." : "Telegram response code: \(code).") }
        case .timedOut:
            lines.append(russian ? "Загрузка публикаций не завершилась за 30 секунд. Сохранено: \(imported). Повторите импорт." : "Publications did not finish loading within 30 seconds. Saved: \(imported). Retry the import.")
        }
        if protectedCount > 0 { lines.append(russian ? "Защищённых записей пропущено: \(protectedCount)." : "Protected items skipped: \(protectedCount).") }
        if unavailablePreview + failedPreviews > 0 { lines.append(russian ? "Не удалось получить превью: \(unavailablePreview + failedPreviews)." : "Previews unavailable: \(unavailablePreview + failedPreviews).") }
        if limited { lines.append(russian ? "За один импорт сохраняется до 60 публикаций." : "Up to 60 publications are saved per import.") }
        return lines.joined(separator: "\n")
    }
}
public struct LocalDemoChat: Codable, Equatable {
    public init() {}
    public var id = UUID()
    public var createdAt: Date? = Date()
    public var firstName = ""
    public var lastName = ""
    public var username = ""
    public var usernames: [LocalDemoUsername]?
    public var displayId = ""
    public var bio = ""
    public var status = ""
    public var avatar: String?
    public var online: Bool?
    public var lastSeen: Date?
    public var premium: Bool?
    public var verified: Bool?
    public var emojiStatusId: Int64?
    public var emojiStatusData: Data?
    public var nameColor: Int32?
    public var collectibleColorData: Data?
    public var backgroundEmojiId: Int64?
    public var profileBackgroundEmojiId: Int64?
    public var profileColor: Int32?
    public var wallpaperData: Data?
    public var wallpaperImage: String?
    public var isContact: Bool?
    public var blocked: Bool?
    public var blockedByPeer: Bool?
    public var scheduledPeerBlockAt: Date?
    public var gifts: [LocalDemoGift]?
    public var giftCollections: [LocalDemoGiftCollection]?
    public var birthdayData: Data?
    public var publications: [LocalDemoPublication]?
    public var publicationsFirst: Bool?
    public var mainProfileTab: Int32?
    public var publicationImportReport: LocalDemoPublicationImportReport?
    public var publicationCopyConsentVersion: Int?
    public var profileMusicData: Data?
    public var sendPaidMessageStars: Int64?
    public var editingHidden: Bool?
    public var muted: Bool?
    public var notificationsEnabled: Bool?
    public var messages: [LocalDemoMessage] = []
    public var visibleMessages: [LocalDemoMessage] { messages.filter { $0.scheduledAt == nil } }
    public var unreadCount: Int { visibleMessages.filter { !$0.outgoing && !$0.read }.count }
    public var visibleUsernames: [String] {
        // TelegramPeerUsername.Flags.isActive is bit 1. Keep server order;
        // inactive collectible names are not displayed by the native profile.
        let active = (usernames ?? []).filter { ($0.flags & (1 << 1)) != 0 }.map { $0.username }
        return active.isEmpty ? (username.isEmpty ? [] : [username]) : active
    }
    public mutating func setBlocked(_ value: Bool) {
        blocked = value
        if value { messages.removeAll { $0.scheduledAt != nil && !$0.outgoing } }
    }
    public mutating func applyPublicProfile(_ source: LocalDemoChat) {
        firstName = source.firstName; lastName = source.lastName; username = source.username; usernames = source.usernames
        displayId = source.displayId; bio = source.bio; status = source.status; avatar = source.avatar
        online = source.online; lastSeen = source.lastSeen; premium = source.premium; verified = source.verified
        emojiStatusId = source.emojiStatusId; profileColor = source.profileColor
        emojiStatusData = source.emojiStatusData; nameColor = source.nameColor
        collectibleColorData = source.collectibleColorData
        backgroundEmojiId = source.backgroundEmojiId; profileBackgroundEmojiId = source.profileBackgroundEmojiId
        birthdayData = source.birthdayData
        profileMusicData = source.profileMusicData; sendPaidMessageStars = source.sendPaidMessageStars
        if let values = source.gifts { gifts = values }
        if let values = source.giftCollections { giftCollections = values }
        if let values = source.publications { publications = values; publicationsFirst = source.publicationsFirst }
        if let tab = source.mainProfileTab { mainProfileTab = tab; publicationsFirst = source.publicationsFirst }
        if let report = source.publicationImportReport { publicationImportReport = report }
    }
    public mutating func addGift(_ gift: LocalDemoGift) {
        var values = gifts ?? []
        if let slug = gift.slug, let index = values.firstIndex(where: { $0.slug == slug }) { values[index] = gift }
        else if values.count < 200 { values.append(gift) }
        gifts = values
    }
    public mutating func appendImportedMessages(_ values: [LocalDemoMessage]) throws {
        func key(_ value: LocalDemoMessage) -> String? {
            guard let peer = value.importedPeer, let message = value.importedMessage else { return nil }
            return "\(peer):\(message)"
        }
        var known: [String: UUID] = [:]
        for value in messages { if let key = key(value) { known[key] = value.id } }
        var replacements: [UUID: UUID] = [:]
        for value in values { if let key = key(value), let old = known[key] { replacements[value.id] = old } }
        var next = messages
        for original in values {
            var value = original
            if let key = key(value) {
                guard known[key] == nil else { continue }
                known[key] = value.id
            }
            if let reply = value.replyTo, let canonical = replacements[reply] { value.replyTo = canonical }
            next.append(value)
        }
        guard next.count <= 5000 else { throw CocoaError(.fileWriteOutOfSpace) }
        messages = next.sorted { $0.date < $1.date }
    }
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
    private var deliveryTimer: DispatchSourceTimer?
    public private(set) var activeChatId: UUID?
    public func setActiveChat(_ id: UUID?) {
        lock.lock(); defer { lock.unlock() }
        activeChatId = id
        guard let id, document.chats.contains(where: { $0.id == id && $0.unreadCount > 0 }) else { return }
        try? update { chats in
            guard let index = chats.firstIndex(where: { $0.id == id }) else { return }
            for j in chats[index].messages.indices where !chats[index].messages[j].outgoing && chats[index].messages[j].scheduledAt == nil {
                chats[index].messages[j].read = true
            }
        }
    }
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
                  document.chats.allSatisfy({ $0.messages.count <= 5000 && ($0.gifts?.count ?? 0) <= 200 && Set($0.messages.map(\.id)).count == $0.messages.count }) else { throw CocoaError(.fileReadCorruptFile) }
        } else { document = Document() }
        try Self.assignMessageIndices(&document)
        cleanup()
        do { try deliverScheduledMessages(); scheduleDelivery() }
        catch { scheduleDelivery(retry: true) }
    }
    deinit { deliveryTimer?.cancel() }

    public func deliverScheduledMessages(now: Date = Date()) throws {
        lock.lock(); defer { lock.unlock() }
        guard document.chats.contains(where: { ($0.scheduledPeerBlockAt.map { $0 <= now } ?? false) || $0.messages.contains(where: { $0.scheduledAt.map { $0 <= now } ?? false }) }) else { return }
        try update { chats in
            for i in chats.indices {
                if let date = chats[i].scheduledPeerBlockAt, date <= now {
                    chats[i].blockedByPeer = true; chats[i].scheduledPeerBlockAt = nil
                }
                if chats[i].blocked == true { chats[i].messages.removeAll { $0.scheduledAt != nil && !$0.outgoing } }
                for j in chats[i].messages.indices {
                    if let date = chats[i].messages[j].scheduledAt, date <= now {
                        chats[i].messages[j].date = date
                        chats[i].messages[j].scheduledAt = nil
                        if !chats[i].messages[j].outgoing { chats[i].messages[j].read = chats[i].id == self.activeChatId }
                        chats[i].messages[j].version = (chats[i].messages[j].version ?? 0) &+ 1
                    }
                }
            }
        }
    }
    private func scheduleDelivery(retry: Bool = false) {
        // Main-queue timer resumes after suspension; no background execution promise.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.deliveryTimer?.cancel(); self.deliveryTimer = nil
            let chats = self.chats
            guard let next = (chats.flatMap({ $0.messages }).compactMap(\.scheduledAt) + chats.compactMap(\.scheduledPeerBlockAt)).min() else { return }
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + max(retry ? 5 : 0.05, min(60, next.timeIntervalSinceNow)))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                do { try self.deliverScheduledMessages(); self.scheduleDelivery() }
                catch { self.scheduleDelivery(retry: true) }
            }
            self.deliveryTimer = timer
            timer.resume()
        }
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
        guard next.chats.count <= 100, next.chats.allSatisfy({ $0.messages.count <= 5000 && ($0.gifts?.count ?? 0) <= 200 && ($0.publications?.count ?? 0) <= 60 && ($0.scheduledPeerBlockAt?.timeIntervalSince1970.isFinite ?? true) && $0.messages.allSatisfy({ $0.scheduledAt?.timeIntervalSince1970.isFinite ?? true }) }) else { throw CocoaError(.fileWriteOutOfSpace) }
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
        scheduleDelivery()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
    public func cleanup() {
        lock.lock(); defer { lock.unlock() }
        var referenced = Set(document.chats.compactMap(\.avatar))
        referenced.formUnion(reservedFiles)
        referenced.formUnion(document.chats.compactMap(\.wallpaperImage))
        for chat in document.chats {
            referenced.formUnion((chat.publications ?? []).map(\.thumbnail))
            referenced.formUnion(chat.messages.compactMap(\.attachment))
            for message in chat.messages { referenced.formUnion(message.attachments ?? []) }
        }
        for url in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            if url.lastPathComponent != "chats.json", (try? file(url.lastPathComponent)) != nil, !referenced.contains(url.lastPathComponent) { removedFile?(url.lastPathComponent); try? fm.removeItem(at: url) }
        }
    }
}
