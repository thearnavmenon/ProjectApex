// NextWeight.swift
// ProjectApex — Features/WorkoutLog
//
// Suggests what to try next for one exercise, from the last time it was logged.
// A fixed rule, on the phone, with no AI and no network:
//
//   • Four weeks or more off  → 70% of last time
//   • Two weeks or more off   → same weight
//   • Every set felt ≤ 6/10   → one step up (5 kg legs, 2.5 kg everything else)
//   • Anything else           → same weight
//
// Lighter warm-up sets are ignored: only sets at the heaviest weight count.

import Foundation

nonisolated enum NextWeight {

    struct Suggestion: Equatable, Sendable {
        let weightKg: Double
        let reps: Int
        /// Short plain-words reason shown next to the numbers.
        let reason: String
    }

    static let easyEffort = 6
    static let longBreakDays = 28
    static let shortBreakDays = 14

    static func suggest(exerciseId: String, lastSets: [LoggedSet], daysSince: Int) -> Suggestion? {
        let definition = ExerciseLibrary.lookup(exerciseId)
        let equipment = definition.map { EquipmentType(typeKey: $0.equipmentType) }

        // More weight makes assisted exercises easier, so "step up" would be backwards.
        // Matched by id: the library lists them under more than one equipment type.
        guard !exerciseId.contains("assisted") else { return nil }

        guard let last = lastSets.compactMap(\.weightKg).max() else { return nil }
        let topSets = lastSets.filter { $0.weightKg == last }
        guard let reps = topSets.compactMap(\.reps).max() else { return nil }

        if daysSince >= longBreakDays {
            let reason = "\(daysSince / 7) weeks off. Start light."
            guard last > 0 else {
                return Suggestion(weightKg: 0, reps: max(1, Int(Double(reps) * 0.7)), reason: reason)
            }
            return Suggestion(weightKg: lighter(than: last, equipment), reps: reps, reason: reason)
        }
        if daysSince >= shortBreakDays {
            return Suggestion(weightKg: last, reps: reps, reason: "\(daysSince) days off. Same again first.")
        }

        let efforts = topSets.compactMap(\.effort)
        guard efforts.count == topSets.count else {
            return Suggestion(weightKg: last, reps: reps, reason: "Same again. Rate your sets to get a step up.")
        }
        guard efforts.allSatisfy({ $0 <= easyEffort }) else {
            return Suggestion(weightKg: last, reps: reps, reason: "Same again until it feels like a \(easyEffort).")
        }
        guard last > 0 else {
            return Suggestion(weightKg: 0, reps: reps + 1, reason: "Felt easy. One more rep.")
        }
        let legs: [PrimaryMuscle] = [.quads, .hamstrings, .glutes, .calves]
        let step = definition.map { legs.contains($0.primaryMuscle) } == true ? 5.0 : 2.5
        return Suggestion(weightKg: heavier(than: last, by: step, equipment), reps: reps, reason: "Felt easy. Step up.")
    }

    // MARK: - Landing on a weight the gym has

    /// The standard weights for this equipment, but only when `weight` is one of
    /// them. If it isn't, the user's gym doesn't match our table, so ignore it.
    private static func table(_ equipment: EquipmentType?, matching weight: Double) -> [Double]? {
        guard let equipment else { return nil }
        let table = DefaultWeightIncrements.defaults(for: equipment)
        return table.contains { abs($0 - weight) < 0.05 } ? table : nil
    }

    private static func heavier(than last: Double, by step: Double, _ equipment: EquipmentType?) -> Double {
        let target = last + step
        return table(equipment, matching: last)?.first { $0 >= target - 0.05 } ?? target
    }

    private static func lighter(than last: Double, _ equipment: EquipmentType?) -> Double {
        let target = last * 0.7
        if let table = table(equipment, matching: last), let lightest = table.first {
            return table.last { $0 <= target } ?? lightest
        }
        return max(1, (target / 2.5).rounded(.down) * 2.5)
    }
}
