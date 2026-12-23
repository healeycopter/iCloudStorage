# Project Spec: iCloud Drive Space Finder (macOS)

## Overview
Build a lightweight, native macOS SwiftUI utility app that scans the user's local iCloud Drive directory (`~/Library/Mobile Documents/`) to identify the largest files and macOS package bundles taking up iCloud storage—**without downloading cloud-only ("evicted") files**.

## Target Environment
- **Platform:** macOS 14.0+ (Sonoma or newer), Apple Silicon native
- **Language / Framework:** Swift 5.9+, SwiftUI
- **Distribution:** Local build / personal use (App Sandbox **disabled** to allow direct reading of `~/Library/Mobile Documents/` via Full Disk Access, or fallback to `NSOpenPanel` folder selection)

---

## Core Technical Requirements

### 1. Safe Metadata-Only Scanning (Critical)
- **Root Directories:**
  - Default scan target: `~/Library/Mobile Documents/com~apple~CloudDocs/`
  - Optional toggle: "Include app containers" to scan the parent `~/Library/Mobile Documents/` directory (catches Pages, Keynote, Obsidian, and third-party app containers).
- **Never Trigger Downloads:**
  - Do **not** open, read, hash, or preview file contents.
  - Use `FileManager.default.enumerator(at:includingPropertiesForKeys:options:)` to inspect metadata only.
- **Logical vs. Physical Size:**
  - Read `URLResourceValues.fileSize` (`.fileSizeKey`) for the **true iCloud size**. Do **not** use `.totalFileAllocatedSizeKey` as the primary size, because cloud-only placeholder files report ~0–4 KB on disk.
  - Read `.ubiquitousItemDownloadingStatusKey` to classify each item as:
    - **Local** (`current`)
    - **Cloud-only** (`notDownloaded`)
    - **Partial / Downloading** (`downloaded` or unknown)
  - Read `.contentModificationDateKey` for last modified date.
- **Package / Bundle Handling:**
  - Check `.isPackageKey`. For macOS packages (e.g., `.pages`, `.key`, `.numbers`, `.rtfd`, `.logicx`), treat the package as a **single logical item**: sum the `.fileSizeKey` of its descendant files internally and skip descending into it as separate rows.
- **Performance & Threading:**
  - Run scanning off the main thread using Swift Concurrency (`Task.detached` or an `actor` scanner).
  - Support **cancellation** via a Stop/Cancel button.
  - Throttle UI progress updates (e.g., every 100 items or 100 ms) to keep the UI responsive.
  - Gracefully skip unreadable/permission-denied subdirectories without aborting the entire scan.

---

## User Interface & Features

### Main Window (`NavigationSplitView` or Single-Window Table Layout)
1. **Top Toolbar / Control Bar:**
   - **Scan / Rescan / Cancel** button.
   - **Toggle:** "Include App Containers" (`com~apple~CloudDocs` vs. full `Mobile Documents`).
   - **Search bar:** Filter results by filename or relative path.
   - **Status Picker:** Filter by `All`, `Cloud-only`, or `Local`.
   - **Summary Strip:** Total logical size found, total item count, and breakdown of Local vs. Cloud-only size.

2. **Results Table (`SwiftUI.Table`):**
   - Sortable columns:
     - **Name** (with small file/package icon)
     - **Location** (relative path inside iCloud Drive)
     - **Size** (formatted via `ByteCountFormatter`, sorted descending by default)
     - **Status** (badge: `Local` / `Cloud-only`)
     - **Modified** (short date)
   - **Context Menu & Row Actions:**
     - **Reveal in Finder** (`NSWorkspace.shared.activateFileViewerSelecting([url])`)
     - **Copy Path** (copies full POSIX path to clipboard)
     - **Move to Trash** (`FileManager.default.trashItem(at:resultingItemURL:)`) with a confirmation alert explaining that deleting from iCloud Drive removes it across all synced devices.

3. **Permissions Handling:**
   - If scanning fails with `NSFileReadNoPermissionError` or returns 0 items due to TCC restrictions, display a clear empty-state prompt with:
     - A button to open **System Settings → Privacy & Security → Full Disk Access** (`x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`).
     - A fallback **"Choose Folder..."** button using `NSOpenPanel` pointing to `~/Library/Mobile Documents/com~apple~CloudDocs`.

---

## Suggested Architecture & File Structure
```text
iCloudSpaceFinder/
├── iCloudSpaceFinderApp.swift      # App entry point, WindowGroup sizing
├── Models/
│   └── ScannedItem.swift           # Identifiable struct (url, name, relativePath, size, isPackage, status, modifiedDate)
├── Services/
│   └── iCloudScanner.swift         # Actor/async scanner with cancellation, package summing, progress callback
├── ViewModels/
│   └── ScannerViewModel.swift      # @Observable or ObservableObject managing state, sorting, filtering, trash action
└── Views/
    ├── ContentView.swift           # Toolbar, summary strip, Table, empty/permission states
    └── StatusBadge.swift           # Pill badge for Local vs. Cloud-only