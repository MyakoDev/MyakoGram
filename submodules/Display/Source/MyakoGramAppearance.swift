import Foundation
import UIKit
import CoreText
import ImageIO

public struct MyakoGramImportedFont: Codable, Equatable {
    public let id: String
    public let fileName: String
    public let name: String
    public let postScriptName: String
}

public struct MyakoGramAppearanceSettings: Codable, Equatable {
    public var backgroundFile: String?
    public var backgroundOpacity: Double = 1.0
    public var backgroundDimming: Double = 0.25
    public var backgroundBlur: Double = 0.45
    public var useBackgroundInChats = false
    public var interfaceFont = "system"
    public var messageFont = "system"
    public var fonts: [MyakoGramImportedFont] = []
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case backgroundFile, backgroundOpacity, backgroundDimming, backgroundBlur, useBackgroundInChats
        case interfaceFont, messageFont, fonts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        backgroundFile = try container.decodeIfPresent(String.self, forKey: .backgroundFile)
        backgroundOpacity = try container.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? 1
        // Retained for old saved settings; the background now uses blur, not dimming.
        backgroundDimming = try container.decodeIfPresent(Double.self, forKey: .backgroundDimming) ?? 0.25
        backgroundBlur = try container.decodeIfPresent(Double.self, forKey: .backgroundBlur) ?? 0.45
        useBackgroundInChats = try container.decodeIfPresent(Bool.self, forKey: .useBackgroundInChats) ?? false
        interfaceFont = try container.decodeIfPresent(String.self, forKey: .interfaceFont) ?? "system"
        messageFont = try container.decodeIfPresent(String.self, forKey: .messageFont) ?? "system"
        fonts = try container.decodeIfPresent([MyakoGramImportedFont].self, forKey: .fonts) ?? []
    }

    public var normalized: Self {
        var result = self
        result.backgroundOpacity = backgroundOpacity.isFinite ? min(1, max(0, backgroundOpacity)) : 1
        result.backgroundDimming = backgroundDimming.isFinite ? min(0.85, max(0, backgroundDimming)) : 0.25
        result.backgroundBlur = backgroundBlur.isFinite ? min(1, max(0, backgroundBlur)) : 0.45
        if let file = result.backgroundFile, !Self.validFile(file, extensions: ["jpg"]) { result.backgroundFile = nil }
        if result.backgroundFile == nil { result.useBackgroundInChats = false }
        var seen = Set<String>()
        result.fonts = Array(fonts.filter { font in
            UUID(uuidString: font.id) != nil && Self.validFile(font.fileName, extensions: ["ttf", "otf"]) &&
            (font.fileName as NSString).deletingPathExtension == font.id && !font.postScriptName.isEmpty &&
            font.postScriptName.count <= 256 && !font.name.isEmpty && font.name.count <= 100 && seen.insert(font.id).inserted
        }.prefix(8))
        let choices = Set(["system", "monocraft"] + result.fonts.map { $0.id })
        if !choices.contains(result.interfaceFont) { result.interfaceFont = "system" }
        if !choices.contains(result.messageFont) { result.messageFont = "system" }
        return result
    }

    private static func validFile(_ name: String, extensions: Set<String>) -> Bool {
        let value = name as NSString
        return extensions.contains(value.pathExtension) && UUID(uuidString: value.deletingPathExtension) != nil && value.lastPathComponent == name
    }
}

public enum MyakoGramAppearanceImportError: Error, Equatable { case invalidImage, invalidFont, tooLarge, fontLimit }

// Device-local appearance, shared by Display/SettingsUI/ChatListUI without a
// reverse dependency from Display to TelegramUIPreferences. Defaults are native.
public final class MyakoGramAppearance {
    public static let shared = MyakoGramAppearance()
    public static let updatedNotification = Notification.Name("MyakoGramAppearanceUpdated")
    private static let key = "MyakoGramAppearance.v1"
    private let lock = NSRecursiveLock()
    private var value: MyakoGramAppearanceSettings
    private let fontCache = NSCache<NSString, UIFont>()
    private var attemptedFonts = Set<String>()

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key), data.count <= 65536,
           let settings = try? JSONDecoder().decode(MyakoGramAppearanceSettings.self, from: data) {
            self.value = settings.normalized
        } else { self.value = MyakoGramAppearanceSettings() }
        fontCache.countLimit = 256
    }

    public var settings: MyakoGramAppearanceSettings {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    public func update(_ change: (inout MyakoGramAppearanceSettings) -> Void) {
        lock.lock()
        let previous = value
        change(&value)
        value = value.normalized
        guard value != previous, let data = try? JSONEncoder().encode(value) else { lock.unlock(); return }
        if previous.interfaceFont != value.interfaceFont || previous.messageFont != value.messageFont || previous.fonts != value.fonts { fontCache.removeAllObjects() }
        UserDefaults.standard.set(data, forKey: Self.key)
        lock.unlock()
        if Thread.isMainThread { NotificationCenter.default.post(name: Self.updatedNotification, object: nil) }
        else { DispatchQueue.main.async { NotificationCenter.default.post(name: Self.updatedNotification, object: nil) } }
    }

    private var directory: URL {
        let parent = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return parent.appendingPathComponent("MyakoGramAppearance", isDirectory: true)
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var url = directory
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    public var backgroundURL: URL? { settings.backgroundFile.map { directory.appendingPathComponent($0) } }

    public func resetBackground() {
        let previous = backgroundURL
        update { $0.backgroundFile = nil; $0.backgroundOpacity = 1; $0.backgroundDimming = 0.25; $0.backgroundBlur = 0.45; $0.useBackgroundInChats = false }
        if let previous { try? FileManager.default.removeItem(at: previous) }
    }

    public func importBackground(from url: URL) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw MyakoGramAppearanceImportError.invalidImage }
        guard size <= 50 * 1024 * 1024 else { throw MyakoGramAppearanceImportError.tooLarge }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2048, kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.85) else { throw MyakoGramAppearanceImportError.invalidImage }
        try prepareDirectory()
        let fileName = UUID().uuidString + ".jpg"
        try data.write(to: directory.appendingPathComponent(fileName), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let previous = backgroundURL
        update { $0.backgroundFile = fileName }
        if let previous { try? FileManager.default.removeItem(at: previous) }
    }

    public func importFont(from url: URL) throws -> String {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        guard ["ttf", "otf"].contains(ext) else { throw MyakoGramAppearanceImportError.invalidFont }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw MyakoGramAppearanceImportError.invalidFont }
        guard size <= 5 * 1024 * 1024 else { throw MyakoGramAppearanceImportError.tooLarge }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= 5 * 1024 * 1024 else { throw MyakoGramAppearanceImportError.tooLarge }
        // Accept actual single-font SFNT/OpenType files, not a renamed font
        // collection or an unrelated file selected through a provider.
        let signature = Data(data.prefix(4))
        guard signature == Data([0, 1, 0, 0]) || signature == Data("OTTO".utf8) else { throw MyakoGramAppearanceImportError.invalidFont }
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first,
              let postScript = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String,
              !postScript.isEmpty, postScript.count <= 256 else { throw MyakoGramAppearanceImportError.invalidFont }
        if postScript == "Monocraft" { return "monocraft" }
        if let existing = settings.fonts.first(where: { $0.postScriptName == postScript }) { return existing.id }
        guard settings.fonts.count < 8 else { throw MyakoGramAppearanceImportError.fontLimit }
        let display = (CTFontDescriptorCopyAttribute(first, kCTFontDisplayNameAttribute) as? String) ?? postScript
        let visibleScalars = display.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let visibleName = visibleScalars.prefix(100).map { String($0) }.joined()
        let name = visibleName.isEmpty ? String(postScript.prefix(100)) : visibleName
        let id = UUID().uuidString
        let fileName = id + "." + ext
        try prepareDirectory()
        let destination = directory.appendingPathComponent(fileName)
        try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let registered = CTFontManagerRegisterFontsForURL(destination as CFURL, .process, nil)
        guard registered || UIFont(name: postScript, size: 16) != nil else {
            try? FileManager.default.removeItem(at: destination)
            throw MyakoGramAppearanceImportError.invalidFont
        }
        update { $0.fonts.append(MyakoGramImportedFont(id: id, fileName: fileName, name: name, postScriptName: postScript)) }
        return id
    }

    public func font(choice: String, size: CGFloat, weight: UIFont.Weight = .regular, italic: Bool = false) -> UIFont? {
        guard choice != "system" else { return nil }
        lock.lock(); defer { lock.unlock() }
        let key = "\(choice)/\(size)/\(weight.rawValue)/\(italic)" as NSString
        if let result = fontCache.object(forKey: key) { return result }
        let name: String
        let url: URL?
        if choice == "monocraft" {
            name = "Monocraft"
            url = Bundle.main.url(forResource: "Monocraft", withExtension: "ttf")
        } else if let font = value.fonts.first(where: { $0.id == choice }) {
            name = font.postScriptName
            url = directory.appendingPathComponent(font.fileName)
        } else { return nil }
        if attemptedFonts.insert(choice).inserted, let url { _ = CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
        guard let base = UIFont(name: name, size: size) else { return nil }
        var descriptor = base.fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        if italic, let updated = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitItalic)) { descriptor = updated }
        let result = UIFont(descriptor: descriptor, size: size)
        fontCache.setObject(result, forKey: key)
        return result
    }

    public func interfaceFont(size: CGFloat, weight: UIFont.Weight = .regular, italic: Bool = false) -> UIFont? {
        return font(choice: settings.interfaceFont, size: size, weight: weight, italic: italic)
    }

    public func messageFont(size: CGFloat, weight: UIFont.Weight = .regular, italic: Bool = false) -> UIFont {
        if let font = font(choice: settings.messageFont, size: size, weight: weight, italic: italic) { return font }
        // Match Telegram's original message fonts even when only the interface
        // font is customized. Code/emoji fonts remain separate as before.
        if italic {
            if weight.rawValue >= UIFont.Weight.semibold.rawValue,
               let descriptor = UIFont.systemFont(ofSize: size).fontDescriptor.withSymbolicTraits([.traitBold, .traitItalic]) { return UIFont(descriptor: descriptor, size: size) }
            return UIFont.italicSystemFont(ofSize: size)
        }
        if weight == .bold { return UIFont.boldSystemFont(ofSize: size) }
        return UIFont.systemFont(ofSize: size, weight: weight)
    }
}
