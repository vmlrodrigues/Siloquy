import Foundation
import Testing
@testable import Siloquy

struct DistributionTests {
    @Test func productionAssetsAreAvailableOffline() throws {
        let bundle = Bundle.main
        #expect(bundle.bundleIdentifier == "com.victorrodrigues.siloquy.ios")
        #expect(!DictationMetrics.currentBuild.contains("Trials"))
        #expect(bundle.url(forResource: "Dictate with Siloquy", withExtension: "shortcut") != nil)
        #expect(bundle.url(forResource: "en-tech", withExtension: "wav") == nil)
        for document in AppDocument.allCases {
            let text = try #require(document.contents)
            #expect(!text.isEmpty)
        }
        let policy = try #require(AppDocument.privacy.contents)
        #expect(policy.contains("siloquy@jeunj.com"))
        #expect(policy.contains("30 days"))
        #expect(policy.contains("ten minutes"))
        #expect(AppDocument.apache.contents?.contains("Apache License") == true)
        #expect(AppDocument.gpl.contents?.contains("GNU GENERAL PUBLIC LICENSE") == true)
    }

    @Test func bundledPrivacyManifestDeclaresAppOnlyDefaults() throws {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let data = try Data(contentsOf: url)
        let object = try PropertyListSerialization.propertyList(from: data, format: nil)
        let manifest = try #require(object as? [String: Any])
        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
        #expect((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.isEmpty == true)
        let entries = try #require(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        #expect(entries.count == 1)
        #expect(entries.first?["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults")
        #expect(entries.first?["NSPrivacyAccessedAPITypeReasons"] as? [String] == ["CA92.1"])
    }

    @Test func officialBetaTermsAndMatchingSourceAreSeparateFromGPL() throws {
        let licence = try #require(AppDocument.iphone.contents)
        #expect(licence.contains("GPL-3.0-only"))
        #expect(licence.contains("Official TestFlight builds"))
        #expect(licence.contains("independent of the GPL"))
        #expect(licence.contains("CohereSupport.swift"))
        let bundle = Bundle.main
        let version = try #require(bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let build = try #require(bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        let url = try #require(BuildSource.download)
        #expect(url.absoluteString == "https://github.com/vmlrodrigues/Siloquy/releases/download/ios-v\(version)-build.\(build)/Siloquy-iPhone-\(version)-\(build)-Source.zip")
        let request = try #require(URLComponents(url: BuildSource.request, resolvingAgainstBaseURL: false))
        #expect(request.path == "siloquy@jeunj.com")
        #expect(request.queryItems?.first?.value == "Source for Siloquy for iPhone \(version) (\(build))")
    }

    @Test func upgradeKeepsExistingChoiceAndFreshInstallUsesNano() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(DictationLanguage.preferred(in: defaults) == .nano(.automatic))
        defaults.set("pt", forKey: "trialDictationLanguage")
        defaults.set("week", forKey: "historyRetention")
        #expect(DictationLanguage.preferred(in: defaults) == .nano(.portuguese))
        let hindi = try #require(SpeechLanguage(rawValue: "hi-IN"))
        DictationLanguage.apple(hindi).store(in: defaults)
        #expect(DictationLanguage.preferred(in: defaults) == .apple(hindi))
        #expect(defaults.string(forKey: "historyRetention") == "week")
        #expect(LanguageChoice.catalog(apple: []).count == 14)
    }
}
