// NextWeightTests.swift
// ProjectApexTests
//
// The free-log suggestion rule: last logged sets in, next weight out. No AI.

import XCTest
@testable import ProjectApex

final class NextWeightTests: XCTestCase {

    private func set(_ kg: Double, _ reps: Int, effort: Int? = nil) -> LoggedSet {
        LoggedSet(weightKg: kg, reps: reps, effort: effort, isDone: true)
    }

    private func suggest(
        _ sets: [LoggedSet],
        days: Int = 3,
        exercise: String
    ) -> NextWeight.Suggestion? {
        NextWeight.suggest(exerciseId: exercise, lastSets: sets, daysSince: days)
    }

    func test_noHistory_noSuggestion() {
        XCTAssertNil(suggest([], exercise: "barbell_bench_press"))
    }

    // MARK: Easy → step up

    func test_upperBody_allSetsEasy_goesUp2point5() {
        let s = suggest([set(60, 10, effort: 6), set(60, 10, effort: 5)], exercise: "barbell_bench_press")
        XCTAssertEqual(s?.weightKg, 62.5)
        XCTAssertEqual(s?.reps, 10)
    }

    func test_legs_allSetsEasy_goesUp5() {
        let s = suggest([set(100, 10, effort: 6)], exercise: "leg_press")
        XCTAssertEqual(s?.weightKg, 110, "Machine stacks jump 100 → 110, so the step lands on a real pin")
    }

    func test_machineUpperBody_stepLandsOnNextPin() {
        let s = suggest([set(40, 10, effort: 5)], exercise: "machine_chest_press")
        XCTAssertEqual(s?.weightKg, 45)
    }

    func test_weightNotInTable_usesPlainStep() {
        // Their gym's stack isn't ours — don't drag 43 onto our table.
        let s = suggest([set(43, 10, effort: 5)], exercise: "machine_chest_press")
        XCTAssertEqual(s?.weightKg, 45.5)
    }

    func test_customExercise_usesUpperBodyStep() {
        let s = suggest([set(20, 12, effort: 6)], exercise: "custom_sled_push")
        XCTAssertEqual(s?.weightKg, 22.5)
    }

    // MARK: Not easy, or unknown → repeat

    func test_oneHardSet_keepsWeight() {
        let s = suggest([set(60, 10, effort: 6), set(60, 9, effort: 8)], exercise: "barbell_bench_press")
        XCTAssertEqual(s?.weightKg, 60)
        XCTAssertEqual(s?.reps, 10)
    }

    func test_missingEffort_keepsWeight() {
        let s = suggest([set(60, 10, effort: 5), set(60, 10)], exercise: "barbell_bench_press")
        XCTAssertEqual(s?.weightKg, 60)
    }

    func test_warmupSetsAreIgnored() {
        let s = suggest([set(20, 10), set(60, 8, effort: 6)], exercise: "barbell_bench_press")
        XCTAssertEqual(s?.weightKg, 62.5)
        XCTAssertEqual(s?.reps, 8)
    }

    // MARK: Time off

    func test_twoWeeksOff_neverGoesUp() {
        let s = suggest([set(60, 10, effort: 5)], days: 14, exercise: "barbell_bench_press")
        XCTAssertEqual(s?.weightKg, 60)
    }

    func test_fourWeeksOff_startsAt70Percent_roundedDown() {
        // 60 × 0.7 = 42 → 40 on a barbell
        let s = suggest([set(60, 10, effort: 5)], days: 28, exercise: "barbell_bench_press")
        XCTAssertEqual(s?.weightKg, 40)
    }

    func test_fourWeeksOff_neverBelowLightestAvailable() {
        let s = suggest([set(25, 10, effort: 9)], days: 40, exercise: "barbell_bench_press")
        XCTAssertEqual(s?.weightKg, 20, "An empty bar is the floor")
    }

    // MARK: Special cases

    func test_bodyweight_easy_addsARep() {
        let s = suggest([set(0, 8, effort: 6)], exercise: "pull_ups")
        XCTAssertEqual(s?.weightKg, 0)
        XCTAssertEqual(s?.reps, 9)
    }

    func test_assistedExercises_noSuggestion() {
        // More weight makes these EASIER, so the step-up rule would be backwards.
        let assisted = ExerciseLibrary.all.filter { $0.name.localizedCaseInsensitiveContains("assisted") }
        XCTAssertEqual(assisted.count, 3)
        for exercise in assisted {
            XCTAssertNil(suggest([set(30, 10, effort: 5)], exercise: exercise.id), exercise.id)
        }
    }
}
