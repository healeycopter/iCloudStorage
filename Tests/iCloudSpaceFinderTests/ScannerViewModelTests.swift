import Foundation
import Testing
@testable import iCloudSpaceFinder

@Suite struct ScannerViewModelTests {

    // MARK: - Helpers

    private func withTemporaryDirectory(_ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScannerViewModelTests-\(UUID().uuidString)", isDirectory: true)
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

    @MainActor
    private func loadScannedItems(into viewModel: ScannerViewModel, root: URL, timeout: TimeInterval = 10) async throws {
        viewModel.setCustomRoot(root)
        let deadline = Date().addingTimeInterval(timeout)
        while viewModel.phase.isScanning, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(viewModel.phase == .finished, "Scan did not finish in time")
    }

    // MARK: - Tests

    @Test @MainActor func defaultSortIsSizeDescending() async throws {
        try await withTemporaryDirectory { dir in
            try writeFile(in: dir, "Big.bin", bytes: 1_000)
            try writeFile(in: dir, "Projects/Medium.txt", bytes: 2_000)
            try writeFile(in: dir, "Projects/Small.txt", bytes: 500)
            try writeFile(in: dir, "Archive/Tiny.txt", bytes: 100)
            try writeFile(in: dir, "Report.pages/index.xml", bytes: 1_500)

            let viewModel = ScannerViewModel()
            try await loadScannedItems(into: viewModel, root: dir)

            #expect(
                viewModel.filteredItems.map(\.name)
                    == ["Medium.txt", "Report.pages", "Big.bin", "Small.txt", "Tiny.txt"]
            )
            #expect(viewModel.filteredItems.first { $0.name == "Report.pages" }?.isPackage == true)
            #expect(viewModel.filteredItems.first { $0.name == "Medium.txt" }?.isPackage == false)
        }
    }

    @Test @MainActor func summaryCoversAllScannedItems() async throws {
        try await withTemporaryDirectory { dir in
            try writeFile(in: dir, "Big.bin", bytes: 1_000)
            try writeFile(in: dir, "Projects/Medium.txt", bytes: 2_000)
            try writeFile(in: dir, "Projects/Small.txt", bytes: 500)
            try writeFile(in: dir, "Archive/Tiny.txt", bytes: 100)
            try writeFile(in: dir, "Report.pages/index.xml", bytes: 1_500)

            let viewModel = ScannerViewModel()
            try await loadScannedItems(into: viewModel, root: dir)

            let summary = viewModel.summary
            #expect(summary.itemCount == 5)
            #expect(summary.totalBytes == 5_100)
            // Local test files carry no iCloud downloading status -> "unknown" -> partial.
            #expect(summary.partialBytes == 5_100)
            #expect(summary.cloudOnlyBytes == 0)
            #expect(summary.localBytes == 0)
        }
    }

    @Test @MainActor func searchMatchesNameAndRelativePath() async throws {
        try await withTemporaryDirectory { dir in
            try writeFile(in: dir, "Big.bin", bytes: 1_000)
            try writeFile(in: dir, "Projects/Medium.txt", bytes: 2_000)
            try writeFile(in: dir, "Projects/Small.txt", bytes: 500)
            try writeFile(in: dir, "Archive/Tiny.txt", bytes: 100)

            let viewModel = ScannerViewModel()
            try await loadScannedItems(into: viewModel, root: dir)

            viewModel.searchText = "medium"
            #expect(viewModel.filteredItems.map(\.name) == ["Medium.txt"])

            viewModel.searchText = "Projects/"
            #expect(Set(viewModel.filteredItems.map(\.name)) == ["Medium.txt", "Small.txt"])

            viewModel.searchText = "  big  "
            #expect(viewModel.filteredItems.map(\.name) == ["Big.bin"])

            viewModel.searchText = "no-such-file"
            #expect(viewModel.filteredItems.isEmpty)
            #expect(viewModel.hasActiveFilters)
        }
    }

    @Test @MainActor func statusFilterTreatsUnknownMetadataAsNotCloudOnly() async throws {
        try await withTemporaryDirectory { dir in
            try writeFile(in: dir, "A.txt", bytes: 10)
            try writeFile(in: dir, "Folder/B.txt", bytes: 20)

            let viewModel = ScannerViewModel()
            try await loadScannedItems(into: viewModel, root: dir)

            // Plain files have no ubiquitous downloading status -> classified as partial.
            #expect(Set(viewModel.items.map(\.status)) == [.partial])

            viewModel.statusFilter = .cloudOnly
            #expect(viewModel.filteredItems.isEmpty)

            viewModel.statusFilter = .local
            #expect(viewModel.filteredItems.count == 2)

            viewModel.statusFilter = .all
            #expect(viewModel.filteredItems.count == 2)
        }
    }

    @Test @MainActor func sortingByNameAndModifiedDate() async throws {
        try await withTemporaryDirectory { dir in
            try writeFile(in: dir, "Big.bin", bytes: 1_000)
            try writeFile(in: dir, "Projects/Medium.txt", bytes: 2_000)
            try writeFile(in: dir, "Projects/Small.txt", bytes: 500)
            try writeFile(in: dir, "Archive/Tiny.txt", bytes: 100)
            try writeFile(in: dir, "Report.pages/index.xml", bytes: 1_500)

            let viewModel = ScannerViewModel()
            try await loadScannedItems(into: viewModel, root: dir)

            viewModel.sortOrder = [KeyPathComparator(\ScannedItem.name)]
            #expect(
                viewModel.filteredItems.map(\.name)
                    == ["Big.bin", "Medium.txt", "Report.pages", "Small.txt", "Tiny.txt"]
            )

            // The Modified column sorts by a non-optional Date; all files have a date here.
            viewModel.sortOrder = [KeyPathComparator(\ScannedItem.modifiedSortDate, order: .reverse)]
            #expect(viewModel.filteredItems.count == 5)
            #expect(viewModel.items.allSatisfy { $0.modifiedDate != nil })
        }
    }

    @Test @MainActor func clearFiltersResetsSearchAndStatus() async throws {
        try await withTemporaryDirectory { dir in
            try writeFile(in: dir, "Big.bin", bytes: 1_000)

            let viewModel = ScannerViewModel()
            try await loadScannedItems(into: viewModel, root: dir)

            viewModel.searchText = "zzz"
            viewModel.statusFilter = .cloudOnly
            #expect(viewModel.hasActiveFilters)

            viewModel.clearFilters()
            #expect(!viewModel.hasActiveFilters)
            #expect(viewModel.searchText == "")
            #expect(viewModel.statusFilter == .all)
            #expect(viewModel.filteredItems.count == 1)
        }
    }
}
