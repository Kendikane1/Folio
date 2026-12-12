<img align="right" src="docs/library.png" width="238" alt="Folio sample library in a macOS SwiftUI preview, with a paper open at page two">

# Folio

An offline research paper reader for iPhone. Save a PDF, read a few paragraphs and put your phone away. The **Continue reading** widget keeps your paper in sight and opens it where you left off.

Built with SwiftUI, PDFKit and WidgetKit for iOS 17 or later. No account, backend or third-party packages are required to read papers.

[Build and run](#build-and-run) · [Verification record](docs/verification.md) · [Privacy](#privacy)

## Try a paper

1. Tap **+** and paste `1706.03762`, an arXiv link or a direct HTTPS PDF link. You can also choose a PDF in Files. Turn off **Open after saving** to queue it.
2. Pinch to zoom, scroll or tap the page number to jump. Switch to **Read as text** for larger type and a choice of backgrounds. Text mode follows the PDF one page at a time.
3. Select text in the PDF and tap the highlighter. Tap it with no selection to revisit saved passages. Sharing the original PDF leaves your highlights private.
4. Add **Folio → Continue reading** in the Home Screen widget gallery or the Lock Screen editor. Finish a paper from the reader menu to advance to the next unfinished paper.

The widget comes in two Home Screen sizes and three Lock Screen styles. iOS controls refresh timing. A tap resolves the current paper from the library, so a stale card can still open the latest reading position.

<br clear="right">

*The library preview uses sample metadata rendered with SwiftUI on macOS. System controls differ on iPhone.*

### From Safari or Files

Share an arXiv page, direct PDF link or PDF file to **Save to Folio**. In the library, tap **Import shared papers**. Failed items stay in the inbox for retry. For sites that require sign-in, save the PDF to Files first.

### Focus in text mode

Open **AA → Focus** to switch between a quieter page and the original extraction. Focus starts on. It looks for recurring headers, page numbers, margin stamps and footnotes near the bottom of the page. On a title page with a distinct title and abstract, it also skips the author block. The setting applies across papers and persists between launches.

PDFs rarely label footnotes consistently. Focus can miss a note or hide a caption. Turn it off to check the surrounding text, or return to the original PDF for exact layout. The filter leaves the file and highlights untouched.

### Reading limits

Folio accepts unlocked PDFs up to 100 MB each. Text mode uses on-device extraction. Multi-column pages can appear out of order, and equations or figures may be missing. Switch back to PDF for the original layout. Scans without a text layer require the PDF view. There is no OCR.

## Build and run

Use a Mac with full Xcode and an iOS Simulator runtime. See the [tested environment and commands](docs/verification.md).

```sh
git clone https://github.com/Kendikane1/Folio.git
cd Folio
open Folio.xcodeproj
```

Choose the **Folio** scheme and an iPhone simulator, then press **Run**. The simulator uses the default identifiers in [Config/Folio.xcconfig](Config/Folio.xcconfig).

### Personal iPhone

1. Add your Apple Account in Xcode settings. Create an untracked `Config/Local.xcconfig` with a unique reverse-DNS bundle identifier and your development team ID. Replace both example values.

   ```xcconfig
   FOLIO_ID = org.example.myunique.Folio
   DEVELOPMENT_TEAM = YOURTEAMID
   ```

2. Check **Signing & Capabilities** for **Folio**, **FolioWidget** and **SaveToFolio**. Use automatic signing with the same team and App Group on all three. The group is derived as `group.$(FOLIO_ID)`.
3. Connect the unlocked iPhone, accept any pairing prompt and enable [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) if requested. Choose the iPhone as the destination and run. If Xcode cannot reach a paired phone, see [Apple’s USB connection guidance](https://developer.apple.com/documentation/technotes/tn3158-resolving-xcode-15-device-connection-issues).
4. If iOS reports an untrusted developer, go to **Settings → General → VPN & Device Management** and verify your own developer account before trusting the build. Launch Folio once before adding widgets.

### Refresh a personal build

With a [Personal Team](https://developer.apple.com/help/account/basics/about-your-developer-account), provisioning expires after seven days. Re-run from Xcode with the same identifiers to refresh the installation. Deleting the app can erase its library.

## Privacy

Folio stores copies of PDFs, reading positions, metadata and highlights in the app’s local storage. The widget reads a small snapshot from the shared App Group. Pending files and links also pass through that group. Clear unwanted shares, particularly links containing private query parameters. Widget titles can be visible on a locked phone.

Importing an arXiv ID contacts arXiv for the paper and citation. Direct links contact the PDF host. Folio has no analytics or library sync service. Device backups may include app data. Keep separate copies of important PDFs.

## Code map

| Area | Entry points |
| --- | --- |
| Library and import | [Library](App/Library.swift), [models and archive](App/Models.swift), [download and validation](App/Import.swift) |
| Reading | [Reader controls](App/Reader.swift), [PDFKit session and text extraction](App/ReadingSession.swift) |
| Resume and sharing | [Shared data and URLs](Shared/Bridge.swift), [widget](Widget/FolioWidget.swift), [share receiver](Share/Receiver.swift) |
| Tests | [PDF and library checks](Tests/Checks.swift), [simulator flow](Tests/FolioUITests.swift), [results and limitations](docs/verification.md) |
