# Gull

A native macOS e-book reader, in Swift with AppKit and SwiftUI. Requires **macOS 26** on Apple Silicon.

![](assets/s1.jpg)

It reads DRM-free EPUB, MOBI / AZW3 / AZW / PRC (Kindle KF8 and legacy Mobipocket), and PDF, with the same features as the Electron app: library folders from disk (live-updated), pinned and finished books, cover thumbnails, table of contents, the segmented chapter scrollbar, in-book search, persistent highlights, footnote popovers, reading-style controls (font, size, line height, paragraph spacing, full width), a paginated two-page spread as an alternative to scrolling, PDF zoom, standalone book windows from Finder, and light/dark appearance.

## Install

1. Download **Gull-x.y.z.dmg** from the [latest release](https://github.com/limboy/gull/releases/latest).
2. Open it and drag **Gull** to **Applications**.
3. Open Gull, then add a folder of books with the sidebar's **Add book folder** button (or drag one from Finder onto the sidebar). Single books open with **File › Open…** (⌘O) or Finder's **Open With**.

Gull is signed and notarized, so macOS opens it without warnings. It updates itself from then on; **Gull › Check for updates…** checks right away.

Gull doesn't remove or bypass DRM; protected books won't open.

## Reading activity

Click the chart button in the toolbar or choose **View › Reading activity** (⌥⌘5). Explore 7, 30 or 90 days at a time. Switch between reading time, highlights and bookmarks to see daily totals, time of day and day of week. Select a book below the charts to focus on it. The daily average includes days without reading.

Gull estimates reading time from the active reader window. Timing pauses when the window loses focus, the display sleeps or there has been no interaction for five minutes. After sleep, a user switch or an idle period, timing resumes on the first scroll, click or key press in the reader. Book titles, identifiers and time intervals stay on this Mac in `~/Library/Application Support/me.limboy.gull/reading-history.json`. Timing starts with this feature. Earlier highlights and bookmarks appear by creation date while they remain saved.

## Build

```bash
xcodegen generate            # project.yml → Gull.xcodeproj
xcodebuild -scheme Gull build
xcodebuild -scheme Gull test
```

## Releases and auto-update

Gull updates itself with [Sparkle](https://sparkle-project.org). Release builds check at launch and every 6 hours, download in the background, and install on quit; once an update is ready, a **Restart to update** button appears in the toolbar. **Gull › Check for updates…** checks on demand (Debug builds only check from the menu). The feed is the `appcast.xml` attached to the latest [GitHub release](https://github.com/limboy/gull/releases/latest).

```bash
scripts/release.sh 3.0.0 notes.md
```

This sets the version, commits it, tags `v3.0.0` (with the notes as its message) and pushes. The Release workflow (`.github/workflows/release.yml`) then builds the app, signs it with the Developer ID, notarizes it, signs the zip for Sparkle, builds a signed and notarized DMG, writes `appcast.xml`, and publishes the GitHub release with all three. Without a notes file, the notes are the commit subjects since the last tag.

The workflow needs these repository secrets: `CSC_LINK` (the Developer ID Application certificate as a base64 `.p12`), `CSC_KEY_PASSWORD` (if the `.p12` has one), `APPLE_API_KEY` (an App Store Connect API key's `.p8` contents), `APPLE_API_KEY_ID`, `APPLE_API_ISSUER`, and `SPARKLE_PRIVATE_KEY` (from `generate_keys -x`; the same key as Magpie, whose public half is `SUPublicEDKey` in `Gull/Info.plist`).

`LOCAL=1 scripts/release.sh …` builds and publishes from your Mac instead, signing updates with the Sparkle key in your Keychain; set `DEVELOPER_ID` and the `APPLE_API_*` variables to sign and notarize too. `scripts/build-release.sh` alone builds into `dist/` without touching git or GitHub. It builds the committed `Gull.xcodeproj`, so run `xcodegen generate` after editing `project.yml`.

## Architecture

| Area | Electron | Native |
| --- | --- | --- |
| Shell / windows / menus | Electron main process | `App/AppDelegate.swift`, `App/MainMenu.swift` (AppKit lifecycle, `NSHostingController` windows) |
| Library, inspector, settings, popups | React + DOM runtime | SwiftUI (`Views/`), `@Observable` stores (`Model/`) |
| ZIP | `adm-zip` | `Parsing/ZipArchive.swift` (Compression framework) |
| EPUB parse + sanitize | `cheerio` | `Parsing/EPUBParser.swift`, `Parsing/ContentSanitizer.swift` (`XMLDocument`) |
| MOBI / KF8 | `@lingo-reader/mobi-parser` | `Parsing/MOBIParser.swift` (PalmDOC, HUFF/CDIC, INDX, skeleton/fragments) |
| Reflowable rendering | Chromium renderer | `WKWebView` + `Resources/Web/reader.js`, served by the `gull://` scheme handler with a strict CSP and no network |
| PDF | pdf.js + worker + wasm | PDFKit (`Reader/PDFReaderController.swift`) |
| Covers | `nativeImage` + renderer pdf.js | `Model/CoverService.swift` (ImageIO, PDFKit), disk-cached |
| Folder watching | `fs.watch` | FSEvents (`Model/FolderScanner.swift`) |
| Persistence | `settings.json` + localStorage | `UserDefaults` + JSON in `~/Library/Application Support/me.limboy.gull` |

Book markup reaches the web view only after sanitizing (no scripts, handlers, remote URLs, or book typography), images are served from the open book by an unguessable per-load token, and every navigation besides the reader shell is cancelled.

## License

Gull is licensed under the [MIT License](LICENSE).
Copyright © 2026 Limboy.

Gull uses [Sparkle](https://sparkle-project.org) (MIT) for software updates, and bundles the Charter, Inter, Open Sans and Geist Mono typefaces under their own licenses.
