import SwiftUI

// Enhancement Prompt Popover for recorder views
struct EnhancementPromptPopover: View {
    @EnvironmentObject var enhancementService: AIEnhancementService
    #if SILOQUY_REDESIGN
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var shortcuts = DevShortcutHints.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(enhancementService.writingModel.needsSetup ? "Writing tools need Gemma" : "This dictation only")
                .font(.headline)
                .padding(.horizontal, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    let toggle = shortcuts.availableLabel(for: .toggleEnhancement)
                    let original = enhancementService.output(for: .recording) == nil
                    row(nil, shortcut: original ? nil : toggle)
                    ForEach(enhancementService.allPrompts) { prompt in
                        let direct = shortcuts.availableLabel(for: .writingPrompt(prompt.id))
                        let canToggle = original && prompt.id == PredefinedPrompts.defaultPromptId
                        row(prompt, shortcut: canToggle ? (toggle ?? direct) : direct)
                    }
                }
            }
        }
        .padding(12)
        .frame(minWidth: 284, maxWidth: 420)
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: min(350, 91 + CGFloat(enhancementService.allPrompts.count) * 34))
        .environment(\.colorScheme, .dark)
    }

    private func row(_ prompt: CustomPrompt?, shortcut: String?) -> some View {
        let selected = prompt?.id == enhancementService.output(for: .recording)?.id
        return Button {
            enhancementService.selectOutput(prompt, for: .recording)
            dismiss()
        } label: {
            RecorderActionLabel(title: prompt?.devActionTitle ?? "Original", flag: prompt?.flagIcon,
                                shortcut: shortcut, selected: selected)
                .background(.white.opacity(selected ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
    #else
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Enhancement Toggle at the top
            HStack(spacing: 8) {
                Toggle("AI Enhancement", isOn: $enhancementService.isEnhancementEnabled)
                    .foregroundColor(.white.opacity(0.9))
                    .font(.headline)
                    .lineLimit(1)
                
                Spacer()
            }
            .padding(.horizontal)
            .padding(.top, 8)
            
            Divider()
                .background(Color.white.opacity(0.1))
            
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    // Available Enhancement Prompts
                    ForEach(enhancementService.allPrompts) { prompt in
                        EnhancementPromptRow(
                            prompt: prompt,
                            isSelected: enhancementService.activePrompt?.id == prompt.id,
                            isDisabled: !enhancementService.isEnhancementEnabled,
                            action: {
                                // If enhancement is disabled, enable it first
                                if !enhancementService.isEnhancementEnabled {
                                    enhancementService.isEnhancementEnabled = true
                                }
                                enhancementService.setActivePrompt(prompt)
                            }
                        )
                    }
                }
                .padding(.horizontal)
            }
        }
        .frame(width: 200)
        .frame(maxHeight: 340)
        .padding(.vertical, 8)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }
    #endif
}

#if SILOQUY_REDESIGN
struct RecorderActionLabel: View {
    let title: String
    let flag: String?
    let shortcut: String?
    let selected: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark").opacity(selected ? 1 : 0)
                .accessibilityHidden(true)
            if let flag { Text(flag).accessibilityHidden(true) }
            Text(title).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let shortcut { Text(shortcut).foregroundStyle(.secondary).fixedSize() }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 30)
    }
}
#endif

#if !SILOQUY_REDESIGN
// Row view for each enhancement prompt in the popover
struct EnhancementPromptRow: View {
    let prompt: CustomPrompt
    let isSelected: Bool
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                // Use the icon from the prompt — a translation prompt shows its flag.
                if prompt.displayIcon.unicodeScalars.contains(where: { !$0.isASCII }) {
                    Text(prompt.displayIcon)
                        .font(.system(size: 14))
                        .opacity(isDisabled ? 0.4 : 1)
                } else {
                    Image(systemName: prompt.displayIcon)
                        .font(.system(size: 14))
                        .foregroundColor(isDisabled ? .white.opacity(0.4) : .white.opacity(0.7))
                }

                Text(prompt.title)
                    .foregroundColor(isDisabled ? .white.opacity(0.4) : .white.opacity(0.9))
                    .font(.system(size: 13))
                    .lineLimit(1)

                if isSelected {
                    Spacer()
                    Image(systemName: "checkmark")
                        .foregroundColor(isDisabled ? .green.opacity(0.7) : .green)
                        .font(.system(size: 10))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(isSelected ? Color.white.opacity(0.1) : Color.clear)
        .cornerRadius(4)
    }
}
#endif
