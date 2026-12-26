import ServiceManagement
import Testing
@testable import Siloquy

struct LoginRemovalTests {
    private let command = ["--siloquy-unregister-login"]

    @Test func launchAndInvalidArgumentsLeaveLoginAlone() {
        for args in [[], ["-psn_0_1"], ["--other"], command + ["extra"]] {
            let result = LoginRemoval.run(arguments: args, status: {
                Issue.record("Unexpected login query")
                return .enabled
            }, unregister: { Issue.record("Unexpected change") })
            #expect(result == (args.count == 2 ? 64 : nil))
        }
    }

    @Test func removeOnceAndVerify() {
        for initial in [SMAppService.Status.enabled, .requiresApproval, .notRegistered] {
            var state = initial
            var calls = 0
            for _ in 0..<2 {
                let result = LoginRemoval.run(arguments: command, status: { state }, unregister: {
                    calls += 1
                    state = .notRegistered
                })
                #expect(result == 0)
            }
            #expect(calls == (initial == .notRegistered ? 0 : 1))
        }
    }

    @Test func serviceCanDisappearAfterUnregisterReturns() {
        var waits = 0
        var calls = 0
        let result = LoginRemoval.run(arguments: command, status: {
            waits == 2 ? .notRegistered : .enabled
        }, wait: { waits += 1 }, unregister: { calls += 1 })
        #expect(result == 0)
        #expect(waits == 2 && calls == 1)
    }

    @Test func missingServiceNeedsIndependentConfirmation() {
        let missing = NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorJobNotFound)
        #expect(LoginRemoval.run(arguments: command, status: { .notFound }, wait: {}, unregister: {}) == 0)
        #expect(LoginRemoval.run(arguments: command, status: { .notFound }, wait: {},
                                 unregister: { throw missing }) == 0)
        #expect(LoginRemoval.run(arguments: command, status: { .notFound }, wait: {},
                                 unregister: { throw NSError(domain: "Other", code: missing.code) }) == 1)
        #expect(LoginRemoval.run(arguments: command, status: { .requiresApproval }, wait: {},
                                 unregister: { throw missing }) == 1)
    }

    @Test func failedOrUnconfirmedRemovalReturnsFailure() {
        enum Failure: Error { case denied }
        #expect(LoginRemoval.run(arguments: command, status: { .enabled }, wait: {}, unregister: {}) == 1)
        #expect(LoginRemoval.run(arguments: command, status: { .notFound }, wait: {},
                                 unregister: { throw Failure.denied }) == 1)
    }
}
