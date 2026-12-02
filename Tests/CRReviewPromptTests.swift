import Foundation
import XCTest

@testable import ComicFlow

@MainActor
final class CRReviewPromptTests: XCTestCase {
    private final class Clock {
        var date = Date(timeIntervalSince1970: 1_700_000_000)
        var uptime: TimeInterval = 10_000
    }

    private final class Version {
        var value = "1.0"
    }

    private final class RequestCounter {
        var value = 0
    }

    @MainActor
    private struct Fixture {
        let defaults: UserDefaults
        let clock: Clock
        let version: Version
        let requests: RequestCounter
        let calendar: Calendar

        func makePrompt(honorLegacyOptOut: Bool = true) -> CRReviewPrompt {
            let clock = clock
            let version = version
            let requests = requests
            return CRReviewPrompt(
                userDefaults: defaults,
                calendar: calendar,
                now: { clock.date },
                monotonicNow: { clock.uptime },
                currentVersion: { version.value },
                honorLegacyOptOut: honorLegacyOptOut,
                reviewRequester: { _ in requests.value += 1 }
            )
        }

        func completeSession(_ duration: TimeInterval,
                             onDay dayOffset: Int,
                             using prompt: CRReviewPrompt,
                             initialPage: Int = 0, pageCount: Int = 12, closingPage: Int = 0,
                             userInitiated: Bool = true) {
            clock.date = Date(timeIntervalSince1970: 1_700_000_000)
                .addingTimeInterval(TimeInterval(dayOffset) * 24 * 60 * 60)
            prompt.beginReading(onPage: initialPage, pageCount: pageCount)
            clock.uptime += duration
            prompt.endReading(onPage: closingPage, userInitiated: userInitiated)
        }
    }

    private var defaultsSuites: [String] = []

    override func tearDown() {
        for suite in defaultsSuites {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        defaultsSuites = []
        super.tearDown()
    }

    func testPauseExcludesBackgroundTimeAndRepeatedLifecycleCallsAreIdempotent() {
        let fixture = makeFixture()
        let prompt = fixture.makePrompt()

        prompt.beginReading(onPage: 0, pageCount: 12)
        prompt.beginReading(onPage: 0, pageCount: 12)
        fixture.clock.uptime += 40
        prompt.pauseReading()
        prompt.pauseReading()
        fixture.clock.uptime += 10_000
        prompt.resumeReading()
        prompt.resumeReading()
        fixture.clock.uptime += 20
        prompt.endReading(onPage: 0, userInitiated: true)
        prompt.endReading(onPage: 0, userInitiated: true)

        let snapshot = prompt.snapshotForTesting
        XCTAssertEqual(snapshot.totalReadingDuration, 60, accuracy: 0.001)
        XCTAssertEqual(snapshot.qualifyingSessionCount, 1)
        XCTAssertEqual(snapshot.distinctReadingDayCount, 1)
        XCTAssertFalse(snapshot.hasActiveReadingSession)
        XCTAssertFalse(snapshot.isReadingSessionPaused)
    }

    func testEligibilityRequiresClosedReaderThreeQualifyingDaysAndTenMinutes() {
        let fixture = makeFixture()
        let prompt = fixture.makePrompt()

        fixture.completeSession(200, onDay: 0, using: prompt)
        fixture.completeSession(200, onDay: 1, using: prompt)
        fixture.clock.date = Date(timeIntervalSince1970: 1_700_000_000)
            .addingTimeInterval(2 * 24 * 60 * 60)
        prompt.beginReading(onPage: 0, pageCount: 12)
        fixture.clock.uptime += 200

        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting(),
                       "A review must not be requested while the reader is open")
        prompt.endReading(onPage: 0, userInitiated: true)

        XCTAssertTrue(prompt.requestReviewIfEligibleForTesting())
        XCTAssertEqual(fixture.requests.value, 1)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting(),
                       "The same marketing version can be attempted only once")
        XCTAssertEqual(prompt.snapshotForTesting.requestAttemptCount, 1)

        let reloaded = fixture.makePrompt()
        XCTAssertFalse(reloaded.requestReviewIfEligibleForTesting(),
                       "The request attempt must persist even if StoreKit showed no UI")
    }

    func testSessionsMustQualifyOnThreeDistinctDays() {
        let fixture = makeFixture()
        let prompt = fixture.makePrompt()

        fixture.completeSession(200, onDay: 0, using: prompt)
        fixture.completeSession(200, onDay: 0, using: prompt)
        fixture.completeSession(200, onDay: 0, using: prompt)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting())
        XCTAssertEqual(prompt.snapshotForTesting.qualifyingSessionCount, 3)
        XCTAssertEqual(prompt.snapshotForTesting.distinctReadingDayCount, 1)

        fixture.completeSession(60, onDay: 1, using: prompt)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting())
        fixture.completeSession(60, onDay: 2, using: prompt)
        XCTAssertTrue(prompt.requestReviewIfEligibleForTesting())
    }

    func testShortSessionsContributeReadingTimeButDoNotQualify() {
        let fixture = makeFixture()
        let prompt = fixture.makePrompt()

        for day in 0..<11 {
            fixture.completeSession(59, onDay: day, using: prompt)
        }

        XCTAssertEqual(prompt.snapshotForTesting.totalReadingDuration, 649, accuracy: 0.001)
        XCTAssertEqual(prompt.snapshotForTesting.qualifyingSessionCount, 0)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting())
        XCTAssertEqual(fixture.requests.value, 0)
    }

    func testCooldownAndRollingAnnualLimitApplyAcrossVersions() {
        let fixture = makeFixture()
        let prompt = fixture.makePrompt()
        fixture.completeSession(200, onDay: 0, using: prompt)
        fixture.completeSession(200, onDay: 1, using: prompt)
        fixture.completeSession(200, onDay: 2, using: prompt)

        XCTAssertTrue(prompt.requestReviewIfEligibleForTesting())
        fixture.version.value = "2.0"
        fixture.completeSession(60, onDay: 2 + 89, using: prompt)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting())
        fixture.completeSession(60, onDay: 2 + 90, using: prompt)
        XCTAssertTrue(prompt.requestReviewIfEligibleForTesting())

        fixture.version.value = "3.0"
        fixture.completeSession(60, onDay: 2 + 180, using: prompt)
        XCTAssertTrue(prompt.requestReviewIfEligibleForTesting())
        fixture.version.value = "4.0"
        fixture.completeSession(60, onDay: 2 + 270, using: prompt)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting(),
                       "Only three attempts are allowed in a rolling year")

        fixture.completeSession(60, onDay: 2 + 367, using: prompt)
        XCTAssertTrue(prompt.requestReviewIfEligibleForTesting())
        XCTAssertEqual(fixture.requests.value, 4)
    }

    func testLegacyRatedChoiceAndInactiveSceneSuppressAutomaticRequest() {
        let fixture = makeFixture()
        let prompt = fixture.makePrompt()
        fixture.completeSession(200, onDay: 0, using: prompt)
        fixture.completeSession(200, onDay: 1, using: prompt)
        fixture.completeSession(200, onDay: 2, using: prompt)

        fixture.defaults.set(-1, forKey: "launchCount")
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting())
        XCTAssertEqual(fixture.requests.value, 0)

        let policyOnlyPrompt = fixture.makePrompt(honorLegacyOptOut: false)
        XCTAssertFalse(policyOnlyPrompt.requestReviewIfEligibleForTesting(), "A relaunch must not replay a closed reader")
        fixture.completeSession(60, onDay: 3, using: policyOnlyPrompt)
        XCTAssertFalse(policyOnlyPrompt.requestReviewIfEligibleForTesting(sceneIsForeground: false))
        XCTAssertTrue(policyOnlyPrompt.requestReviewIfEligibleForTesting(sceneIsForeground: true))
        XCTAssertEqual(fixture.requests.value, 1)
    }

    func testPausedSessionSurvivesTerminationWithoutBackgroundAccrual() {
        let fixture = makeFixture()
        var prompt: CRReviewPrompt? = fixture.makePrompt()
        prompt?.beginReading(onPage: 0, pageCount: 12)
        fixture.clock.uptime += 75
        prompt?.pauseReading()
        fixture.clock.uptime += 50_000
        prompt = nil

        let recovered = fixture.makePrompt()
        XCTAssertEqual(recovered.snapshotForTesting.totalReadingDuration, 75, accuracy: 0.001)
        XCTAssertEqual(recovered.snapshotForTesting.qualifyingSessionCount, 1)
        XCTAssertFalse(recovered.snapshotForTesting.hasActiveReadingSession)
    }

    func testOneCompletedComicQualifiesOnlyWithProgressAndFiveMinutesOfActiveReading() {
        let fixture = makeFixture()
        let prompt = fixture.makePrompt()
        fixture.completeSession(299, onDay: 0, using: prompt, closingPage: 11)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting())
        fixture.completeSession(300, onDay: 0, using: prompt, initialPage: 11, closingPage: 11)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting(), "Reopening on the last page is not a completion")
        fixture.completeSession(300, onDay: 0, using: prompt, pageCount: 1)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting(), "A one-page preview is not a completed comic")
        fixture.completeSession(300, onDay: 0, using: prompt, initialPage: 8, closingPage: 11)
        XCTAssertTrue(prompt.requestReviewIfEligibleForTesting())
        XCTAssertEqual(fixture.requests.value, 1)
    }

    func testAutomaticReplacementOrBriefOrUnreadableExitDoesNotReplayPriorReading() {
        let fixture = makeFixture()
        let prompt = fixture.makePrompt()
        for day in 0..<3 {
            fixture.completeSession(200, onDay: day, using: prompt)
        }
        fixture.completeSession(400, onDay: 3, using: prompt, closingPage: 11, userInitiated: false)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting(), "Import or Finder replaced the reader")
        fixture.completeSession(59, onDay: 3, using: prompt)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting())
        fixture.completeSession(400, onDay: 3, using: prompt, closingPage: -1)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting(), "No page was rendered when the reader closed")
        fixture.completeSession(60, onDay: 3, using: prompt)
        fixture.clock.uptime += 31
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting(), "A stale opportunity must not interrupt other work")
        fixture.completeSession(60, onDay: 3, using: prompt)
        fixture.clock.uptime += 2
        XCTAssertTrue(prompt.requestReviewIfEligibleForTesting())
    }

    func testClosingAtTheEndWhileMostTimeWasPausedDoesNotQualify() {
        let fixture = makeFixture()
        let prompt = fixture.makePrompt()
        prompt.beginReading(onPage: 0, pageCount: 12)
        fixture.clock.uptime += 30
        prompt.pauseReading()
        fixture.clock.uptime += 900
        prompt.resumeReading()
        fixture.clock.uptime += 30
        prompt.endReading(onPage: 11, userInitiated: true)
        XCTAssertFalse(prompt.requestReviewIfEligibleForTesting())
        XCTAssertEqual(prompt.snapshotForTesting.totalReadingDuration, 60)
    }

    private func makeFixture() -> Fixture {
        let suite = "CRReviewPromptTests.\(UUID().uuidString)"
        defaultsSuites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return Fixture(defaults: defaults,
                       clock: Clock(),
                       version: Version(),
                       requests: RequestCounter(),
                       calendar: calendar)
    }
}
