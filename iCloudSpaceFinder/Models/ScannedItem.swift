import Foundation

/// How an item is stored relative to iCloud Drive.
///
/// Mirrors the mapping in the spec of `URLUbiquitousItemDownloadingStatus`:
/// - `.current`      -> `.local`
/// - `.notDownloaded` -> `.cloudOnly`
/// - `.downloaded` (stale local copy) or unknown -> `.partial`
enum StorageStatus: String, CaseIterable, Identifiable, Sendable, Comparable {
    case local
    case partial
    case cloudOnly

    var id: String { rawValue }

    /// Human readable label used in the table badge.
    var label: String {
        switch self {
        case .local: return "Local"
        case .partial: return "Partial"
        case .cloudOnly: return "Cloud-only"
        }
    }

    /// Sort rank so the Status column can be sorted deterministically.
    private var sortRank: Int {
        switch self {
        case .local: return 0
        case .partial: return 1
        case .cloudOnly: return 2
        }
    }

    static func < (lhs: StorageStatus, rhs: StorageStatus) -> Bool {
        lhs.sortRank < rhs.sortRank
    }

    /// Classifies an item from its `ubiquitousItemDownloadingStatus` resource value.
    static func from(downloadingStatus: URLUbiquitousItemDownloadingStatus?) -> StorageStatus {
        guard let downloadingStatus else { return .partial }
        if downloadingStatus == .current { return .local }
        if downloadingStatus == .notDownloaded { return .cloudOnly }
        return .partial
    }
}

/// One logical item (a regular file or a macOS package/bundle) found during a scan.
struct ScannedItem: Identifiable, Hashable, Sendable {
    /// Full file URL. Also serves as the stable identity for table selection.
    let url: URL
    /// File name including extension (e.g. `Report.pages`).
    let name: String
    /// Path relative to the scan root, including the item name
    /// (e.g. `Projects/Designs/Logo.png`).
    let relativePath: String
    /// Logical (logical/cloud) size in bytes, from `.fileSizeKey`.
    let size: Int64
    /// `true` for macOS packages such as `.pages`, `.key`, `.numbers`, `.rtfd`, `.logicx`.
    let isPackage: Bool
    /// Local / Partial / Cloud-only classification.
    let status: StorageStatus
    /// Last content modification date, if available.
    let modifiedDate: Date?

    var id: URL { url }

    /// Non-optional sort key for the Modified column (`nil` dates sort first).
    var modifiedSortDate: Date {
        modifiedDate ?? .distantPast
    }

    /// Parent folder relative to the scan root (e.g. `Projects/Designs`), or `/` at the root.
    var relativeDirectoryPath: String {
        let directory = (relativePath as NSString).deletingLastPathComponent
        return directory.isEmpty ? "/" : directory
    }

    var formattedSize: String {
        ScannedItem.formatBytes(size)
    }

    var formattedModifiedDate: String {
        guard let modifiedDate else { return "—" }
        return ScannedItem.dateFormatter.string(from: modifiedDate)
    }

    /// Formats a byte count the same way Finder does (decimal, adaptive units).
    static func formatBytes(_ bytes: Int64) -> String {
        byteFormatter.string(fromByteCount: bytes)
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = true
        formatter.isAdaptive = true
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()
}
