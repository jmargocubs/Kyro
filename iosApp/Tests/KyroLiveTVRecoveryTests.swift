import XCTest
@testable import Silo

/// Bounded recovery of live channels: one other transport for a start that got no answer, and a
/// limited number of fresh connections for a channel that stops while playing.
@MainActor
final class KyroLiveTVRecoveryTests: XCTestCase {
    private var scheduler: RecoveryScheduler!
    private var output: RecoveryOutput!
    private var controller: LiveTVPlaybackController!
    private let url = URL(string: "https://tv.example/1.ts")!

    override func setUp() async throws {
        scheduler = RecoveryScheduler()
        output = RecoveryOutput()
        controller = LiveTVPlaybackController(scheduler: scheduler)
        controller.output = output
    }

    private func play() {
        controller.play(channelID: "1", url: url)
        controller.phaseChanged(.playing, generation: controller.generation)
    }

    func testWithoutABudgetAStoppedChannelFailsAtOnce() {
        play()
        controller.phaseChanged(.ended, generation: controller.generation)
        XCTAssertEqual(controller.state, .failed)
        XCTAssertEqual(output.loads, 1)
    }

    func testAPlayingChannelReconnectsWithinItsBudgetThenFails() {
        controller.automaticRestartBudget = 2
        play()
        for attempt in 1...2 {
            controller.phaseChanged(.ended, generation: controller.generation)
            XCTAssertEqual(controller.state, .connecting)
            XCTAssertEqual(output.loads, attempt + 1)
            controller.phaseChanged(.playing, generation: controller.generation)
            scheduler.now += LiveTVPlaybackController.automaticRestartSpacingSeconds
        }
        controller.phaseChanged(.ended, generation: controller.generation)
        XCTAssertEqual(controller.state, .failed, "never endless")
        XCTAssertEqual(output.loads, 3)
    }

    func testAChannelThatDropsAgainAtOnceIsNotHammered() {
        controller.automaticRestartBudget = 2
        play()
        controller.phaseChanged(.ended, generation: controller.generation)
        controller.phaseChanged(.playing, generation: controller.generation)
        controller.phaseChanged(.ended, generation: controller.generation)
        XCTAssertEqual(controller.state, .failed)
        XCTAssertEqual(output.loads, 2)
    }

    func testARefusalOrAStartThatNeverPlayedIsNotRestarted() {
        controller.automaticRestartBudget = 2
        controller.play(channelID: "1", url: url)
        controller.phaseChanged(.failed(.network, detail: "liveSourceUnavailable"), generation: controller.generation)
        XCTAssertEqual(controller.state, .failed)
        controller.retry()
        controller.phaseChanged(.playing, generation: controller.generation)
        controller.phaseChanged(.failed(.refused, detail: "sourceRefused 403"), generation: controller.generation)
        XCTAssertEqual(controller.state, .failed)
        XCTAssertEqual(output.loads, 2)
    }

    func testAnUnansweredStartUsesItsOneAlternative() {
        var alternatives = 1
        controller.onStartFailure = { _, _ in
            alternatives -= 1
            return alternatives >= 0
        }
        controller.play(channelID: "1", url: url)
        controller.connectionDroppedBeforeData(generation: controller.generation)
        XCTAssertEqual(controller.state, .connecting)
        XCTAssertEqual(output.loads, 2)
        controller.phaseChanged(.failed(.network, detail: nil), generation: controller.generation)
        XCTAssertEqual(controller.state, .failed)
        XCTAssertEqual(output.loads, 2)
    }

    func testALateDropReportDoesNotTouchAPlayingChannel() {
        play()
        controller.connectionDroppedBeforeData(generation: controller.generation)
        XCTAssertEqual(controller.state, .playing)
    }

    #if os(tvOS)
    func testAppleTVForegroundRestartsOnePlayingOrConnectingTune() {
        controller.play(channelID: "1", url: url)
        let before = controller.generation
        controller.suspendLiveForBackground()
        XCTAssertFalse(controller.isStartupTimerArmed)
        controller.phaseChanged(.playing, generation: before)
        XCTAssertEqual(controller.state, .paused)
        XCTAssertTrue(controller.resumeLiveAfterBackground())
        XCTAssertFalse(controller.resumeLiveAfterBackground())
        XCTAssertEqual(output.loads, 2)
        XCTAssertTrue(controller.isStartupTimerArmed)
    }

    func testAppleTVForegroundDoesNotOverridePauseOrStop() {
        play()
        controller.togglePlayback()
        controller.suspendLiveForBackground()
        XCTAssertFalse(controller.resumeLiveAfterBackground())
        XCTAssertEqual(output.loads, 1)
        controller.togglePlayback()
        XCTAssertEqual(output.loads, 2, "manual Play opens a fresh live edge")
        controller.suspendLiveForBackground()
        controller.stop()
        XCTAssertFalse(controller.resumeLiveAfterBackground())
        XCTAssertEqual(controller.state, .stopped)
    }
    #endif
}

@MainActor
private final class RecoveryScheduler: LiveTVScheduling {
    var now: Double = 0
    func schedule(after seconds: Double, _ action: @escaping @MainActor @Sendable () -> Void) -> LiveTVTimerHandle {
        LiveTVTimerHandle {}
    }
}

@MainActor
private final class RecoveryOutput: LiveTVPlaybackOutput {
    private(set) var loads = 0
    func load(_ url: URL, generation: Int) { loads += 1 }
    func recoverLiveSource(_ url: URL, generation: Int) -> Bool { true }
    func resume() {}
    func pause() {}
    func clear(final: Bool) {}
}
