import Foundation

struct LocalDemoMessage: Codable, Equatable {
    var id = UUID()
    var text = ""
    var outgoing = true
    var date = Date()
    var read = true
    var replyTo: UUID?
    var reaction = ""
    var attachment: String?
    var video = false
    var width: Int32 = 640
    var height: Int32 = 480
    var duration: Double = 0
}
struct LocalDemoChat: Codable, Equatable {
    var id = UUID()
    var firstName = ""
    var lastName = ""
    var username = ""
    var displayId = ""
    var bio = ""
    var status = ""
    var avatar: String?
    var messages: [LocalDemoMessage] = []
    var title: String { [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ") }
}

// Standalone files only. No Postbox peer/message records, engine requests or uploads.
final class LocalDemoStore {
    private struct Document: Codable { var version = 1; var chats: [LocalDemoChat] = [] }
    private var document: Document
    private let directory: URL
    private let fm = FileManager.default
    var removedFile: ((String) -> Void)?
    static func resourceNumber(_ token: String) -> Int64 {
        let hex = token.components(separatedBy: ".")[0].replacingOccurrences(of: "-", with: "")
        return Int64(bitPattern: UInt64(hex.prefix(16), radix: 16) ?? 0)
    }
    var chats: [LocalDemoChat] { document.chats }

    init(directory: URL) throws {
        self.directory = directory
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
                  document.chats.allSatisfy({ $0.messages.count <= 5000 && Set($0.messages.map(\.id)).count == $0.messages.count }) else { throw CocoaError(.fileReadCorruptFile) }
        } else { document = Document() }
        cleanup()
    }
    func file(_ token: String) throws -> URL {
        let parts = token.split(separator: ".")
        guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil,
              ["jpg", "png", "mov", "mp4"].contains(String(parts[1])) else { throw CocoaError(.fileReadInvalidFileName) }
        return directory.appendingPathComponent(token)
    }
    func importFile(_ source: URL, ext: String) throws -> String {
        let token = UUID().uuidString + "." + ext
        let target = try file(token)
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 && size <= 200 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        try fm.copyItem(at: source, to: target)
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
        #endif
        return token
    }
    func update(_ change: (inout [LocalDemoChat]) -> Void) throws {
        var next = document
        change(&next.chats)
        guard next.chats.count <= 100, next.chats.allSatisfy({ $0.messages.count <= 5000 }) else { throw CocoaError(.fileWriteOutOfSpace) }
        let data = try JSONEncoder().encode(next)
        guard data.count <= 16 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        #if os(iOS)
        try data.write(to: directory.appendingPathComponent("chats.json"), options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: directory.appendingPathComponent("chats.json"), options: .atomic)
        #endif
        document = next
        cleanup()
    }
    func cleanup() {
        var referenced = Set(document.chats.compactMap(\.avatar))
        for chat in document.chats { referenced.formUnion(chat.messages.compactMap(\.attachment)) }
        for url in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            if url.lastPathComponent != "chats.json", (try? file(url.lastPathComponent)) != nil, !referenced.contains(url.lastPathComponent) { removedFile?(url.lastPathComponent); try? fm.removeItem(at: url) }
        }
    }
}
