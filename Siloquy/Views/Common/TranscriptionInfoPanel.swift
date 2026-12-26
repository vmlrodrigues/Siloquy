import SwiftUI
import SwiftData

/// Reusable component that displays transcription Details and AI Request sections.
/// Used in both the inline history sliding panel and the separate history window's metadata view.
struct TranscriptionInfoPanel: View {
    let transcription: Transcription
    @Environment(\.modelContext) private var modelContext
    @State private var confirmRemoval = false
    @State private var removalFailed = false

    var body: some View {
        Form {
            detailsSection
            aiRequestSection
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .alert("Remove this saved request?", isPresented: $confirmRemoval) {
            Button("Remove", role: .destructive, action: removeRequest)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes the old prompt and its copy of your input. The transcription, enhanced text and recording will stay in history.")
        }
        .alert("Couldn’t remove the saved request", isPresented: $removalFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    // MARK: - Details Section

    private var detailsSection: some View {
        Section {
            metadataRow(
                icon: "calendar",
                label: "Date",
                value: transcription.timestamp.formatted(date: .abbreviated, time: .shortened)
            )

            metadataRow(
                icon: "hourglass",
                label: "Duration",
                value: transcription.duration.formatTiming()
            )

            if let modelName = transcription.transcriptionModelName {
                metadataRow(
                    icon: "cpu.fill",
                    label: "Transcription Model",
                    value: modelName
                )

                if let duration = transcription.transcriptionDuration {
                    metadataRow(
                        icon: "clock.fill",
                        label: "Transcription Time",
                        value: duration.formatTiming()
                    )
                }
            }

            if let aiModel = transcription.aiEnhancementModelName {
                metadataRow(
                    icon: "sparkles",
                    label: "Enhancement Model",
                    value: aiModel
                )

                if let duration = transcription.enhancementDuration {
                    metadataRow(
                        icon: "clock.fill",
                        label: "Enhancement Time",
                        value: duration.formatTiming()
                    )
                }
            }

            if let promptName = transcription.promptName {
                metadataRow(
                    icon: "text.bubble.fill",
                    label: "Prompt",
                    value: promptName
                )
            }
        } header: {
            Text("Details")
        }
    }

    // MARK: - AI Request Section

    @ViewBuilder
    private var aiRequestSection: some View {
        if transcription.aiRequestSystemMessage != nil || transcription.aiRequestUserMessage != nil {
            Section {
                DisclosureGroup("View saved request") {
                    Text(verbatim: fullRequestText)
                        .font(.system(size: 11, design: .monospaced))
                        .lineSpacing(2)
                        .textSelection(.enabled)
                    CopyIconButton(textToCopy: fullRequestText)
                }
                Button("Remove saved request…", role: .destructive) {
                    confirmRemoval = true
                }
            } header: {
                Text("Legacy AI request")
            } footer: {
                Text("An earlier version saved this request. It may include text from other apps.")
            }
        }
    }

    private func removeRequest() {
        let systemMessage = transcription.aiRequestSystemMessage
        let userMessage = transcription.aiRequestUserMessage
        transcription.removeSavedRequest()
        do {
            try modelContext.save()
        } catch {
            transcription.aiRequestSystemMessage = systemMessage
            transcription.aiRequestUserMessage = userMessage
            removalFailed = true
        }
    }

    // MARK: - Helpers

    private var fullRequestText: String {
        var parts: [String] = []
        if let sys = transcription.aiRequestSystemMessage, !sys.isEmpty {
            parts.append("System Prompt:\n\(sys)")
        }
        if let user = transcription.aiRequestUserMessage, !user.isEmpty {
            parts.append("User Message:\n\(user)")
        }
        return parts.joined(separator: "\n\n")
    }

    private func metadataRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 20, height: 20)

            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)

            Spacer(minLength: 0)

            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(1)
        }
    }
}
