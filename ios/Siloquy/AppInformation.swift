import SwiftUI

enum AppDocument: String, CaseIterable, Identifiable {
    case privacy = "iPhonePrivacy"
    case iphone = "LICENCE"
    case gpl = "GPL-3.0"
    case apache = "Apache-2.0"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .privacy: "Privacy policy"
        case .iphone: "iPhone licence"
        case .gpl: "GNU GPL v3"
        case .apache: "Apache License 2.0"
        }
    }

    var contents: String? {
        guard let url = Bundle.main.url(forResource: rawValue, withExtension: "txt") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

struct DocumentView: View {
    let document: AppDocument
    var body: some View {
        ScrollView {
            if let text = document.contents {
                VStack(alignment: .leading, spacing: 24) {
                    if document == .privacy || document == .iphone {
                        ForEach(text.trimmingCharacters(in: .whitespacesAndNewlines)
                            .components(separatedBy: "\n\n"), id: \.self) { section in
                            VStack(alignment: .leading, spacing: 7) {
                                let parts = section.split(separator: "\n", maxSplits: 1)
                                if let heading = parts.first {
                                    Text(verbatim: String(heading)).font(.headline).accessibilityAddTraits(.isHeader)
                                }
                                if parts.count == 2 { Text(verbatim: String(parts[1])) }
                            }
                        }
                        Link(document == .privacy ? "Email support" : "Request source by email",
                             destination: document == .privacy ? URL(string: "mailto:siloquy@jeunj.com")! : BuildSource.request)
                            .frame(minHeight: 44)
                    } else {
                        let paragraphs = text.components(separatedBy: "\n\n")
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(paragraphs.indices, id: \.self) { index in
                                Text(verbatim: paragraphs[index]).font(.callout)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled).padding(22)
            } else {
                ContentUnavailableView("Document unavailable", systemImage: "doc",
                    description: Text("Please contact siloquy@jeunj.com for a copy."))
            }
        }
        .background(Color.paper)
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum BuildSource {
    static var request: URL {
        var mail = URLComponents(string: "mailto:siloquy@jeunj.com")!
        mail.queryItems = [URLQueryItem(name: "subject", value: "Source for Siloquy for iPhone \(DictationMetrics.currentBuild)")]
        return mail.url!
    }

    static var download: URL? {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return nil }
        return URL(string: "https://github.com/vmlrodrigues/Siloquy/releases/download/ios-v\(version)-build.\(build)/Siloquy-iPhone-\(version)-\(build)-Source.zip")
    }
}

struct LicencesView: View {
    var body: some View {
        List {
            Section("Siloquy for iPhone") {
                Text("You can build, change and share the iPhone source under GPLv3. Apple’s TestFlight terms apply separately to the official beta.")
                NavigationLink(AppDocument.iphone.title) { DocumentView(document: .iphone) }
                NavigationLink(AppDocument.gpl.title) { DocumentView(document: .gpl) }
                #if DEBUG
                Link("Request source for \(DictationMetrics.currentBuild)", destination: BuildSource.request)
                #else
                if let url = BuildSource.download {
                    Link("Source for \(DictationMetrics.currentBuild)", destination: url)
                }
                #endif
            }
            Section("On-device transcription") {
                Text("Cohere Nano, Fluid Inference’s Core ML conversion and the adapted FluidAudio decoder use the Apache License 2.0.")
                NavigationLink(AppDocument.apache.title) { DocumentView(document: .apache) }
                Link("Cohere Nano", destination: URL(string: "https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano")!)
                Link("Core ML conversion", destination: URL(string: "https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml")!)
                Link("FluidAudio", destination: URL(string: "https://github.com/FluidInference/FluidAudio")!)
            }
            Section {
                Text("Thanks to Prakash Joshi Pax for VoiceInk, where Siloquy for Mac began. The iPhone app was developed independently.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden).background(Color.paper)
        .navigationTitle("Open-source licences")
        .navigationBarTitleDisplayMode(.inline)
    }
}
