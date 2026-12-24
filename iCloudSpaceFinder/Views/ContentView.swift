import SwiftUI
import AppKit

struct ContentView: View {
    @State private var viewModel = ScannerViewModel()

    var body: some View {
        @Bindable var viewModel = viewModel

        VStack(spacing: 0) {
            ControlBar(viewModel: viewModel)
            Divider()

            if viewModel.phase == .finished, !viewModel.items.isEmpty {
                SummaryStrip(
                    summary: viewModel.summary,
                    filteredCount: viewModel.filteredItems.count,
                    hasActiveFilters: viewModel.hasActiveFilters,
                    customRootName: viewModel.customRoot?.lastPathComponent,
                    scanDuration: viewModel.lastScanDuration,
                    skippedCount: viewModel.skippedCount,
                    onResetRoot: { viewModel.clearCustomRoot() }
                )
                Divider()
            }

            if let message = viewModel.actionErrorMessage {
                ActionErrorBanner(message: message) {
                    viewModel.dismissActionError()
                }
            }

            mainContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 900, minHeight: 560)
        .alert(
            "Move to Trash?",
            isPresented: Binding(
                get: { viewModel.pendingTrashItem != nil },
                set: { isPresented in
                    if !isPresented {
                        viewModel.cancelTrash()
                    }
                }
            ),
            presenting: viewModel.pendingTrashItem
        ) { item in
            Button("Move to Trash", role: .destructive) {
                viewModel.confirmTrash(item)
            }
            Button("Cancel", role: .cancel) {
                viewModel.cancelTrash()
            }
        } message: { item in
            Text("“\(item.name)” (\(item.formattedSize)) will be moved to the Trash. Deleting from iCloud Drive removes it across all synced devices.")
        }
    }

    // MARK: - Main content states

    @ViewBuilder
    private var mainContent: some View {
        switch viewModel.phase {
        case .idle:
            WelcomeView(
                scanRootPath: viewModel.scanRootPathDisplay,
                onScan: { viewModel.startScan() },
                onChooseFolder: { viewModel.chooseFolder() }
            )
        case .scanning:
            ScanningView(
                progress: viewModel.progress,
                targetName: viewModel.scanRootDisplayName,
                onCancel: { viewModel.cancelScan() }
            )
        case .finished:
            if viewModel.items.isEmpty {
                PermissionPromptView(
                    kind: .noResults,
                    scanRootPath: viewModel.scanRootPathDisplay,
                    onOpenFullDiskAccess: { viewModel.openFullDiskAccessSettings() },
                    onChooseFolder: { viewModel.chooseFolder() },
                    onRescan: { viewModel.startScan() }
                )
            } else {
                resultsArea
            }
        case .failed(let error):
            PermissionPromptView(
                kind: .failure(error),
                scanRootPath: viewModel.scanRootPathDisplay,
                onOpenFullDiskAccess: { viewModel.openFullDiskAccessSettings() },
                onChooseFolder: { viewModel.chooseFolder() },
                onRescan: { viewModel.startScan() }
            )
        }
    }

    @ViewBuilder
    private var resultsArea: some View {
        if viewModel.filteredItems.isEmpty {
            NoResultsView(
                query: viewModel.searchText,
                statusFilter: viewModel.statusFilter,
                totalCount: viewModel.items.count,
                onClear: { viewModel.clearFilters() }
            )
        } else {
            ResultsTable(viewModel: viewModel)
        }
    }
}

// MARK: - Control bar

private struct ControlBar: View {
    @Bindable var viewModel: ScannerViewModel

    var body: some View {
        HStack(spacing: 12) {
            scanButton
                .fixedSize()

            Toggle("Include App Containers", isOn: $viewModel.includeAppContainers)
                .toggleStyle(.checkbox)
                .disabled(viewModel.phase.isScanning)
                .help("Also scan iCloud app containers (Pages, Keynote, Obsidian, …) under ~/Library/Mobile Documents")

            Spacer(minLength: 8)

            SearchField(text: $viewModel.searchText)

            Picker("Status", selection: $viewModel.statusFilter) {
                ForEach(StatusFilter.allCases) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
            .help("Filter results by storage status")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var scanButton: some View {
        if viewModel.phase.isScanning {
            Button(role: .cancel) {
                viewModel.cancelScan()
            } label: {
                Label("Cancel", systemImage: "stop.fill")
            }
            .keyboardShortcut(.cancelAction)
            .help("Stop the current scan")
        } else {
            Button {
                viewModel.startScan()
            } label: {
                Label(viewModel.phase == .idle ? "Scan" : "Rescan", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("r", modifiers: .command)
            .help("Scan \(viewModel.scanRootPathDisplay) for large files and packages (⌘R)")
        }
    }
}

private struct SearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .imageScale(.small)
            TextField("Search name or path", text: $text)
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        )
        .frame(width: 230)
    }
}

// MARK: - Summary strip

private struct SummaryStrip: View {
    let summary: ScanSummary
    let filteredCount: Int
    let hasActiveFilters: Bool
    let customRootName: String?
    let scanDuration: TimeInterval?
    let skippedCount: Int
    let onResetRoot: () -> Void

    var body: some View {
        HStack(spacing: 22) {
            SummaryMetric(
                title: "Total size",
                value: ScannedItem.formatBytes(summary.totalBytes),
                icon: "externaldrive",
                tint: .primary,
                help: "Logical size of every file found in the scanned folder. iCloud Photos, device backups, Mail, and Messages are not part of iCloud Drive and are not included."
            )
            SummaryMetric(
                title: "Items",
                value: summary.itemCount.formatted(),
                icon: "doc.on.doc",
                tint: .primary
            )
            SummaryMetric(
                title: "Local",
                value: ScannedItem.formatBytes(summary.localBytes),
                icon: "checkmark.circle.fill",
                tint: .green
            )
            SummaryMetric(
                title: "Cloud-only",
                value: ScannedItem.formatBytes(summary.cloudOnlyBytes),
                icon: "icloud",
                tint: .blue
            )
            if summary.partialBytes > 0 {
                SummaryMetric(
                    title: "Partial",
                    value: ScannedItem.formatBytes(summary.partialBytes),
                    icon: "circle.lefthalf.filled",
                    tint: .orange
                )
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 3) {
                if hasActiveFilters {
                    Text("Showing \(filteredCount.formatted()) of \(summary.itemCount.formatted())")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                }

                HStack(spacing: 8) {
                    if let scanDuration {
                        Text("Scanned in \(scanDuration.formatted(.number.precision(.fractionLength(1)))) s")
                    }
                    if skippedCount > 0 {
                        Text("· \(skippedCount) unreadable skipped")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let customRootName {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                        Text(customRootName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Use iCloud Drive", action: onResetRoot)
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Currently scanning a custom folder. Click to return to the default iCloud Drive location.")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

private struct SummaryMetric: View {
    let title: String
    let value: String
    let icon: String
    let tint: Color
    var help: String = ""

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .imageScale(.small)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Text(value)
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .help(help.isEmpty ? title : help)
    }
}

private struct ActionErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.callout)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("Dismiss", action: onDismiss)
                .buttonStyle(.link)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}

// MARK: - Results table

private struct ResultsTable: View {
    @Bindable var viewModel: ScannerViewModel

    var body: some View {
        Table(viewModel.filteredItems, selection: $viewModel.selection, sortOrder: $viewModel.sortOrder) {
            TableColumn("Name", value: \.name) { item in
                HStack(spacing: 6) {
                    Image(systemName: item.isPackage ? "shippingbox" : "doc")
                        .foregroundStyle(.secondary)
                        .imageScale(.small)
                        .frame(width: 16)
                    Text(item.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help(item.name)
            }
            .width(min: 180, ideal: 260)

            TableColumn("Location", value: \.relativePath) { item in
                Text(item.relativeDirectoryPath)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.relativePath)
            }
            .width(min: 140, ideal: 220)

            TableColumn("Size", value: \.size) { item in
                Text(item.formattedSize)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 80, ideal: 100, max: 140)

            TableColumn("Status", value: \.status) { item in
                StatusBadge(status: item.status)
            }
            .width(min: 100, ideal: 110, max: 130)

            TableColumn("Modified", value: \.modifiedSortDate) { item in
                Text(item.formattedModifiedDate)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .width(min: 120, ideal: 140, max: 170)
        }
        .contextMenu(forSelectionType: ScannedItem.ID.self) { ids in
            contextMenu(for: ids)
        } primaryAction: { ids in
            // Double-click reveals the item in Finder.
            if ids.count == 1, let item = viewModel.item(withID: ids.first) {
                viewModel.revealInFinder(item)
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for ids: Set<ScannedItem.ID>) -> some View {
        if ids.count == 1, let item = viewModel.item(withID: ids.first) {
            Button {
                viewModel.revealInFinder(item)
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }

            Button {
                viewModel.copyPath(item)
            } label: {
                Label("Copy Path", systemImage: "doc.on.doc")
            }

            Divider()

            Button(role: .destructive) {
                viewModel.requestTrash(item)
            } label: {
                Label("Move to Trash…", systemImage: "trash")
            }
        }
    }
}

// MARK: - Welcome

private struct WelcomeView: View {
    let scanRootPath: String
    let onScan: () -> Void
    let onChooseFolder: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "icloud")
                .font(.system(size: 56, weight: .regular))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("iCloud Space Finder")
                    .font(.title.weight(.semibold))
                Text("Find the largest files and packages in your iCloud Drive — without downloading anything.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
            }

            VStack(alignment: .leading, spacing: 10) {
                FeatureRow(icon: "eye.slash", text: "Reads metadata only — cloud-only files stay in the cloud.")
                FeatureRow(icon: "shippingbox", text: "Packages like .pages, .key, .numbers, .rtfd and .logicx are measured as one item.")
                FeatureRow(icon: "folder", text: "Reveal in Finder, copy the path, or move large items to the Trash.")
            }
            .padding(.vertical, 4)

            HStack(spacing: 12) {
                Button(action: onScan) {
                    Label("Scan iCloud Drive", systemImage: "magnifyingglass")
                        .frame(minWidth: 150)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button(action: onChooseFolder) {
                    Label("Choose Folder…", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .padding(.top, 4)

            Text("Default scan target: \(scanRootPath)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FeatureRow: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.tint)
                .frame(width: 18)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Scanning

private struct ScanningView: View {
    let progress: ScanProgress
    let targetName: String
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)

            Text("Scanning \(targetName)…")
                .font(.title3.weight(.medium))

            Text("\(progress.scannedCount.formatted()) entries inspected · \(progress.itemsFound.formatted()) items found · \(ScannedItem.formatBytes(progress.bytesFound)) so far")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .multilineTextAlignment(.center)

            if !progress.currentItemName.isEmpty {
                Text(progress.currentItemName)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 420)
            }

            Button("Cancel Scan", role: .cancel, action: onCancel)
                .controlSize(.large)
                .padding(.top, 4)

            Text("Reading metadata only — cloud-only files are never downloaded.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Permission / empty / error prompt

private enum PermissionPromptKind {
    case noResults
    case failure(ScanError)
}

private struct PermissionPromptView: View {
    let kind: PermissionPromptKind
    let scanRootPath: String
    let onOpenFullDiskAccess: () -> Void
    let onChooseFolder: () -> Void
    let onRescan: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: iconName)
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(iconTint)
                .accessibilityHidden(true)

            Text(title)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)

            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 560)
                .fixedSize(horizontal: false, vertical: true)

            Text(scanRootPath)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .textSelection(.enabled)

            HStack(spacing: 12) {
                if showsFullDiskAccessButton {
                    Button(action: onOpenFullDiskAccess) {
                        Label("Open Full Disk Access…", systemImage: "gearshape")
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Opens System Settings → Privacy & Security → Full Disk Access. Enable iCloud Space Finder, then Rescan.")
                }

                if showsFullDiskAccessButton {
                    Button(action: onChooseFolder) {
                        Label("Choose Folder…", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button(action: onChooseFolder) {
                        Label("Choose Folder…", systemImage: "folder")
                    }
                    .buttonStyle(.borderedProminent)
                }

                if case .failure = kind {
                    Button("Try Again", action: onRescan)
                        .buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
            .padding(.top, 4)

            if showsFullDiskAccessButton {
                Text("After granting Full Disk Access, press Rescan (⌘R). If macOS asks, quit and reopen the app first.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var showsFullDiskAccessButton: Bool {
        switch kind {
        case .noResults:
            return true
        case .failure(let error):
            switch error {
            case .permissionDenied, .rootNotFound:
                return true
            case .rootNotDirectory, .failed:
                return false
            }
        }
    }

    private var iconName: String {
        switch kind {
        case .noResults:
            return "magnifyingglass"
        case .failure(let error):
            switch error {
            case .permissionDenied:
                return "lock.shield"
            case .rootNotFound:
                return "exclamationmark.triangle"
            case .rootNotDirectory:
                return "folder"
            case .failed:
                return "exclamationmark.triangle"
            }
        }
    }

    private var iconTint: Color {
        switch kind {
        case .noResults:
            return .secondary
        case .failure(let error):
            switch error {
            case .permissionDenied, .rootNotFound:
                return .orange
            case .rootNotDirectory, .failed:
                return .red
            }
        }
    }

    private var title: String {
        switch kind {
        case .noResults:
            return "No Files Found"
        case .failure(let error):
            switch error {
            case .permissionDenied:
                return "Full Disk Access Needed"
            case .rootNotFound:
                return "iCloud Drive Not Found"
            case .rootNotDirectory:
                return "Not a Folder"
            case .failed:
                return "Scan Failed"
            }
        }
    }

    private var message: String {
        switch kind {
        case .noResults:
            return "The scan finished without finding any files. If there are files in iCloud Drive, the app may not have permission to read ~/Library/Mobile Documents. Grant Full Disk Access below, or choose a folder to scan instead."
        case .failure(let error):
            switch error {
            case .permissionDenied:
                return "macOS blocked access to the iCloud Drive folder. Grant Full Disk Access to iCloud Space Finder in System Settings → Privacy & Security → Full Disk Access, then press Rescan. Scanning reads file metadata only — nothing is downloaded."
            case .rootNotFound:
                return "The iCloud Drive folder couldn't be found. Make sure iCloud Drive is turned on in System Settings → Apple Account → iCloud → iCloud Drive, or choose a different folder to scan."
            case .rootNotDirectory:
                return "The selected path is not a folder. Choose a folder to scan instead."
            case .failed(_, let reason):
                return "The folder couldn't be scanned: \(reason)"
            }
        }
    }
}

// MARK: - No filter matches

private struct NoResultsView: View {
    let query: String
    let statusFilter: StatusFilter
    let totalCount: Int
    let onClear: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No Matching Files")
                .font(.title3.weight(.semibold))
            Text(descriptionText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Button("Clear Search & Filters", action: onClear)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var descriptionText: String {
        var parts: [String] = []
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            parts.append("matching “\(trimmed)”")
        }
        switch statusFilter {
        case .all:
            break
        case .cloudOnly:
            parts.append("with status Cloud-only")
        case .local:
            parts.append("with status Local")
        }
        let filterText = parts.isEmpty ? "the current filters" : parts.joined(separator: " ")
        return "None of the \(totalCount.formatted()) scanned items match \(filterText)."
    }
}
