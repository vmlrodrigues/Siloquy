import SwiftUI

/// The "use this model" control on a model card.
///
/// The button names the language that will use the model.
struct ModelLanguageAssignment: View {
    let model: any TranscriptionModel

    @ObservedObject private var languages = DictationLanguageManager.shared

    var body: some View {
        let language = languages.current

        if let required = language.requiredModelName, model.name != required {
            EmptyView()
        } else if !language.isSupported(by: model) {
            // Offering the button would be a trap: assigning it would either fail or
            // silently fall back to a language the user did not ask for.
            Text("No \(language.nativeName)")
                .font(.system(size: 12))
                .foregroundColor(Color(.tertiaryLabelColor))
                .help("\(model.displayName) cannot transcribe \(language.englishName).")
        } else if languages.model(for: language)?.name == model.name {
            Text("Used for \(language.nativeName)")
                .font(.system(size: 12))
                .foregroundColor(Color(.secondaryLabelColor))
        } else {
            Button {
                languages.setModel(model, for: language)
            } label: {
                Text("Use for \(language.nativeName)")
                    .font(.system(size: 12))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Make \(model.displayName) the model used when you dictate in \(language.englishName).")
        }
    }
}
