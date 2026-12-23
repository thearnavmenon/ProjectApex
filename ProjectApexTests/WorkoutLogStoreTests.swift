// WorkoutLogStoreTests.swift
// ProjectApexTests
//
// The on-device free-workout log: it must survive a kill, never save sets the
// user didn't tick, and never lose a workout because the server was down.

import XCTest
@testable import ProjectApex

@MainActor
final class WorkoutLogStoreTests: XCTestCase {

    private var fileURL: URL!

    override func setUp() async throws {
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("workout-log-\(UUID().uuidString).json")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func makeStore() -> WorkoutLogStore { WorkoutLogStore(fileURL: fileURL) }

    /// Logs and finishes a one-exercise workout.
    private func logWorkout(
        in store: WorkoutLogStore,
        exercise: String = "barbell_bench_press",
        kg: Double = 60,
        reps: Int = 10,
        effort: Int? = 6,
        at date: Date = Date()
    ) {
        store.addExercise(id: exercise, name: exercise, now: date)
        store.draft?.exercises[0].sets = [LoggedSet(weightKg: kg, reps: reps, effort: effort, isDone: true)]
        store.finish(now: date)
    }

    // MARK: Draft

    func test_draftSurvivesRelaunch() {
        let store = makeStore()
        store.addExercise(id: "leg_press", name: "Leg Press")
        store.draft?.exercises[0].sets[0].weightKg = 80

        let reopened = makeStore()
        XCTAssertEqual(reopened.draft?.exercises.first?.exerciseId, "leg_press")
        XCTAssertEqual(reopened.draft?.exercises.first?.sets.first?.weightKg, 80)
    }

    func test_addingSameExerciseTwice_keepsOne() {
        let store = makeStore()
        store.addExercise(id: "leg_press", name: "Leg Press")
        store.addExercise(id: "leg_press", name: "Leg Press")
        XCTAssertEqual(store.draft?.exercises.count, 1)
    }

    func test_firstTimeExercise_startsBlank() {
        let store = makeStore()
        store.addExercise(id: "leg_press", name: "Leg Press")
        XCTAssertNil(store.draft?.exercises[0].sets[0].weightKg)
        XCTAssertNil(store.draft?.exercises[0].sets[0].reps)
    }

    func test_knownExercise_startsFromSuggestion() {
        let store = makeStore()
        logWorkout(in: store, kg: 60, reps: 10, effort: 6)
        store.addExercise(id: "barbell_bench_press", name: "Barbell Bench Press")
        XCTAssertEqual(store.draft?.exercises[0].sets[0].weightKg, 62.5)
        XCTAssertEqual(store.draft?.exercises[0].sets[0].reps, 10)
        XCTAssertEqual(store.draft?.exercises[0].sets[0].isDone, false, "A suggestion is not a logged set")
    }

    func test_addSet_copiesNumbersButNotDoneOrEffort() {
        let store = makeStore()
        store.addExercise(id: "leg_press", name: "Leg Press")
        let exercise = store.draft!.exercises[0]
        store.draft?.exercises[0].sets[0] = LoggedSet(weightKg: 80, reps: 10, effort: 7, isDone: true)
        store.addSet(toExercise: exercise.id)

        let added = store.draft!.exercises[0].sets[1]
        XCTAssertEqual(added.weightKg, 80)
        XCTAssertEqual(added.reps, 10)
        XCTAssertNil(added.effort)
        XCTAssertFalse(added.isDone)
    }

    // MARK: Ticking a set

    func test_blankWeight_blocksWeightedExercises_butNotBodyweightOrCustom() {
        let blank = LoggedSet(reps: 10)
        func exercise(_ id: String) -> LoggedExercise { LoggedExercise(exerciseId: id, name: id, sets: []) }
        XCTAssertFalse(exercise("leg_press").canLog(blank))
        XCTAssertTrue(exercise("leg_press").canLog(LoggedSet(weightKg: 80, reps: 10)))
        XCTAssertFalse(exercise("leg_press").canLog(LoggedSet(weightKg: 80)), "No reps, nothing to log")
        XCTAssertTrue(exercise("pull_ups").canLog(blank))
        XCTAssertTrue(exercise("custom_burpees").canLog(blank))
    }

    // MARK: Finish

    func test_finish_keepsOnlyDoneSets_andDropsEmptyExercises() {
        let store = makeStore()
        store.addExercise(id: "leg_press", name: "Leg Press")
        store.addExercise(id: "lat_pulldown", name: "Lat Pulldown")
        store.draft?.exercises[0].sets = [
            LoggedSet(weightKg: 80, reps: 10, isDone: true),
            LoggedSet(weightKg: 80, reps: 10, isDone: false),
        ]
        store.finish()

        XCTAssertNil(store.draft)
        XCTAssertEqual(store.history.count, 1)
        XCTAssertEqual(store.history[0].exercises.map(\.exerciseId), ["leg_press"])
        XCTAssertEqual(store.history[0].exercises[0].sets.count, 1)
    }

    func test_finish_blankWeightMeansBodyweight_andStillGetsASuggestion() {
        let store = makeStore()
        store.addExercise(id: "pull_ups", name: "Pull-Ups")
        store.draft?.exercises[0].sets = [LoggedSet(reps: 8, effort: 6, isDone: true)]
        store.finish()
        XCTAssertEqual(store.history[0].exercises[0].sets[0].weightKg, 0)
        XCTAssertEqual(store.suggestion(exerciseId: "pull_ups")?.reps, 9)
    }

    func test_finish_withNothingDone_doesNothing() {
        let store = makeStore()
        store.addExercise(id: "leg_press", name: "Leg Press")
        store.finish()
        XCTAssertNotNil(store.draft, "Nothing ticked: keep the draft rather than saving an empty workout")
        XCTAssertTrue(store.history.isEmpty)
    }

    func test_history_survivesRelaunch_newestFirst() {
        let store = makeStore()
        logWorkout(in: store, kg: 60, at: Date(timeIntervalSinceNow: -86_400))
        logWorkout(in: store, kg: 65)

        let reopened = makeStore()
        XCTAssertEqual(reopened.history.map { $0.exercises[0].sets[0].weightKg }, [65, 60])
    }

    /// Regression: restoring the draft used to trigger a save before history was
    /// loaded, wiping every past workout from disk. Only a SECOND relaunch showed it.
    func test_opening_neverRewritesTheFile() throws {
        let store = makeStore()
        logWorkout(in: store, exercise: "leg_press")
        store.addExercise(id: "leg_press", name: "Leg Press")
        let before = try Data(contentsOf: fileURL)

        _ = makeStore()
        XCTAssertEqual(try Data(contentsOf: fileURL), before)

        let reopenedAgain = makeStore()
        XCTAssertEqual(reopenedAgain.history.count, 1)
        XCTAssertNotNil(reopenedAgain.draft)
    }

    func test_lastTime_usesMostRecentWorkoutWithThatExercise() {
        let store = makeStore()
        logWorkout(in: store, exercise: "leg_press", kg: 80, at: Date(timeIntervalSinceNow: -5 * 86_400))
        logWorkout(in: store, exercise: "lat_pulldown", kg: 40)
        XCTAssertEqual(store.lastTime(exerciseId: "leg_press")?.sets.first?.weightKg, 80)
        XCTAssertNil(store.lastTime(exerciseId: "barbell_row"))
    }

    // MARK: Damaged file

    func test_damagedFile_isSetAside_notOverwritten() throws {
        try Data("not json".utf8).write(to: fileURL)
        let store = makeStore()
        store.addExercise(id: "leg_press", name: "Leg Press")

        let backup = fileURL.appendingPathExtension("damaged")
        defer { try? FileManager.default.removeItem(at: backup) }
        XCTAssertEqual(try Data(contentsOf: backup), Data("not json".utf8))
    }

    // MARK: Upload

    func test_failedUpload_keepsWorkout_andRetriesLater() async {
        let store = makeStore()
        logWorkout(in: store)

        await store.sync { _ in throw URLError(.cannotFindHost) }
        XCTAssertFalse(store.history[0].isSynced)

        let reopened = makeStore()
        var uploaded: [UUID] = []
        await reopened.sync { uploaded.append($0.id) }
        XCTAssertEqual(uploaded, [reopened.history[0].id])
        XCTAssertTrue(reopened.history[0].isSynced)
    }

    func test_syncedWorkout_isNotUploadedAgain() async {
        let store = makeStore()
        logWorkout(in: store)
        await store.sync { _ in }
        var count = 0
        await store.sync { _ in count += 1 }
        XCTAssertEqual(count, 0)
    }

    func test_clear_removesEverything() {
        let store = makeStore()
        logWorkout(in: store)
        store.addExercise(id: "leg_press", name: "Leg Press")
        store.clear()
        XCTAssertNil(store.draft)
        XCTAssertTrue(makeStore().history.isEmpty)
    }

    // MARK: Payloads

    func test_sessionPayload_isCompletedAndHasNoProgramme() throws {
        let store = makeStore()
        logWorkout(in: store)
        let json = try encode(FreeWorkoutSessionPayload(store.history[0], userId: UUID()))
        XCTAssertNil(json["program_id"])
        XCTAssertEqual(json["day_type"] as? String, "", "Blank so programme generation skips it as a day label")
        XCTAssertEqual(json["status"] as? String, "completed")
        XCTAssertEqual(json["completed"] as? Bool, true)
        XCTAssertEqual(json["manually_logged"] as? Bool, true)
        XCTAssertNotNil(json["week_number"], "NOT NULL column")
    }

    func test_setPayloads_labelHeaviestAsTop_andLighterAsWarmupOrBackoff() {
        let workout = LoggedWorkout(
            startedAt: Date(), finishedAt: Date(),
            exercises: [LoggedExercise(exerciseId: "barbell_bench_press", name: "Bench", sets: [
                LoggedSet(weightKg: 20, reps: 10, isDone: true),
                LoggedSet(weightKg: 60, reps: 8, effort: 8, isDone: true),
                LoggedSet(weightKg: 50, reps: 10, isDone: true),
            ])]
        )
        let payloads = freeWorkoutSetPayloads(workout)
        XCTAssertEqual(payloads.map(\.intent), ["warmup", "top", "backoff"])
        XCTAssertEqual(payloads.map(\.setNumber), [1, 2, 3])
        XCTAssertEqual(payloads[1].rpeFelt, 8)
        XCTAssertEqual(payloads[1].primaryMuscle, "chest")
    }

    private func encode<T: Encodable>(_ value: T) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }
}
