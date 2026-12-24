// WorkoutLogView.swift
// ProjectApex — Features/WorkoutLog
//
// Log any workout: add exercises as you go, type weight and reps, tick the set.
// Each exercise shows what you did last time and what to try today (NextWeight).
// Past workouts are listed underneath.

import SwiftUI

// MARK: - WorkoutLogView

struct WorkoutLogView: View {

    let store: WorkoutLogStore
    /// Called after a workout is finished, so the caller can upload it.
    var onFinished: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var showPicker = false
    @State private var confirmDiscard = false
    @State private var confirmFinish = false
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let error = store.saveError {
                        Text(error)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Apex.amber)
                    }
                    if let draft = store.draft {
                        ForEach(draft.exercises) { exercise in
                            ExerciseCard(store: store, exercise: exercise, isTyping: $isTyping)
                        }
                    } else {
                        intro
                    }
                    addExerciseButton
                    if !store.history.isEmpty {
                        ApexSectionLabel(text: "Past workouts").padding(.top, 16)
                        ForEach(store.history) { PastWorkoutCard(workout: $0) }
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Apex.bg.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { if store.draft != nil && !isTyping { finishBar } }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Apex.bg, for: .navigationBar)
            .toolbar { toolbarContent }
            .sheet(isPresented: $showPicker) {
                ExercisePickerView(store: store)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Log your workout")
                .font(.system(size: 26, weight: .heavy))
                .fontWidth(.condensed)
                .foregroundStyle(Apex.text)
            Text("Add any exercise and write down what you lift. Next time, you'll see what you did and what to try.")
                .font(.subheadline)
                .foregroundStyle(Apex.textDim)
        }
        .padding(.vertical, 8)
    }

    private var addExerciseButton: some View {
        Button { showPicker = true } label: {
            // Filled only when it is the one thing to do; Finish takes over after.
            ApexButton(title: "Add exercise", kind: store.draft == nil ? .filled : .ghost, icon: "plus")
        }
        .buttonStyle(.plain)
    }

    private var finishBar: some View {
        let done = store.doneSetCount
        return Group {
            if done == 0 {
                Text("Tick each set as you finish it")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Apex.textDim)
                    .frame(maxWidth: .infinity, minHeight: 44)
            } else {
                Button {
                    if hasUntickedNumbers { confirmFinish = true } else { finish() }
                } label: {
                    ApexButton(title: "Finish · \(done) \(done == 1 ? "set" : "sets")")
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Apex.bg)
        .alert("Finish workout?", isPresented: $confirmFinish) {
            Button("Finish") { finish() }
            Button("Go back", role: .cancel) {}
        } message: {
            Text("Some sets aren't ticked. They won't be saved.")
        }
    }

    private var hasUntickedNumbers: Bool {
        store.draft?.exercises.contains { $0.sets.contains { !$0.isDone && $0.reps != nil } } ?? false
    }

    private func finish() {
        store.finish()
        onFinished()
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { dismiss() } label: { Image(systemName: "xmark") }
                .tint(Apex.text)
                .accessibilityLabel("Close")
                .accessibilityHint("Your workout stays saved")
        }
        ToolbarItem(placement: .principal) { ApexSectionLabel(text: "Workout log") }
        if store.draft != nil {
            ToolbarItem(placement: .topBarTrailing) {
                Button { confirmDiscard = true } label: { Image(systemName: "trash") }
                    .tint(Apex.textDim)
                    .accessibilityLabel("Discard workout")
                    .alert("Discard this workout?", isPresented: $confirmDiscard) {
                        Button("Discard", role: .destructive) { store.discardDraft() }
                        Button("Keep", role: .cancel) {}
                    } message: {
                        Text("Everything you've entered today will be deleted.")
                    }
            }
        }
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Done") { isTyping = false }
        }
    }
}

// MARK: - Entry button

/// Opens the log from the Workout tab. Says "Continue" while one is in progress.
struct LogOwnWorkoutButton: View {

    let kind: ApexButton.Kind
    let action: () -> Void

    @Environment(AppDependencies.self) private var deps

    var body: some View {
        Button(action: action) {
            ApexButton(
                title: deps.workoutLog.draft == nil ? "Log my own workout" : "Continue my workout",
                kind: kind,
                icon: "square.and.pencil"
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Exercise card

private struct ExerciseCard: View {

    let store: WorkoutLogStore
    let exercise: LoggedExercise
    var isTyping: FocusState<Bool>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(16)
            columnTitles
            ForEach(Array(exercise.sets.enumerated()), id: \.element.id) { index, set in
                SetRow(number: index + 1, exercise: exercise, set: binding(for: set), isTyping: isTyping)
                    .contextMenu {
                        Button("Delete set", systemImage: "trash", role: .destructive) {
                            store.removeSet(set.id, fromExercise: exercise.id)
                        }
                    }
            }
            Button { store.addSet(toExercise: exercise.id) } label: {
                Label("Add set", systemImage: "plus")
                    .font(.system(size: 13, weight: .bold))
                    .fontWidth(.condensed)
                    .textCase(.uppercase)
                    .foregroundStyle(Apex.accent)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
        }
        .apexCard()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(exercise.name)
                    .font(.system(size: 18, weight: .bold))
                    .fontWidth(.condensed)
                    .foregroundStyle(Apex.text)
                Spacer()
                Menu {
                    Button("Remove exercise", systemImage: "trash", role: .destructive) {
                        store.removeExercise(exercise.id)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(Apex.textDim)
                        .frame(width: 44, height: 28)
                }
                .accessibilityLabel("Options for \(exercise.name)")
            }
            if let last = store.lastTime(exerciseId: exercise.exerciseId) {
                Text("Last time, \(last.date.formatted(.dateTime.day().month())): \(last.sets.summary)")
                    .font(.system(size: 13))
                    .foregroundStyle(Apex.textDim)
            } else {
                Text("First time. Go light: stop with about 4 reps left in you.")
                    .font(.system(size: 13))
                    .foregroundStyle(Apex.textDim)
            }
            if let next = store.suggestion(exerciseId: exercise.exerciseId) {
                Text("Try \(LoggedSet(weightKg: next.weightKg, reps: next.reps).summary). \(next.reason)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Apex.text)
            }
        }
    }

    private var columnTitles: some View {
        HStack(spacing: 8) {
            ApexSectionLabel(text: "Set", color: Apex.textFaint).frame(width: 28)
            ApexSectionLabel(text: "Kg", color: Apex.textFaint).frame(maxWidth: .infinity)
            ApexSectionLabel(text: "Reps", color: Apex.textFaint).frame(maxWidth: .infinity)
            ApexSectionLabel(text: "Felt /10", color: Apex.textFaint).frame(maxWidth: .infinity)
            Color.clear.frame(width: 44, height: 1)
        }
        .padding(.horizontal, 12)
        .accessibilityHidden(true)
    }

    /// Looks the set up by id on every read and write, so a row being removed
    /// can never index past the end.
    private func binding(for set: LoggedSet) -> Binding<LoggedSet> {
        Binding(
            get: {
                store.draft?.exercises.first { $0.id == exercise.id }?
                    .sets.first { $0.id == set.id } ?? set
            },
            set: { newValue in
                guard let e = store.draft?.exercises.firstIndex(where: { $0.id == exercise.id }),
                      let s = store.draft?.exercises[e].sets.firstIndex(where: { $0.id == set.id })
                else { return }
                store.draft?.exercises[e].sets[s] = newValue
            }
        )
    }
}

// MARK: - Set row

private struct SetRow: View {

    let number: Int
    let exercise: LoggedExercise
    @Binding var set: LoggedSet
    var isTyping: FocusState<Bool>.Binding

    private var canTick: Bool { exercise.canLog(set) }

    var body: some View {
        HStack(spacing: 8) {
            ApexNumeral(text: "\(number)", size: 15, color: Apex.textDim).frame(width: 28)
            NumberField(value: $set.weightKg, placeholder: exercise.needsWeight ? "–" : "BW", label: "Set \(number) weight in kilos", isTyping: isTyping)
            NumberField(
                value: Binding(
                    get: { set.reps.map(Double.init) },
                    set: { newValue in
                        set.reps = newValue.map { Int(min($0, 999)) }
                    }
                ),
                placeholder: "–", label: "Set \(number) reps", isTyping: isTyping, wholeNumbers: true
            )
            effortMenu
            Button { set.isDone.toggle() } label: {
                Image(systemName: set.isDone ? "checkmark.square.fill" : "square")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(set.isDone ? Apex.accent : Apex.textDim)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .disabled(!canTick)
            .opacity(canTick ? 1 : 0.35)
            .accessibilityLabel(set.isDone ? "Set \(number) done" : "Mark set \(number) done")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        // Clearing a number on a ticked set un-ticks it.
        .onChange(of: canTick) { _, canTick in if !canTick { set.isDone = false } }
        .sensoryFeedback(.success, trigger: set.isDone) { _, isDone in isDone }
    }

    private var effortMenu: some View {
        Menu {
            Button("10 · Nothing left") { set.effort = 10 }
            Button("9 · 1 more rep left") { set.effort = 9 }
            Button("8 · 2 more left") { set.effort = 8 }
            Button("7 · 3 more left") { set.effort = 7 }
            Button("6 · 4 more left") { set.effort = 6 }
            Button("5 · Very easy") { set.effort = 5 }
            if set.effort != nil { Button("Clear") { set.effort = nil } }
        } label: {
            ApexNumeral(text: set.effort.map(String.init) ?? "–", size: 18,
                        color: set.effort == nil ? Apex.textFaint : Apex.text)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: Apex.corner))
        }
        .accessibilityLabel("Set \(number), how hard it felt")
        .accessibilityValue(set.effort.map { "\($0) out of 10" } ?? "Not rated")
    }
}

/// A number box that keeps what the user typed ("62," or "62.") while they type.
private struct NumberField: View {

    @Binding var value: Double?
    let placeholder: String
    let label: String
    var isTyping: FocusState<Bool>.Binding
    var wholeNumbers = false

    @State private var text = ""

    var body: some View {
        TextField(placeholder, text: $text)
            .keyboardType(wholeNumbers ? .numberPad : .decimalPad)
            .focused(isTyping)
            .multilineTextAlignment(.center)
            .font(Apex.numeral(18, weight: .bold))
            .fontWidth(.condensed)
            .foregroundStyle(Apex.text)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: Apex.corner))
            .accessibilityLabel(label)
            .onAppear { text = value?.plain ?? "" }
            .onChange(of: text) { _, new in
                let parsed = Self.parse(new)
                if parsed != value { value = parsed }
            }
            .onChange(of: value) { _, new in
                if Self.parse(text) != new { text = new?.plain ?? "" }
            }
    }

    private static func parse(_ text: String) -> Double? {
        guard let number = Double(text.replacingOccurrences(of: ",", with: ".")),
              number.isFinite, number >= 0 else { return nil }
        return min(number, 9_999)
    }
}

// MARK: - Past workout card

private struct PastWorkoutCard: View {

    let workout: LoggedWorkout

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(workout.startedAt.formatted(.dateTime.weekday(.wide).day().month()))
                .font(.system(size: 16, weight: .bold))
                .fontWidth(.condensed)
                .foregroundStyle(Apex.text)
            ForEach(workout.exercises) { exercise in
                VStack(alignment: .leading, spacing: 1) {
                    Text(exercise.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Apex.text)
                    Text(exercise.sets.summary)
                        .font(.system(size: 13))
                        .foregroundStyle(Apex.textDim)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .apexCard()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Exercise picker

private struct ExercisePickerView: View {

    let store: WorkoutLogStore

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private struct Choice: Identifiable, Hashable {
        let id: String
        let name: String
    }

    var body: some View {
        NavigationStack {
            List {
                section("Recent", recent)
                ForEach(PrimaryMuscle.allCases, id: \.self) { muscle in
                    section(muscle.rawValue.capitalized, library(muscle))
                }
                // Last, so a real match is always the easier tap.
                if let custom = customChoice {
                    Section { row(custom, title: "Add “\(custom.name)”", icon: "plus") }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search or type your own")
            .scrollContentBackground(.hidden)
            .background(Apex.bg.ignoresSafeArea())
            .navigationTitle("Add exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func section(_ title: String, _ choices: [Choice]) -> some View {
        if !choices.isEmpty {
            Section(title) { ForEach(choices) { row($0, title: $0.name) } }
        }
    }

    private func row(_ choice: Choice, title: String, icon: String? = nil) -> some View {
        Button {
            store.addExercise(id: choice.id, name: choice.name)
            dismiss()
        } label: {
            HStack {
                if let icon { Image(systemName: icon).foregroundStyle(Apex.accent) }
                Text(title).foregroundStyle(Apex.text)
            }
        }
        .listRowBackground(Apex.surface)
    }

    // MARK: Choices

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func matches(_ name: String) -> Bool {
        // Every word must appear, in any order: "press leg" finds Leg Press.
        trimmed.split(separator: " ").allSatisfy { name.localizedCaseInsensitiveContains($0) }
    }

    /// Everything logged before, most recent first, including the user's own exercises.
    private var logged: [Choice] {
        var seen = Set<String>()
        return store.history.flatMap(\.exercises)
            .filter { seen.insert($0.exerciseId).inserted }
            .map { Choice(id: $0.exerciseId, name: $0.name) }
    }

    private var recent: [Choice] {
        let found = logged.filter { matches($0.name) }
        return trimmed.isEmpty ? Array(found.prefix(8)) : found
    }

    private func library(_ muscle: PrimaryMuscle) -> [Choice] {
        ExerciseLibrary.all
            .filter { $0.primaryMuscle == muscle && matches($0.name) }
            .map { Choice(id: $0.id, name: $0.name) }
    }

    /// Offered whenever the typed name isn't already an exercise.
    private var customChoice: Choice? {
        guard !trimmed.isEmpty else { return nil }
        let known = ExerciseLibrary.all.map(\.name) + logged.map(\.name)
        guard !known.contains(where: { $0.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) else { return nil }
        let slug = trimmed.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "_")
        guard !slug.isEmpty else { return nil }
        return Choice(id: "custom_\(slug)", name: trimmed)
    }
}

// MARK: - Formatting

private extension Double {
    /// "60", "62.5" — no grouping, no trailing zeros.
    var plain: String { formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) }
}

private extension LoggedSet {
    /// "60 kg × 10", or "10 reps" for bodyweight.
    var summary: String {
        let kg = weightKg ?? 0
        return kg > 0 ? "\(kg.plain) kg × \(reps ?? 0)" : "\(reps ?? 0) reps"
    }
}

private extension [LoggedSet] {
    var summary: String { map(\.summary).joined(separator: ", ") }
}
