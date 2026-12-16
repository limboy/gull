import AppKit
import CoreText
import Observation

/// What one book sets for itself in the toolbar's reading menu. Typography
/// fields left nil follow the global settings (Gull › Settings); the layout
/// fields (pages, width, chapter scrollbar) belong to books alone and fall
/// back to fixed defaults.
nonisolated struct LayoutOverrides: Codable, Equatable, Sendable {
    var font: String?
    var fallbackFont: String?
    var fontSize: Double?
    var lineHeight: Double?
    var paraSpacing: Double?
    var fullWidth: Bool?
    var paginated: Bool?
    var chapterScrollbar: Bool?

    var isEmpty: Bool { self == LayoutOverrides() }

    /// Whether the book overrides any of the global typography.
    var hasTypography: Bool {
        font != nil || fallbackFont != nil || fontSize != nil || lineHeight != nil || paraSpacing != nil
    }

    mutating func clearTypography() {
        font = nil
        fallbackFont = nil
        fontSize = nil
        lineHeight = nil
        paraSpacing = nil
    }
}

/// The values that shape a book, resolved: global typography, then the book's own.
nonisolated struct BookLayout: Equatable, Sendable {
    var font: String
    var fallbackFont: String
    var fontSize: Double
    var lineHeight: Double
    var paraSpacing: Double
    var fullWidth = false
    var paginated = false
    var chapterScrollbar = true

    func applying(_ overrides: LayoutOverrides?) -> BookLayout {
        guard let overrides else { return self }
        var layout = self
        if let value = overrides.font, ReadingFont(rawValue: value) != nil { layout.font = value }
        if let value = overrides.fallbackFont, value.isEmpty || FontChoice.systemFamily(of: value) != nil {
            layout.fallbackFont = value
        }
        if let value = overrides.fontSize { layout.fontSize = value }
        if let value = overrides.lineHeight { layout.lineHeight = value }
        if let value = overrides.paraSpacing { layout.paraSpacing = value }
        if let value = overrides.fullWidth { layout.fullWidth = value }
        if let value = overrides.paginated { layout.paginated = value }
        if let value = overrides.chapterScrollbar { layout.chapterScrollbar = value }
        return layout
    }
}

/// Each book's own settings, stored as differences from the global settings
/// (and the layout defaults), keyed like highlights (publication identifier,
/// else path). A book with no differences has no entry.
@Observable
final class BookSettingsStore {
    static let shared = BookSettingsStore()

    private(set) var byBook: [String: LayoutOverrides] = [:]
    @ObservationIgnored private lazy var saver = DebouncedSaver { [weak self] in
        guard let self else { return }
        Storage.save(byBook, to: "book-settings.json")
    }

    private init() {
        let stored = Storage.load([String: LayoutOverrides].self, from: "book-settings.json") ?? [:]
        // Drop font overrides left by builds that stored installed families as the default font.
        byBook = stored.compactMapValues { value in
            var value = value
            if let font = value.font, ReadingFont(rawValue: font) == nil { value.font = nil }
            if let fallback = value.fallbackFont, !fallback.isEmpty,
               FontChoice.systemFamily(of: fallback) == nil { value.fallbackFont = nil }
            return value.isEmpty ? nil : value
        }
    }

    func overrides(for key: String) -> LayoutOverrides? { key.isEmpty ? nil : byBook[key] }

    func update(_ key: String, _ change: (inout LayoutOverrides) -> Void) {
        guard !key.isEmpty else { return }
        var value = byBook[key] ?? LayoutOverrides()
        change(&value)
        byBook[key] = value.isEmpty ? nil : value
        saver.schedule()
    }

    func flush() { saver.flush() }
}

/// A book is set in two fonts: a default font (one of the bundled ones,
/// `ReadingFont`) and a fallback font for the characters it lacks, such as
/// Chinese and Japanese. The fallback is an installed family, stored as
/// `system:<family>`, or "" to let WebKit pick (PingFang, Hiragino…).
nonisolated enum FontChoice {
    static let systemPrefix = "system:"
    static let automaticFallback = ""

    static func id(forSystemFamily family: String) -> String { systemPrefix + family }

    static func systemFamily(of id: String) -> String? {
        id.hasPrefix(systemPrefix) ? String(id.dropFirst(systemPrefix.count)) : nil
    }

    static func label(for id: String) -> String {
        ReadingFont(rawValue: id)?.label ?? ReadingFont.charter.label
    }

    /// The CSS `font-family` list. The default font comes first; the fallback
    /// only catches the characters it lacks, ahead of the default's own fallbacks.
    static func cssFamily(font id: String, fallback: String) -> String {
        let font = ReadingFont(rawValue: id) ?? .charter
        guard let family = systemFamily(of: fallback), !family.isEmpty else { return font.cssFamily }
        // The bundled family's list starts with its own name; put the fallback right after it.
        var families = font.cssFamily.components(separatedBy: ", ")
        families.insert(quoted(family), at: min(1, families.count))
        return families.joined(separator: ", ")
    }

    /// A family name as a CSS string. Quotes and backslashes can't appear in a
    /// real family name, so they're dropped rather than escaped.
    static func quoted(_ family: String) -> String {
        let cleaned = family.filter { $0 != "'" && $0 != "\"" && $0 != "\\" && !$0.isNewline && $0 != ";" }
        return "'\(cleaned)'"
    }
}

/// The installed fallback fonts, looked up once.
@MainActor
enum SystemFonts {
    /// Families with Chinese or Japanese glyphs, the characters the bundled fonts lack.
    static let fallbacks: [String] = {
        var families = Set<String>()
        for language in ["zh-Hans", "zh-Hant", "ja"] {
            let attributes = [kCTFontLanguagesAttribute: [language]] as CFDictionary
            let descriptor = CTFontDescriptorCreateWithAttributes(attributes)
            let mandatory = Set([kCTFontLanguagesAttribute]) as CFSet
            guard let matches = CTFontDescriptorCreateMatchingFontDescriptors(descriptor, mandatory) as? [CTFontDescriptor]
            else { continue }
            for match in matches {
                if let family = CTFontDescriptorCopyAttribute(match, kCTFontFamilyNameAttribute) as? String,
                   !family.hasPrefix(".") {
                    families.insert(family)
                }
            }
        }
        return families.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }()

    /// How a fallback choice reads in menus.
    static func fallbackLabel(for id: String) -> String {
        FontChoice.systemFamily(of: id).map(displayName) ?? "Automatic"
    }

    /// A family's name in the user's language ("Songti SC" reads "宋体-简" in Chinese).
    static func displayName(_ family: String) -> String {
        NSFontManager.shared.localizedName(forFamily: family, face: nil)
    }
}
