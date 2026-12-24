import Foundation
import Observation
import AppKit

/// Filter options for the status picker in the control bar.
enum StatusFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case cloudOnly = "Cloud-only"
    case local = "Local"

    var id: String { rawValue }
}

/// High-level lifecycle of the current scan.
enum ScanPhase: Equatable {
    case idle
    case scanning
    case finished
    case failed(ScanError)

    var isScanning: Bool {
        self == .scanning
    }
}

/// Aggregate numbers shown in the summary strip.
struct ScanSummary: Equatable {
    var itemCount = 0
    var totalBytes: Int64 = 0
    var localBytes: Int64 = 0
    var cloudOnlyBytes: Int64 = 0
    var partialBytes: Int64 = 0
}

/// Main-actor state for the window: drives scanning, filtering, sorting and file actions.
@MainActor
@Observable
final class ScannerViewModel {

    // MARK: - Scan configuration

    /// When `true`, scans `~/Library/Mobile Documents/` (iCloud Drive + app containers).
    /// When `false` (default), scans only `~/Library/Mobile Documents/com~apple~CloudDocs/`.
    var includeAppContainers = false

    /// Folder picked through "Choose Folder…". Overrides the default iCloud roots.
    private(set) var customRoot: URL?

    // MARK: - Results

    private(set) var items: [ScannedItem] = []
    private(set) var phase: ScanPhase = .idle
    private(set) var progress: ScanProgress = .zero
    private(set) var skippedCount = 0
    private(set) var lastScanDuration: TimeInterval?

    // MARK: - Table state

    var searchText = ""
    var statusFilter: StatusFilter = .all
    var sortOrder: [KeyPathComparator<ScannedItem>] = [
        KeyPathComparator(\ScannedItem.size, order: .reverse)
    ]
    var selection: Set<ScannedItem.ID> = []

    // MARK: - Alerts & messages

    /// Set while the "Move to Trash?" confirmation alert is showing.
    var pendingTrashItem: ScannedItem?
    /// Non-nil when an action (currently only trashing) failed; shown as an inline banner.
    var actionErrorMessage: String?

    // MARK: - Private

    private var scanTask: Task<Void, Never>?
    private var activeScanID = UUID()

    // MARK: - Derived state

    /// The folder the next scan will read.
    var scanRoot: URL {
        if let customRoot { return customRoot }
        return includeAppContainers ? ICloudLocation.mobileDocumentsRoot : ICloudLocation.cloudDocsRoot
    }

    /// Short name describing the scan target, e.g. "iCloud Drive" or "Mobile Documents".
    var scanRootDisplayName: String {
        if let customRoot { return customRoot.lastPathComponent }
        return includeAppContainers ? "Mobile Documents" : "iCloud Drive"
    }

    /// Scan root path with the home directory abbreviated to `~`.
    var scanRootPathDisplay: String {
        let path = scanRoot.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    /// Summary across every item found by the last scan (unaffected by filters).
    var summary: ScanSummary {
        var summary = ScanSummary()
        summary.itemCount = items.count
        for item in items {
            summary.totalBytes += item.size
            switch item.status {
            case .local: summary.localBytes += item.size
            case .cloudOnly: summary.cloudOnlyBytes += item.size
            case .partial: summary.partialBytes += item.size
            }
        }
        return summary
    }

    /// Items after applying the search text, status filter and table sort order.
    var filteredItems: [ScannedItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        let matched = items.filter { item in
            switch statusFilter {
            case .all:
                break
            case .cloudOnly:
                if item.status != .cloudOnly { return false }
            case .local:
                // Anything that isn't purely cloud-only is at least partly available locally.
                if item.status == .cloudOnly { return false }
            }

            if query.isEmpty { return true }
            return item.name.localizedCaseInsensitiveContains(query)
                || item.relativePath.localizedCaseInsensitiveContains(query)
        }

        return matched.sorted(using: sortOrder)
    }

    var hasActiveFilters: Bool {
        statusFilter != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Scanning

    /// Starts a fresh scan of `scanRoot`. Cancels any in-flight scan first.
    func startScan() {
        scanTask?.cancel()

        let scanID = UUID()
        activeScanID = scanID

        items = []
        selection = []
        progress = .zero
        skippedCount = 0
        lastScanDuration = nil
        pendingTrashItem = nil
        actionErrorMessage = nil
        phase = .scanning

        let root = scanRoot
        let scanner = iCloudScanner()

        scanTask = Task { [weak self] in
            do {
                let result = try await scanner.scan(root: root) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.receiveProgress(progress, scanID: scanID)
                    }
                }

                guard let self else { return }
                if Task.isCancelled {
                    self.completeCancellation(scanID: scanID)
                } else {
                    self.completeScan(result, scanID: scanID)
                }
            } catch is CancellationError {
                self?.completeCancellation(scanID: scanID)
            } catch let error as ScanError {
                self?.completeFailure(error, scanID: scanID)
            } catch {
                self?.completeFailure(
                    .failed(path: root.path, reason: error.localizedDescription),
                    scanID: scanID
                )
            }
        }
    }

    /// Cancels the in-flight scan and discards partial results.
    func cancelScan() {
        guard phase.isScanning else { return }
        scanTask?.cancel()
        scanTask = nil
        activeScanID = UUID() // invalidate any callbacks from the cancelled task
        progress = .zero
        phase = .idle
    }

    private func receiveProgress(_ progress: ScanProgress, scanID: UUID) {
        guard scanID == activeScanID, phase.isScanning else { return }
        self.progress = progress
    }

    private func completeScan(_ result: ScanResult, scanID: UUID) {
        guard scanID == activeScanID else { return }
        scanTask = nil
        items = result.items
        skippedCount = result.skippedCount
        lastScanDuration = result.duration
        progress = ScanProgress(
            scannedCount: result.scannedCount,
            itemsFound: result.items.count,
            bytesFound: result.items.reduce(Int64(0)) { $0 + $1.size },
            currentItemName: ""
        )
        phase = .finished
    }

    private func completeCancellation(scanID: UUID) {
        guard scanID == activeScanID else { return }
        scanTask = nil
        progress = .zero
        phase = .idle
    }

    private func completeFailure(_ error: ScanError, scanID: UUID) {
        guard scanID == activeScanID else { return }
        scanTask = nil
        phase = .failed(error)
    }

    // MARK: - Filters

    func clearFilters() {
        searchText = ""
        statusFilter = .all
    }

    func item(withID id: ScannedItem.ID?) -> ScannedItem? {
        guard let id else { return nil }
        return items.first { $0.id == id }
    }

    // MARK: - Folder selection / permissions

    /// Switches to a user-chosen folder and immediately scans it.
    func setCustomRoot(_ url: URL) {
        customRoot = url
        startScan()
    }

    /// Returns to the default iCloud Drive root and rescans.
    func clearCustomRoot() {
        guard customRoot != nil else { return }
        customRoot = nil
        startScan()
    }

    /// Fallback folder chooser (`NSOpenPanel`), starting at iCloud Drive when available.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Choose"
        panel.message = "Choose a folder to scan."

        let cloudDocs = ICloudLocation.cloudDocsRoot
        let mobileDocuments = ICloudLocation.mobileDocumentsRoot
        if FileManager.default.fileExists(atPath: cloudDocs.path) {
            panel.directoryURL = cloudDocs
        } else if FileManager.default.fileExists(atPath: mobileDocuments.path) {
            panel.directoryURL = mobileDocuments
        } else {
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        }

        guard panel.runModal() == .OK, let url = panel.url else { return }
        setCustomRoot(url)
    }

    /// Opens System Settings → Privacy & Security → Full Disk Access.
    func openFullDiskAccessSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Item actions

    func revealInFinder(_ item: ScannedItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func copyPath(_ item: ScannedItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.url.path, forType: .string)
    }

    /// Shows the confirmation alert for trashing `item`.
    func requestTrash(_ item: ScannedItem) {
        pendingTrashItem = item
    }

    func cancelTrash() {
        pendingTrashItem = nil
    }

    /// Moves the item to the Trash after the user confirmed the alert.
    func confirmTrash(_ item: ScannedItem) {
        pendingTrashItem = nil

        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                }.value

                items.removeAll { $0.id == item.id }
                selection.remove(item.id)

                if items.isEmpty {
                    // Nothing left to show: return to the welcome state instead of
                    // showing the "no files found / permission" prompt.
                    phase = .idle
                }
            } catch {
                actionErrorMessage = "Couldn't move “\(item.name)” to the Trash: \(error.localizedDescription)"
            }
        }
    }

    func dismissActionError() {
        actionErrorMessage = nil
    }
}
