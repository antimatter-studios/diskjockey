//
//  SystemExtensionMountDecisionTests.swift — what a virtual image mount
//  does when the extension it needs is not active yet (diskjockey#619).
//
//  A mount can arrive while the app's activation request is still
//  running: it then waits for that request instead of attaching, and it
//  waits again after an approval, rather than reporting that the mount
//  succeeded. A state only the user can clear is reported as such, so the
//  view shows the prompt instead of a bare error.
//
//  Host-free: no request is submitted and SystemExtensions is not imported.
//

import Testing
@testable import DiskJockeyLibrary

@Suite("System extension activation decision for a mount")
struct SystemExtensionMountDecisionTests {
    private func decision(_ events: [SystemExtensionActivationEvent])
        -> SystemExtensionActivationDecision {
        var activation = SystemExtensionActivation()
        for event in events { activation.handle(event) }
        return activation.mountDecision
    }

    @Test func aMountWhileARequestIsRunningWaits() {
        // The request the app submitted is not finished, so the mount
        // must wait for it and never attach, and never report success.
        #expect(decision([.requestSubmitted]) == .wait)
    }

    @Test func aMountWhileTheUserMustApproveIsBlocked() {
        #expect(decision([.requestSubmitted, .needsUserApproval])
                == .blocked(.awaitingUserApproval))
    }

    @Test func aMountWhileARestartIsRequiredIsBlocked() {
        #expect(decision([.requestSubmitted, .willCompleteAfterReboot])
                == .blocked(.activatedAfterRestart))
    }

    @Test func aMountWithoutARequestSubmitsOne() {
        #expect(decision([]) == .request)
    }

    @Test func aMountAfterAFailureSubmitsANewRequest() {
        #expect(decision([.requestSubmitted, .failed(code: 8)]) == .request)
    }

    @Test func aMountAfterActivationProceeds() {
        #expect(decision([.requestSubmitted, .completed]) == .proceed)
    }

    @Test func aMountWaitingForARequestProceedsOnceItCompletes() {
        // The same activation the mount waited on is the one that decides
        // it may now attach: waiting is not a refusal.
        var activation = SystemExtensionActivation()
        activation.handle(.requestSubmitted)
        #expect(activation.mountDecision == .wait)
        activation.handle(.completed)
        #expect(activation.mountDecision == .proceed)
    }
}
