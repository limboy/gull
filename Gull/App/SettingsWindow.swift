import AppKit
import SwiftUI

/// Gull › Settings: the app's appearance (Auto, Light, Dark), the reading theme
/// used for each, and the typography every book starts from (a book can set
/// its own from the toolbar). There is one of it, and it is never restored at launch.
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable],
            backing: .buffered, defer: true
        )
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.contentViewController = NSHostingController(rootView: SettingsView())
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc func show(_ sender: Any?) {
        guard let window else { return }
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    @Bindable private var settings = ReaderSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            section("Appearance") {
                Picker("Appearance", selection: $settings.appearance) {
                    ForEach(AppearanceMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            section("Light Theme") {
                ThemeRow(themes: ReaderTheme.light, selection: $settings.lightThemeId)
            }
            section("Dark Theme") {
                ThemeRow(themes: ReaderTheme.dark, selection: $settings.darkThemeId)
            }
            section("Typography") {
                TypographySettings(settings: settings)
                Text("Books use these unless you change them for a book in its Reading Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .fixedSize()
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
    }
}

/// The default font, CJK font, size, line height and paragraph spacing.
private struct TypographySettings: View {
    @Bindable var settings: ReaderSettings

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                label("Font:")
                Menu(FontChoice.label(for: settings.font)) {
                    Picker("Font", selection: $settings.font) {
                        ForEach(ReadingFont.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    Divider()
                    Picker("Chinese & Japanese Fonts", selection: $settings.font) {
                        ForEach(SystemFonts.cjk, id: \.self) {
                            Text(SystemFonts.displayName($0)).tag(FontChoice.id(forSystemFamily: $0))
                        }
                    }
                    Picker("All Fonts", selection: $settings.font) {
                        ForEach(SystemFonts.all, id: \.self) { Text($0).tag(FontChoice.id(forSystemFamily: $0)) }
                    }
                }
                .fixedSize()
                .gridColumnAlignment(.leading)
            }
            GridRow {
                label("Chinese & Japanese:")
                Picker("Chinese & Japanese", selection: $settings.cjkFont) {
                    Text("Automatic").tag(FontChoice.automaticCJK)
                    Divider()
                    ForEach(SystemFonts.cjk, id: \.self) {
                        Text(SystemFonts.displayName($0)).tag(FontChoice.id(forSystemFamily: $0))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            GridRow {
                label("Font Size:")
                picker("Font Size", ReaderSettings.fontSizes, $settings.fontSize)
            }
            GridRow {
                label("Line Height:")
                picker("Line Height", ReaderSettings.lineHeights, $settings.lineHeight)
            }
            GridRow {
                label("Paragraphs:")
                picker("Paragraphs", ReaderSettings.paragraphSpacings, $settings.paraSpacing)
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).gridColumnAlignment(.trailing)
    }

    private func picker(_ title: String, _ options: [ReadingOption<Double>], _ selection: Binding<Double>) -> some View {
        Picker(title, selection: selection) {
            ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
        }
        .labelsHidden()
        .fixedSize()
    }
}

/// The six themes for one appearance, as swatches showing their page and text colors.
private struct ThemeRow: View {
    let themes: [ReaderTheme]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 14) {
            ForEach(themes) { theme in
                ThemeSwatch(theme: theme, isSelected: theme.id == selection) { selection = theme.id }
            }
        }
    }
}

private struct ThemeSwatch: View {
    let theme: ReaderTheme
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(hex: theme.background))
                    .frame(width: 68, height: 50)
                    .overlay {
                        Text("Aa")
                            .font(.custom("Charter", size: 20))
                            .foregroundStyle(Color(hex: theme.text))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(isSelected ? Color.accentColor : Color(nsColor: .separatorColor),
                                          lineWidth: isSelected ? 2.5 : 1)
                    }
                Text(theme.name)
                    .font(.caption)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension NSColor {
    /// A color from a `#rrggbb` string, as the reader themes are written.
    convenience init(hex: String) {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                  blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: String) { self.init(nsColor: NSColor(hex: hex)) }
}
