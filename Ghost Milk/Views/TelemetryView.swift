import SwiftUI

struct TelemetryView: View {
    @EnvironmentObject var app: AppController
    @ObservedObject var hub = TelemetryHub.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    phaseCard
                    gaugeGrid
                    residencyCard
                    flowCard
                    privacyNote
                }
                .padding(12)
            }
            .background(Theme.ink)
            .navigationTitle("Telemetry")
        }
    }

    private var phaseCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle()
                    .fill(app.engine.state == .generating ? Theme.accent : Theme.textSecondary)
                    .frame(width: 8, height: 8)
                Text(hub.snapshot.phase)
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(app.engine.loadedModelName ?? "no model")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Text("Engine state: " + app.engine.state.rawValue)
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
        }
        .ghostCard()
    }

    private var gaugeGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            gauge("tok/s decode", String(format: "%.1f", hub.snapshot.tokensPerSecond))
            gauge("footprint (charged)", String(format: "%.0f MB", hub.snapshot.footprintMB))
            gauge("resident", String(format: "%.0f MB", hub.snapshot.residentMB))
            gauge("page-ins", String(format: "%.0f MB", hub.snapshot.pageInsMB))
            gauge("MTP acceptance", hub.snapshot.mtpActive
                  ? String(format: "%.0f%%", hub.snapshot.mtpAcceptance * 100) : "off")
            gauge("context",
                  String(hub.snapshot.contextUsed) + " / " + String(hub.snapshot.contextLength))
        }
    }

    private func gauge(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ghostCard()
    }

    private var residencyCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Residency").font(.headline).foregroundStyle(Theme.textPrimary)
            Text(app.settingsStore.settings.residency.title)
                .font(.subheadline)
                .foregroundStyle(Theme.accent)
            Text(app.settingsStore.settings.residency.blurb)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
            Text("Est. footprint " + app.settingsStore.settings.residency.memoryEstimate)
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
        }
        .ghostCard()
    }

    private var flowCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Layer flow").font(.headline).foregroundStyle(Theme.textPrimary)
            if hub.recentFlow.isEmpty {
                Text("Start a generation to watch the streaming pipeline.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
            ForEach(Array(hub.recentFlow.suffix(12).enumerated().reversed()), id: \.offset) { _, event in
                HStack(spacing: 8) {
                    Text("#" + String(event.step))
                        .font(.caption2.monospaced())
                        .foregroundStyle(Theme.accentDim)
                        .frame(width: 48, alignment: .leading)
                    Text(event.residencyDescription)
                        .font(.caption2)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                }
            }
        }
        .ghostCard()
    }

    private var privacyNote: some View {
        Text("All numbers are measured on this device. Charged footprint is what iOS holds the app to; mmapped clean file pages stay outside it — that is the SSD streaming trick.")
            .font(.caption2)
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 4)
    }
}
