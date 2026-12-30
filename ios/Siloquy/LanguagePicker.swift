import SwiftUI

extension DictationViewModel {
    var languageGuidance: String {
        switch selectedLanguage {
        case .nano(.automatic):
            "Cohere Nano detects one of \(NanoLanguage.allCases.count - 1) languages each time. Choose other languages manually."
        case .nano:
            "Cohere Nano will use \(selectedLanguage.name) until you change it. Choose Auto-detect to switch languages between dictations."
        case .apple:
            languageReady ? "Apple Speech is ready offline. This language stays selected until you change it."
                : "iOS may need to download speech files once."
        }
    }
}

struct HomeLanguage: View {
    @EnvironmentObject private var model: DictationViewModel
    var body: some View {
        VStack(spacing: 4) {
            SpeechLanguageButton(home: true)
            Text(model.switchingTo.map { "Preparing \($0.name)…" } ?? model.selectedLanguage.homeCaption)
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}

struct SpeechLanguageButton: View {
    @EnvironmentObject private var model: DictationViewModel
    @State private var choosing = false
    var home = false

    var body: some View {
        Button { choosing = true } label: {
            if home {
                HStack(spacing: 8) {
                    Image(systemName: "globe")
                    Text(model.selectedLanguage.displayName)
                        .multilineTextAlignment(.center)
                    Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
                }
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 22))
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text("Speech language").fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 10)
                        value.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Speech language")
                        value
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(model.busy)
        .accessibilityLabel("Speech language")
        .accessibilityValue(model.selectedLanguage.displayName)
        .accessibilityHint("Applies to the next dictation, including the Action Button.")
        .accessibilityIdentifier("speechLanguage")
        .sheet(isPresented: $choosing) {
            LanguageSheet()
        }
    }

    private var value: some View {
        HStack(spacing: 6) {
            Text(model.selectedLanguage.displayName)
            Image(systemName: "chevron.up.chevron.down").font(.caption)
        }.foregroundStyle(.secondary)
    }
}

private struct LanguageSheet: View {
    @EnvironmentObject private var model: DictationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var choices = LanguageChoice.catalog(apple: [])
    @State private var loading = true
    @State private var pending: LanguageChoice?
    @State private var preparing: LanguageChoice?
    @State private var selectionTask: Task<Void, Never>?
    @State private var failure: String?
    @State private var refresh = 0

    var body: some View {
        NavigationStack {
            Group {
                if !choices.isEmpty {
                    languageList
                } else if loading {
                    ProgressView("Checking languages…")
                } else {
                    ContentUnavailableView {
                        Label("No speech languages available", systemImage: "globe")
                    } description: {
                        Text("Apple Speech couldn’t list languages on this iPhone.")
                    } actions: {
                        Button("Try again") { refresh += 1 }
                    }
                }
            }
            .background(Color.paper)
            .navigationTitle("Speech language")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        selectionTask?.cancel()
                        if preparing != nil { model.cancelLanguageSwitch() }
                        dismiss()
                    }
                }
            }
        }
        .interactiveDismissDisabled(preparing != nil)
        // A background Action Button press dismisses the sheet. The requested
        // change survives it unless cancelled or superseded by the user.
        .onChange(of: model.session.idle) { _, idle in
            if !idle { dismiss() }
        }
        .task(id: refresh) {
            loading = true
            let available = await SpeechTranscriptionService.languageChoices()
            guard !Task.isCancelled else { return }
            choices = LanguageChoice.catalog(apple: available)
            loading = false
        }
        .alert("Download speech files?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { choice in
            Button("Download and use") { apply(choice) }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text("iOS needs offline speech files for \(choice.names.name). Your next dictation after the download will use this language.")
        }
        .alert("Couldn’t prepare language", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("OK") { model.switchFailure = nil } } message: { Text(failure ?? "") }
    }

    private var languageList: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = choices.filter { $0.matches(search) }
        let recents: [LanguageChoice] = search.isEmpty ? model.recentLanguages.compactMap { id in
            results.first { $0.id == id }
        } : []
        let remaining = results.filter { choice in !recents.contains { $0.id == choice.id } }
        let nano = remaining.filter { $0.language.engine == .nano }
        let apple = remaining.filter { $0.language.engine == .apple }
        let showAuto = search.isEmpty || "Auto-detect".localizedStandardContains(search)
        return List {
            if showAuto { autoSection }
            if !recents.isEmpty {
                Section("Recent") {
                    ForEach(recents) { row($0) }
                }.listRowBackground(Color.card)
            }
            if !nano.isEmpty {
                Section("Works with Auto-detect") {
                    ForEach(nano) { row($0) }
                }.listRowBackground(Color.card)
            }
            if !apple.isEmpty {
                Section {
                    ForEach(apple) { row($0) }
                } header: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Other languages")
                        Text("Choose one to use Apple Speech.").font(.footnote).fontWeight(.regular)
                    }.textCase(nil)
                }.listRowBackground(Color.card)
            }
            if loading { ProgressView("Checking other languages…").listRowBackground(Color.clear) }
        }
        .disabled(model.busy || preparing != nil)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .overlay {
            if !loading && results.isEmpty && !showAuto {
                ContentUnavailableView("No matching languages", systemImage: "magnifyingglass",
                    description: Text("Try a different language or region."))
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search languages")
        .safeAreaInset(edge: .bottom) {
            if let preparing {
                ProgressView("Preparing \(preparing.names.name)…").padding()
                    .frame(maxWidth: .infinity).background(.regularMaterial)
            }
        }
    }

    private var autoSection: some View {
        let automatic = DictationLanguage.nano(.automatic)
        return Section {
            Button { apply(LanguageChoice(automatic)) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "waveform").font(.title3).foregroundStyle(Color.ember)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(automatic.displayName).fontWeight(.medium)
                        Text("Recognise any of \(NanoLanguage.allCases.count - 1) languages each time you dictate.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    checkmark(automatic)
                }.frame(minHeight: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("language-auto")
            .accessibilityAddTraits(model.selectedLanguage == automatic ? .isSelected : [])
        }.listRowBackground(Color.card)
    }

    private func row(_ choice: LanguageChoice) -> some View {
        Button {
            if choice.needsDownload { pending = choice }
            else { apply(choice) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    LanguageTitle(names: choice.names)
                    if choice.needsDownload {
                        Text("Download required").font(.caption).foregroundStyle(.secondary)
                    } else if choice.language.engine == .apple && model.recentLanguages.contains(choice.id) {
                        Text("Apple Speech").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if choice.needsDownload {
                    Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                } else {
                    checkmark(choice.language)
                }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("language-" + choice.id)
        .accessibilityAddTraits(!choice.needsDownload && model.selectedLanguage == choice.language ? .isSelected : [])
    }

    @ViewBuilder private func checkmark(_ language: DictationLanguage) -> some View {
        if model.selectedLanguage == language {
            Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.ember).accessibilityHidden(true)
        }
    }

    private func apply(_ choice: LanguageChoice) {
        guard !model.busy, preparing == nil else { return }
        switch choice.language {
        case .nano(let selection):
            model.selectNanoLanguage(selection)
            dismiss()
        case .apple(let language):
            preparing = choice
            selectionTask = Task {
                defer { preparing = nil }
                do {
                    try await model.selectAppleLanguage(language, install: choice.needsDownload)
                    dismiss()
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError) else { return }
                    failure = model.switchFailure ?? "Your language hasn’t changed."
                    refresh += 1
                }
            }
        }
    }
}

private struct LanguageTitle: View {
    let names: LanguageNames
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(names.name)
            if let native = names.native {
                Text(native).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

#Preview("Language names") {
    List {
        ForEach([NanoLanguage.dutch, .arabic, .portuguese, .japanese], id: \.self) {
            LanguageTitle(names: LanguageChoice(.nano($0)).names)
        }
    }
}
