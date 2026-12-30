import SwiftUI

private func elapsed(_ seconds: Double) -> String {
    if seconds < 0.001 { return "<1 ms" }
    if seconds < 1 { return "\(Int((seconds * 1000).rounded())) ms" }
    return seconds.formatted(.number.precision(.fractionLength(2))) + " s"
}

struct DiagnosticsView: View {
    @ObservedObject private var sessions = DiagnosticSessions.shared
    @ObservedObject private var log = DiagnosticLog.shared
    @State private var clearing = false

    var body: some View {
        List {
            if sessions.storageFailed {
                Text("Couldn’t access saved timings. Recent changes may be temporary.").foregroundStyle(.secondary)
            }
            if sessions.runs.isEmpty {
                ContentUnavailableView("No timings yet", systemImage: "stopwatch",
                    description: Text("Dictate with the Action Button or in Siloquy. Timings start with this build."))
                    .listRowBackground(Color.clear)
            } else {
                ComparisonSection(runs: sessions.runs)
                Section("Latest attempts · All settings") {
                    ForEach(sessions.runs.prefix(5)) { run in
                        LinkToMeasurement(run: run)
                    }
                    if sessions.runs.count > 5 {
                        NavigationLink("All attempts") {
                            List(sessions.runs) { LinkToMeasurement(run: $0) }
                                .scrollContentBackground(.hidden).background(Color.paper)
                                .navigationTitle("All attempts")
                        }
                    }
                }
            }
            Section {
                NavigationLink("Event log") {
                    List {
                        ForEach(Array(log.lines.enumerated().reversed()), id: \.offset) { _, line in
                            Text(line).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    .overlay {
                        if log.lines.isEmpty { ContentUnavailableView("No events", systemImage: "list.bullet") }
                    }
                    .navigationTitle("Event log").navigationBarTitleDisplayMode(.inline)
                }
                if !sessions.runs.isEmpty {
                    ShareLink(item: TimingReport(runs: sessions.runs),
                              preview: SharePreview("Siloquy timings", icon: Image(systemName: "tablecells"))) {
                        Label("Share timings", systemImage: "square.and.arrow.up")
                    }
                }
                if !sessions.runs.isEmpty || !log.lines.isEmpty || sessions.storageFailed {
                    Button("Clear diagnostics", role: .destructive) { clearing = true }
                }
            } footer: {
                Text("This iPhone keeps up to 100 attempts and 300 events. Timings follow your History retention setting. The CSV includes all attempts, model details, language and outcomes. It omits words, audio, dates and events.")
            }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden).background(Color.paper)
        .confirmationDialog("Clear all timings and events?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Clear timings and events", role: .destructive) { sessions.clear(); log.clear() }
        } message: { Text("Your dictations will stay in History.") }
    }
}

private struct ComparisonSection: View {
    enum Metric: String, CaseIterable {
        case raw = "Original", ready = "Refined", copy = "Copied"
        var field: KeyPath<DictationMetrics, Double?> {
            switch self {
            case .raw: \.stopToRaw
            case .ready: \.stopToReady
            case .copy: \.stopToCopy
            }
        }
        var explanation: String {
            switch self {
            case .raw: "Stop to original text, including any remaining wait for the model."
            case .ready: "Stop to finished text, including refinement."
            case .copy: "Stop to copy confirmation, including time spent approving prompts."
            }
        }
    }
    enum Length: String, CaseIterable {
        case all = "All lengths", short = "Under 10 s", medium = "10–30 s", long = "Over 30 s"
        func includes(_ seconds: Double) -> Bool {
            switch self {
            case .all: true
            case .short: seconds < 10
            case .medium: (10...30).contains(seconds)
            case .long: seconds > 30
            }
        }
    }
    let runs: [DictationMetrics]
    @State private var selected: ModelComparison.Group?
    @State private var metric: Metric = .raw
    @State private var length: Length = .all
    @State private var modelUse: ModelComparison.ModelUse = .all
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let comparison = ModelComparison(runs)
        let group = selected.flatMap { comparison.groups.contains($0) ? $0 : nil } ?? comparison.groups.first
        Section {
            if let group {
                let canFilterLoad = comparison.samples.contains { ModelComparison.Group($0) == group && $0.model != .apple }
                let rows = comparison.rows(for: group, modelUse: canFilterLoad ? modelUse : .all, length: length.includes)
                let current = metric == .ready && group.output == .original ? Metric.raw : metric
                VStack(alignment: .leading, spacing: 16) {
                    if comparison.groups.count > 1 {
                        Menu {
                            ForEach(comparison.groups, id: \.self) { item in
                                Button {
                                    selected = item
                                    length = .all
                                    metric = .raw
                                    modelUse = .all
                                } label: {
                                    let name = item.label + " · " + item.build
                                    if item == group { Label(name, systemImage: "checkmark") }
                                    else { Text(name) }
                                }
                            }
                        } label: {
                            HStack { Text(group.label).fixedSize(horizontal: false, vertical: true); Image(systemName: "chevron.down") }
                        }.buttonStyle(.borderless)
                            .accessibilityLabel("Compare sessions, \(group.label)")
                            .accessibilityIdentifier("comparisonGroup")
                    } else { Text(group.label).foregroundStyle(.secondary) }
                    if comparison.groups.count > 1 || group.build != DictationMetrics.currentBuild {
                        Text("Siloquy " + group.build).font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("Time after Stop", selection: Binding(get: { current }, set: { metric = $0 })) {
                        Text(Metric.raw.rawValue).tag(Metric.raw)
                        if group.output == .refined { Text(Metric.ready.rawValue).tag(Metric.ready) }
                        Text(Metric.copy.rawValue).tag(Metric.copy)
                    }.pickerStyle(.segmented)
                    if rows.isEmpty {
                        Text("No matches. Try another filter.").foregroundStyle(.secondary)
                    } else {
                        let longest = rows.compactMap { $0.median(current.field) }.max() ?? 0
                        ForEach(rows) { row in
                            if let value = row.median(current.field) {
                                modelRow(row, value: value, longest: longest)
                            }
                        }
                    }
                }.padding(.vertical, 4)
                Picker("Recording", selection: $length) {
                    ForEach(Length.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.menu)
                if canFilterLoad {
                    Picker("Model load", selection: $modelUse) {
                        ForEach(ModelComparison.ModelUse.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.menu)
                }
            } else {
                Text("Dictate in Siloquy or use the Dictate with Siloquy shortcut. Comparisons start after a successful save and confirmed copy.").foregroundStyle(.secondary)
            }
        } header: {
            Text("Median wait after Stop")
        } footer: {
            if let group {
                let current = metric == .ready && group.output == .original ? Metric.raw : metric
                Text(current.explanation + " Only confirmed copies with matching settings appear here." +
                     (modelUse == .all ? "" : " Apple Speech is excluded because iOS manages its model."))
            }
        }
    }

    private func modelRow(_ row: ModelComparison.Row, value: Double, longest: Double) -> some View {
        let count = row.samples.count
        let duration = row.median(\.recording) ?? 0
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: 7) {
            layout {
                Text(row.id.rawValue).font(.headline)
                if !typeSize.isAccessibilitySize { Spacer() }
                Text(elapsed(value)).monospacedDigit().fontWeight(.semibold)
            }
            GeometryReader { proxy in
                Capsule().fill(Color.secondary.opacity(0.14))
                    .overlay(alignment: .leading) {
                        Capsule().fill(Color.ember.gradient)
                            .frame(width: proxy.size.width * min(1, value / max(longest, 0.001)))
                    }
            }.frame(height: 6).accessibilityHidden(true)
            Text("\(count) \(count == 1 ? "sample" : "samples") · \(elapsed(duration)) median recording")
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }
}

private struct LinkToMeasurement: View {
    let run: DictationMetrics
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        NavigationLink {
            MeasurementDetail(runID: run.id)
        } label: {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                VStack(alignment: .leading, spacing: 4) {
                    Text(run.model.rawValue).font(.headline)
                    Text(run.date.formatted(date: .abbreviated, time: .standard) + " · " + run.route.rawValue)
                        .foregroundStyle(.secondary).font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 2) }
                if let delay = run.stopToCopy, run.comparable {
                    VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing) {
                        Text(elapsed(delay)).monospacedDigit()
                        Text("to copy").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(run.saveFailed ? "Save failed" : run.output == .fallback && run.outcome == .copied ? "Fallback" : run.outcome.rawValue)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 3)
        }.accessibilityIdentifier("attempt-\(run.id)")
    }
}

struct HistoryTimingLink: View {
    @ObservedObject private var sessions = DiagnosticSessions.shared
    let date: Date
    var body: some View {
        if let run = sessions.runs.first(where: { $0.historyDate == date }) {
            NavigationLink {
                MeasurementDetail(runID: run.id)
            } label: {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Dictation timings")
                            Text(run.model.rawValue).font(.subheadline).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "stopwatch") }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote)
                }.frame(minHeight: 44)
            }.accessibilityLabel("Dictation timings, \(run.model.rawValue)")
                .accessibilityIdentifier("historyTimings")
        }
    }
}

private struct MeasurementDetail: View {
    @ObservedObject private var sessions = DiagnosticSessions.shared
    let runID: UUID
    var body: some View {
        List {
            if let run = sessions.runs.first(where: { $0.id == runID }) {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(run.model.rawValue).font(.editorial)
                        Text(run.date.formatted(date: .abbreviated, time: .standard) + " · " + run.route.rawValue)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.vertical, 3)
                    LabeledContent("Result", value: run.outcome.rawValue)
                    LabeledContent("Language setting", value: run.languageName)
                    if let output = run.output { LabeledContent("Output", value: output.rawValue) }
                    else { LabeledContent("Requested", value: run.requested.rawValue) }
                    timing("Total time", run.elapsedToFailure)
                    if let point = run.failurePoint { LabeledContent("Failed during", value: point.rawValue) }
                    if run.saveFailed && run.failure != .save { Text("Couldn’t save to History.") }
                    if let issue = run.failure, issue != .interruptedSaved {
                        if run.failurePoint == .loading { Text("Siloquy couldn’t load this model. Try another speech model in Settings.") }
                        else if run.failurePoint == .audio { Text("Siloquy couldn’t read the temporary recording.") }
                        else { Text(issue.localizedDescription) }
                    }
                }
                if run.stopToRaw != nil {
                    Section {
                        timing("Original text", run.stopToRaw)
                        if run.refinement != nil { timing("Finished output", run.stopToReady) }
                        timing("Ready for Shortcuts", run.stopToHandoff)
                        timing("Copy confirmed", run.stopToCopy)
                    } header: { Text("Time from Stop") } footer: {
                        if run.outcome == .unconfirmed { Text("Shortcuts hasn’t confirmed this copy. It may still have succeeded.") }
                        else if run.route == .shortcut && run.stopToCopy != nil { Text("Copy includes any wait for clipboard permission. Paste happens separately.") }
                    }
                }
                Section {
                    timing("Startup", run.startup)
                    timing("Recording", run.recording)
                    if let load = run.load {
                        if let time = run.modelLoad {
                            timing("Load model", time)
                            if run.modelWait == 0 { LabeledContent("Wait for model", value: "None") }
                            else { timing("Wait for model", run.modelWait) }
                        }
                        else { LabeledContent("Model loading", value: load.rawValue) }
                    }
                    timing(run.streamed ? "Finalise live speech" : "Transcription", run.recognition)
                    timing("Refine wording", run.refinement)
                    timing("Wait for Shortcuts", run.handoffToCopy)
                } header: { Text("Individual stages") } footer: {
                    if run.modelWait != nil {
                        Text("Loading can overlap recording. Only the remaining wait delays transcription.")
                    }
                    Text("Siloquy " + run.build + (run.streamed ? " · Apple Speech works while you speak. Only the final wait is shown." : ""))
                }
            } else {
                ContentUnavailableView("Timings unavailable", systemImage: "stopwatch")
            }
        }
        .navigationTitle("Dictation details").navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden).background(Color.paper)
    }

    @ViewBuilder private func timing(_ title: String, _ value: Double?) -> some View {
        if let value { LabeledContent(title, value: elapsed(value)).monospacedDigit() }
    }
}
