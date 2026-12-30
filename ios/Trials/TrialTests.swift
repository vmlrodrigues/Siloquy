import XCTest

final class TrialTests: XCTestCase {
    func testSyntheticDictations() async throws {
        let dir = try XCTUnwrap(Bundle(for: Self.self).resourceURL).appendingPathComponent("Samples")
        try await ModelTrial.run(at: dir)
    }
}
