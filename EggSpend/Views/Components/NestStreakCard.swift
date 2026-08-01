import SwiftUI

/// Home card for the nest streak: how many days in a row the user has kept their
/// ledger current, a seven-day dot row, and the no-spend escape hatch.
///
/// Deliberately dumb — every streak semantic (what counts as a day, which day is
/// `.missed`, whether the streak is at risk) is decided by `StreakCalculator` and
/// handed in. The card only renders and reports taps, so the rules can't drift
/// between the number and the dots.
///
/// The no-spend button is the point of the whole card. Without it a streak
/// punishes a spend-free day, which is the best kind of day a budgeting app can
/// produce — see `NoSpendLedger` for the full reasoning.
struct NestStreakCard: View {
    let streak: StreakCalculator.Streak
    let days: [StreakCalculator.RecentDay]
    /// Whether today is already marked no-spend, which changes the footer from a
    /// call to action into a confirmation plus undo.
    let todayIsNoSpend: Bool
    var onMarkNoSpend: () -> Void
    var onUndoNoSpend: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Derived copy

    private var hasStreak: Bool { streak.current > 0 }

    private var titleText: String {
        hasStreak ? "\(streak.current)-day streak" : "Start a streak"
    }

    private var statusText: String {
        if todayIsNoSpend { return "Today marked as a no-spend day" }
        if streak.coveredToday { return "Today's logged" }
        if hasStreak { return "Log something or mark today no-spend to keep it" }
        return "Log a transaction to begin"
    }

    private var accentColor: Color {
        if todayIsNoSpend { return .nestLeafGreen }
        if streak.isAtRisk { return .twig }
        return hasStreak ? .yolk : .twig
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            summary
                // Combined so VoiceOver reads the streak as one statement instead
                // of seven anonymous dots. The action row below stays outside this
                // wrapper so its buttons keep their own actionable traits.
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Nest streak")
                .accessibilityValue(accessibilityValue)

            actionRow
        }
        .padding(Space.sm)
        .nestCard()
    }

    // MARK: - Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            header
            dayRow
            Text(statusText)
                .font(NestType.meta)
                .foregroundStyle(Color.textSecondaryWarm)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Image(systemName: hasStreak ? "flame.fill" : "flame")
                .font(.subheadline)
                .foregroundStyle(accentColor)
                // Pulsing a flame is charming once and irritating on every render;
                // it only runs while the streak is live, and never under Reduce Motion.
                .symbolEffect(.pulse, isActive: hasStreak && !reduceMotion)

            Text(titleText)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.nestBrown)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: Space.xs)

            if streak.best > streak.current, streak.best > 0 {
                Text("Best \(streak.best)")
                    .font(NestType.overline)
                    .foregroundStyle(Color.textSecondaryWarm)
                    .lineLimit(1)
            }
        }
    }

    /// Seven dots, oldest to newest. Hidden at accessibility text sizes: the dots
    /// carry no information the combined VoiceOver value doesn't already state, and
    /// they'd either overflow the card or shrink below a legible size.
    @ViewBuilder
    private var dayRow: some View {
        if !dynamicTypeSize.isAccessibilitySize {
            HStack(spacing: Space.xs) {
                ForEach(days) { day in
                    dot(for: day.status)
                }
            }
        }
    }

    private func dot(for status: StreakCalculator.DayStatus) -> some View {
        Group {
            switch status {
            case .logged:
                Circle().fill(Color.yolk)
            case .noSpend:
                Circle().fill(Color.nestLeafGreen.opacity(0.35))
                    .overlay { Circle().strokeBorder(Color.nestLeafGreen, lineWidth: 1.5) }
            case .missed:
                Circle().strokeBorder(Color.twig.opacity(0.35), lineWidth: 1.5)
            }
        }
        .frame(width: 10, height: 10)
    }

    // MARK: - Actions

    @ViewBuilder
    private var actionRow: some View {
        if todayIsNoSpend {
            HStack(spacing: Space.sm) {
                Label("No-spend day", systemImage: "leaf.fill")
                    .font(NestType.meta.weight(.semibold))
                    .foregroundStyle(Color.nestLeafGreen)

                Spacer(minLength: Space.xs)

                Button("Undo", action: onUndoNoSpend)
                    .font(NestType.meta.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.textSecondaryWarm)
                    .accessibilityHint("Removes today's no-spend mark")
            }
        } else if !streak.coveredToday {
            Button(action: onMarkNoSpend) {
                Label("I spent nothing today", systemImage: "leaf.fill")
                    .font(NestType.meta.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 36)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.nestLeafGreen)
            .background(Color.nestLeafGreen.opacity(0.12), in: Capsule())
            .accessibilityHint("Marks today as a no-spend day so your streak continues")
        }
    }

    // MARK: - Accessibility

    private var accessibilityValue: String {
        let streakPhrase = hasStreak
            ? "\(streak.current) day\(streak.current == 1 ? "" : "s") in a row, best \(streak.best)"
            : "No active streak"
        return "\(streakPhrase). \(statusText)"
    }
}

// MARK: - Preview

private struct NestStreakCardPreview: View {
    private let today = Calendar.current.startOfDay(for: .now)

    private func day(_ offset: Int, _ status: StreakCalculator.DayStatus) -> StreakCalculator.RecentDay {
        StreakCalculator.RecentDay(
            date: Calendar.current.date(byAdding: .day, value: -offset, to: today) ?? today,
            status: status
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Space.md) {
                // Live streak, today already logged.
                NestStreakCard(
                    streak: StreakCalculator.Streak(current: 12, best: 30, lastLoggedDay: today, coveredToday: true),
                    days: [day(6, .logged), day(5, .logged), day(4, .noSpend), day(3, .logged),
                           day(2, .logged), day(1, .noSpend), day(0, .logged)],
                    todayIsNoSpend: false,
                    onMarkNoSpend: {},
                    onUndoNoSpend: {}
                )

                // At risk: the call-to-action state the no-spend button exists for.
                NestStreakCard(
                    streak: StreakCalculator.Streak(current: 5, best: 30, lastLoggedDay: today, coveredToday: false),
                    days: [day(6, .logged), day(5, .missed), day(4, .logged), day(3, .logged),
                           day(2, .logged), day(1, .logged), day(0, .missed)],
                    todayIsNoSpend: false,
                    onMarkNoSpend: {},
                    onUndoNoSpend: {}
                )

                // Today marked no-spend, with undo available.
                NestStreakCard(
                    streak: StreakCalculator.Streak(current: 5, best: 30, lastLoggedDay: today, coveredToday: true),
                    days: [day(6, .logged), day(5, .logged), day(4, .logged), day(3, .logged),
                           day(2, .logged), day(1, .logged), day(0, .noSpend)],
                    todayIsNoSpend: true,
                    onMarkNoSpend: {},
                    onUndoNoSpend: {}
                )

                // Cold start.
                NestStreakCard(
                    streak: .empty,
                    days: (0..<7).reversed().map { day($0, .missed) },
                    todayIsNoSpend: false,
                    onMarkNoSpend: {},
                    onUndoNoSpend: {}
                )
            }
            .padding(Space.lg)
        }
        .background(Color.nestCream)
    }
}

#Preview("Nest Streak Card") {
    NestStreakCardPreview()
}
