import XCTest
@testable import EggSpend

final class NoSpendLedgerTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var ledger: NoSpendLedger!

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        return calendar
    }()

    override func setUpWithError() throws {
        // A throwaway suite per test, so these never touch the real app defaults
        // and can't leak state between cases.
        suiteName = "NoSpendLedgerTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        ledger = NoSpendLedger(defaults: defaults)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        ledger = nil
        suiteName = nil
    }

    private func day(_ year: Int, _ month: Int, _ dayOfMonth: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: dayOfMonth)) ?? .now
    }

    // MARK: - Day keys

    func testDayKeyIsZeroPadded() {
        XCTAssertEqual(NoSpendLedger.dayKey(for: day(2026, 7, 4), calendar: calendar), "2026-07-04")
        XCTAssertEqual(NoSpendLedger.dayKey(for: day(2026, 12, 25), calendar: calendar), "2026-12-25")
    }

    func testDayKeyIsStableAcrossTimesOfDay() {
        let morning = calendar.date(from: DateComponents(year: 2026, month: 7, day: 28, hour: 0, minute: 5)) ?? .now
        let night = calendar.date(from: DateComponents(year: 2026, month: 7, day: 28, hour: 23, minute: 55)) ?? .now
        XCTAssertEqual(
            NoSpendLedger.dayKey(for: morning, calendar: calendar),
            NoSpendLedger.dayKey(for: night, calendar: calendar)
        )
    }

    func testDayKeyRoundTripsAcrossALeapDay() {
        let leapDay = day(2024, 2, 29)
        let key = NoSpendLedger.dayKey(for: leapDay, calendar: calendar)
        XCTAssertEqual(key, "2024-02-29")
        XCTAssertEqual(NoSpendLedger.date(fromDayKey: key, calendar: calendar), leapDay)
    }

    func testMalformedDayKeysAreRejectedNotCrashed() {
        XCTAssertNil(NoSpendLedger.date(fromDayKey: "", calendar: calendar))
        XCTAssertNil(NoSpendLedger.date(fromDayKey: "2026-07", calendar: calendar))
        XCTAssertNil(NoSpendLedger.date(fromDayKey: "not-a-date", calendar: calendar))
        XCTAssertNil(NoSpendLedger.date(fromDayKey: "2026-07-28-extra", calendar: calendar))
    }

    func testCorruptedStoredKeysAreDroppedFromReads() {
        defaults.set(["2026-07-28", "garbage", "2026-07-27"], forKey: NoSpendLedger.markedDaysKey)
        let days = ledger.markedDays(calendar: calendar)
        XCTAssertEqual(days, [day(2026, 7, 28), day(2026, 7, 27)])
    }

    // MARK: - Markable window

    func testTodayAndYesterdayAreMarkable() {
        let now = day(2026, 7, 28)
        XCTAssertTrue(NoSpendLedger.isMarkable(day(2026, 7, 28), asOf: now, calendar: calendar))
        XCTAssertTrue(NoSpendLedger.isMarkable(day(2026, 7, 27), asOf: now, calendar: calendar))
    }

    func testFutureDaysAreNotMarkable() {
        let now = day(2026, 7, 28)
        XCTAssertFalse(NoSpendLedger.isMarkable(day(2026, 7, 29), asOf: now, calendar: calendar))
        XCTAssertFalse(NoSpendLedger.isMarkable(day(2026, 8, 15), asOf: now, calendar: calendar))
    }

    func testDaysOlderThanYesterdayAreNotMarkable() {
        let now = day(2026, 7, 28)
        XCTAssertFalse(NoSpendLedger.isMarkable(day(2026, 7, 26), asOf: now, calendar: calendar))
        XCTAssertFalse(NoSpendLedger.isMarkable(day(2026, 1, 1), asOf: now, calendar: calendar))
    }

    // MARK: - Writes

    func testMarkingTodayPersists() {
        let now = day(2026, 7, 28)
        XCTAssertTrue(ledger.mark(now, asOf: now, calendar: calendar))
        XCTAssertTrue(ledger.isMarked(now, calendar: calendar))
        XCTAssertEqual(ledger.markedDays(calendar: calendar), [now])
    }

    func testMarkingTwiceIsIdempotent() {
        let now = day(2026, 7, 28)
        XCTAssertTrue(ledger.mark(now, asOf: now, calendar: calendar))
        XCTAssertFalse(ledger.mark(now, asOf: now, calendar: calendar), "Second mark reports no change")
        XCTAssertEqual(ledger.markedDayKeys.count, 1)
    }

    func testMarkingAFutureDayWritesNothing() {
        let now = day(2026, 7, 28)
        XCTAssertFalse(ledger.mark(day(2026, 7, 29), asOf: now, calendar: calendar))
        XCTAssertTrue(ledger.markedDayKeys.isEmpty, "A rejected mark must not leave a record")
    }

    func testMarkingAnOldDayWritesNothing() {
        let now = day(2026, 7, 28)
        XCTAssertFalse(ledger.mark(day(2026, 7, 20), asOf: now, calendar: calendar))
        XCTAssertTrue(ledger.markedDayKeys.isEmpty)
    }

    func testUnmarkRemovesTheDay() {
        let now = day(2026, 7, 28)
        ledger.mark(now, asOf: now, calendar: calendar)
        XCTAssertTrue(ledger.unmark(now, calendar: calendar))
        XCTAssertFalse(ledger.isMarked(now, calendar: calendar))
    }

    func testUnmarkIgnoresTheMarkableWindow() {
        // Undoing a mistake must stay possible after the day ages out of the
        // window — otherwise a mis-tap is permanent.
        let markedOn = day(2026, 7, 28)
        ledger.mark(markedOn, asOf: markedOn, calendar: calendar)
        XCTAssertTrue(ledger.unmark(markedOn, calendar: calendar), "Unmark is not window-limited")
        XCTAssertTrue(ledger.markedDayKeys.isEmpty)
    }

    func testUnmarkingAnUnmarkedDayReportsNoChange() {
        XCTAssertFalse(ledger.unmark(day(2026, 7, 28), calendar: calendar))
    }

    func testResetClearsEverything() {
        let now = day(2026, 7, 28)
        ledger.mark(now, asOf: now, calendar: calendar)
        ledger.mark(day(2026, 7, 27), asOf: now, calendar: calendar)
        ledger.reset()
        XCTAssertTrue(ledger.markedDayKeys.isEmpty)
    }

    func testStoredKeysAreSortedForDeterminism() {
        let now = day(2026, 7, 28)
        ledger.mark(now, asOf: now, calendar: calendar)
        ledger.mark(day(2026, 7, 27), asOf: now, calendar: calendar)
        XCTAssertEqual(defaults.stringArray(forKey: NoSpendLedger.markedDaysKey), ["2026-07-27", "2026-07-28"])
    }

    // MARK: - Integration with the streak

    func testMarkedDaysFeedTheStreakCalculator() {
        let today = day(2026, 7, 28)
        ledger.mark(today, asOf: today, calendar: calendar)

        let result = StreakCalculator.streak(
            loggedDays: [day(2026, 7, 27)],
            noSpendDays: ledger.markedDays(calendar: calendar),
            asOf: today,
            calendar: calendar
        )
        XCTAssertEqual(result.current, 2)
        XCTAssertTrue(result.coveredToday)
    }
}
