import SwiftUI

/// Pill-shaped badge showing whether an item is Local, Partial, or Cloud-only.
struct StatusBadge: View {
    let status: StorageStatus

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text(status.label)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.15)))
        .foregroundStyle(tint)
        .overlay(Capsule().stroke(tint.opacity(0.35), lineWidth: 0.5))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Status: \(status.label)")
        .help(helpText)
    }

    private var tint: Color {
        switch status {
        case .local: return .green
        case .partial: return .orange
        case .cloudOnly: return .blue
        }
    }

    private var helpText: String {
        switch status {
        case .local:
            return "Stored locally and up to date"
        case .partial:
            return "Partially downloaded, downloading, or storage status unknown"
        case .cloudOnly:
            return "Stored in iCloud only (not downloaded)"
        }
    }
}
