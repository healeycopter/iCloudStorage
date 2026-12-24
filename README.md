# iCloud Space Finder

A lightweight, native macOS SwiftUI utility that scans your local iCloud Drive folder (`~/Library/Mobile Documents/`) to find the largest files and macOS package bundles — **without downloading cloud-only ("evicted") files**.

> Project spec: [`icloud-storage-spec.md`](icloud-storage-spec.md)

## Features

- **Metadata-only scanning** — reads `URLResourceValues` only; never opens, reads, hashes, or previews file contents, so cloud-only placeholders are never materialized.
- **Accurate logical sizes** — uses `.fileSizeKey` (the real iCloud size) rather than `.totalFileAllocatedSizeKey` (which is ~0–4 KB for cloud-only placeholders).
- **Storage classification** — maps `.ubiquitousItemDownloadingStatusKey` to **Local** (`current`), **Cloud-only** (`notDownloaded`), or **Partial** (`downloaded` / unknown).
- **Package-aware** — macOS packages (`.pages`, `.key`, `.numbers`, `.rtfd`, `.logicx`, …) are reported as a single logical item whose size is the sum of all descendant files (hidden ones included).
- **Off-main-thread & cancellable** — an `actor`-isolated scanner runs via Swift Concurrency, checks `Task.isCancelled` throughout, and throttles UI progress updates to every 100 entries or 100 ms.
- **Resilient** — unreadable subdirectories are skipped via the enumerator error handler; partial failures don't abort the scan.
- **Scan targets** — default `~/Library/Mobile Documents/com~apple~CloudDocs/`, or toggle **Include App Containers** to scan all of `~/Library/Mobile Documents/` (Pages, Keynote, Obsidian, third-party containers).
- **Synced Desktop & Documents** — when iCloud's "Desktop & Documents Folders" feature is on, macOS exposes `~/Desktop` and `~/Documents` inside `com~apple~CloudDocs` as symlinks (and `FileManager`'s enumerator does not report them). The scanner detects these two symlinks explicitly and scans those folders, so their files appear as `Desktop/…` and `Documents/…`. Every other symlink is skipped.
- **Results table** (`SwiftUI.Table`) — sortable **Name** (file/package icon), **Location** (relative folder path), **Size** (default: descending), **Status** (pill badge), **Modified**; search by file name or relative path; status filter **All / Cloud-only / Local**.
- **Summary strip** — total logical size, item count, and Local / Cloud-only / Partial breakdown, plus scan duration and skipped-entry count.
- **Row actions** (context menu + double-click):
  - **Reveal in Finder**
  - **Copy Path** (full POSIX path)
  - **Move to Trash…** — confirmation alert warns that deleting from iCloud Drive removes the item across all synced devices.
- **Permissions handling** — if scanning is denied (`NSFileReadNoPermissionError` / `EACCES`) or returns no items, an empty-state prompt offers:
  - **Open Full Disk Access…** → `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`
  - **Choose Folder…** → `NSOpenPanel` starting at iCloud Drive (fallback when Full Disk Access isn't an option).

## Requirements

- macOS 14.0+ (Sonoma or newer), Apple Silicon native (arm64)
- Swift 5.9+ toolchain — either Xcode 15+ **or** the Command Line Tools alone (verified with CLT-only Swift 6.3 on macOS 26.7)
- No third-party dependencies

## Build & Run

### Local `.app` bundle (no Xcode required)

```bash
./scripts/build-app.sh            # release build -> build/iCloudSpaceFinder.app (ad-hoc signed)
open build/iCloudSpaceFinder.app
```

`build-app.sh` compiles the Swift package, assembles `build/iCloudSpaceFinder.app` with an `Info.plist` (`com.healeycopter.iCloudSpaceFinder`, minimum macOS 14.0), strips extended attributes, and ad-hoc signs it. **No App Sandbox entitlement** is included, so the app can read `~/Library/Mobile Documents/` once Full Disk Access is granted.

### SwiftPM / Xcode

```bash
swift run                         # compiles and launches the executable directly
```

Or open `Package.swift` in Xcode and run the **iCloudSpaceFinder** scheme. If you set up your own Xcode target, leave **App Sandbox** disabled.

### Tests

```bash
./scripts/test.sh                 # 16 Swift Testing tests (scanner + view model)
```

`scripts/test.sh` wraps `swift test` and adds the framework/rpath flags the Command Line Tools–only toolchain needs to load the bundled `Testing.framework`; on a full Xcode toolchain it simply runs `swift test`.

## Permissions (Full Disk Access)

macOS protects `~/Library/Mobile Documents/` with TCC. For the app to enumerate iCloud Drive directly:

1. Build the app (`./scripts/build-app.sh`).
2. Open **System Settings → Privacy & Security → Full Disk Access** (the app's empty-state prompt has an **Open Full Disk Access…** button).
3. Enable **iCloudSpaceFinder** (or `build/iCloudSpaceFinder.app`), then start/restart the app and press **Rescan** (⌘R).

Notes:
- Because the app is ad-hoc signed, each rebuild produces a new code identity; macOS may require re-enabling Full Disk Access after a rebuild.
- If you'd rather not grant Full Disk Access, use **Choose Folder…** to pick a folder; `NSOpenPanel` (Powerbox) grants access to that folder for the session.
- Granting Full Disk Access to a terminal and running `swift run` from it also works for development.
- The scanner deliberately never falls back to opening files or triggering iCloud downloads; it only lists directories and reads resource values.

## How the scan stays download-free

| Guarantee | Implementation |
| --- | --- |
| Metadata only | `FileManager.default.enumerator(at:includingPropertiesForKeys:options:errorHandler:)` with `[.fileSizeKey, .isDirectoryKey, .isPackageKey, .isRegularFileKey, .isSymbolicLinkKey, .ubiquitousItemDownloadingStatusKey, .contentModificationDateKey]` |
| No content access | No `Data(contentsOf:)`, `FileHandle`, `NSImage(contentsOf:)`, QuickLook, hashing, or previews anywhere in the app target |
| Logical size | `.fileSizeKey` only (`fileSize`), never `.totalFileAllocatedSizeKey` |
| Packages | On `isPackageKey == true`: `enumerator.skipDescendants()` on the outer enumerator; a nested enumerator sums `.fileSizeKey` of every regular descendant file (hidden included) and aggregates descendant storage statuses |
| Symlinks | Not followed, with one deliberate exception: the iCloud Drive `Desktop` and `Documents` symlinks at the `com~apple~CloudDocs` root that resolve to `~/Desktop` / `~/Documents` are walked as synced folders (`Desktop/…`, `Documents/…`). All other symlinks are skipped |
| Hidden files | Skipped at the scan root via `.skipsHiddenFiles` (hidden descendants of packages still count toward the package size) |
| Unreadable subdirectories | Enumerator `errorHandler` increments a skipped counter and returns `true` to continue |
| Root permission errors | Root preflight (`contentsOfDirectory`) maps `NSFileReadNoPermissionError` / `EACCES` / `EPERM` to `ScanError.permissionDenied`, surfaced as the Full Disk Access prompt |
| Cancellation | `Task.isCancelled` checked on every entry and inside package enumeration; `ScannerViewModel.cancelScan()` cancels the task and invalidates the run ID |
| Progress throttling | Callback fired at most every 100 inspected entries or 100 ms (`ScanProgress`) |

### Storage status mapping

| `ubiquitousItemDownloadingStatus` | `StorageStatus` | Badge |
| --- | --- | --- |
| `.current` | `.local` | **Local** (green) |
| `.notDownloaded` | `.cloudOnly` | **Cloud-only** (blue) |
| `.downloaded` | `.partial` | **Partial** (orange) |
| missing / unknown | `.partial` | **Partial** (orange) |

- A package's status is derived by aggregating its descendant files: all local → Local, all cloud-only → Cloud-only, mixed → Partial; an empty package falls back to its own directory status.
- Items without iCloud ubiquity metadata (e.g. non-ubiquitous files when scanning app containers) are classified as **Partial**, per the spec's "downloaded or unknown" rule. The **Local** filter therefore shows everything that is not purely cloud-only (Local + Partial); the **Cloud-only** filter shows only `.cloudOnly`.

## Project Structure

```text
.
├── Package.swift                         # SwiftPM manifest (executable + Swift Testing target)
├── icloud-storage-spec.md                # Project spec
├── scripts/
│   ├── build-app.sh                      # Builds build/iCloudSpaceFinder.app (ad-hoc signed)
│   └── test.sh                           # Runs the test suite with CLT-compatible Testing flags
├── iCloudSpaceFinder/
│   ├── iCloudSpaceFinderApp.swift        # App entry point, WindowGroup sizing (1120×700, min 900×560)
│   ├── Models/
│   │   └── ScannedItem.swift             # ScannedItem, StorageStatus, formatting helpers
│   ├── Services/
│   │   └── iCloudScanner.swift           # Actor scanner: metadata-only walk, package summing, cancellation, progress
│   ├── ViewModels/
│   │   └── ScannerViewModel.swift        # @Observable state: scan lifecycle, filtering/sorting, trash, folder picker
│   └── Views/
│       ├── ContentView.swift             # Control bar, summary strip, table, welcome/scanning/permission/no-results states
│       └── StatusBadge.swift             # Pill badge for Local / Partial / Cloud-only
└── Tests/
    └── iCloudSpaceFinderTests/
        ├── iCloudScannerTests.swift      # Scanner behaviour on temporary folders
        └── ScannerViewModelTests.swift   # Filtering, sorting, summary logic
```

## Keyboard Shortcuts & Actions

- **⌘R** — Scan / Rescan (and Cancel during a scan via the Cancel button or **Esc**)
- **Double-click** a row — Reveal in Finder
- **Right-click** a row — Reveal in Finder, Copy Path, Move to Trash…
- Search field matches file name **or** relative path (case-insensitive)
- Toggle **Include App Containers** before scanning to switch between `com~apple~CloudDocs` and all of `~/Library/Mobile Documents`

## Scope: "Total size" vs. iCloud storage usage

**Total size** is the sum of the logical sizes of every file/package found in the scanned folder. It is **not** the "X of 50 GB used" number shown in System Settings → iCloud → Storage, because that figure also includes iCloud data that does not live in `~/Library/Mobile Documents/`:

| Included in the app's total | Not included (not part of iCloud Drive) |
| --- | --- |
| Visible iCloud Drive files (`com~apple~CloudDocs`, including all subfolders) | iCloud Photos library (stored in `~/Pictures/Photos Library.photoslibrary` / iCloud) |
| Synced `~/Desktop` and `~/Documents` (Desktop & Documents Folders) | iPhone/iPad backups (`~/Library/Application Support/MobileSync/Backup` / iCloud) |
| App containers when **Include App Containers** is checked (`iCloud~com~…`, Pages, Numbers, Keynote, Obsidian, …) | iCloud Mail, Messages, Safari data, app CloudKit data, etc. |

Also note that hidden entries at the scan root (e.g. `.DS_Store`, the hidden `.Trash` folder inside `Mobile Documents`) are skipped, so recently deleted items still in iCloud Drive's Trash are not counted. For a full per-category iCloud storage breakdown, use **System Settings → Apple Account → iCloud → Storage**.

## Notes & Limitations

- Sizes are logical (iCloud) sizes formatted with `ByteCountFormatter` (`.file` style, decimal units, like Finder).
- When scanning the full `Mobile Documents` folder, relative paths start with the container name (e.g. `com~apple~CloudDocs/Projects/Logo.png`, `iCloud~com~apple~Pages/…`).
- Hidden entries at the scan root (e.g. `.DS_Store`, hidden folders) are not listed.
- Trashing uses `FileManager.trashItem(at:resultingItemURL:)`; failures are shown as a dismissible inline banner.
- Trashing a package moves the whole package; the item list and summary update immediately.
- Ad-hoc signed, no sandbox, no hardened runtime — intended for local personal builds.
- Building requires a macOS 14+ SDK (verified with Command Line Tools + macOS 26.5 SDK; the resulting binary targets macOS 14.0+ and arm64).

## Tested

- `swift build` — debug, zero warnings
- `./scripts/build-app.sh release` — builds, assembles, ad-hoc signs and verifies `build/iCloudSpaceFinder.app`
- `./scripts/test.sh` — 16 tests in 2 suites pass (scanner: sizes/paths, hidden-file skipping, package summing, synced Desktop/Documents symlink handling, error mapping, cancellation, progress throttling; view model: default sort, summary, search, status filter, sorting, filter reset)
