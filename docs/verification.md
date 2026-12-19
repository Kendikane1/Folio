# Verification record

## Build 13 · Reader navigation and paste · 16 December 2026

[Selected check output](results/reader-navigation.txt) covers the [paste flow](../App/Library.swift), [equation recognition](../App/MathSource.swift), [page grouping](../App/ImageDocument.swift) and [reader gestures](../Tests/FolioUITests.swift). On an Apple silicon Mac running macOS 26.3 with Xcode 26.6, the offline run passed 163 checks. The separate network run passed 179 checks including the offline cases. Both used the native test sources with a reused compiler module cache. A clean unsigned Release build for generic iOS included the widget, share extension and 12 math fonts. The paired phone reported build 13 after an in-place installation.

To repeat, set `FOLIO_SIMULATOR_UDID` to the ID of an available iPhone simulator. The tests use disposable libraries. The network run needs public web access.

```sh
Tests/check.sh
Tests/check.sh --network
xcodebuild -project Folio.xcodeproj -scheme Folio -configuration Debug \
  -destination "platform=iOS Simulator,id=$FOLIO_SIMULATOR_UDID" \
  -parallel-testing-enabled NO test
```

All seven UI tests passed together on the iPhone 15 Pro simulator with iOS 26.5 before the final equation sizing adjustment. The 150-section navigation test scrolls twice, swipes back, reopens the document and checks that a previously visible heading is on screen. It then repeats the exit gesture on a PDF. The image test caught a stale counter after a vertical swipe. The counter now follows the page at the centre of the viewport. The test checks the counter after a vertical swipe, an edge swipe and an arrow tap, then returns to reading.

**Clipboard.** Native checks pass real item providers to the library, including a repeated value and a cancelled request followed by a new one. These isolate Folio's handling after the system provides the item. For an end-to-end check, copy Markdown on a nearby Mac, paste once in Documents, return to the list and paste again. Verify that **Already saved** offers **Open** and leaves the reader closed. Copy different text and check that a new document opens. Transfer delay and the content supplied by Universal Clipboard still need a paired Mac and iPhone.

**Equations.** A separate Debug simulator probe fed 79 detected expressions from an 81-block Markdown sample to the iPhone renderer at 20 points. One expression failed on the previous build. With circular arrow support all 79 produced images. Two plain Unicode lines stayed as text. This private sample is excluded. The count measures successful layout, without judging every symbol. The native suite includes public cases for circular arrows, subscripted variables, powers, wrapped quotients and code that should stay literal.

The first swipe test after the sizing change failed because the entire sum now fitted on screen. A simulator screenshot confirmed that the final term was visible. The [fixture](../App/SimulatorFixture.swift) now includes a longer binomial expansion to test sideways scrolling separately from fitting the sum. All three math UI tests passed together on the final layout, including the check that only the long equation moved.

**Image documents.** The [public post procedure](#public-photo-post-check) passed 14 checks on an eight-page post, including reopening each image. In a separate offline refresh of a saved copy, all eight original page images matched byte for byte. The revised transcript had 197 blocks and 42 visual details. Spot checks on pages 3–5 showed the table, curve and flowchart as grouped images. Check a saved document with **Refresh formatting**, compare the results with **Show original pages** and confirm that dragging a magnified image pans within the page. Recognition and grouping can still miss labels or reorder columns. No character error rate was measured.

### Opening a long document

The [timing runs](results/reader-navigation.txt) compare build 12 (fcb440c) with build 13 before the final adjustment for wrapping symbol lists and sizing wide equations. The fixture has 150 headings, 150 paragraphs with two small inline equations apiece and a title. It exercises the parsed document cache and lazy reader together. These timings measure work until the reader sets its ready flag in a Debug simulator. They include scheduling, loading and initial layout. They cannot measure finger-to-display latency or predict performance on a physical iPhone.

| Measurement | Build 12 | Build 13 |
| --- | ---: | ---: |
| Median reopen in one process, 5 samples | 362 ms | 58 ms |
| Range of reopen times | 346–371 ms | 43–69 ms |
| Paragraph view construction calls before ready on each reopen | 602 | 14 |
| Median import at process launch, 3 samples | 961 ms | 980 ms |
| Median of 100 scroll steps including sleeps, 3 samples | 1.813 s | 1.814 s |

Reopening took less time in these runs. The import and scroll measurements show no clear timing improvement. Lazy layout moves some work into scrolling and estimates total height. The runs ended at the same offset of 4,000 points with different reported content heights. The navigation test separately checks the resumed passage.

To repeat on an iPhone 15 Pro simulator with iOS 26.5, make disposable copies of fcb440c and this revision. Use the [same simulator fixture](../App/SimulatorFixture.swift) from this revision in both. Run in Debug with `FOLIO_UI_LONG` set to 1 and a new UUID for `FOLIO_UI_RUN` on each launch. Use the same simulator and run one build at a time.

1. For the reopen run, append [ReopenProbe.swift](../Tests/ReopenProbe.swift) to `App/SimulatorFixture.swift` in each copy. In `App/ArticleReader.swift` increment `ReopenProbe.paragraphs` at the beginning of `paragraph(_:)` and call `ReopenProbe.ready(library, id: paper.id)` immediately before setting ready to true. Read `Documents/reopens.txt` from the simulator app container and move it out before the next run. The probe excludes the first import, waits a second before closing and a second before calling `Library.open` for the same ID. It records five reopens per build.
2. For the separate launch runs, start from clean copies and use the [scroll probe](../Tests/ScrollProbe.swift) with the paragraph counter described under [Scrolling](#scrolling). Record `CACurrentMediaTime()` immediately before the fixture calls `db.add` for the long document. At the same ready point record elapsed seconds and paragraph calls, then start `ScrollProbe.run()` in a Task. Repeat three times in new processes per build. Read and remove `Documents/probe` after each run. The timer starts inside app initialisation, so this includes some startup work.

## Build 12 · PDF resume on iPhone · 16 December 2026

In the [resume test](../Tests/FolioUITests.swift), a five-page fixture reached page two and returned to text mode through the widget URL. On build 11, switching back to PDF and reopening advanced the displayed page. The [iPhone sampler](../App/ReadingSession.swift) now converts the top of the visible PDF view into page coordinates. The test retained its page-two assertions.

Run `testReadAndResume` with the following command on an iPhone simulator. On iPhone 15 Pro with iOS 26.5 and Xcode 26.6, the first build 12 run timed out waiting for the text view. An isolated rerun of the same binary passed, including the final page-two check. The unsigned Release build succeeded. A paired iPhone reported build 12 after the signed update. The simulator exercise covers this fixture and mode sequence. It does not establish exact line restoration at every zoom or orientation.

```sh
xcodebuild -project Folio.xcodeproj -scheme Folio -configuration Debug \
  -destination "platform=iOS Simulator,id=$FOLIO_SIMULATOR_UDID" \
  -parallel-testing-enabled NO \
  -only-testing:FolioUITests/FolioUITests/testReadAndResume test
```

## Build 11 · Document refresh and scrolling · 16 December 2026

Use **… → Refresh formatting** on a document or in its reader. [Refresh and replacement](../App/Library.swift) and [page recognition](../App/ImageDocument.swift) are covered by [native checks](../Tests/Checks.swift). On Apple silicon with macOS 26.3, Xcode 26.6 and a reused compiler module cache, `Tests/check.sh` passed 156 checks and `Tests/check.sh --network` passed 172 including arXiv. [Selected output and timings](results/reader-refresh.txt) include a cancelled refresh, byte equality of saved page images, retained progress and quotes, a legacy post and Markdown equation recognition.

The [simulator tests](../Tests/FolioUITests.swift) `testDefinitionRefresh` and `testImageDocument` passed together on iPhone 15 Pro with iOS 26.5. They cover the reader menu, the document list, rename persistence, typeset definitions and original page navigation. Use the Xcode command below for build 10 with these two test names. An early check missed the transient confirmation after the menu closed. The confirmation now lasts three seconds and the Markdown test checks immediately. The unsigned Release build included both extensions and math fonts. The paired iPhone reported build 11 after installation. Timing measurements used the simulator and Mac.

The broader simulator suite also exercised the Files picker, wide equations and PDF resume. A wide-equation swipe failed in one run and passed in isolation. The PDF test repeatedly reopened on a later page after switching modes. The scrolling measurements below concern the document reader.

### Scrolling

The [scroll probe](../Tests/ScrollProbe.swift) drives a UIKit scroll view from the main actor in Debug. It requests 100 changes of 40 points with a 16 ms sleep after each. Lower elapsed time is better. Each run ended at 4,000 points on the same saved eight-page document with 250 blocks, 40 crops and a height of 27,337.33 points. In [three runs per version](results/reader-refresh.txt), the median elapsed time went from 5.28 s to 1.82 s. Calls to construct paragraph views during each loop fell from 20,200 to zero. The footer still updates. The probe measures main actor scheduling and view work including the requested sleeps. It cannot measure displayed frames, touch latency or physical iPhone performance.

To repeat the comparison, use disposable source copies of `fa7940b` and this revision and a dedicated simulator. The probe is excluded from app targets.

1. Append the probe file to `App/SimulatorFixture.swift` in each copy. Immediately before `return db`, open the first saved document with `if let item = db.shelf.documents.first { db.open(item.id) }` and start `Task { await ScrollProbe.run() }`.
2. Add `ScrollProbe.calls += 1` as the first statement of `paragraph(_:)` in `App/ArticleReader.swift`. Build only for the Debug simulator.
3. Set `FOLIO_UI_RUN` to a fresh UUID and `FOLIO_UI_POST` to a public photo post URL for the first launch. Choose a long document exceeding 5,000 points. Remove the URL after import. Keep the same UUID, app identifier and data container across launches and builds. Install updates over the app.
4. Read and move the `Documents/probe` file out of the simulator app container after each run. Check the ending position and height before comparing. The p95 field is the 95th sorted loop interval in seconds. The fixture uses third-party material and is excluded. Different posts, machine load and recognition versions can change the result.

### Repeat sharing

Follow the [public photo post check](#public-photo-post-check). Three additional shares of the same URL now exercise duplicate detection. The [recorded runs](results/reader-refresh.txt) used the same eight-image source, first with the repeat loop copied into `fa7940b`, then with this revision. Median time from handing off the URL to selecting the saved reader went from 16.97 s to 0.015 s. The check polls every 10 ms. The earlier path downloaded the images and repeated recognition. The current path checks the local copy. These numbers exclude initial import and rendering. Network latency affects the earlier path.

## Build 10 · Equations and document structure · 16 December 2026

<img src="math-light.png" width="240" alt="Quadratic formula and Gaussian integral in light mode"> <img src="math-dark.png" width="240" alt="The same equations in dark mode">

These iPhone 15 Pro simulator previews use the [sample Markdown](../App/SimulatorFixture.swift) on iOS 26.5. A visual check covered inline symbols, a fraction, a square root and integral limits in both appearances. An initial layout clipped a long summation. The revised layout measures the equation before centring it. [The swipe test](../Tests/FolioUITests.swift) checks that a wide equation moves horizontally.

On macOS 26.3 with Xcode 26.6 and a reused module cache, the [offline checks](results/math-offline.txt) passed 147 assertions and [the run with live sources](results/math-network.txt) passed 163. The linked files are excerpts. Run `Tests/check.sh` and `Tests/check.sh --network` from the repository root. The macOS suite checks source parsing and preservation. Rendering is exercised on iOS.

To repeat the simulator checks, set `FOLIO_SIMULATOR_UDID` to a simulator identifier from `xcrun simctl list devices available` and run the following.

```sh
xcodebuild -project Folio.xcodeproj -scheme Folio -configuration Debug \
  -destination "platform=iOS Simulator,id=$FOLIO_SIMULATOR_UDID" \
  -parallel-testing-enabled NO \
  -only-testing:FolioUITests/FolioUITests/testMathReader \
  -only-testing:FolioUITests/FolioUITests/testWideEquations \
  -only-testing:FolioUITests/FolioUITests/testImageDocument test
```

All three passed. A clean unsigned Release build using the [resolved dependency](../Folio.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) included the math font, licence and both extensions. The [public post check](#public-photo-post-check) reopened [eight page images with text](results/math-photo-post.txt) and counted 40 regions including charts and formula candidates. The count does not establish recognition accuracy. Confirm numbers and symbols against the page. The paired iPhone reported build 10 after installation. Visual and gesture checks used the simulator.

## Build 9 · Image documents and renaming · 16 December 2026

The [offline suite](../Tests/Checks.swift) generates two labelled images, hands them to the share receiver and reads the stored transcript in order. It checks the page count after PDF export and confirms that archive expiry removes the saved file. Separate fixtures exercise title changes, missing pages and unrelated replies. Run `Tests/check.sh` on macOS for the [138-check offline run](results/image-documents-offline.txt) or `Tests/check.sh --network` for the [154-check run with live sources](results/image-documents-regression.txt). These records are excerpts. Both runs used a persistent compiler module cache on Apple silicon, macOS 26.3 and Xcode 26.6.

### Public photo post check

Choose a public X photo post with clearly legible text on every page. Set `POST_URL` to its HTTPS link and `PAGE_COUNT` to the number of images shown in the post. Run from the repository root.

```sh
Tests/check.sh --photo-post "$POST_URL" "$PAGE_COUNT"
```

If X omits the image list, you can opt in to the same public lookup as the app by placing `--allow-public-lookup` before `--photo-post`. This sends the public post ID to FxTwitter, which also sees your IP address. The default command only contacts X and its media host.

To check a written X Article, paste the original public post URL in **Documents**. If prompted, cancel once and check that no item appeared. Paste again and choose **Allow once**. Check the title, author, heading order, link destinations and image positions against the original. Reopen Folio offline and paste the same URL again. The saved copy should open from Articles without a new prompt or duplicate. The offline suite uses a synthetic article with an emoji before a link, an untrusted media host, a preview with no full text and an archived copy.

[One live run](results/image-documents-live.txt) used an eight-image post with two-column text and charts. The check passes an item provider containing the URL to the share receiver, imports the pending item, reopens the library and decodes each page image. All eight pages contained recognised text. Word counts are whitespace-delimited OCR output. The 21 crops are automatically selected regions and may include ordinary text. No transcription accuracy, chart coverage or numeric fidelity was measured. The source images and transcript are excluded from the repository. This procedure can be repeated with other public posts. Availability and page markup can change.

### iPhone checks

Set `FOLIO_SIMULATOR_UDID` to an installed iPhone simulator identifier. Run these two tests on their own to exercise the older Files picker and the new image reader.

```sh
xcodebuild -project Folio.xcodeproj -scheme Folio -configuration Debug \
  -destination "platform=iOS Simulator,id=$FOLIO_SIMULATOR_UDID" \
  -parallel-testing-enabled NO \
  -only-testing:FolioUITests/FolioUITests/testDocumentPicker \
  -only-testing:FolioUITests/FolioUITests/testImageDocument test
```

Both tests passed on an iPhone 15 Pro simulator with iOS 26.5. The image test changes a title, relaunches, opens the renamed document, views the second original page and returns to reading. An earlier run tapped the menu before it opened. The test now waits for the import overlay to clear and retries the menu if needed. A separate simulator run passed the public link into the paste handler and displayed an eight-page document.

The unsigned Release build from a clean source archive included both extensions. The paired iPhone reported build 8 before installation and build 9 afterwards. This verifies installation. The host app’s share sheet, the Photos selection UI and OCR on physical hardware were not exercised.

## Build 8 · Document import · 13 December 2026

On build 7 the simulator registered a tap on **Choose from Files** but stayed in Documents. Build 8 uses one file picker for the library and Documents. On an iPhone 15 Pro simulator running iOS 26.5, [testDocumentPicker](../Tests/FolioUITests.swift) opened Files from **Choose from Files**, dismissed it, then opened it again from **+** and dismissed it. The test checks for the system Cancel button and verifies that the import control is available again after each dismissal.

To repeat the UI check, set `FOLIO_SIMULATOR_UDID` to the identifier of an iPhone simulator from `xcrun simctl list devices available` and run this from the repository root.

```sh
xcodebuild -project Folio.xcodeproj -scheme Folio -configuration Debug \
  -destination "platform=iOS Simulator,id=$FOLIO_SIMULATOR_UDID" \
  -parallel-testing-enabled NO -only-testing:FolioUITests/FolioUITests/testDocumentPicker test
```

All 127 offline checks passed using the [standard suite](../Tests/check.sh) with a reused compiler module cache. The [new paste checks](results/paste-offline.txt) compare the title, bytes and hash against a file import, verify the title fallback and reject blank or oversized text.

The paired iPhone reported build 7 before installation and build 8 afterwards. These checks did not exercise file selection from a storage provider, taps on the physical phone or Universal Clipboard between devices.

## Build 7 · Documents · 13 December 2026

[Source and tests](https://github.com/Kendikane1/Folio/commit/6170792eb506b09a67e3a007c7863e4340e1c521) add a separate list and inbox for local reading documents. Use the [standard commands](#reproduce-the-checks). Both suites run the same new document fixtures on macOS.

| Check | Observation |
| --- | --- |
| [Offline](results/documents-offline.txt) | 124 of 124 checks passed. |
| [Live sources](results/documents-live.txt) | 140 of 140 checks passed, including the arXiv and web article regressions. |
| Release build | The clean source archive built for iOS and included both extensions. |
| Development install | Signatures, provisioning and App Group membership verified. The paired iPhone reported build 6 before the upgrade and build 7 afterwards. |

The Markdown fixture tests headings, task markers, nesting, links, emphasis, quotes, code and table structure. It compares the saved bytes with the original and checks that a saved highlight and reading position reopen. The shared widget snapshot stays empty in a documents-only library and continues to point to the previous paper when both formats are present. The share test stages a file URL via an item provider, clears the regular inbox and imports the document separately. Other fixtures cover a short HTML report, literal text formats and invalid inputs.

Visual checks used the macOS SwiftUI reader and list at phone width. The tests do not exercise the iPhone file picker, real share sheet, touch controls or every Markdown dialect. For a device check, save the [sample handoff](examples/handoff.md) to Files. Open a paper first, then import the handoff under **… → Documents**. Check the table, mark a passage, reopen offline and tap the widget. The widget should still return to the paper.

## Build 6 · Library item menu · 12 December 2026

The library now offers **Details** and **Archive for 14 days** from the same menu on the current read and list rows. The existing archive confirmation and retention policy still apply. All 99 offline checks passed with the same assertions as [build 5](results/archive-offline.txt). The signed iOS build installed over build 5 and the phone reported build 6. These checks do not exercise the menu taps.

To check manually, tap **…** beside a queued paper, choose **Archive for 14 days** and confirm. Restore it from **… → Archive** and verify it is still queued. Repeat with **More** below the current read and check that restoration preserves the reading position.

## Build 5 · Archive and storage · 12 December 2026

[Source and tests](https://github.com/Kendikane1/Folio/commit/9a4b067e252b8cdba9e9c58d2015cbe344f102c9) add a temporary archive for papers and articles and a way to remove downloaded illustrations from individual articles. Run the [standard commands](#reproduce-the-checks) from that revision.

| Check | Observation |
| --- | --- |
| [Offline fixtures](results/archive-offline.txt) | 99 of 99 checks passed on macOS. |
| [Live inputs](results/archive-live.txt) | 115 of 115 checks passed on macOS. The runs share checks. |
| Release build | A clean source archive built for iOS with both extensions embedded. |
| Upgrade | Verified signatures and device provisioning. An iPhone 15 Pro reported build 4 before the in-place upgrade and build 5 afterwards. |

The [test suite](../Tests/Checks.swift) passes explicit dates to the archive operations. It checks that an item still exists one second before the deadline, that restoration cancels deletion and that a separate PDF expires exactly at 336 hours. It also opens a library with an overdue article and checks the saved file is gone. The tests check the original PDF and an unrelated library item survive cleanup, and that archiving the last active item clears the shared widget snapshot.

The storage fixture compares the reported savings with the change in the article file’s byte count. It checks the saved text, links and caption, restores the marked passage and reading position on reimport, and verifies that a subsequent figure download restores the image. These are logical file sizes. Filesystem allocation and device storage readings can differ.

These checks simulate elapsed time. They do not measure a two-week wait, widget refresh timing or touch interactions on the device. For a manual check, archive a disposable read, confirm it disappears from search, restore it from **… → Archive**, then remove an article’s figures under **… → Storage** and reopen the article offline.

## Build 4 · Figures in reading mode · 12 December 2026

[Source and checks](https://github.com/Kendikane1/Folio/commit/6b1b40b66f10e7f8e342a52eece58fee8456aebb) cover inline figures, a gallery and an enlarged view. The [commands below](#reproduce-the-checks) exercise the import and extraction code on macOS and build the iOS targets.

| Check | Observation |
| --- | --- |
| [Generated inputs](results/figures-offline.txt) | 85 of 85 checks passed. The fixtures include vector artwork in a PDF with a nonzero page origin and an article saved without images. |
| [Live inputs](results/figures-live.txt) | 101 of 101 checks passed. This run includes shared checks from the offline suite. |
| iOS Release | Built from a clean Git archive of the linked source. Both embedded extensions were present. |
| Signed Debug | Verified signatures, provisioning for the paired device and App Group membership for the app, widget and share extension. |

### What the figure checks cover

- **PDF.** The [Attention Is All You Need](https://arxiv.org/abs/1706.03762) download had SHA-256 `bdfaa68d8984f0dc02beaca527b76f207d99b666d31d1da728ee0728182df697` in the layout inspection. Folio found figures 1–5 on pages 3, 4, 13, 14 and 15, and three numbered equations on pages 4, 5 and 7. The live checks verify those page sequences, caption numbering, two wrapped endings and nonblank renders. At phone width in a macOS SwiftUI preview, a repeated panel label initially appeared below the page 14 caption. The revised filter removes repeated labels in the figure area. The preview and regression assertion were checked again.
- **Article.** The [Plato’s Key](https://hazyresearch.stanford.edu/blog/2026-11-25-platos-key) snapshot reopened with a cover image, four distinct static SVG chart panels paired with two captions, and links to four interactive figures. The interactive diagrams depend on page scripts and have no static drawing in the source. The reader retains their descriptions and links to the respective page fragments.
- **Saved copies.** The fixture checks that an old article accepts illustrations without changing its saved position or highlight, and that a changed source text is rejected. An early SVG fixture failed its pixel check once and passed on rerun. The renderer now waits for the corresponding navigation to finish, checks for visible content and retries blank snapshots before falling back. Both recorded runs include the fixture.
- **Scope.** Nonblank pixels alone cannot establish fidelity. Visual inspection covered the five PDF figures, three equations and four static chart panels. These examples do not measure detection accuracy on other layouts. Missing captions, unusual columns, scanned pages, external styling and script-generated art can require the original. The macOS checks do not exercise UIKit gestures.

### Simulator observation

A separate temporary iOS 26.5 simulator harness loaded the inspected PDF and the article HTML, with the remote cover omitted. It exercised the same reader, chart renderer and zoom canvas. The first run ended before chart rendering completed. The second saved three of four panels and missed the first one. After extending the cold start allowance and retrying missed captioned panels, one further run returned four distinct 1,680-pixel-wide snapshots. The first panel was visible in the full-screen viewer. This single successful run does not establish a failure rate.

The simulator also returned the same eight PDF regions. The page 3 preview showed the architecture diagram above its caption. Programmatic changes took the zoom scale from 0.315 to 0.945, set a pan offset of (35, 55) points, then refitted the image at 0.178 on a landscape-sized canvas. The harness was separate from the published test suite. Use the manual steps below to check touch gestures, dismissal and navigation on hardware.

### Check on iPhone

1. Import `1706.03762`, choose **Read as text** and visit pages 3 and 4. Compare the diagrams and first numbered equation to the PDF. Turn figures and captions off separately under **AA**.
2. Open **… → Figures**, choose figure 4 and check page 14. Tap the image, pinch, pan, rotate, double-tap and dismiss. Check that the same passage is still visible.
3. Save the article above or use **Download figures** on an earlier copy. Reopen offline and inspect both pairs of static charts. Reconnect and follow an interactive diagram to its source.

## Build 3 · Articles and collections · 12 December 2026

[Build 3](https://github.com/Kendikane1/Folio/commit/4ad04345a794357032c6b2f18338589f521bc55d) adds offline article snapshots and named collections. The checks cover whether a PDF library can accept a web article, retain both types and return to the article through the same widget link.

| Check | Observation |
| --- | --- |
| [Offline fixtures](results/articles-offline.txt) | 77 of 77 checks passed on macOS |
| [Live imports](results/articles-live.txt) | 84 of 84 checks passed on macOS, including the previous arXiv case and a Hazy Research article |
| iOS Release build | `Tests/ios.sh` succeeded from a clean source archive of the linked revision and verified both embedded extensions. |
| Development build | Verified code signatures, App Group membership and device provisioning on the app and both extensions. |
| Physical upgrade | An iPhone 15 Pro running iOS 26.6 reported build 2 before the USB upgrade and build 3 after it. This verifies installation only. |

The original build 3 included a sample link in the add sheet. The subsequent source revision removes the shortcut. The same article remains a network test input.

Run the [commands below](#reproduce-the-checks) from the repository root. Both runs use temporary libraries. The offline input includes HTML with a relative link, an unsupported link scheme, figure caption, list, code sample and unrelated page elements. The test reopens an index without the optional article fields, groups a PDF and an article together, checks the saved 43% article position and marked passage, and removes the article without removing the PDF.

The network check passes the URL for [Plato’s Key](https://hazyresearch.stanford.edu/blog/2026-11-25-platos-key) through an item provider and the share inbox. It reopens the resulting offline snapshot and checks its title, source, links, reading estimate and minimum counts of five headings and six captions. The post is a live development example. Its markup may change. Passing these assertions does not establish complete extraction or correct mathematical layout on this or other sites.

The tests exercise the share receiver, local storage and widget snapshot logic. They do not automate Safari or place widgets on a physical device. The [Build 2 simulator issue](#simulator-discrepancy) remains open.

## Build 2 · Focus · 12 December 2026

[Build 2](https://github.com/Kendikane1/Folio/commit/ccae3efdcc09d625fdcfbf99b6a6929e809a10b1) adds an optional layout filter to text mode. It starts enabled. The question is whether the reader can omit likely notes and running text while retaining the main passage.

| Check | Observation |
| --- | --- |
| [Generated PDF and layout cases](results/focus-fixture.txt) | 62 of 62 checks passed on macOS |
| [Live import and first-page extraction](results/focus-arxiv.txt) | 65 of 65 checks passed on macOS |
| iPhone installation | The signed update installed over build 1. The device reported version 1.0, build 2 and a running Folio process. |
| Physical Focus switch | On one iPhone, manual taps turned Focus off and back on. |
| Clean build | `Tests/ios.sh` passed from a fresh public clone at [8f02340](https://github.com/Kendikane1/Folio/commit/8f02340bd50fd81b1fa8521c627d56881c87a251), including both extension bundle checks. |
| [Simulator UI test](../Tests/FolioUITests.swift) | Failed on iOS 26.5. The simulated Focus tap left its reported value at 1. |

### Simulator discrepancy

A first run timed out waiting for the next-page control. A repeat opened page two, switched to text mode and opened Appearance. The Focus value did not change after a tap. Diagnostic retries with longer waits, a tap near the trailing edge and a tap on the switch control also failed. The cause remains unresolved. The simulator test stopped before checking relaunch, widget URL resume and the import sheet. The physical switch observation is separate from the automatic checks.

### What Focus checks

The [layout cases](../Tests/Checks.swift) supply line rectangles for a title, byline, abstract, running header, numbered heading, body text, page number and several footnote styles. A sparse page tests the fallback. The live check inspects the first page of arXiv 1706.03762 for a title, abstract heading and closing words. It also checks for the absence of email markers, the margin stamp and a contribution note. The sample was used during development. These checks do not establish accuracy on other publishers, multi-column layouts or scanned pages.

The [filter](../App/ReadingSession.swift) compares line heights, page coordinates and nearby pages. It can misclassify small text, captions and lines that start with numbers. Turn off **AA → Focus** to compare the full extraction and use the PDF to confirm the layout. The [commands below](#reproduce-the-checks) exercise both the shared reading logic and the new checks.

## Build 1 · Resume · 12 December 2026

The main question for this build was whether a reader could close a paper and return to the same passage. The [app source](https://github.com/Kendikane1/Folio/commit/0a6edda5592dfbc9171ac3c099cce37c8ef9d54a) was unchanged when the [PDFKit check](https://github.com/Kendikane1/Folio/commit/cc18f3b7dc54a18eac8a45d3d6bbf7d9be4254ca) was tightened.

| Check | Observation | Scope |
| --- | --- | --- |
| [Generated PDF](results/fixture.txt) | 56 of 56 checks passed | Six-page fixture and temporary library on macOS |
| [Live import](results/arxiv.txt) | 58 of 58 checks passed | One public arXiv paper, including metadata and byte identity on repeat import |
| iPhone build | Release build succeeded with signing disabled | Verified the app bundle contained both extension bundles |
| Device installation | Signed Debug build installed and launched on an iPhone 15 Pro running iOS 26.6 | Verified signatures, device provisioning, shared group entitlements and the app process. First launch required developer trust. |
| [Simulator UI flow](../Tests/FolioUITests.swift) | Inconclusive | The simulator build succeeded. The run was stopped under low disk space before a test result was available. |

The two PDF runs exercise many of the same assertions. The counts describe individual runs. They do not measure reliability across papers or devices.

### What resume checks

[Checks.swift](../Tests/Checks.swift) writes a page-four position at 1.75× the fit scale, saves a highlight and opens a new library instance from disk. It follows the widget URL, attaches a fresh PDFKit view and samples the result. The test requires page four to be current and visible, both coordinates to be within three PDF points and relative zoom to differ by less than 0.02. It separately verifies text mode and its offset, erasing a highlight and preserving the original PDF bytes.

An earlier run checked after a fixed 280 ms and sometimes observed page one despite a saved page-four destination. The revised test allows up to 100 waits of 30 ms for PDFKit to report the target page and then checks the displayed result. This changed the test timing and assertions. It gives no guarantee about restore latency on iPhone.

### Reproduce the checks

The recorded environment used Apple silicon, macOS 26.3, Xcode 26.6 (17F113), Swift 6.3.3 and the iPhoneOS 26.5 SDK. The simulator attempt used iOS 26.5. Run from the repository root in a graphical macOS session.

```sh
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
Tests/check.sh
Tests/check.sh --network
Tests/ios.sh
```

- [check.sh](../Tests/check.sh) compiles native app code with a temporary library. The default input is generated locally. The optional network run downloads [arXiv 1706.03762](https://arxiv.org/abs/1706.03762) and requests citation data. It uses the current unversioned URL, so a changed paper, metadata or network response can change the result. The records retain assertion names, position diagnostics and totals. Example credentials in an invalid URL are redacted.
- [ios.sh](../Tests/ios.sh) performs an unsigned build and checks the embedded extensions. To run the UI flow too, select an installed iPhone simulator from `xcrun simctl list devices available` and run `FOLIO_SIMULATOR_UDID="<simulator ID>" Tests/ios.sh`. The Debug simulator fixture uses a separate temporary library.
- For a signed build, follow the [device instructions](../README.md#personal-iphone). Use the same team and bundle identifiers for upgrades.

### Manual checks still open

- Add both Home Screen sizes and each Lock Screen style. Tap with Folio closed, then finish or remove the current paper and check the next tap. Widget snapshots and URL routing have automated coverage. System placement and refresh timing need on-device observation.
- Share a link from Safari and a PDF from Files, then import each from Folio’s inbox. The automated checks use item providers and the extension activation rule.
- Reopen a saved PDF in airplane mode. Check rotation, large text, two-column extraction, highlight selection and resume after backgrounding on a phone.
