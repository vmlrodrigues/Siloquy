#if SILOQUY_REDESIGN
import SwiftData
import SwiftUI

/// Show metadata on Home, keeping the words private until a row is opened.
/// Full history remains the single place for search, export and deletion.
struct DevRecentHistory: View {
    let show: (ViewType) -> Void
    @Environment(\.modelContext) private var modelContext
    @State private var expandedID: UUID?
    @State private var recent: [Transcription] = []

    static func recentDictations(in context: ModelContext) throws -> [Transcription] {
        // The store can skip obvious placeholders. History also understands
        // legacy imports, failed enhancements and whitespace-only results.
        let cancelled = TranscriptionStatus.canceled.rawValue
        var fetch = FetchDescriptor<Transcription>(
            predicate: #Predicate<Transcription> { item in
                (item.transcriptionStatus == nil || item.transcriptionStatus != cancelled) &&
                (item.text != "" || item.enhancedText != nil)
            },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        let pageSize = 12
        fetch.fetchLimit = pageSize
        var results: [Transcription] = []
        while true {
            let page = try context.fetch(fetch)
            for item in page where item.historyText != nil {
                results.append(item)
                if results.count == 3 { return results }
            }
            guard page.count == pageSize else { return results }
            fetch.fetchOffset = (fetch.fetchOffset ?? 0) + page.count
        }
    }

    private func refresh() {
        recent = (try? Self.recentDictations(in: modelContext)) ?? []
        if !recent.contains(where: { $0.id == expandedID }) { expandedID = nil }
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
                Text(DevRetentionPolicy.current.immediateDeletionMessage
                     ?? "Your first dictation will appear here. Open a recording to see or copy the words.")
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
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave, object: modelContext)) { _ in
            refresh()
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
