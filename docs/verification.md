# Verification record

## 12 December 2026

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
