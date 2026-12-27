#if SILOQUY_REDESIGN
import SwiftUI

struct DevAbout: View {
    @EnvironmentObject private var fluid: FluidAudioModelManager
    @EnvironmentObject private var ai: AIService
    @State private var showModels = false

    static let releases = URL(string: "https://github.com/vmlrodrigues/Siloquy/releases/latest")!
    private var version: String? {
        guard let marketing = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            return nil
        }
        return Self.versionLabel(marketing: marketing, build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    }

    // The private installer uses the Sparkle build format, e.g. 0.19.0b1.
    nonisolated static func versionLabel(marketing: String, build: String?) -> String {
        let prefix = marketing + "b"
        guard let build, build.hasPrefix(prefix),
              let beta = Int(build.dropFirst(prefix.count)), beta > 0,
              build == prefix + String(beta) else { return marketing }
        return "\(marketing) Beta \(beta)"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 6) {
                    if let icon = AppDelegate.waveformIcon ?? NSApp.applicationIconImage {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 128, height: 128)
                            .accessibilityHidden(true)
                    }
                    WorkspaceTitle("Siloquy")
                    Text("by Victor Rodrigues").font(.title3)
                }
                VStack(spacing: 10) {
                    if let version {
                        Text("Version \(version)").font(.system(.body, design: .monospaced))
                    }
                    Link(destination: Self.releases) {
                        Label("Latest public release", systemImage: "arrow.up.right")
                    }
                    #if LOCAL_BUILD
                    Text("Siloquy Dev updates when you rebuild it locally.\nPublic releases install separately.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                    #endif
                }
                Divider()
                HStack(spacing: 24) {
                    Link("Source code", destination: URL(string: "https://github.com/vmlrodrigues/Siloquy")!)
                    Button("Contact support", action: EmailSupport.openSupportEmail).buttonStyle(.link)
                }
                DisclosureGroup("Parakeet and Gemma revisions", isExpanded: $showModels) {
                    if showModels {
                        InstalledModelList(fluid: fluid, gemma: ai.gemmaService)
                            .padding(.top, 8)
                    }
                }
                DisclosureGroup("Credits and licence") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Thanks to Prakash Joshi Pax for making [VoiceInk](https://github.com/Beingpax/VoiceInk) open source and giving Siloquy its start.")
                        Text("You can modify and redistribute Siloquy under the [GNU GPL v3](https://github.com/vmlrodrigues/Siloquy/blob/main/LICENSE). It comes without warranty.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
                }
            }
            .foregroundStyle(Color.siloquyInk)
            .frame(maxWidth: 420)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
    }
}
#endif
