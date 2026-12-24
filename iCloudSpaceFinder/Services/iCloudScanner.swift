import Foundation

/// Well-known iCloud Drive locations inside the user's home folder.
enum ICloudLocation {
    /// `~/Library/Mobile Documents/` — contains iCloud Drive plus every app container.
    static var mobileDocumentsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Mobile Documents", isDirectory: true)
    }

    /// `~/Library/Mobile Documents/com~apple~CloudDocs/` — the user-visible iCloud Drive.
    static var cloudDocsRoot: URL {
        mobileDocumentsRoot
            .appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
    }
}

/// Errors surfaced by `iCloudScanner`.
enum ScanError: LocalizedError, Equatable {
    case permissionDenied(path: String)
    case rootNotFound(path: String)
    case rootNotDirectory(path: String)
    case failed(path: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied(let path):
            return "Permission denied while reading \(path)."
        case .rootNotFound(let path):
            return "The folder \(path) does not exist."
        case .rootNotDirectory(let path):
            return "\(path) is not a folder."
        case .failed(let path, let reason):
            return "Could not scan \(path): \(reason)"
        }
    }
}

/// Throttled progress snapshot delivered while a scan is running.
struct ScanProgress: Sendable, Equatable {
    var scannedCount: Int = 0
    var itemsFound: Int = 0
    var bytesFound: Int64 = 0
    var currentItemName: String = ""

    static let zero = ScanProgress()
}

/// Final outcome of a completed scan.
struct ScanResult: Sendable {
    var items: [ScannedItem]
    var scannedCount: Int
    var skippedCount: Int
    var duration: TimeInterval
}

/// Simple thread-safe counter shared with enumerator error handlers.
private final class SkippedCounter: @unchecked Sendable {
    private var value = 0
    private let lock = NSLock()

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Aggregates the storage statuses of a package's descendant files.
private struct StatusAggregate {
    private var localCount = 0
    private var cloudOnlyCount = 0
    private var otherCount = 0

    mutating func add(_ status: StorageStatus) {
        switch status {
        case .local: localCount += 1
        case .cloudOnly: cloudOnlyCount += 1
        case .partial: otherCount += 1
        }
    }

    private var isEmpty: Bool {
        localCount == 0 && cloudOnlyCount == 0 && otherCount == 0
    }

    /// - All descendants local -> `.local`
    /// - All descendants cloud-only -> `.cloudOnly`
    /// - Mixed (or partially unknown) -> `.partial`
    var resolved: StorageStatus? {
        guard !isEmpty else { return nil }
        if cloudOnlyCount == 0 && otherCount == 0 { return .local }
        if localCount == 0 && otherCount == 0 { return .cloudOnly }
        return .partial
    }
}

/// Actor-isolated, metadata-only scanner for iCloud Drive.
///
/// Safety guarantees:
/// - Only reads `URLResourceValues`; file contents are never opened, read, hashed or previewed,
///   so cloud-only ("evicted") files are never materialized/downloaded.
/// - Uses `.fileSizeKey` (logical/cloud size), never `.totalFileAllocatedSizeKey`.
/// - Runs off the main thread (actor executor) and cooperatively checks `Task.isCancelled`.
actor iCloudScanner {
    private let fileManager = FileManager.default
    private let cloudDocsRoot: URL
    private let homeDirectory: URL

    /// - Parameters:
    ///   - cloudDocsRoot: The iCloud Drive root (`com~apple~CloudDocs`). Used to recognise the
    ///     iCloud-managed `Desktop` / `Documents` symlinks created by the
    ///     "Desktop & Documents Folders" sync feature.
    ///   - homeDirectory: The user's home directory (used to validate those symlinks).
    init(
        cloudDocsRoot: URL = ICloudLocation.cloudDocsRoot,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.cloudDocsRoot = cloudDocsRoot.standardizedFileURL
        self.homeDirectory = homeDirectory.standardizedFileURL
    }

    private static let resourceKeys: Set<URLResourceKey> = [
        .fileSizeKey,
        .isDirectoryKey,
        .isPackageKey,
        .isRegularFileKey,
        .isSymbolicLinkKey,
        .ubiquitousItemDownloadingStatusKey,
        .contentModificationDateKey
    ]

    private static let resourceKeyArray = Array(resourceKeys)

    // MARK: - Public API

    /// Scans `root` and returns one `ScannedItem` per regular file and per package.
    ///
    /// - Parameters:
    ///   - root: Folder to scan (hidden files are skipped).
    ///   - progress: Throttled progress callback (every 100 inspected entries or 100 ms).
    /// - Throws: `CancellationError` when the calling task is cancelled, or `ScanError`.
    func scan(
        root: URL,
        progress: @escaping @Sendable (ScanProgress) -> Void = { _ in }
    ) async throws -> ScanResult {
        try performScan(root: root, progress: progress)
    }

    /// Synchronous implementation. Runs on the actor's executor (never the main thread)
    /// and is called from the async `scan(root:progress:)` entry point.
    private func performScan(
        root: URL,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) throws -> ScanResult {
        let startedAt = Date()
        let rootURL = root.standardizedFileURL
        let keys = Self.resourceKeys

        // 1. Validate the root folder.
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: rootURL.path, isDirectory: &isDirectory) else {
            throw ScanError.rootNotFound(path: rootURL.path)
        }
        guard isDirectory.boolValue else {
            throw ScanError.rootNotDirectory(path: rootURL.path)
        }

        // 2. Preflight the root so permission errors (TCC / Full Disk Access) surface as a
        //    dedicated error rather than silently producing an empty result.
        do {
            _ = try fileManager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil, options: [])
        } catch {
            throw Self.mapToScanError(error, url: rootURL)
        }

        if Task.isCancelled { throw CancellationError() }

        let skipped = SkippedCounter()

        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: Self.resourceKeyArray,
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in
                // Unreadable / permission-denied subdirectory: skip it and keep going.
                skipped.increment()
                return true
            }
        ) else {
            throw ScanError.failed(path: rootURL.path, reason: "The folder could not be enumerated.")
        }

        var items: [ScannedItem] = []
        var scannedCount = 0
        var bytesFound: Int64 = 0

        var lastReportDate = Date.distantPast
        var itemsSinceReport = 0
        let reportItemInterval = 100
        let reportTimeInterval: TimeInterval = 0.1

        // Resolved targets of iCloud-synced Desktop/Documents folders already walked.
        var visitedSyncedFolders: Set<String> = []

        // Throttle UI progress updates: every 100 entries or 100 ms.
        func reportProgress(currentItemName: String) {
            itemsSinceReport += 1
            let now = Date()
            if itemsSinceReport >= reportItemInterval || now.timeIntervalSince(lastReportDate) >= reportTimeInterval {
                lastReportDate = now
                itemsSinceReport = 0
                progress(ScanProgress(
                    scannedCount: scannedCount,
                    itemsFound: items.count,
                    bytesFound: bytesFound,
                    currentItemName: currentItemName
                ))
            }
        }

        // Processes one entry from any enumerator. `relativePath` is the path shown in the
        // UI; it differs from the URL path for files inside iCloud's synced
        // Desktop/Documents folders (e.g. `Documents/Zoom/video.mp4`).
        func processEntry(
            at url: URL,
            relativePath: String,
            enumerator: FileManager.DirectoryEnumerator
        ) throws {
            if Task.isCancelled { throw CancellationError() }

            do {
                let values = try url.resourceValues(forKeys: keys)
                scannedCount += 1

                let isSymlink = values.isSymbolicLink ?? false
                let isDirectory = values.isDirectory ?? false
                let isPackage = values.isPackage ?? false
                let isRegularFile = values.isRegularFile ?? false

                if isSymlink {
                    // Symlinks are never followed here: they contribute no iCloud size of
                    // their own and could point outside the scan root. iCloud Drive's synced
                    // Desktop/Documents symlinks are not reported by the enumerator at all, so
                    // they are detected and walked explicitly in scanSyncedFolders().
                } else if isDirectory {
                    if isPackage {
                        // Packages are reported as one logical item. Sum their descendants'
                        // logical sizes here and stop the enumerator from listing them as rows.
                        enumerator.skipDescendants()
                        if let package = try scanPackage(
                            at: url,
                            relativePath: relativePath,
                            keys: keys,
                            skipped: skipped
                        ) {
                            items.append(package)
                            bytesFound += package.size
                        }
                    }
                    // Plain directories: the enumerator descends into them automatically.
                } else if isRegularFile {
                    let size = Int64(values.fileSize ?? 0)
                    let item = ScannedItem(
                        url: url,
                        name: url.lastPathComponent,
                        relativePath: relativePath,
                        size: size,
                        isPackage: false,
                        status: StorageStatus.from(downloadingStatus: values.ubiquitousItemDownloadingStatus),
                        modifiedDate: values.contentModificationDate
                    )
                    items.append(item)
                    bytesFound += size
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Metadata unreadable (permission denied, vanished file, …): skip this entry.
                skipped.increment()
            }
        }

        // iCloud Drive's "Desktop & Documents Folders" feature exposes ~/Desktop and
        // ~/Documents inside com~apple~CloudDocs as symlinks. FileManager's enumerator does
        // not report those symlinks at all, so when the scan root is iCloud Drive (or one of
        // its ancestors, e.g. all of Mobile Documents) they are detected and walked here.
        // Only symlinks at the cloudDocs root resolving to the matching home folder qualify.
        func scanSyncedFolders() throws {
            let rootComponents = rootURL.standardizedFileURL.pathComponents
            let cloudComponents = cloudDocsRoot.standardizedFileURL.pathComponents

            guard cloudComponents.count >= rootComponents.count,
                  Array(cloudComponents.prefix(rootComponents.count)) == rootComponents else {
                return
            }

            for name in ["Desktop", "Documents"] {
                if Task.isCancelled { throw CancellationError() }

                let linkURL = cloudDocsRoot.appendingPathComponent(name, isDirectory: true)
                guard let target = Self.syncedFolderDestination(
                    for: linkURL,
                    cloudDocsRoot: cloudDocsRoot,
                    homeDirectory: homeDirectory
                ), visitedSyncedFolders.insert(target.path).inserted else {
                    continue
                }

                guard let subEnumerator = fileManager.enumerator(
                    at: target,
                    includingPropertiesForKeys: Self.resourceKeyArray,
                    options: [.skipsHiddenFiles],
                    errorHandler: { _, _ in
                        skipped.increment()
                        return true
                    }
                ) else {
                    continue
                }

                let prefix = Self.relativePath(of: linkURL, under: rootURL)
                for case let childURL as URL in subEnumerator {
                    if Task.isCancelled { throw CancellationError() }

                    let childRelativePath = prefix + "/" + Self.relativePath(of: childURL, under: target)
                    try processEntry(
                        at: childURL,
                        relativePath: childRelativePath,
                        enumerator: subEnumerator
                    )
                    reportProgress(currentItemName: childURL.lastPathComponent)
                }
            }
        }

        // 3. Walk the tree. The enumerator is directory-asynchronous and reads metadata only;
        //    no file contents are touched.
        for case let url as URL in enumerator {
            if Task.isCancelled { throw CancellationError() }

            try processEntry(
                at: url,
                relativePath: Self.relativePath(of: url, under: rootURL),
                enumerator: enumerator
            )
            reportProgress(currentItemName: url.lastPathComponent)
        }

        // 4. Add the contents of iCloud's synced Desktop/Documents folders.
        try scanSyncedFolders()

        if Task.isCancelled { throw CancellationError() }

        return ScanResult(
            items: items,
            scannedCount: scannedCount,
            skippedCount: skipped.count,
            duration: Date().timeIntervalSince(startedAt)
        )
    }

    // MARK: - Packages

    /// Computes the logical size and storage status of a package/bundle.
    /// Hidden descendants are included in the summed size.
    private func scanPackage(
        at packageURL: URL,
        relativePath: String,
        keys: Set<URLResourceKey>,
        skipped: SkippedCounter
    ) throws -> ScannedItem? {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: packageURL.path, isDirectory: &isDirectory) else {
            return nil
        }

        let ownValues = try? packageURL.resourceValues(forKeys: keys)

        var totalSize: Int64 = 0
        var aggregate = StatusAggregate()

        if let enumerator = fileManager.enumerator(
            at: packageURL,
            includingPropertiesForKeys: Self.resourceKeyArray,
            options: [], // packages need their complete contents counted, hidden files included
            errorHandler: { _, _ in
                skipped.increment()
                return true
            }
        ) {
            for case let url as URL in enumerator {
                if Task.isCancelled { throw CancellationError() }

                do {
                    let values = try url.resourceValues(forKeys: keys)

                    if values.isSymbolicLink ?? false { continue }
                    if values.isDirectory ?? false { continue }
                    guard values.isRegularFile ?? false else { continue }

                    totalSize += Int64(values.fileSize ?? 0)
                    aggregate.add(
                        StorageStatus.from(downloadingStatus: values.ubiquitousItemDownloadingStatus)
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    skipped.increment()
                }
            }
        }

        let status: StorageStatus
        if let resolved = aggregate.resolved {
            status = resolved
        } else {
            // Empty package: fall back to the package directory's own downloading status.
            status = StorageStatus.from(downloadingStatus: ownValues?.ubiquitousItemDownloadingStatus)
        }

        return ScannedItem(
            url: packageURL,
            name: packageURL.lastPathComponent,
            relativePath: relativePath,
            size: totalSize,
            isPackage: true,
            status: status,
            modifiedDate: ownValues?.contentModificationDate
        )
    }

    // MARK: - Helpers

    /// Returns the resolved folder URL when `symlinkURL` is one of iCloud Drive's synced
    /// "Desktop" / "Documents" symlinks, and `nil` for every other symlink.
    ///
    /// When the "Desktop & Documents Folders" iCloud feature is enabled, macOS creates
    /// `Desktop` and `Documents` symlinks at the root of `com~apple~CloudDocs` that point at
    /// `~/Desktop` and `~/Documents`. Those folders are part of iCloud Drive, so the scanner
    /// follows exactly these two symlinks — and only when they live at the iCloud Drive root
    /// and resolve to the matching home-directory folder.
    static func syncedFolderDestination(
        for symlinkURL: URL,
        cloudDocsRoot: URL,
        homeDirectory: URL
    ) -> URL? {
        let name = symlinkURL.lastPathComponent
        guard name == "Desktop" || name == "Documents" else { return nil }

        let parent = symlinkURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let normalizedCloudDocsRoot = cloudDocsRoot.resolvingSymlinksInPath().standardizedFileURL
        guard parent == normalizedCloudDocsRoot else { return nil }

        let resolved = symlinkURL.resolvingSymlinksInPath().standardizedFileURL
        let expected = homeDirectory
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .appendingPathComponent(name, isDirectory: true)
            .standardizedFileURL
        guard resolved == expected else { return nil }

        return resolved
    }

    /// Path relative to the scan root, e.g. `Projects/Designs/Logo.png`.
    private static func relativePath(of url: URL, under root: URL) -> String {
        let rootComponents = root.standardizedFileURL.pathComponents
        let components = url.standardizedFileURL.pathComponents

        guard components.count > rootComponents.count,
              Array(components.prefix(rootComponents.count)) == rootComponents else {
            return url.lastPathComponent
        }

        return components.dropFirst(rootComponents.count).joined(separator: "/")
    }

    private static func mapToScanError(_ error: Error, url: URL) -> ScanError {
        let nsError = error as NSError

        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileReadNoPermissionError:
                return .permissionDenied(path: url.path)
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError:
                return .rootNotFound(path: url.path)
            default:
                break
            }
        }

        if nsError.domain == NSPOSIXErrorDomain {
            switch Int32(nsError.code) {
            case EACCES, EPERM:
                return .permissionDenied(path: url.path)
            case ENOENT:
                return .rootNotFound(path: url.path)
            default:
                break
            }
        }

        return .failed(path: url.path, reason: nsError.localizedDescription)
    }
}
