#if SILOQUY_REDESIGN
import SwiftData
import SwiftUI

/// Show metadata on Home, keeping the words private until a row is opened.
/// Full history remains the single place for search, export and deletion.
struct DevRecentHistory: View {
    let show: (ViewType) -> Void
    @State private var expandedID: UUID?
    @Query(Self.recentDescriptor()) private var recent: [Transcription]

    private static func recentDescriptor() -> FetchDescriptor<Transcription> {
        var fetch = FetchDescriptor<Transcription>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        fetch.fetchLimit = 3
        return fetch
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 20) {
                Text("Recent dictations")
                    .font(.system(size: 23, weight: .semibold, design: .serif))
                    .foregroundStyle(Color.siloquyInk)
                Spacer()
                Button {
                    show(.history)
                } label: {
                    Label("All history", systemImage: "magnifyingglass")
                }
                .buttonStyle(.link)
                .help("Search, export or delete dictations")
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.bottom, 12)

            if recent.isEmpty {
                Text(DevRetentionPolicy.current == .history(minutes: 0)
                     ? "Immediate deletion is on. New dictations won’t appear here."
                     : "Your first dictation will appear here. Open a recording to see or copy the words.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 14)
            } else {
                ForEach(recent) { item in
                    DevHistoryRow(item: item, expanded: expandedID == item.id) {
                        expandedID = expandedID == item.id ? nil : item.id
                    }
                    Divider()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            expandedID = nil
        }
    }
}

private struct DevHistoryRow: View {
    let item: Transcription
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .frame(width: 12)
                    Text(item.timestamp, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .fontWeight(.medium)
                        .monospacedDigit()
                    if !expanded {
                        Text(item.historyLabel).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if item.duration > 0 {
                        Text(item.duration.formatTiming()).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .frame(height: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? "Hide transcript" : "Reveal transcript")
            if !expanded, let text = item.historyText {
                CopyIconButton(textToCopy: text)
                    .accessibilityLabel(item.historyCopyLabel)
            }
        }

        if expanded {
            DevHistoryDetail(transcription: item)
                .padding(.leading, 24)
                .padding(.bottom, 16)
        }
    }
}
#endif
