import Foundation

// MARK: - Nest Moment

/// A celebration-worthy event ("hatch moment") detected from existing app data.
///
/// `id` is the load-bearing field: it is stable across launches and recomputations,
/// so `MilestoneLedger` can guarantee each moment is celebrated exactly once. Never
/// derive an `id` from anything volatile (a formatted amount, a date, an array
/// index) — a drifting id re-fires an old celebration.
struct NestMoment: Identifiable, Equatable {

    enum Kind: String, Equatable {
        case firstEntry
        case streak
        case goalProgress
        case goalReached
        case debtFree
        case netWorth

        /// Which moment wins when several unlock at the same time. Rarity first:
        /// paying off a debt or finishing a goal is a once-in-a-long-while event,
        /// a streak tick is not.
        var priority: Int {
            switch self {
            case .goalReached: return 100
            case .debtFree:    return 90
            case .netWorth:    return 80
            case .streak:      return 70
            case .goalProgress: return 60
            case .firstEntry:  return 50
            }
        }
    }

    /// Semantic accent, resolved to a `Color` in the view layer — this type stays
    /// in `Utilities/` and must not import SwiftUI.
    enum Accent: String, Equatable {
        case yolk
        case leaf
        case blue
        case brown
    }

    let id: String
    let kind: Kind
    let title: String
    let message: String
    let icon: String
    let accent: Accent

    var priority: Int { kind.priority }
}

// MARK: - Milestone Engine

/// Detects `NestMoment`s from the data the app already has. Pure and deterministic:
/// same inputs, same output, no persistence and no side effects — deciding what has
/// *already been celebrated* is `MilestoneLedger`'s job, deliberately kept separate
/// so this can be tested without touching UserDefaults.
///
/// Anti-spam rule: at most one moment per "ladder". A user who crosses several
/// net-worth thresholds in one go gets the highest one, not five stacked
/// celebrations; likewise one moment per savings goal, and one streak moment.
enum MilestoneEngine {

    /// Net-worth levels worth marking, ascending.
    static let netWorthThresholds: [Double] = [
        1_000, 5_000, 10_000, 25_000, 50_000, 100_000, 250_000, 500_000, 1_000_000
    ]

    /// Savings-goal completion percentages worth marking before the goal is met.
    static let goalProgressThresholds = [25, 50, 75]

    /// Balances within half a cent of zero are zero. Account balances are `Double`
    /// (see the currency note in CLAUDE.md), so `== 0` is not safe here.
    private static let zeroTolerance = 0.005

    static func moments(
        transactions: [Transaction],
        accounts: [Account],
        goals: [SavingsGoal],
        snapshots: [BalanceSnapshot],
        streak: StreakCalculator.Streak,
        locale: Locale = .current
    ) -> [NestMoment] {
        var moments: [NestMoment] = []

        moments.append(contentsOf: firstEntryMoment(transactions: transactions))
        moments.append(contentsOf: streakMoment(streak: streak))
        moments.append(contentsOf: goalMoments(goals: goals, locale: locale))
        moments.append(contentsOf: debtFreeMoments(accounts: accounts, snapshots: snapshots))
        moments.append(contentsOf: netWorthMoments(accounts: accounts, locale: locale))

        // Highest priority first; `id` breaks ties so the ordering is stable no
        // matter what order the model arrays arrived in.
        return moments.sorted {
            $0.priority != $1.priority ? $0.priority > $1.priority : $0.id < $1.id
        }
    }

    // MARK: First entry

    private static func firstEntryMoment(transactions: [Transaction]) -> [NestMoment] {
        // Mirrors StreakCalculator's definition of "the user logged this" —
        // an auto-materialized recurring charge is not a first entry.
        guard transactions.contains(where: { !$0.isGenerated }) else { return [] }
        return [NestMoment(
            id: "first-entry",
            kind: .firstEntry,
            title: "First egg in the nest",
            message: "You logged your first transaction. Everything EggSpend shows you grows from here.",
            icon: "sparkles",
            accent: .yolk
        )]
    }

    // MARK: Streak

    private static func streakMoment(streak: StreakCalculator.Streak) -> [NestMoment] {
        guard let length = StreakCalculator.celebratedLength(reachedBy: streak.current) else { return [] }
        return [NestMoment(
            id: "streak-\(length)",
            kind: .streak,
            title: "\(length)-day streak",
            message: streakMessage(for: length),
            icon: "flame.fill",
            accent: .yolk
        )]
    }

    private static func streakMessage(for length: Int) -> String {
        switch length {
        case ..<7:   return "Three days of logging in a row. This is how the habit starts."
        case ..<30:  return "\(length) days straight. Your numbers are staying honest because you keep showing up."
        case ..<365: return "\(length) days without a gap. Most people never get here."
        default:     return "A full year of logging. Your nest has a year of real history in it now."
        }
    }

    // MARK: Savings goals

    private static func goalMoments(goals: [SavingsGoal], locale: Locale) -> [NestMoment] {
        goals.compactMap { goal -> NestMoment? in
            if goal.isGoalMet {
                return NestMoment(
                    id: "goal-\(goal.id.uuidString)-reached",
                    kind: .goalReached,
                    title: "\(goal.name) is fully funded",
                    message: "You reached \(CurrencyFormat.money(goal.targetAmount, locale: locale)). That goal is done.",
                    icon: "checkmark.seal.fill",
                    accent: .leaf
                )
            }
            // `progress` is already clamped to 0...1 by the model; floor so 49.9%
            // never reads as "50%".
            let percent = Int((goal.progress * 100).rounded(.down))
            guard let threshold = goalProgressThresholds.last(where: { percent >= $0 }) else { return nil }
            return NestMoment(
                id: "goal-\(goal.id.uuidString)-\(threshold)",
                kind: .goalProgress,
                title: "\(goal.name) is \(threshold)% there",
                message: "\(CurrencyFormat.money(goal.remainingAmount, locale: locale)) left to go.",
                icon: "target",
                accent: .blue
            )
        }
    }

    // MARK: Debt payoff

    /// A liability account whose balance has reached zero **and** which we can
    /// prove used to carry a balance. The proof comes from `BalanceSnapshot`
    /// history rather than the live balance alone — otherwise simply adding a
    /// brand-new credit card with a $0 balance would "celebrate" a debt that
    /// never existed.
    private static func debtFreeMoments(accounts: [Account], snapshots: [BalanceSnapshot]) -> [NestMoment] {
        let everOwed = Set(
            snapshots
                .filter { abs($0.balance) >= zeroTolerance }
                .map(\.accountID)
        )

        return accounts.compactMap { account -> NestMoment? in
            guard account.isLiability,
                  !account.isArchived,
                  abs(account.balance) < zeroTolerance,
                  everOwed.contains(account.id) else { return nil }
            return NestMoment(
                id: "debt-free-\(account.id.uuidString)",
                kind: .debtFree,
                title: "\(account.name) is paid off",
                message: "That balance is at zero. One less thing pulling on your nest egg.",
                icon: "checkmark.circle.fill",
                accent: .leaf
            )
        }
    }

    // MARK: Net worth

    private static func netWorthMoments(accounts: [Account], locale: Locale) -> [NestMoment] {
        let netWorth = NetWorthCalculator.current(accounts: accounts)
        guard let threshold = netWorthThresholds.last(where: { netWorth >= $0 }) else { return [] }
        return [NestMoment(
            // Int conversion keeps the id free of locale-dependent formatting —
            // "net-worth-10000" must mean the same thing in every region.
            id: "net-worth-\(Int(threshold))",
            kind: .netWorth,
            title: "Nest egg past \(CurrencyFormat.money(threshold, locale: locale))",
            message: "Your net worth crossed \(CurrencyFormat.money(threshold, locale: locale)) — assets minus everything you owe.",
            icon: "chart.line.uptrend.xyaxis",
            accent: .leaf
        )]
    }
}

// MARK: - Milestone Ledger

/// Remembers which `NestMoment`s have already been celebrated, so each one fires
/// exactly once. Backed by `UserDefaults` (a handful of short strings, no reason
/// to put it in the CloudKit-synced store) with the store injectable for tests.
///
/// **Priming.** The first time this ledger is used it marks everything currently
/// detectable as already-seen without showing any of it. Without that, shipping
/// this feature would greet an existing user with a stack of celebrations for a
/// goal they finished months ago, a card they paid off last year, and a net-worth
/// level they crossed before the feature existed. Only moments earned *after*
/// priming are ever shown.
struct MilestoneLedger {
    static let seenIDsKey = "nestMomentSeenIDs"
    static let primedKey = "nestMomentLedgerPrimed"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var seenIDs: Set<String> {
        Set(defaults.stringArray(forKey: Self.seenIDsKey) ?? [])
    }

    var isPrimed: Bool {
        defaults.bool(forKey: Self.primedKey)
    }

    func markSeen(_ id: String) {
        var ids = seenIDs
        guard ids.insert(id).inserted else { return }
        // Sorted so the stored value is deterministic (Set iteration order isn't).
        defaults.set(ids.sorted(), forKey: Self.seenIDsKey)
    }

    func unseen(in moments: [NestMoment]) -> [NestMoment] {
        let seen = seenIDs
        return moments.filter { !seen.contains($0.id) }
    }

    /// Swallows every currently-detectable moment on first use. Returns `true` if
    /// this call did the priming, `false` if the ledger was already primed.
    @discardableResult
    func primeIfNeeded(with moments: [NestMoment]) -> Bool {
        guard !isPrimed else { return false }
        // Union rather than overwrite: harmless today (nothing can be marked seen
        // before priming) but it keeps this from being a data-losing write if a
        // future caller ever seeds the ledger some other way.
        let primed = seenIDs.union(moments.map(\.id))
        defaults.set(primed.sorted(), forKey: Self.seenIDsKey)
        defaults.set(true, forKey: Self.primedKey)
        return true
    }

    /// Clears both keys. Used by the Settings data reset so a wiped app behaves
    /// like a fresh install rather than silently suppressing every moment the
    /// erased data had already earned.
    func reset() {
        defaults.removeObject(forKey: Self.seenIDsKey)
        defaults.removeObject(forKey: Self.primedKey)
    }
}
