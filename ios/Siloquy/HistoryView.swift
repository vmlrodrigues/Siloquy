import SwiftUI
import SwiftData

struct RecentList: View {
    @EnvironmentObject private var model: DictationViewModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var path: [ContentView.Page]
    @Query private var recent: [DictationEntry]

    init(path: Binding<[ContentView.Page]>) {
        _path = path
        var query = FetchDescriptor<DictationEntry>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        query.fetchLimit = 4
        _recent = Query(query)
    }

    var body: some View {
        let rows = recent.dropFirst(model.showingSavedResult ? 1 : 0).prefix(3)
        if !rows.isEmpty {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 14))
            VStack(alignment: .leading, spacing: 8) {
                layout {
                    Text("Recent").font(.title2.bold())
                    if !typeSize.isAccessibilitySize { Spacer() }
                    Button("All history") { path.append(.history) }.frame(minHeight: 44)
                }
                ForEach(rows) { row in
                    Divider()
                    layout {
                        NavigationLink { EntryView(entry: row) } label: { EntryLabel(entry: row) }
                            .buttonStyle(.plain)
                        CopyButton(text: row.displayText)
                    }
                }
            }
        }
    }
}

struct HistoryView: View {
    @EnvironmentObject private var model: DictationViewModel
    @Environment(\.modelContext) private var context
    @Query(sort: \DictationEntry.createdAt, order: .reverse) private var entries: [DictationEntry]
    @State private var query = ""
    @State private var failed = false
    private var filtered: [DictationEntry] {
        entries.filter { query.isEmpty || $0.displayText.localizedCaseInsensitiveContains(query) ||
            $0.rawText.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List(filtered) { entry in
            NavigationLink { EntryView(entry: entry) } label: { EntryLabel(entry: entry) }
            .swipeActions(edge: .leading) { CopyButton(text: entry.displayText) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    let date = entry.createdAt
                    context.delete(entry)
                    do {
                        try context.save()
                        model.diagnostics.remove(historyDate: date)
                        model.forgetResult()
                    }
                    catch { context.rollback(); failed = true }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Color.paper)
        .overlay {
            if !Persistence.available { ContentUnavailableView("History unavailable", systemImage: "exclamationmark.triangle") }
            else if entries.isEmpty {
                ContentUnavailableView("No dictations yet", systemImage: "waveform",
                    description: Text("Your saved dictations will appear here."))
            } else if filtered.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .alert("Couldn’t delete this dictation", isPresented: $failed) { Button("OK") {} }
        .searchable(text: $query, prompt: "Search dictations")
        .navigationTitle("History")
    }
}

private struct EntryLabel: View {
    let entry: DictationEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(.secondary)
            Text(entry.displayText).lineLimit(2).multilineTextAlignment(.leading)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
    }
}

private struct EntryView: View {
    let entry: DictationEntry
    @State private var original = false
    var body: some View {
        let text = original ? entry.rawText : entry.displayText
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(entry.createdAt.formatted(date: .long, time: .shortened)).foregroundStyle(.secondary)
                if entry.usedEnhancement {
                    Picker("Version", selection: $original) {
                        Text("Refined").tag(false)
                        Text("Original").tag(true)
                    }.pickerStyle(.segmented)
                }
                Text(text).font(.title3).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                CopyButton(text: text)
                HistoryTimingLink(date: entry.createdAt)
            }.padding(22)
        }.background(Color.paper).navigationTitle("Dictation").navigationBarTitleDisplayMode(.inline)
    }
}

struct AppSettings: View {
    @EnvironmentObject private var model: DictationViewModel
    @Environment(\.modelContext) private var context
    @Binding var setup: Bool
    @AppStorage("historyRetention") private var retention = HistoryRetention.month
    @AppStorage(OutputMode.key) private var output = OutputMode.original
    @State private var pending: HistoryRetention?
    @State private var clear = false
    @State private var failed = false

    var body: some View {
        Form {
            Section {
                SpeechLanguageButton()
                Text(model.languageGuidance).font(.footnote).foregroundStyle(.secondary)
                if !model.languageReady && model.permission == .granted {
                    if model.preparing { ProgressView("Preparing speech…") }
                    else { Button("Prepare offline speech") { Task { await model.prepare() } }.disabled(model.busy) }
                    if let issue = model.issue { Text(issue.localizedDescription).font(.footnote) }
                }
                Picker("Output", selection: $output) {
                    ForEach(OutputMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode).disabled(mode == .refined && model.refinementIssue != nil)
                    }
                }
            } header: { Text("Dictation") } footer: {
                Text(model.refinementIssue ?? "Refine wording uses Apple Intelligence. If it can’t finish, you’ll get the original transcript.")
            }
            Section("Setup") {
                if model.ready {
                    NavigationLink("Action Button") { ScrollView { ActionButtonGuide().padding(22) }.background(Color.paper) }
                } else {
                    Button("Finish dictation setup") { setup = true }.disabled(model.busy)
                }
                LabeledContent("Microphone", value: model.permission == .granted ? "Allowed" : "Off")
                LabeledContent("Live Activities", value: model.activities ? "Allowed" : "Off")
                if !model.activities || model.permission == .denied { OpenSettings() }
                if model.ready { Button("Replay setup") { setup = true }.disabled(model.busy) }
            }
            Section {
                Picker("Keep dictations", selection: Binding(get: { retention }, set: select)) {
                    ForEach(HistoryRetention.allCases) { Text($0.label).tag($0) }
                }
                Button("Clear history", role: .destructive) { clear = true }
                    .confirmationDialog("Delete all saved dictations and timings? This can’t be undone.", isPresented: $clear,
                                        titleVisibility: .visible) {
                        Button("Delete all dictations", role: .destructive) {
                            do {
                                try context.delete(model: DictationEntry.self)
                                try context.save()
                                model.diagnostics.clear()
                                model.discardRecovery()
                                model.forgetResult()
                            } catch { context.rollback(); failed = true }
                        }
                    }
            } header: { Text("History") } footer: {
                Text("Siloquy saves text and recent timings. If speech files are missing during recovery, temporary audio is available for 10 minutes. Clearing history also removes pending recovery and timings. Your clipboard stays unchanged.")
            }
            Section {
                NavigationLink("Diagnostics") { DiagnosticsView() }
                NavigationLink(AppDocument.privacy.title) { DocumentView(document: .privacy) }
                NavigationLink("Open-source licences") { LicencesView() }
                LabeledContent("Siloquy", value: DictationMetrics.currentBuild)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.paper)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove dictations older than \(pending?.label ?? "")?",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { choice in
            Button("Keep \(choice.label)", role: .destructive) { retention = choice; model.forgetResult() }
        }
        .alert("Couldn’t clear history", isPresented: $failed) { Button("OK") {} }
    }

    private func select(_ new: HistoryRetention) {
        if new.shortens(retention) { pending = new }
        else { retention = new }
    }
}
