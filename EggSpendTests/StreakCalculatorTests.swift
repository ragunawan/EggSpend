import XCTest
import SwiftData
@testable import EggSpend

final class StreakCalculatorTests: XCTestCase {
    var container: ModelContainer!
    var context: ModelContext!

    /// Fixed Gregorian calendar in a DST-observing zone, so day math is
    /// deterministic and the spring-forward case below is exercised for real.
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        return calendar
    }()

    override func setUpWithError() throws {
        let schema = Schema([Transaction.self, TransactionCategory.self, Account.self,
                             Budget.self, RecurringTransaction.self, SavingsGoal.self, Transfer.self, BalanceSnapshot.self, CategoryRule.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        container = try ModelContainer(for: schema, configurations: [config])
        context = ModelContext(container)
    }

    override func tearDownWithError() throws {
        container = nil
        context = nil
    }

    private func day(_ year: Int, _ month: Int, _ dayOfMonth: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: dayOfMonth)) ?? .now
    }

    /// A transaction whose `createdAt` is pinned — the field the streak reads.
    private func logged(on createdAt: Date, dated: Date? = nil, isGenerated: Bool = false) -> Transaction {
        let transaction = Transaction(
            title: "Coffee",
            amount: 4.50,
            date: dated ?? createdAt,
            type: .expense,
            isGenerated: isGenerated
        )
        transaction.createdAt = createdAt
        return transaction
    }

    // MARK: - Run length

    func testEmptyWhenNothingLogged() {
        let result = StreakCalculator.streak(loggedDays: [], asOf: day(2026, 7, 28), calendar: calendar)
        XCTAssertEqual(result, .empty)
        XCTAssertFalse(result.isAtRisk)
    }

    func testSingleDayLoggedTodayIsAOneDayStreak() {
        let result = StreakCalculator.streak(
            loggedDays: [day(2026, 7, 28)],
            asOf: day(2026, 7, 28),
            calendar: calendar
        )
        XCTAssertEqual(result.current, 1)
        XCTAssertEqual(result.best, 1)
        XCTAssertTrue(result.coveredToday)
        XCTAssertFalse(result.isAtRisk)
    }

    func testConsecutiveDaysAccumulate() {
        let days: Set<Date> = [day(2026, 7, 26), day(2026, 7, 27), day(2026, 7, 28)]
        let result = StreakCalculator.streak(loggedDays: days, asOf: day(2026, 7, 28), calendar: calendar)
        XCTAssertEqual(result.current, 3)
        XCTAssertEqual(result.best, 3)
    }

    func testGraceDayKeepsStreakAliveWhenLastLoggedYesterday() {
        let days: Set<Date> = [day(2026, 7, 26), day(2026, 7, 27)]
        let result = StreakCalculator.streak(loggedDays: days, asOf: day(2026, 7, 28), calendar: calendar)
        XCTAssertEqual(result.current, 2, "Yesterday's entry keeps the run alive through today")
        XCTAssertFalse(result.coveredToday)
        XCTAssertTrue(result.isAtRisk, "A live streak with nothing logged today is the nudge state")
    }

    func testTwoDayGapBreaksCurrentStreakButPreservesBest() {
        let days: Set<Date> = [day(2026, 7, 20), day(2026, 7, 21), day(2026, 7, 22), day(2026, 7, 23)]
        let result = StreakCalculator.streak(loggedDays: days, asOf: day(2026, 7, 28), calendar: calendar)
        XCTAssertEqual(result.current, 0)
        XCTAssertEqual(result.best, 4)
        XCTAssertFalse(result.isAtRisk, "Nothing left to lose once the run is broken")
        XCTAssertEqual(result.lastLoggedDay, day(2026, 7, 23))
    }

    func testBestReflectsAnEarlierLongerRun() {
        let days: Set<Date> = [
            day(2026, 6, 1), day(2026, 6, 2), day(2026, 6, 3), day(2026, 6, 4), day(2026, 6, 5),
            day(2026, 7, 27), day(2026, 7, 28)
        ]
        let result = StreakCalculator.streak(loggedDays: days, asOf: day(2026, 7, 28), calendar: calendar)
        XCTAssertEqual(result.current, 2)
        XCTAssertEqual(result.best, 5)
    }

    func testRunSpansMonthBoundary() {
        let days: Set<Date> = [day(2026, 6, 29), day(2026, 6, 30), day(2026, 7, 1)]
        let result = StreakCalculator.streak(loggedDays: days, asOf: day(2026, 7, 1), calendar: calendar)
        XCTAssertEqual(result.current, 3)
    }

    func testDaylightSavingTransitionDoesNotBreakRun() {
        // US spring-forward 2026 is March 8: that day is only 23 hours long, so
        // any 86,400-second arithmetic would drop the run here.
        let days: Set<Date> = [day(2026, 3, 7), day(2026, 3, 8), day(2026, 3, 9)]
        let result = StreakCalculator.streak(loggedDays: days, asOf: day(2026, 3, 9), calendar: calendar)
        XCTAssertEqual(result.current, 3)
        XCTAssertEqual(result.best, 3)
    }

    // MARK: - No-spend days

    func testNoSpendDayBridgesAGapThatWouldOtherwiseBreakTheStreak() {
        // Logged Mon and Wed, spent nothing Tue. Without the no-spend mark this is
        // two separate runs; with it, one unbroken three-day streak.
        let entries: Set<Date> = [day(2026, 7, 27), day(2026, 7, 29)]
        let broken = StreakCalculator.streak(loggedDays: entries, asOf: day(2026, 7, 29), calendar: calendar)
        XCTAssertEqual(broken.current, 1)

        let bridged = StreakCalculator.streak(
            loggedDays: entries,
            noSpendDays: [day(2026, 7, 28)],
            asOf: day(2026, 7, 29),
            calendar: calendar
        )
        XCTAssertEqual(bridged.current, 3, "A no-spend day must count toward the run")
        XCTAssertEqual(bridged.best, 3)
    }

    func testNoSpendDayAloneCoversToday() {
        let result = StreakCalculator.streak(
            loggedDays: [day(2026, 7, 27)],
            noSpendDays: [day(2026, 7, 28)],
            asOf: day(2026, 7, 28),
            calendar: calendar
        )
        XCTAssertEqual(result.current, 2)
        XCTAssertTrue(result.coveredToday)
        XCTAssertFalse(result.isAtRisk, "Marking today no-spend clears the nudge state")
    }

    func testFutureNoSpendDaysAreIgnored() {
        // The read-side honesty guard: a mark dated ahead of today must not be able
        // to run the streak forward on its own.
        let result = StreakCalculator.streak(
            loggedDays: [],
            noSpendDays: [day(2026, 7, 29), day(2026, 7, 30), day(2026, 7, 31)],
            asOf: day(2026, 7, 28),
            calendar: calendar
        )
        XCTAssertEqual(result, .empty)
    }

    func testNoSpendDayCannotResurrectALongBrokenStreak() {
        let entries: Set<Date> = [day(2026, 7, 1), day(2026, 7, 2)]
        let result = StreakCalculator.streak(
            loggedDays: entries,
            noSpendDays: [day(2026, 7, 28)],
            asOf: day(2026, 7, 28),
            calendar: calendar
        )
        XCTAssertEqual(result.current, 1, "Today is covered, but the July 2 run stays severed")
        XCTAssertEqual(result.best, 2)
    }

    // MARK: - What counts as logging

    func testLoggedDaysUsesCreatedAtNotTransactionDate() {
        // The CSV-import defense: ninety days of backdated history imported in one
        // sitting is one logging day, not ninety.
        let importDay = day(2026, 7, 28)
        let transactions = (1...90).map { offset -> Transaction in
            let backdated = calendar.date(byAdding: .day, value: -offset, to: importDay) ?? importDay
            return logged(on: importDay, dated: backdated)
        }

        let days = StreakCalculator.loggedDays(transactions: transactions, calendar: calendar)
        XCTAssertEqual(days, [importDay])
    }

    func testGeneratedTransactionsDoNotSustainAStreak() {
        // Recurring items materialize on launch with no user involvement.
        let transactions = [
            logged(on: day(2026, 7, 26), isGenerated: true),
            logged(on: day(2026, 7, 27), isGenerated: true),
            logged(on: day(2026, 7, 28), isGenerated: true)
        ]
        let days = StreakCalculator.loggedDays(transactions: transactions, calendar: calendar)
        XCTAssertTrue(days.isEmpty)
    }

    func testBalanceAdjustmentsAndTransfersCount() {
        let adjustment = Transaction(title: "Balance correction", amount: 12, date: day(2026, 7, 27),
                                     type: .expense, isAdjustment: true)
        adjustment.createdAt = day(2026, 7, 27)

        let transfer = Transfer(amount: 100, date: day(2026, 7, 28), fromAccount: nil, toAccount: nil)
        transfer.createdAt = day(2026, 7, 28)

        let days = StreakCalculator.loggedDays(
            transactions: [adjustment],
            transfers: [transfer],
            calendar: calendar
        )
        XCTAssertEqual(days, [day(2026, 7, 27), day(2026, 7, 28)])
    }

    func testMultipleEntriesOnOneDayCountOnce() {
        let transactions = [
            logged(on: day(2026, 7, 28)),
            logged(on: day(2026, 7, 28)),
            logged(on: day(2026, 7, 28))
        ]
        XCTAssertEqual(StreakCalculator.loggedDays(transactions: transactions, calendar: calendar).count, 1)
    }

    // MARK: - Recent day row

    func testRecentDaysReportsStatusesOldestFirst() {
        let today = day(2026, 7, 28)
        let days = StreakCalculator.recentDays(
            count: 4,
            loggedDays: [today, day(2026, 7, 26)],
            noSpendDays: [day(2026, 7, 27)],
            asOf: today,
            calendar: calendar
        )

        XCTAssertEqual(days.map(\.date), [day(2026, 7, 25), day(2026, 7, 26), day(2026, 7, 27), today])
        XCTAssertEqual(days.map(\.status), [.missed, .logged, .noSpend, .logged])
    }

    func testLoggedWinsOverNoSpendOnTheSameDay() {
        let today = day(2026, 7, 28)
        let days = StreakCalculator.recentDays(
            count: 1,
            loggedDays: [today],
            noSpendDays: [today],
            asOf: today,
            calendar: calendar
        )
        XCTAssertEqual(days.map(\.status), [.logged])
    }

    // MARK: - Celebrated lengths

    func testCelebratedLengthReturnsHighestThresholdReached() {
        XCTAssertNil(StreakCalculator.celebratedLength(reachedBy: 2))
        XCTAssertEqual(StreakCalculator.celebratedLength(reachedBy: 3), 3)
        XCTAssertEqual(StreakCalculator.celebratedLength(reachedBy: 6), 3)
        XCTAssertEqual(StreakCalculator.celebratedLength(reachedBy: 7), 7)
        XCTAssertEqual(StreakCalculator.celebratedLength(reachedBy: 400), 365)
    }
}
