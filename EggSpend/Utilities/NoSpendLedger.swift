import Foundation

/// Days the user explicitly marked as "I spent nothing today".
///
/// **Why this exists.** `StreakCalculator` counts days the user hand-logged
/// something, which on its own makes a spend-free day break the streak — the
/// mechanic would punish the exact behavior a budgeting app exists to encourage,
/// and would push the user toward inventing a transaction to protect a number.
/// Marking a no-spend day is still a deliberate action (the user opened the app
/// and told it something true), so it keeps the streak honest while removing the
/// perverse incentive.
///
/// **Honesty rules**, enforced in `isMarkable(_:asOf:)`:
/// - You cannot mark a future day. Pre-declaring a week of no-spend days would
///   let the streak run itself, and `StreakCalculator` treats any day at-or-after
///   today as "logged today".
/// - You cannot mark anything older than yesterday. One day of reach matches the
///   streak's existing one-day grace period, so a forgotten evening is
///   recoverable but a long-broken streak can't be retroactively repaired.
///
/// **Storage.** `UserDefaults`, keyed by calendar day, matching `MilestoneLedger`'s
/// shape. This is deliberately device-local and not part of the CloudKit-synced
/// SwiftData store: a no-spend mark is engagement bookkeeping, not financial
/// record, and adding a tenth `@Model` would mean a schema migration on a
/// CloudKit-backed container plus touching the schema list in every test file.
/// The trade-off is that a two-device user has two separate streaks and a
/// reinstall starts over. If this ever needs to sync, promote it to a `@Model`
/// with a `day` string key — the `dayKey(for:)` format below is designed to port
/// over unchanged.
struct NoSpendLedger {
    static let markedDaysKey = "noSpendDays"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: - Day keys

    /// Stable `yyyy-MM-dd` key for a calendar day.
    ///
    /// Built from `DateComponents` rather than a `DateFormatter` so it is pure,
    /// allocation-free, and immune to locale surprises (a Persian or Buddhist
    /// calendar locale would otherwise format a different year into the key).
    /// Storing the *day* rather than a `Date` also means the record survives a
    /// timezone change: a day marked in Tokyo stays that calendar day after the
    /// user flies home, instead of sliding across midnight.
    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Inverse of `dayKey(for:)`, returning the `startOfDay` the key denotes.
    /// Returns `nil` for malformed keys so a corrupted default can't crash a read.
    static func date(fromDayKey key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    // MARK: - Policy

    /// Whether `date` is a day the user is allowed to mark: today or yesterday only.
    static func isMarkable(_ date: Date, asOf now: Date = .now, calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        guard let daysAgo = calendar.dateComponents([.day], from: day, to: today).day else { return false }
        return daysAgo == 0 || daysAgo == 1
    }

    // MARK: - Reads

    var markedDayKeys: Set<String> {
        Set(defaults.stringArray(forKey: Self.markedDaysKey) ?? [])
    }

    /// Marked days as `startOfDay` dates, ready to union into a streak calculation.
    /// Unparseable keys are dropped rather than surfaced.
    func markedDays(calendar: Calendar = .current) -> Set<Date> {
        Set(markedDayKeys.compactMap { Self.date(fromDayKey: $0, calendar: calendar) })
    }

    func isMarked(_ date: Date, calendar: Calendar = .current) -> Bool {
        markedDayKeys.contains(Self.dayKey(for: date, calendar: calendar))
    }

    // MARK: - Writes

    /// Marks `date` as a no-spend day. Returns `false` (and writes nothing) when
    /// the day is outside the markable window or already marked.
    @discardableResult
    func mark(_ date: Date, asOf now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard Self.isMarkable(date, asOf: now, calendar: calendar) else { return false }
        var keys = markedDayKeys
        guard keys.insert(Self.dayKey(for: date, calendar: calendar)).inserted else { return false }
        // Sorted so the stored value is deterministic (Set iteration order isn't).
        defaults.set(keys.sorted(), forKey: Self.markedDaysKey)
        return true
    }

    /// Removes a mark. Unlike `mark`, this is not window-limited — undoing a
    /// mistake must always be possible, including on a day that has since aged
    /// out of the markable window.
    @discardableResult
    func unmark(_ date: Date, calendar: Calendar = .current) -> Bool {
        var keys = markedDayKeys
        guard keys.remove(Self.dayKey(for: date, calendar: calendar)) != nil else { return false }
        defaults.set(keys.sorted(), forKey: Self.markedDaysKey)
        return true
    }

    /// Clears every mark. Used by the Settings data reset so a wiped app starts over.
    func reset() {
        defaults.removeObject(forKey: Self.markedDaysKey)
    }
}
