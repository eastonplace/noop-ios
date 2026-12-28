import Foundation

/// Entered values win over a corrected set, even if the user intentionally
/// cleared a field or retyped the same number. Untouched values follow the log.
struct LiftDraft {
    fileprivate var defaults = LiftInput()
    private var enteredWeight: String?
    private var enteredReps: String?
    var warmup = false
    var rpe: Double?
    var note = ""
    var showingNote = false
    var extraSet = false

    var weight: String {
        get { enteredWeight ?? defaults.weight }
        set { enteredWeight = newValue }
    }
    var repetitions: String {
        get { enteredReps ?? defaults.repetitions }
        set { enteredReps = newValue }
    }
    var input: LiftInput { LiftInput(weight: weight, repetitions: repetitions) }

    fileprivate mutating func invalidateLoad() {
        defaults.weight = ""
        if enteredWeight != nil { enteredWeight = "" }
    }

    mutating func fillLoad(_ amount: Double, locale: Locale) {
        var value = LiftInput()
        value.fillLoad(amount, locale: locale)
        weight = value.weight
    }
}

/// Local to the active Lift. Never write unconfirmed input into a persisted session.
struct LiftDrafts {
    private var selected: UUID?
    private var pending = [UUID: LiftDraft]()
    private var loggedAt: ContinuousClock.Instant?
    var current = LiftDraft()

    // A typed pound value cannot safely be reinterpreted as kilograms on return.
    // Force an explicit re-entry for edited loads. Untouched defaults refill.
    mutating func invalidateLoads() {
        current.invalidateLoad()
        for id in pending.keys { pending[id]?.invalidateLoad() }
    }

    mutating func refresh(
        _ session: TrainingSession, previous: Performance?, units: Units, locale: Locale
    ) {
        guard let item = session.currentItem else { return }
        if selected != item.id {
            if let selected { pending[selected] = current }
            selected = item.id
            current = pending.removeValue(forKey: item.id) ?? LiftDraft()
        }
        let last = session.sets.last { $0.exerciseID == item.id && !$0.isWarmup }
        var defaults = LiftInput()
        if let kg = last?.weightKg ?? item.targetKg ?? previous?.weightKg {
            defaults.fillLoad(units.weight(kg), locale: locale)
        } else if item.move.equipment.lowercased() == "body weight" {
            defaults.weight = "0"
        }
        defaults.repetitions = (last?.reps ?? item.repBounds?.lowerBound ?? previous?.reps).map(String.init) ?? ""
        current.defaults = defaults
    }

    // A fast second tap can land on a newly rendered set, even after the
    // previous control token changed. Use monotonic time, independent of rest.
    func canSubmit(_ id: UUID, at now: ContinuousClock.Instant = .now) -> Bool {
        selected == id && (loggedAt.map { now - $0 >= .milliseconds(450) } ?? true)
    }

    mutating func logged(at now: ContinuousClock.Instant = .now) {
        loggedAt = now
        current = LiftDraft()
    }
}
