// WorkoutLogStore.swift
// ProjectApex — Features/WorkoutLog
//
// The free-workout log: any exercise, in any order, with no programme.
//
// The phone is the source of truth. Every change is written to one JSON file in
// Application Support straight away, so a kill mid-workout loses nothing and the
// log works with no network and with the database asleep.
//
// Finished workouts are copied to Supabase when it can be reached. This does NOT
// go through WriteAheadQueue: that queue dead-letters an item after 5 failed
// tries, which would strand a workout logged while the database was paused. Here
// a workout simply stays `isSynced == false` and is tried again at next launch.

import Foundation
import Observation

// MARK: - Models

nonisolated struct LoggedSet: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    /// Nil until typed. 0 or nil on a done set means bodyweight.
    var weightKg: Double? = nil
    var reps: Int? = nil
    /// How hard it felt, 1–10. Optional.
    var effort: Int? = nil
    /// Only ticked sets are saved — prefilled suggestions are not.
    var isDone = false
}

nonisolated struct LoggedExercise: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    /// ExerciseLibrary id, or `custom_…` for one the user typed in.
    let exerciseId: String
    let name: String
    var sets: [LoggedSet]

    /// True when a blank weight must be a slip, not bodyweight. The user's own
    /// exercises could be either, so those are never blocked.
    var needsWeight: Bool {
        guard let definition = ExerciseLibrary.lookup(exerciseId) else { return false }
        return !definition.bodyweightOnly
    }

    /// Whether a set has enough filled in to be ticked as done.
    func canLog(_ set: LoggedSet) -> Bool {
        (set.reps ?? 0) > 0 && (!needsWeight || set.weightKg != nil)
    }
}

nonisolated struct LoggedWorkout: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    let startedAt: Date
    var finishedAt: Date? = nil
    var exercises: [LoggedExercise] = []
    var isSynced = false
}

// MARK: - Store

@Observable
final class WorkoutLogStore {

    /// The workout in progress. Edits save immediately.
    var draft: LoggedWorkout? { didSet { if isLoaded && draft != oldValue { save() } } }
    /// Finished workouts, newest first.
    private(set) var history: [LoggedWorkout] = []
    /// Set when the log could not be written to the phone.
    private(set) var saveError: String?

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var isSyncing = false
    /// False while `init` restores the file. Under @Observable, `didSet` DOES run
    /// for assignments made in `init`, so without this the first restored property
    /// would save over the ones not restored yet.
    @ObservationIgnored private var isLoaded = false

    private nonisolated struct Snapshot: Codable {
        var draft: LoggedWorkout?
        var history: [LoggedWorkout]
    }

    init(fileURL: URL = WorkoutLogStore.defaultFileURL) {
        self.fileURL = fileURL
        defer { isLoaded = true }
        guard let data = try? Data(contentsOf: fileURL) else { return }
        if let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            draft = snapshot.draft
            history = snapshot.history
        } else {
            // Unreadable: move it aside so the next save can't overwrite it.
            let backup = fileURL.appendingPathExtension("damaged")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: fileURL, to: backup)
        }
    }

    nonisolated static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "workout-log.json")
    }

    // MARK: Editing the workout in progress

    /// Adds an exercise, starting the workout if needed. Prefills the first set
    /// from the suggestion when this exercise has been logged before.
    func addExercise(id: String, name: String, now: Date = Date()) {
        var workout = draft ?? LoggedWorkout(startedAt: now)
        guard !workout.exercises.contains(where: { $0.exerciseId == id }) else { return }
        let suggested = suggestion(exerciseId: id, now: now)
        workout.exercises.append(LoggedExercise(
            exerciseId: id,
            name: name,
            sets: [LoggedSet(weightKg: suggested?.weightKg, reps: suggested?.reps)]
        ))
        draft = workout
    }

    func removeExercise(_ id: UUID) {
        draft?.exercises.removeAll { $0.id == id }
        if draft?.exercises.isEmpty == true { draft = nil }
    }

    /// Adds a set with the same weight and reps as the one before it.
    func addSet(toExercise id: UUID) {
        guard let index = draft?.exercises.firstIndex(where: { $0.id == id }) else { return }
        let previous = draft?.exercises[index].sets.last
        draft?.exercises[index].sets.append(LoggedSet(weightKg: previous?.weightKg, reps: previous?.reps))
    }

    func removeSet(_ setId: UUID, fromExercise id: UUID) {
        guard let index = draft?.exercises.firstIndex(where: { $0.id == id }) else { return }
        draft?.exercises[index].sets.removeAll { $0.id == setId }
    }

    func discardDraft() { draft = nil }

    /// Number of ticked sets in the workout in progress.
    var doneSetCount: Int {
        draft?.exercises.reduce(0) { $0 + $1.sets.filter(\.isDone).count } ?? 0
    }

    /// Moves the ticked sets into history. Does nothing if none are ticked.
    func finish(now: Date = Date()) {
        guard var workout = draft, doneSetCount > 0 else { return }
        workout.finishedAt = now
        workout.exercises = workout.exercises.compactMap { exercise in
            var kept = exercise
            kept.sets = exercise.sets.filter(\.isDone).map { set in
                var set = set
                set.weightKg = set.weightKg ?? 0   // left blank = bodyweight
                return set
            }
            return kept.sets.isEmpty ? nil : kept
        }
        history.insert(workout, at: 0)
        draft = nil   // saves both
    }

    /// Wipes the log from this phone (Settings → Reset all data).
    func clear() {
        history = []
        draft = nil
        save()
    }

    // MARK: Looking back

    func lastTime(exerciseId: String) -> (date: Date, sets: [LoggedSet])? {
        for workout in history {
            if let exercise = workout.exercises.first(where: { $0.exerciseId == exerciseId }) {
                return (workout.startedAt, exercise.sets)
            }
        }
        return nil
    }

    func suggestion(exerciseId: String, now: Date = Date()) -> NextWeight.Suggestion? {
        guard let last = lastTime(exerciseId: exerciseId) else { return nil }
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: last.date), to: calendar.startOfDay(for: now)
        ).day ?? 0
        return NextWeight.suggest(exerciseId: exerciseId, lastSets: last.sets, daysSince: days)
    }

    // MARK: Copying to the server

    /// Uploads every finished workout the server doesn't have yet, oldest first.
    /// Stops at the first failure; the rest wait for the next call.
    func sync(upload: (LoggedWorkout) async throws -> Void) async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        while let workout = history.last(where: { !$0.isSynced }) {
            do {
                try await upload(workout)
            } catch {
                print("[WorkoutLogStore] upload failed, will retry: \(error.localizedDescription)")
                return
            }
            // Re-find it: history may have changed while uploading.
            guard let index = history.firstIndex(where: { $0.id == workout.id }) else { continue }
            history[index].isSynced = true
            save()
        }
    }

    // MARK: Saving

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try JSONEncoder().encode(Snapshot(draft: draft, history: history))
                .write(to: fileURL, options: .atomic)
            saveError = nil
        } catch {
            saveError = "Couldn't save to this phone: \(error.localizedDescription)"
        }
    }

    // Same isolated-deinit workaround as the other @Observable classes here.
    nonisolated deinit {}
}

// MARK: - Server copy

/// `workout_sessions` row for a free workout. `program_id` is left out (nullable).
/// `day_type` and `week_number` are NOT NULL: a blank day type is skipped by the
/// programme generator's day-label lookup, and week 0 matches no programme week.
nonisolated struct FreeWorkoutSessionPayload: Encodable, Sendable {
    let id: String
    let userId: String
    let sessionDate: String
    let weekNumber = 0
    let dayType = ""
    let completed = true
    let manuallyLogged = true
    let status = "completed"

    enum CodingKeys: String, CodingKey {
        case id
        case userId         = "user_id"
        case sessionDate    = "session_date"
        case weekNumber     = "week_number"
        case dayType        = "day_type"
        case completed
        case manuallyLogged = "manually_logged"
        case status
    }

    @MainActor init(_ workout: LoggedWorkout, userId: UUID) {
        self.id = workout.id.uuidString
        self.userId = userId.uuidString
        self.sessionDate = SetLog.formatLocalDate(workout.startedAt)
    }
}

/// `set_logs` rows for a free workout. The log never asks for a set's intent, so
/// it is worked out the same way the 2026-05 backfill did: heaviest = top, at
/// least half of that = backoff, lighter = warmup.
func freeWorkoutSetPayloads(_ workout: LoggedWorkout) -> [ManualSetLogPayload] {
    workout.exercises.flatMap { exercise -> [ManualSetLogPayload] in
        let heaviest = exercise.sets.compactMap(\.weightKg).max() ?? 0
        return exercise.sets.enumerated().map { index, set in
            let weight = set.weightKg ?? 0
            let intent: SetIntent = weight >= heaviest ? .top : (weight >= heaviest * 0.5 ? .backoff : .warmup)
            return ManualSetLogPayload(
                from: SetLog(
                    id: set.id,
                    sessionId: workout.id,
                    exerciseId: exercise.exerciseId,
                    setNumber: index + 1,
                    weightKg: weight,
                    repsCompleted: set.reps ?? 0,
                    rpeFelt: set.effort,
                    rirEstimated: set.effort.map { max(0, 10 - $0) },
                    aiPrescribed: nil,
                    loggedAt: workout.startedAt,
                    primaryMuscle: ExerciseLibrary.primaryMuscle(for: exercise.exerciseId)?.rawValue
                ),
                intent: intent
            )
        }
    }
}

extension AppDependencies {
    /// Sends waiting free workouts to Supabase. Safe to call often: uploads are
    /// upserts keyed on ids made on the phone, so a repeat can't duplicate rows.
    func syncWorkoutLog() async {
        guard workoutLog.history.contains(where: { !$0.isSynced }),
              let userId = await resolvedOwnerUserId() else { return }
        await workoutLog.sync { [supabaseClient] workout in
            try await supabaseClient.upsert(
                FreeWorkoutSessionPayload(workout, userId: userId), table: "workout_sessions"
            )
            try await supabaseClient.upsert(freeWorkoutSetPayloads(workout), table: "set_logs")
        }
    }
}
