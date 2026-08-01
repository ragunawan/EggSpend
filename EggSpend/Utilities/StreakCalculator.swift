import Foundation

/// "Nest streak" — how many days in a row the user has hand-logged money movement.
///
/// This is an *engagement* metric, not a financial one, and the distinction drives
/// every choice below:
///
/// - **Keyed on `createdAt`, never `date`.** `date` is the day the money moved and
///   is freely backdated ("I bought this last Tuesday"); `createdAt` is the moment
///   the row was written, which is the only field that answers "did you actually
///   open EggSpend and log something that day?". A CSV import of three months of
///   history is one logging day, not ninety.
/// - **Excludes `isGenerated`.** `processRecurringTransactions` materializes overdue
///   recurring items on launch with no user involvement, so counting them would keep
///   a streak alive for somebody who never logged anything.
/// - **Includes `isAdjustment`.** Those rows only exist because the user hand-edited
///   an account balance (see `AccountBalanceService.applyBalanceEdit`), which is
///   exactly the engagement this measures — unlike the spend metrics elsewhere in the
///   app, which exclude adjustments because they aren't real spending.
/// - **Includes `Transfer`s.** Moving money between your own accounts is logging too.
/// - **Includes explicitly marked no-spend days.** A day where the user spent
///   nothing produces no transaction, so counting logged rows alone would break the
///   streak for the *best* possible financial day and quietly reward inventing a
///   transaction to protect the number. `NoSpendLedger` lets the user say "I spent
///   nothing today" instead, which is still a deliberate action and still true. See
///   that type for the rules that keep the escape hatch honest.
///
/// All day math goes through `Calendar.dateComponents(_:from:to:)` on `startOfDay`
/// values rather than 86,400-second arithmetic, so DST transitions don't silently
/// break or extend a run.
enum StreakCalculator {

    // MARK: - Result

    struct Streak: Equatable {
        /// Length of the run of consecutive active days ending today or yesterday.
        /// `0` once the run is broken (two or more days missed).
        let current: Int
        /// Longest run ever recorded, including the current one.
        let best: Int
        /// `startOfDay` of the most recent active day; `nil` when nothing was ever recorded.
        let lastLoggedDay: Date?
        /// Whether today is already accounted for — either something was logged or
        /// the day was marked no-spend. Named for the streak's question ("is today
        /// safe?"), not for how it was answered.
        let coveredToday: Bool

        /// A live streak that today hasn't extended yet — the state worth nudging about.
        /// Deliberately false when `current == 0`: there is nothing left to lose.
        var isAtRisk: Bool { current > 0 && !coveredToday }

        static let empty = Streak(current: 0, best: 0, lastLoggedDay: nil, coveredToday: false)
    }

    // MARK: - Day status

    /// How a single calendar day contributed to the streak. Drives the day-dot row
    /// in `NestStreakCard`; kept here so the view never re-derives streak semantics.
    enum DayStatus: Equatable {
        case logged
        case noSpend
        case missed
    }

    struct RecentDay: Identifiable, Equatable {
        var id: Date { date }
        let date: Date
        let status: DayStatus
    }

    /// Streak lengths worth celebrating, ascending. Shared with `MilestoneEngine`
    /// so the card and the celebration can never disagree about what counts.
    static let celebratedLengths = [3, 7, 14, 30, 60, 100, 365]

    /// The largest celebrated length this streak has reached, or `nil` below the
    /// first threshold.
    static func celebratedLength(reachedBy current: Int) -> Int? {
        celebratedLengths.last { current >= $0 }
    }

    // MARK: - Calculation

    /// Distinct days (as `startOfDay`) on which the user hand-logged something.
    static func loggedDays(
        transactions: [Transaction],
        transfers: [Transfer] = [],
        calendar: Calendar = .current
    ) -> Set<Date> {
        var days: Set<Date> = []
        for transaction in transactions where !transaction.isGenerated {
            days.insert(calendar.startOfDay(for: transaction.createdAt))
        }
        for transfer in transfers {
            days.insert(calendar.startOfDay(for: transfer.createdAt))
        }
        return days
    }

    static func streak(
        transactions: [Transaction],
        transfers: [Transfer] = [],
        noSpendDays: Set<Date> = [],
        asOf now: Date = .now,
        calendar: Calendar = .current
    ) -> Streak {
        streak(
            loggedDays: loggedDays(transactions: transactions, transfers: transfers, calendar: calendar),
            noSpendDays: noSpendDays,
            asOf: now,
            calendar: calendar
        )
    }

    /// The last `count` days ending today, oldest first, each tagged with how it
    /// contributed. A day that was both logged and marked no-spend reads as
    /// `.logged` — an actual transaction is the stronger signal, and the two
    /// together mean the user logged something after marking the day quiet.
    static func recentDays(
        count: Int = 7,
        loggedDays: Set<Date>,
        noSpendDays: Set<Date> = [],
        asOf now: Date = .now,
        calendar: Calendar = .current
    ) -> [RecentDay] {
        let today = calendar.startOfDay(for: now)
        return (0..<max(0, count)).reversed().compactMap { offset in
            guard let shifted = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            // Re-normalize: subtracting a day from midnight lands on a wall-clock
            // time that may not exist on a spring-forward date.
            let day = calendar.startOfDay(for: shifted)
            let status: DayStatus
            if loggedDays.contains(day) {
                status = .logged
            } else if noSpendDays.contains(day) {
                status = .noSpend
            } else {
                status = .missed
            }
            return RecentDay(date: day, status: status)
        }
    }

    /// Core run-length math over an already-reduced set of days.
    /// Split out from the model-walking overload above so tests can pin the
    /// calendar edges (DST, month/year boundaries, leap day) without building
    /// SwiftData fixtures for each one.
    static func streak(
        loggedDays: Set<Date>,
        noSpendDays: Set<Date> = [],
        asOf now: Date = .now,
        calendar: Calendar = .current
    ) -> Streak {
        let today = calendar.startOfDay(for: now)
        // A no-spend mark dated in the future would read as "covered today" via the
        // clamp below and let a streak run itself. `NoSpendLedger.isMarkable` already
        // refuses to write one; this is the read-side guard for a value that slipped
        // in some other way (a timezone jump backward across the date line).
        let days = loggedDays.union(noSpendDays.filter { calendar.startOfDay(for: $0) <= today })

        guard let newest = days.max() else { return .empty }
        let sorted = days.sorted()

        // Best run: one ascending pass, breaking the run whenever two adjacent
        // days aren't exactly one calendar day apart.
        var best = 1
        var run = 1
        for (previous, day) in zip(sorted, sorted.dropFirst()) {
            run = isNextDay(day, after: previous, calendar: calendar) ? run + 1 : 1
            best = max(best, run)
        }

        // A `createdAt` in the future (device clock skew, or a fixture) would
        // otherwise read as a negative gap and mark a logged-today streak "at
        // risk"; clamping treats anything at-or-after today as logged today.
        let daysSinceNewest = max(0, calendar.dateComponents([.day], from: newest, to: today).day ?? 0)

        // One grace day: logging at 11pm Monday then 1am Wednesday keeps the run
        // alive, missing a full day ends it.
        guard daysSinceNewest <= 1 else {
            return Streak(current: 0, best: best, lastLoggedDay: newest, coveredToday: false)
        }

        var current = 1
        var cursor = newest
        for day in sorted.dropLast().reversed() {
            guard isNextDay(cursor, after: day, calendar: calendar) else { break }
            current += 1
            cursor = day
        }

        return Streak(
            current: current,
            best: max(best, current),
            lastLoggedDay: newest,
            coveredToday: daysSinceNewest == 0
        )
    }

    private static func isNextDay(_ day: Date, after previous: Date, calendar: Calendar) -> Bool {
        calendar.dateComponents([.day], from: previous, to: day).day == 1
    }
}
