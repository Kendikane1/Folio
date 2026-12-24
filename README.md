<img align="right" src="docs/library.png" width="238" alt="Folio sample library in a macOS SwiftUI preview, with a paper open at page two">

# Folio

Read research papers, articles and blog posts offline on iPhone. Keep a reading list across formats and pick up where you left off from the **Continue reading** widget.

Built with SwiftUI, PDFKit and WidgetKit for iOS 17 or later. Reading requires no account or backend. The HTML parser uses the libxml2 library shipped with the Apple SDK.

[Build and run](#build-and-run) · [Verification record](docs/verification.md) · [Privacy](#privacy)

Swipe right from the left edge of a paper, article or document to return to its list. The back button does the same thing. Long documents load paragraphs as you scroll. Folio keeps a small in-memory cache of recently parsed text files so reopening one can skip Markdown parsing.

## Read a handoff or local report

Go to **… → Documents** in the library. Try the [sample Markdown handoff](docs/examples/handoff.md).

- **Copy text from a Mac.** Select the Markdown source in your editor, copy it, then tap **Paste** in Documents. With [Universal Clipboard](https://support.apple.com/en-us/102430), nearby devices on the same Apple Account can share copied text when Wi-Fi, Bluetooth and Handoff are enabled. Folio opens new text as a local Markdown document. The first top-level heading or first nonblank line supplies the title. A paste starting with a formula can appear as **Math notes**.
- **If the clipboard is slow**, tap **Paste** once. When iOS hands Folio the transfer, you can cancel it. If the clipboard still contains a document already in the list, **Already saved** shows its title. Tap **Open** to read that copy or copy the new text again and retry.
- **Keep the original file.** Send it with [AirDrop](https://support.apple.com/guide/mac-help/use-airdrop-to-send-items-to-nearby-devices-mh35868/mac) or save it to iCloud Drive. Tap **+** or **Choose from Files** in Documents and select the file. If Files offers **Save to Folio**, shared documents wait under **Documents → Import shared documents**. This inbox is separate from shared papers and articles.

- Markdown (`.md`, `.markdown`) supports headings, emphasis, HTTPS links, lists, checkboxes, quotes, code blocks and tables. Checkboxes are read-only. Wide tables scroll sideways.
- Plain text (`.txt`) keeps paragraph breaks. JSON, JSONL, YAML, YML and LOG files use monospaced text with their original indentation. Static HTML and HTM reports use text extraction. Scripts, external assets, interactive elements and complex layouts are omitted.
- Use **AA** for type size and theme, hold a passage to highlight it, and use the list button to jump between headings and highlights. Folio remembers your position offline.

To change the title, choose **… → Rename** beside a document. The filename, text, position and highlights stay intact. Papers and articles keep their imported titles.

To update a saved copy, choose **… → Refresh formatting** beside it or inside the reader. Markdown and text already use the current renderer on open. Refresh also recounts the blocks and reading time. For images, it reruns text recognition and rebuilds diagram crops from the saved pages, even offline. This can take a few seconds per page. Leave space for a second copy during the refresh.

The title and reading percentage stay in place. Changes to the layout can move the exact sentence. Folio matches highlights by text on the same page. If recognition changes the wording, the original quote stays in the highlights list and jumps to that page. In text files, unmatched quotes jump to the first block.

Documents have their own search and stay off the main shelf and widgets. They count toward **Storage** and can use the same 14-day **Archive**. Folio copies each file. Later edits in Files require a new import. Opening a file again with identical bytes and the same extension reopens the saved copy. Changed content creates another copy.

Use UTF-8 files up to 512 KB. The reader limits documents to 2,500 blocks and Markdown tables to 500 rows including the header and 32 columns. Embedded images are not fetched. Relative links and local paths remain inactive. Use **Share original** to access the complete file.

## Read a set of images

Open **… → Documents**. A set of pages becomes one offline document.

- **Photos** — tap the photo icon next to **+** and select images in reading order. The selection badges show the page numbers. You can also share a group of images from Photos using **Save to Folio**. In that case Folio uses the order supplied by the sharing app.
- **X** — paste a public post link in Documents or the library’s **+** sheet. For **Save to Folio** shares, tap **Documents → Import shared documents**. Photo sets stay in Documents. Written X Articles open in Articles, with headings, links and available images. Use the original post link with `/status/` in the URL. Standalone `/i/article/` links are unsupported. A repeat import of the post ID reuses the saved copy, including one still in the Archive. If the source is unavailable, paste the article text or select the saved photos in order.
- **Reading** — tap a page heading or the page icon to check the original layout. Scroll vertically, swipe sideways or use the arrows to turn pages. An edge swipe here stays in the originals. Pinch or double-tap to zoom, drag to pan and zoom back out to resume paging. Tap **Reading** to return to the text. Hold a paragraph for highlighting. Choose **Share pages as PDF** to export the page images.

Folio uses Apple Vision on device. iOS 26 and later use document recognition with a line recognition fallback. Older versions use line recognition. Detected tables and dense groups of labels may appear as zoomable crops. Folio reads clear two-column pages down the left column first. For older imports, use **… → Refresh formatting** to rebuild the transcript and crops from the saved images. Recognition can miss text, mix columns or misread numbers. Check the page image for exact wording, diagrams and tables. Even a page with no recognised text remains available.

Choose up to 20 images, 24 MB each and 100 MB total. Folio stores resized JPEG copies up to 3,000 pixels on the longest side. The encoded page images are limited to 48 MB per document and the transcript to 4,000 blocks. The PDF export uses those copies and omits the transcript and highlights.

## Read equations

Folio typesets LaTeX in reading mode on iPhone. Try pasting the following into **Documents**.

```md
If \(a \ne 0\), the roots of $ax^2 + bx + c = 0$ are

\[
x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}.
\]
```

Use `$…$` or `\(…\)` for inline math and `$$…$$` or `\[…\]` for display math. Short lists of spaced symbols can wrap onto another line. The reader scales equations with a small overflow to fit. Swipe across a very wide equation to see the rest. The reader supports common fractions, scripts, radicals, sums, integrals, matrices and aligned expressions. In Markdown, use a `math`, `latex` or `tex` fence for an equation. Folio also recognises short indexed variables such as `x_A`, and some groups of definitions with powers, differences and bracketed fractions in unlabelled or plain text fences. Inline code and fences labelled with programming languages stay literal. Unsupported expressions can fall back to their source. Folio does not run a TeX engine or execute page scripts.

The [iPhone renderer](App/MathText.swift) uses [SwiftMath 1.8.0](https://github.com/mgriebling/SwiftMath/tree/1.8.0) under its [MIT licence](App/SwiftMathLicense.txt). Xcode downloads the pinned package on first build. The fonts ship with the app and equation rendering works offline.

PDF text mode can typeset literal LaTeX when the source survives extraction. A printed equation often has no TeX source. For new image documents Folio keeps likely equation groups as zoomable crops. Existing scans retain their saved text and gain heading and bullet formatting. Web imports can recover TeX from annotated MathML, KaTeX and math/tex elements. Old web snapshots cannot recover markup discarded at import.

## Read an article

Tap **+**, paste an HTTPS article URL and choose **Save link**. Folio saves readable text and supported illustrations on your device for offline reading.

- Hold a paragraph to highlight it. Use the list button to jump to a heading or highlight.
- Tap **AA** for text size, background, figures and captions. **Open original** takes you to the live page.
- Article widgets track percentage read. The time estimate assumes 220 words per minute.

## Read with figures

In a paper, choose **Read as text**. Articles open in reading mode automatically.

- Tap a diagram to enlarge it. Pinch or double-tap to zoom, then drag to pan. Rotate for more room. Tap **×** or swipe down when zoomed out to return to the passage.
- Choose **… → Figures** for a thumbnail list. Tap a row to jump to its page or article passage. The viewer also links back to the PDF page or website.
- **AA → Show figures** and **Show captions** work independently. Numbered display equations that Folio recognizes stay with the prose.
- For articles saved before figure support, use **… → Download figures** once while online. Folio checks that the text still matches before adding artwork to the saved copy. An interactive diagram with no static image can open at the source.

## Set a read aside

Tap **…** beside a library item or **More** beneath the current read. Choose **Archive for 14 days** and confirm. You can also archive from **Details** or the reader’s **…** menu. Archived papers and articles disappear from library views, search, highlights, collections and the widget. Open **… → Archive** in the library to see the deletion date, restore an item or delete it early. Restoring keeps its position, status, highlights and collections. Importing the same item before expiry also restores it.

After 14 days (336 hours), Folio permanently deletes the saved copy and its highlights. It checks at launch, when returning to the foreground, every minute while active and before storing imports. If the app is closed, removal waits until it runs again. The source file in Files is untouched.

## Manage storage

Open **… → Storage** in the library for a breakdown of saved files, largest first. The total includes archived copies and excludes the app, library index and pending imports. File sizes are logical byte counts, so they can differ from the space iOS reports.

Use **Remove figures** to clear a single article’s downloaded artwork while keeping its text, captions, links and highlights. The displayed savings compare the saved file with a copy encoded without the images. **Download figures** in the article can retrieve them again if the source is available and the text still matches. PDF diagrams are part of the PDF.

## Organize your library

**All**, **Papers** and **Articles** filter the shelf. Choose **Details** from the item’s menu to create a collection. Select the same name on other items to group them, including papers and articles together. An item can appear in more than one collection.

Tap a checked name to remove that membership. Empty collections disappear automatically. The widget follows the last active item across the entire library, independent of the current filter.

## Try a paper

1. Tap **+** and paste `1706.03762`, an arXiv link or a direct HTTPS PDF link. You can also choose a PDF in Files. Turn off **Open after saving** to queue it.
2. Pinch to zoom, scroll or tap the page number to jump. Switch to **Read as text** for larger type and a choice of backgrounds. Text mode follows the PDF one page at a time.
3. Select text in the PDF and tap the highlighter. Tap it with no selection to revisit saved passages. Sharing the original PDF leaves your highlights private.
4. Add **Folio → Continue reading** in the Home Screen widget gallery or the Lock Screen editor. Finish a paper from the reader menu to advance to the next unfinished paper.

The optional **Research picks** widget shows up to three recent results from Discover. Open Discover or pull to refresh to update it. The widget reads a separate local snapshot and never contacts a provider. Tapping a pick brings it to the top of Discover when it’s still in the snapshot. Changing or forgetting the connected key clears that snapshot.

The Continue reading widget comes in two Home Screen sizes and three Lock Screen styles. iOS controls refresh timing. A tap resolves the current paper from the library, so a stale card can still open the latest reading position.

<br clear="right">

*The library preview uses sample metadata rendered with SwiftUI on macOS. System controls differ on iPhone.*

### From Safari or Files

Share an article, arXiv page, direct PDF link or PDF file to **Save to Folio**. In the library, tap **Import shared items**. Failed items stay in the inbox for retry. For sites that require sign-in, save the PDF to Files first.

### Focus in PDF text mode

Open **AA → Focus** to switch between a quieter page and the original extraction. Focus starts on. It looks for recurring headers, page numbers, margin stamps and footnotes near the bottom of the page. On a title page with a distinct title and abstract, it also skips the author block. The setting applies across papers and persists between launches.

PDFs rarely label footnotes consistently. Focus can miss a note or hide a caption. Turn it off to check the surrounding text, or return to the original PDF for exact layout. The filter leaves the file and highlights untouched.

### Reading limits

The article reader works best with public HTML pages containing the article in the initial response. It keeps headings, paragraphs, lists, quotations, code, figure captions and supported HTTPS links. It fetches supported images from the same HTTPS origin and renders a subset of static SVG. The renderer rebuilds allowed shapes and text in an isolated, nonpersistent WebKit view with JavaScript disabled. It never loads the original HTML into that view. Images on separate CDN domains, external styles, animation and video playback require the original site. Each import considers up to 40 image candidates, with a 5 MB limit per download, 12 MB of encoded artwork and a time budget for starting requests. Pages requiring JavaScript or a login, complex tables and mathematical notation may import incompletely. For those pages, use the original site or import a PDF. HTML input is limited to 8 MB. Reimporting the same final URL, ignoring its fragment, keeps the first saved snapshot and your position.

Folio accepts unlocked PDFs up to 100 MB each. Text mode uses on-device extraction. Folio looks for numbered captions below figures, trims nearby whitespace and renders the corresponding region directly from the original PDF. It can also render isolated numbered equations containing an equals sign. Multi-column pages can appear out of order, and equations or figures may be missing. Switch back to PDF for the original layout. Scans without a text layer require the PDF view. Image recognition applies only to images imported into Documents.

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

## Discover and alphaXiv

Tap the compass on the shelf to browse up to 15 papers at a time. Trending comes from Hugging Face Daily Papers. Search uses arXiv. The list is cached in memory for 20 minutes. Pull to refresh. Tap a title to preview the abstract or **Save** to queue its PDF.

To connect an optional personal key, open **… → alphaXiv Account**. Create the key under **Settings → MCP/API** on alphaXiv and use **Test & Save** in Folio. Connected readers get Hot, For You and alphaXiv search. **Forget alphaXiv key** clears the local credential and cached feeds. Revoke a key on alphaXiv if needed.

Share or paste an alphaXiv paper link to save the corresponding arXiv PDF. In an arXiv reader, **… → Download Overview** requests a Markdown companion for that paper. The **PDF · Text · Overview** switch appears once the overview is saved. **Remove Overview** keeps the PDF, position and highlights. Overviews may describe a different revision of a paper. Check claims against the original PDF. **Export reading notes** shares Markdown. **Copy quote & ask on alphaXiv** copies the passage and opens the paper page. You decide whether to paste the quote there.

## Privacy

Discovery requests go directly to the selected provider. Search sends the query, and **Related to a paper** sends the title you choose. Connected search falls back to arXiv if alphaXiv fails or returns no readable results. When a feed only supplies IDs, Folio sends up to 15 public paper IDs to arXiv in one request for titles and abstracts. An empty Hot feed falls back to HF Daily. These fallbacks are labeled and leave the widget unchanged. Folio keeps the key in this device’s iOS Keychain and sends it only to the alphaXiv API. Downloading an overview sends the paper ID to the public Markdown endpoint and can use the connected API if no readable overview is available. Saved overviews are local. Opening a saved paper and changing reading modes work offline.

Folio stores imported document files and filenames, PDF copies, extracted article text and illustrations, source URLs and links, reading positions, metadata and highlights in the app’s local storage. Continue reading and Research picks read separate snapshots from the shared App Group. The picks snapshot contains titles, author names, sources and arXiv IDs for up to three papers from Trending, Hot or For You. Searches and empty feeds leave it unchanged. Pending files and links also pass through that group. Clear unwanted shares, particularly links containing private query parameters. Widget titles can be visible on a locked phone.

Selected photos and recognised text stay in the local document. Importing an X status URL contacts x.com and can request images from pbs.twimg.com. Folio strips tracking parameters and stores the canonical post link. When X omits the post content, Folio can request the public article or photo list from api.fxtwitter.com. This independent service sees the numeric post ID and your IP address. The lookup requires permission. Choose **Allow once** or **Allow for public posts**. To reset the choice, use **… → Forget FxTwitter permission** in the main library. No X account is needed. Reading saved posts and reopening duplicates work offline.

Importing an arXiv ID contacts arXiv for the paper and citation. Other links contact the hosting site and may redirect. Saving an article or choosing **Download figures** may request images from that site. Reading the saved copy requires no image requests. Saved URLs can include sensitive query parameters. Check them before sharing. Folio has no analytics or library sync service. Device backups may include app data. Keep separate copies of important PDFs.

## Code map

| Area | Entry points |
| --- | --- |
| Library and import | [Library](App/Library.swift), [models and archive](App/Models.swift), [download and validation](App/Import.swift) |
| Mathematics | [LaTeX recognition](App/MathSource.swift), [native layout](App/MathText.swift) |
| Documents | [Library and layout](App/Documents.swift), [Markdown and text parsing](App/DocumentText.swift) |
| Image documents | [Page recognition](App/ImageDocument.swift), [originals and export](App/ImageReader.swift), [public post import](App/PhotoPost.swift) |
| Articles and collections | [HTML parser](App/Article.swift), [article reader](App/ArticleReader.swift), [collection membership and filters](App/Collections.swift) |
| Archive and storage | [Management screens and file measurements](App/Management.swift), [expiry and restoration](App/Library.swift) |
| Figures | [Article artwork](App/ArticleArt.swift), [PDF regions](App/PageArt.swift), [gallery and viewer](App/Figures.swift) |
| Reading | [Reader controls](App/Reader.swift), [PDFKit session and text extraction](App/ReadingSession.swift) |
| Resume and sharing | [Shared data and URLs](Shared/Bridge.swift), [widget](Widget/FolioWidget.swift), [share receiver](Share/Receiver.swift) |
| Tests | [PDF and library checks](Tests/Checks.swift), [simulator flow](Tests/FolioUITests.swift), [results and limitations](docs/verification.md) |
