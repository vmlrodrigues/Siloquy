import SwiftUI

struct AudioFileRow: View {
    @ObservedObject var item: AudioFileQueueItem
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onRemove: () -> Void
    let canRetry: Bool
    let onRetry: () -> Void

    #if SILOQUY_REDESIGN
    @State private var selectedTab: TranscriptionTab = .enhanced
    #else
    @State private var selectedTab: TranscriptionTab = .original
    #endif

    private var displayText: String {
        switch selectedTab {
        case .original:
            return item.transcription?.text ?? ""
        case .enhanced:
            #if SILOQUY_REDESIGN
            return item.transcription?.historyText ?? ""
            #else
            return item.transcription?.enhancedText ?? ""
            #endif
        }
    }

    /// Text for copy/save — matches visible content regardless of expansion state.
    private var actionText: String {
        if isExpanded {
            return displayText
        }
        #if SILOQUY_REDESIGN
        return item.transcription?.historyText ?? ""
        #else
        return item.transcription?.enhancedText ?? item.transcription?.text ?? ""
        #endif
    }

    var body: some View {
        switch item.status {
        case .pending:
            pendingRow
        case .processing(let phase):
            processingRow(phase: phase)
        case .completed:
            completedRows
        case .failed(let message):
            failedRow(message: message)
        }
    }

    // MARK: - Pending

    private var pendingRow: some View {
        HStack {
            Image(systemName: "clock")
                .foregroundColor(.secondary)

            Text(item.filename)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            Text("Waiting")
                .font(.caption)
                .foregroundColor(.secondary)

            Button {
                onRemove()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove file from list")
        }
    }

    // MARK: - Processing

    private func processingRow(phase: QueueItemStatus.ProcessingPhase) -> some View {
        HStack {
            ProgressView()
                .scaleEffect(0.5)
                .frame(width: 16, height: 16)

            Text(item.filename)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            Text(phase.rawValue)
                .font(.caption)
                .foregroundColor(.accentColor)
        }
    }

    // MARK: - Completed

    @ViewBuilder
    private var completedRows: some View {
        HStack {
            #if SILOQUY_REDESIGN
            if item.transcription?.writingWarning != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            #else
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
            #endif

            Text(item.filename)
                .foregroundColor(.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            if !isExpanded, item.transcription != nil {
                Text(actionText)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if let transcription = item.transcription {
                #if SILOQUY_REDESIGN
                if item.isTemporary {
                    Text("Temporary").font(.caption).foregroundStyle(.secondary)
                }
                #endif
                HStack(spacing: 2) {
                    CopyIconButton(textToCopy: actionText)
                    SaveIconButton(textToSave: actionText)
                }

                if transcription.duration > 0 {
                    Text(formatDuration(transcription.duration))
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)
                }
            }

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundColor(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .animation(.easeInOut(duration: 0.2), value: isExpanded)
        }
        .contentShape(Rectangle())
        .onTapGesture { onToggleExpand() }

        #if SILOQUY_REDESIGN
        if let warning = item.transcription?.writingWarning {
            Text(warning).font(.callout).foregroundStyle(.secondary)
        }
        #endif

        if isExpanded, let transcription = item.transcription {
            if transcription.enhancedText != nil {
                HStack(spacing: 4) {
                    tabButton(tab: .original)
                    tabButton(tab: .enhanced)
                    Spacer()
                }
            }

            ScrollView {
                Text(displayText)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 350)

            HStack(spacing: 12) {
                if let model = transcription.transcriptionModelName {
                    Label(model, systemImage: "cpu")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if let prompt = transcription.promptName {
                    Label(prompt, systemImage: "sparkles")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
        }
    }

    private func tabButton(tab: TranscriptionTab) -> some View {
        #if SILOQUY_REDESIGN
        let title = tab == .original ? "Original" : (item.transcription?.historyResultLabel ?? tab.rawValue)
        #else
        let title = tab.rawValue
        #endif
        return Button {
            selectedTab = tab
        } label: {
            Text(title)
                .font(.subheadline.weight(selectedTab == tab ? .semibold : .regular))
                .foregroundColor(selectedTab == tab ? .accentColor : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selectedTab == tab ? Color.accentColor.opacity(0.12) : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Failed

    private func failedRow(message: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundColor(.red)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.filename)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(message)
                    .font(.caption)
                    .foregroundColor(.red.opacity(0.8))
                    .lineLimit(2)
            }

            Spacer()

            Button {
                onRetry()
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.bordered)
            .disabled(!canRetry)
            .help("Retry this file only")
            .accessibilityLabel("Retry transcription of \(item.filename)")
            .controlSize(.small)
        }
    }

    // MARK: - Helpers

    private func formatDuration(_ duration: TimeInterval) -> String {
        guard duration.isFinite, duration >= 0 else { return "–" }
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}
