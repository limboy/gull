import AppKit
import CoreText
import Observation

/// The typography settings one book can override. Each nil field follows the
/// global setting; a book whose overrides exist (even all nil) uses "This
/// Book Only" mode, so later edits from the menu land here.
nonisolated struct LayoutOverrides: Codable, Equatable, Sendable {
    var font: String?
    var cjkFont: String?
    var fontSize: Double?
    var lineHeight: Double?
    var paraSpacing: Double?
    var fullWidth: Bool?
    var paginated: Bool?

    var isEmpty: Bool { self == LayoutOverrides() }
}

/// The values that shape reflowable text, resolved for one book.
nonisolated struct BookLayout: Equatable, Sendable {
    var font: String
    var cjkFont: String
    var fontSize: Double
    var lineHeight: Double
    var paraSpacing: Double
    var fullWidth: Bool
    var paginated: Bool

    func applying(_ overrides: LayoutOverrides?) -> BookLayout {
        guard let overrides else { return self }
        var layout = self
        if let value = overrides.font { layout.font = value }
        if let value = overrides.cjkFont { layout.cjkFont = value }
        if let value = overrides.fontSize { layout.fontSize = value }
        if let value = overrides.lineHeight { layout.lineHeight = value }
        if let value = overrides.paraSpacing { layout.paraSpacing = value }
        if let value = overrides.fullWidth { layout.fullWidth = value }
        if let value = overrides.paginated { layout.paginated = value }
        return layout
    }
}

/// Per-book typography overrides, stored as differences from the global
/// settings and keyed like highlights (publication identifier, else path).
@Observable
final class BookSettingsStore {
    static let shared = BookSettingsStore()

    private(set) var byBook: [String: LayoutOverrides] = [:]
    @ObservationIgnored private lazy var saver = DebouncedSaver { [weak self] in
        guard let self else { return }
        Storage.save(byBook, to: "book-settings.json")
    }

    private init() {
        byBook = Storage.load([String: LayoutOverrides].self, from: "book-settings.json") ?? [:]
    }

    func overrides(for key: String) -> LayoutOverrides? { key.isEmpty ? nil : byBook[key] }

    func isEnabled(for key: String) -> Bool { overrides(for: key) != nil }

    func setEnabled(_ enabled: Bool, for key: String) {
        guard !key.isEmpty, enabled != isEnabled(for: key) else { return }
        byBook[key] = enabled ? LayoutOverrides() : nil
        saver.schedule()
    }

    func update(_ key: String, _ change: (inout LayoutOverrides) -> Void) {
        guard !key.isEmpty, var value = byBook[key] else { return }
        change(&value)
        byBook[key] = value
        saver.schedule()
    }

    func flush() { saver.flush() }
}

/// The fonts a book can be set in: the bundled ones (`ReadingFont`) and any
/// family installed on the Mac, stored as `system:<family>`.
nonisolated enum FontChoice {
    static let systemPrefix = "system:"
    /// The CJK font value meaning "let WebKit pick" (PingFang, Hiragino…).
    static let automaticCJK = ""

    static func id(forSystemFamily family: String) -> String { systemPrefix + family }

    static func systemFamily(of id: String) -> String? {
        id.hasPrefix(systemPrefix) ? String(id.dropFirst(systemPrefix.count)) : nil
    }

    static func label(for id: String) -> String {
        if let font = ReadingFont(rawValue: id) { return font.label }
        return systemFamily(of: id) ?? id
    }

    /// The CSS `font-family` list: the chosen font, then the CJK font (which only
    /// catches the characters the first lacks), then the built-in fallbacks.
    static func cssFamily(font id: String, cjk: String) -> String {
        var families: [String] = []
        let builtIn = ReadingFont(rawValue: id)
        if let family = systemFamily(of: id) { families.append(quoted(family)) }
        if let family = systemFamily(of: cjk) { families.append(quoted(family)) }
        families.append((builtIn ?? .systemSans).cssFamily)
        return families.joined(separator: ", ")
    }

    /// A family name as a CSS string. Quotes and backslashes can't appear in a
    /// real family name, so they're dropped rather than escaped.
    static func quoted(_ family: String) -> String {
        let cleaned = family.filter { $0 != "'" && $0 != "\"" && $0 != "\\" && !$0.isNewline && $0 != ";" }
        return "'\(cleaned)'"
    }
}

/// The installed font families, looked up once.
@MainActor
enum SystemFonts {
    /// Every family a book could be set in, by name. Hidden system families
    /// (their names start with a period) are left out.
    static let all: [String] = NSFontManager.shared.availableFontFamilies
        .filter { !$0.hasPrefix(".") }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

    /// Families with Chinese or Japanese glyphs, for setting CJK text.
    static let cjk: [String] = {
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

    /// A family's name in the user's language ("Songti SC" reads "宋体-简" in Chinese).
    static func displayName(_ family: String) -> String {
        NSFontManager.shared.localizedName(forFamily: family, face: nil)
    }
}
