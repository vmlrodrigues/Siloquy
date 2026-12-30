import SwiftUI

@main
struct SiloquyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(DictationViewModel.shared)
                #if DEBUG && targetEnvironment(simulator)
                .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("-LightPreview") ? .light : nil)
                #endif
        }
        .modelContainer(Persistence.container)
    }
}
