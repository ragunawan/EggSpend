import Foundation

/// Hidden delights — the literal Easter eggs in an app named after eggs.
///
/// Every rule in here is pure and deterministic so the whole set is unit-testable
/// without a simulator: no randomness, no `Date.now` reached for internally, no
/// UI state. The view layer decides how to *show* an egg; this type only decides
/// whether one exists.
///
/// Design rule for anything added here: an Easter egg may never change a number,
/// a balance, or a saved record. They are cosmetic by construction — a delight
/// that silently altered someone's finances would be a bug, not a joke.
enum EasterEgg {

    // MARK: - Golden egg amounts

    /// A playful amount worth acknowledging when the user types it.
    struct GoldenEgg: Identifiable, Equatable {
        let id: String
        let label: String
        let icon: String
    }

    /// Amounts (in whole cents) with a hand-written nod, checked before the
    /// pattern rules below so a value matching both gets the specific label.
    private static let namedAmounts: [Int: (label: String, icon: String)] = [
        1:       ("Every penny counts",  "centsign.circle.fill"),
        314:     ("Pi to the penny",     "circle.circle.fill"),
        420:     ("Nice round number",   "leaf.fill"),
        777:     ("Lucky sevens",        "seal.fill"),
        1_337:   ("Elite spending",      "terminal.fill"),
        4_200:   ("The Answer",          "questionmark.circle.fill"),
        12_345:  ("Counting up",         "list.number"),
        100_000: ("Four figures",        "banknote.fill"),
        1_000_000: ("Five figures",      "building.columns.fill"),
    ]

    /// The full catalogue, for the "eggs found" counter on the hidden nest screen.
    static var goldenEggCount: Int { namedAmounts.count + 1 }  // + the repeating-digits rule

    /// Returns a golden egg when `amount` is one of the playful values, else `nil`.
    ///
    /// Works in whole cents rather than `Double` comparisons so `13.37` matches
    /// exactly once and near-misses like `13.371` don't.
    static func goldenEgg(forAmount amount: Double) -> GoldenEgg? {
        // Double → Int conversion traps on out-of-range values, so bound this
        // before converting. Nothing above a billion is a joke amount anyway.
        guard amount.isFinite, amount > 0, amount < 1_000_000_000 else { return nil }
        let cents = Int((amount * 100).rounded())
        guard cents > 0 else { return nil }

        if let named = namedAmounts[cents] {
            return GoldenEgg(id: "golden-\(cents)", label: named.label, icon: named.icon)
        }

        // Three or more identical digits: 1.11, 11.11, 2.22, 555.55 …
        let digits = String(cents)
        if digits.count >= 3, Set(digits).count == 1 {
            return GoldenEgg(id: "golden-repdigit", label: "Repeating digits", icon: "circle.hexagongrid.fill")
        }

        return nil
    }

    // MARK: - Seasonal eggs

    enum Season: String, Equatable, CaseIterable {
        /// The anniversary of the user's first launch.
        case hatchDay
        case easter
        case aprilFools
        case leapDay
        case newYear

        var label: String {
            switch self {
            case .hatchDay:   return "Happy hatch day"
            case .easter:     return "You found the Easter egg"
            case .aprilFools: return "No tricks in here"
            case .leapDay:    return "A day that barely exists"
            case .newYear:    return "Fresh nest, fresh year"
            }
        }

        var icon: String {
            switch self {
            case .hatchDay:   return "birthday.cake.fill"
            case .easter:     return "sparkles"
            case .aprilFools: return "theatermasks.fill"
            case .leapDay:    return "calendar.badge.plus"
            case .newYear:    return "fireworks"
            }
        }
    }

    /// Checked in this order so a collision resolves the same way every time.
    /// Easter genuinely can land on April 1st (it did in 2018), and a hatch day
    /// can land on any of them — the personal one wins, then the namesake.
    private static let seasonPrecedence: [Season] = [.hatchDay, .easter, .aprilFools, .leapDay, .newYear]

    /// The season in effect on `date`, or `nil` on the ~360 ordinary days a year.
    static func season(
        on date: Date,
        installedOn installDate: Date? = nil,
        calendar: Calendar = .current
    ) -> Season? {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }

        return seasonPrecedence.first { season in
            switch season {
            case .hatchDay:
                guard let installDate else { return false }
                let installed = calendar.dateComponents([.year, .month, .day], from: installDate)
                // Strictly later year, so the install day itself isn't an anniversary.
                return installed.month == month && installed.day == day && (installed.year ?? year) < year
            case .easter:
                let easter = easterSunday(year: year)
                return easter.month == month && easter.day == day
            case .aprilFools:
                return month == 4 && day == 1
            case .leapDay:
                return month == 2 && day == 29
            case .newYear:
                return month == 1 && day == 1
            }
        }
    }

    /// The date of Easter Sunday in the Gregorian calendar, by the anonymous
    /// Gregorian computus (Meeus/Jones/Butcher). Integer arithmetic only —
    /// valid for any Gregorian year, and the reason this app can find its own
    /// namesake holiday without shipping a lookup table.
    static func easterSunday(year: Int) -> (month: Int, day: Int) {
        let a = year % 19
        let b = year / 100
        let c = year % 100
        let d = b / 4
        let e = b % 4
        let f = (b + 8) / 25
        let g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4
        let k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let numerator = h + l - 7 * m + 114
        return (month: numerator / 31, day: (numerator % 31) + 1)
    }

    // MARK: - Tap to hatch

    /// Counts rapid repeated taps on the Home title. Seven taps in a row, each
    /// within `window` of the last, opens the hidden nest screen; pausing resets.
    ///
    /// A value type with an injected clock rather than a `Timer`, so the whole
    /// gesture can be exercised in tests.
    struct HatchTapCounter: Equatable {
        static let tapsRequired = 7
        static let window: TimeInterval = 1.5

        private(set) var count = 0
        private var lastTap: Date?

        init() {}

        /// Registers one tap. Returns `true` exactly on the tap that completes the
        /// sequence, and resets so the next tap starts a fresh run.
        mutating func registerTap(at now: Date = .now) -> Bool {
            if let lastTap, now.timeIntervalSince(lastTap) > Self.window {
                count = 0
            }
            count += 1
            lastTap = now
            guard count >= Self.tapsRequired else { return false }
            reset()
            return true
        }

        mutating func reset() {
            count = 0
            lastTap = nil
        }
    }

    // MARK: - Persistence

    /// Records which golden eggs the user has stumbled onto, for the counter on
    /// the hidden nest screen. `UserDefaults`-backed and injectable, matching
    /// `MilestoneLedger`'s shape.
    struct GoldenEggCollection {
        static let foundIDsKey = "goldenEggsFound"

        private let defaults: UserDefaults

        init(defaults: UserDefaults = .standard) {
            self.defaults = defaults
        }

        var foundIDs: Set<String> {
            Set(defaults.stringArray(forKey: Self.foundIDsKey) ?? [])
        }

        func record(_ egg: GoldenEgg) {
            var ids = foundIDs
            guard ids.insert(egg.id).inserted else { return }
            defaults.set(ids.sorted(), forKey: Self.foundIDsKey)
        }

        func reset() {
            defaults.removeObject(forKey: Self.foundIDsKey)
        }
    }

    /// The day this install first ran, stamped lazily on first read. Used only for
    /// the `hatchDay` season — nothing financial depends on it, so a reinstall
    /// simply starts the anniversary clock over.
    static let installDateKey = "nestInstallDate"

    static func installDate(defaults: UserDefaults = .standard, now: Date = .now) -> Date {
        if let stored = defaults.object(forKey: installDateKey) as? Date { return stored }
        defaults.set(now, forKey: installDateKey)
        return now
    }
}
