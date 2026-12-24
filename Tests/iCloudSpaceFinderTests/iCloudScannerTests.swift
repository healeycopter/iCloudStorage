import Foundation
import Testing
@testable import iCloudSpaceFinder

@Suite struct iCloudScannerTests {

    // MARK: - Helpers

    private func withTemporaryDirectory(_ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("iCloudScannerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try await body(dir)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    private func writeFile(in dir: URL, _ relativePath: String, bytes: Int) throws -> URL {
        let url = dir.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return url
    }

    // MARK: - Tests

    @Test func scansFilesWithLogicalSizesAndRelativePaths() async throws {
        try await withTemporaryDirectory { dir in
            try writeFile(in: dir, "Big.bin", bytes: 10_000)
            try writeFile(in: dir, "Folder/Medium.txt", bytes: 2_000)
            try writeFile(in: dir, "Folder/Nested/Small.txt", bytes: 500)

            let result = try await iCloudScanner().scan(root: dir)

            #expect(result.items.count == 3)
            #expect(result.items.first { $0.name == "Big.bin" }?.size == 10_000)
            #expect(result.items.first { $0.name == "Medium.txt" }?.relativePath == "Folder/Medium.txt")
            #expect(result.items.first { $0.name == "Medium.txt" }?.relativeDirectoryPath == "Folder")
            #expect(result.items.first { $0.name == "Small.txt" }?.relativeDirectoryPath == "Folder/Nested")
            #expect(result.items.reduce(Int64(0)) { $0 + $1.size } == 12_500)
            #expect(result.items.allSatisfy { !$0.isPackage })
        }
    }

    @Test func skipsHiddenFilesAndDirectories() async throws {
        try await withTemporaryDirectory { dir in
            try writeFile(in: dir, "Visible.txt", bytes: 10)
            try writeFile(in: dir, ".Hidden.txt", bytes: 20)
            try writeFile(in: dir, ".HiddenDir/Inside.txt", bytes: 30)

            let result = try await iCloudScanner().scan(root: dir)

            #expect(result.items.map(\.name) == ["Visible.txt"])
        }
    }

    @Test func packageIsReportedAsSingleItemWithSummedSize() async throws {
        try await withTemporaryDirectory { dir in
            try writeFile(in: dir, "Report.pages/index.xml", bytes: 1_000)
            try writeFile(in: dir, "Report.pages/Data/blob.bin", bytes: 4_000)
            try writeFile(in: dir, "Report.pages/.hidden-cache", bytes: 500)
            try writeFile(in: dir, "Normal.txt", bytes: 100)

            let result = try await iCloudScanner().scan(root: dir)

            #expect(result.items.count == 2, "Package descendants must not be listed as separate rows")
            let package = try #require(result.items.first { $0.name == "Report.pages" })
            #expect(package.isPackage)
            #expect(package.size == 5_500, "Package size should sum every descendant file, including hidden ones")
            #expect(package.relativePath == "Report.pages")
            #expect(!result.items.contains { $0.relativePath.hasPrefix("Report.pages/") })
        }
    }

    @Test func followsICloudSyncedDesktopAndDocumentsSymlinks() async throws {
        try await withTemporaryDirectory { base in
            let home = base.appendingPathComponent("home", isDirectory: true)
            let cloudDocs = base.appendingPathComponent("cloudDocs", isDirectory: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: cloudDocs, withIntermediateDirectories: true)

            // The synced folders live in the home directory...
            try writeFile(in: home, "Documents/Zoom/Big.mp4", bytes: 5_000)
            try writeFile(in: home, "Documents/Note.txt", bytes: 100)
            try writeFile(in: home, "Desktop/Screenshot.png", bytes: 200)
            try writeFile(in: home, "Documents/Report.pages/index.xml", bytes: 700)

            // ...and iCloud Drive exposes them as symlinks at the cloudDocs root.
            try FileManager.default.createSymbolicLink(
                at: cloudDocs.appendingPathComponent("Documents"),
                withDestinationURL: home.appendingPathComponent("Documents", isDirectory: true)
            )
            try FileManager.default.createSymbolicLink(
                at: cloudDocs.appendingPathComponent("Desktop"),
                withDestinationURL: home.appendingPathComponent("Desktop", isDirectory: true)
            )
            try writeFile(in: cloudDocs, "Booking.pdf", bytes: 50)

            // Any other symlink at the root must not be followed.
            try FileManager.default.createSymbolicLink(
                at: cloudDocs.appendingPathComponent("Elsewhere"),
                withDestinationURL: home.appendingPathComponent("Documents", isDirectory: true)
            )

            let scanner = iCloudScanner(cloudDocsRoot: cloudDocs, homeDirectory: home)
            let result = try await scanner.scan(root: cloudDocs)

            #expect(
                result.items.map(\.name).sorted()
                    == ["Big.mp4", "Booking.pdf", "Note.txt", "Report.pages", "Screenshot.png"]
            )
            #expect(result.items.first { $0.name == "Big.mp4" }?.relativePath == "Documents/Zoom/Big.mp4")
            #expect(result.items.first { $0.name == "Big.mp4" }?.relativeDirectoryPath == "Documents/Zoom")
            #expect(result.items.first { $0.name == "Screenshot.png" }?.relativePath == "Desktop/Screenshot.png")
            #expect(result.items.first { $0.name == "Report.pages" }?.relativePath == "Documents/Report.pages")
            #expect(result.items.first { $0.name == "Report.pages" }?.size == 700)
            #expect(result.items.reduce(Int64(0)) { $0 + $1.size } == 6_050)
        }
    }

    @Test func syncedSymlinksKeepContainerPrefixWhenScanningMobileDocuments() async throws {
        try await withTemporaryDirectory { base in
            let home = base.appendingPathComponent("home", isDirectory: true)
            let mobileDocuments = base.appendingPathComponent("Mobile Documents", isDirectory: true)
            let cloudDocs = mobileDocuments.appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: cloudDocs, withIntermediateDirectories: true)

            try writeFile(in: home, "Documents/Big.mp4", bytes: 1_000)
            try FileManager.default.createSymbolicLink(
                at: cloudDocs.appendingPathComponent("Documents"),
                withDestinationURL: home.appendingPathComponent("Documents", isDirectory: true)
            )

            let scanner = iCloudScanner(cloudDocsRoot: cloudDocs, homeDirectory: home)
            let result = try await scanner.scan(root: mobileDocuments)

            #expect(result.items.count == 1)
            #expect(result.items.first?.relativePath == "com~apple~CloudDocs/Documents/Big.mp4")
        }
    }

    @Test func syncedFolderDetectionRejectsOtherSymlinks() async throws {
        try await withTemporaryDirectory { base in
            let home = base.appendingPathComponent("home", isDirectory: true)
            let cloudDocs = base.appendingPathComponent("cloudDocs", isDirectory: true)
            let elsewhere = base.appendingPathComponent("elsewhere", isDirectory: true)
            let docsInHome = home.appendingPathComponent("Documents", isDirectory: true)
            let docsElsewhere = elsewhere.appendingPathComponent("Documents", isDirectory: true)
            for dir in [docsInHome, cloudDocs, elsewhere, docsElsewhere] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }

            // Recognised: cloudDocs/Documents -> ~/Documents
            let valid = cloudDocs.appendingPathComponent("Documents")
            try FileManager.default.createSymbolicLink(at: valid, withDestinationURL: docsInHome)
            #expect(iCloudScanner.syncedFolderDestination(for: valid, cloudDocsRoot: cloudDocs, homeDirectory: home) != nil)

            // Rejected: right name at the cloudDocs root, but pointing somewhere else.
            let badTargetDir = base.appendingPathComponent("cloudDocs2", isDirectory: true)
            try FileManager.default.createDirectory(at: badTargetDir, withIntermediateDirectories: true)
            let badTarget = badTargetDir.appendingPathComponent("Documents")
            try FileManager.default.createSymbolicLink(at: badTarget, withDestinationURL: docsElsewhere)
            #expect(iCloudScanner.syncedFolderDestination(for: badTarget, cloudDocsRoot: badTargetDir, homeDirectory: home) == nil)

            // Rejected: right target, but not at the cloudDocs root.
            let notAtRoot = elsewhere.appendingPathComponent("Documents")
            #expect(iCloudScanner.syncedFolderDestination(for: notAtRoot, cloudDocsRoot: cloudDocs, homeDirectory: home) == nil)

            // Rejected: right location and target, but a different name.
            let wrongName = cloudDocs.appendingPathComponent("Desktop")
            try FileManager.default.createSymbolicLink(at: wrongName, withDestinationURL: docsInHome)
            #expect(iCloudScanner.syncedFolderDestination(for: wrongName, cloudDocsRoot: cloudDocs, homeDirectory: home) == nil)
        }
    }

    @Test func missingRootThrowsRootNotFound() async throws {
        try await withTemporaryDirectory { dir in
            let missing = dir.appendingPathComponent("does-not-exist")
            do {
                _ = try await iCloudScanner().scan(root: missing)
                Issue.record("Expected ScanError.rootNotFound")
            } catch let error as ScanError {
                #expect(error == .rootNotFound(path: missing.standardizedFileURL.path))
            }
        }
    }

    @Test func fileAsRootThrowsRootNotDirectory() async throws {
        try await withTemporaryDirectory { dir in
            let file = try writeFile(in: dir, "NotAFolder.txt", bytes: 5)
            do {
                _ = try await iCloudScanner().scan(root: file)
                Issue.record("Expected ScanError.rootNotDirectory")
            } catch let error as ScanError {
                #expect(error == .rootNotDirectory(path: file.standardizedFileURL.path))
            }
        }
    }

    @Test func cancellationThrowsCancellationError() async throws {
        try await withTemporaryDirectory { dir in
            for index in 0..<50 {
                try writeFile(in: dir, "File\(index).txt", bytes: 10)
            }
            let task = Task { () -> ScanResult in
                withUnsafeCurrentTask { $0?.cancel() }
                return try await iCloudScanner().scan(root: dir)
            }

            do {
                _ = try await task.value
                Issue.record("Expected CancellationError")
            } catch is CancellationError {
                // expected
            }
        }
    }

    @Test func progressIsReportedDuringScan() async throws {
        try await withTemporaryDirectory { dir in
            for index in 0..<250 {
                try writeFile(in: dir, "File\(index).txt", bytes: 1)
            }

            let box = ProgressBox()
            let result = try await iCloudScanner().scan(root: dir) { progress in
                box.append(progress)
            }

            let snapshots = box.values
            #expect(result.scannedCount == 250)
            #expect(result.items.count == 250)
            #expect(!snapshots.isEmpty, "Expected at least one throttled progress update")
            #expect((snapshots.last?.scannedCount ?? 0) <= 250)
            let scannedCounts = snapshots.map(\.scannedCount)
            #expect(scannedCounts == scannedCounts.sorted(), "Progress updates should be monotonic")
        }
    }
}

/// Thread-safe collector used to inspect progress callbacks from the scanner.
private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ScanProgress] = []

    func append(_ progress: ScanProgress) {
        lock.lock()
        storage.append(progress)
        lock.unlock()
    }

    var values: [ScanProgress] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
