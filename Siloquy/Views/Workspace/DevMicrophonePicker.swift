#if SILOQUY_REDESIGN
import SwiftUI

/// Check the routing preference, even when the selected mic and the current
/// system input happen to be the same physical device.
struct DevMicrophonePicker: View {
    @EnvironmentObject private var engine: VoiceInkEngine
    @ObservedObject private var audio = AudioDeviceManager.shared
    private let inMenu: Bool

    init(inMenu: Bool = false) {
        self.inMenu = inMenu
    }

    private var choice: Binding<DevMicrophoneChoice> {
        Binding(get: { audio.microphoneChoice }, set: { selection in
            guard engine.recordingState == .idle else { return }
            audio.selectMicrophone(selection)
        })
    }

    private func title(_ name: String) -> String {
        inMenu && name.count > 30 ? String(name.prefix(29)) + "…" : name
    }

    var body: some View {
        Picker("Microphone", selection: choice) {
            let current = audio.microphoneChoice == .followSystem
                ? audio.microphoneSummary : audio.getSystemDefaultDeviceName() ?? "Unavailable"
            Text(title("Follow macOS · \(current)"))
                .tag(DevMicrophoneChoice.followSystem)
            if !audio.prioritizedDevices.isEmpty {
                let saved = audio.microphoneChoice == .savedPriorities
                    ? "Saved list · \(audio.microphoneSummary)" : "Saved priority list"
                Text(title(saved)).tag(DevMicrophoneChoice.savedPriorities)
            }
            if case .device(let uid) = audio.microphoneChoice,
               !audio.availableDevices.contains(where: { $0.uid == uid }) {
                Text("Saved microphone disconnected")
                    .tag(DevMicrophoneChoice.device(uid))
                    .disabled(true)
            }
            ForEach(audio.availableDevices, id: \.uid) { device in
                Text(title(device.name)).tag(DevMicrophoneChoice.device(device.uid))
            }
        }
        .disabled(engine.recordingState != .idle)
        .help(engine.recordingState == .idle
              ? "Follow macOS uses the system input at the start of each dictation."
              : "Finish this dictation before changing microphones.")
        if !inMenu, let reason = audio.microphoneUnavailableReason {
            Text(reason).foregroundStyle(.secondary)
        }
    }
}

struct DevMicrophoneMenu: View {
    @EnvironmentObject private var menu: MenuBarManager
    @EnvironmentObject private var engine: VoiceInkEngine

    var body: some View {
        Menu("Microphone") {
            DevMicrophonePicker(inMenu: true)
                .labelsHidden()
                .pickerStyle(.inline)
            Divider()
            Button("Recording and microphone…") {
                menu.openMainWindowAndNavigate(to: ViewType.audioInput.rawValue)
            }
        }
        .disabled(engine.recordingState != .idle)
    }
}
#endif
