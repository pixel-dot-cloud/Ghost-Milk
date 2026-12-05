import SwiftUI

/// Time travel: the fork tree of the current conversation family, with each
/// branch's Warm Start state and one-tap switching.
struct BranchTreeView: View {
    @EnvironmentObject var app: AppController
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var hub = TelemetryHub.shared

    @State private var fingerprint: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                contextCard
                tree
            }
            .padding(12)
        }
        .background(Theme.ink)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .principal) { header }
            ToolbarItem(placement: .topBarLeading) { backButton }
        }
        .safeAreaInset(edge: .bottom) { newBranchButton }
        .task { fingerprint = await app.engine.currentFingerprint() }
    }

    // MARK: - Derived

    private var current: Conversation? {
        app.chatStore.current ?? app.chatStore.conversations.first
    }

    private var root: Conversation? {
        current.map { app.chatStore.familyRoot(for: $0) }
    }

    private var branches: [Conversation] {
        guard let root else { return [] }
        return app.chatStore.branches(from: root)
    }

    private func isWarm(_ branch: Conversation) -> Bool {
        guard let fingerprint,
              branch.stateFingerprint == fingerprint,
              branch.stateFile != nil,
              branch.stateTokenCount > 0 else { return false }
        return true
    }

    private var contextUsed: Int { hub.snapshot.contextUsed }
    private var contextTotal: Int { max(hub.snapshot.contextLength, 1) }
    private var contextPercent: Int {
        min(100, Int(round(Double(contextUsed) / Double(contextTotal) * 100)))
    }

    private var baseLine: String {
        "Base • " + String(contextUsed / 1024) + "/" + String(contextTotal / 1024) + "K tokens"
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 2) {
            Text(current?.title ?? "Branches")
                .font(.headline)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Text("\(branches.count) branches • \(branches.reduce(0) { $0 + $1.messages.count }) messages")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private var backButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "chevron.left")
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 36, height: 36)
                .background(Color.white.opacity(0.06), in: Circle())
                .overlay(Circle().strokeBorder(Theme.cardStroke, lineWidth: 1))
        }
    }

    // MARK: - Context in use

    private var contextCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "cylinder.fill")
                    .font(.body)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 40, height: 40)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Theme.cardStroke, lineWidth: 1))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Context in use")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(baseLine)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Text("\(contextPercent)%")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(Theme.accent)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.06))
                    Capsule().fill(Theme.accent)
                        .frame(width: max(6, geo.size.width * Double(contextPercent) / 100))
                }
            }
            .frame(height: 5)
        }
        .ghostCard()
    }

    // MARK: - The tree

    private var tree: some View {
        VStack(spacing: 10) {
            let list = branches
            ForEach(Array(list.enumerated()), id: \.element.id) { index, branch in
                BranchRow(
                    branch: branch,
                    active: branch.id == app.chatStore.currentID,
                    warm: isWarm(branch),
                    first: index == 0,
                    last: index == list.count - 1
                ) {
                    app.chatStore.currentID = branch.id
                    dismiss()
                }
            }
        }
    }

    // MARK: - New branch

    private var newBranchButton: some View {
        Button {
            if let current {
                let index = max(0, current.messages.count - 1)
                _ = app.chatStore.branch(current, at: index)
            }
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "plus")
                    .font(.body.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.08), in: Circle())
                Text("New branch from latest message")
                    .font(.body.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Theme.cardStroke, lineWidth: 1))
            .foregroundStyle(Theme.textPrimary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.ink)
    }
}

// MARK: - Row

private struct BranchRow: View {
    var branch: Conversation
    var active: Bool
    var warm: Bool
    var first: Bool
    var last: Bool
    var onTap: () -> Void

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE, MMM d"
        return f
    }()

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            rail
            Button(action: onTap) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(branch.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Text("\(branch.messages.count) messages")
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                        Text(Self.formatter.string(from: branch.createdAt))
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 8)
                    stateChip
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(14)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(active ? Theme.accent : Theme.cardStroke,
                                      lineWidth: active ? 1.5 : 1)
                )
            }
            .buttonStyle(.plain)
        }
    }

    /// Vertical connector rail with a node dot for this branch.
    private var rail: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Theme.cardStroke)
                .frame(width: 1.5)
                .frame(maxHeight: first ? 0 : .infinity)
            nodeDot
                .padding(.vertical, 3)
            Rectangle()
                .fill(Theme.cardStroke)
                .frame(width: 1.5)
                .frame(maxHeight: last ? 0 : .infinity)
        }
        .frame(width: 16)
    }

    @ViewBuilder
    private var nodeDot: some View {
        if active {
            Circle()
                .fill(Theme.accent)
                .frame(width: 10, height: 10)
        } else {
            Circle()
                .strokeBorder(Theme.textSecondary, lineWidth: 1.5)
                .frame(width: 10, height: 10)
        }
    }

    private var stateChip: some View {
        VStack(alignment: .leading, spacing: 1) {
            if warm {
                HStack(spacing: 4) {
                    Circle().fill(Theme.accent).frame(width: 5, height: 5)
                    Text("Warm")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(Theme.accent)
                Text("Instant resume")
                    .font(.caption2)
                    .foregroundStyle(Theme.accent.opacity(0.8))
            } else {
                HStack(spacing: 4) {
                    Circle().fill(Theme.textSecondary).frame(width: 5, height: 5)
                    Text("Needs re-prefill")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(warm ? Theme.accent.opacity(0.12) : Color.white.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
