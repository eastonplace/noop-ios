import Foundation
import NOOPLogic

/// Weekday slots are Monday first. Minute targets describe available time,
/// never a mandatory timer or an instruction to stop a recording.
struct TrainingWeekPlan: Equatable {
    enum Focus: String, CaseIterable { case mixed = "Both", lift = "Lift", cardio = "Cardio" }
    struct Slot: Equatable {
        var lift: Int
        var cardio: Int
        var routineID: UUID?
        var minutes: Int { lift + cardio }
    }
    var weeks = 4
    var start = Date()
    var sport = "Running"
    var focus = Focus.mixed
    var days: [Slot] = [
        Slot(lift: 45, cardio: 15), Slot(lift: 0, cardio: 30), Slot(lift: 45, cardio: 0),
        Slot(lift: 0, cardio: 0), Slot(lift: 45, cardio: 20), Slot(lift: 0, cardio: 60),
        Slot(lift: 0, cardio: 0)
    ]

    func slot(_ day: Int) -> Slot {
        var slot = days[day]
        if focus == .lift { slot.cardio = 0 }
        if focus == .cardio { slot.lift = 0 }
        return slot
    }

    var week: [Slot] { days.indices.map(slot) }
    var canSave: Bool {
        (1...16).contains(weeks) && days.count == 7 && Sports.all.contains(sport)
            && week.allSatisfy { (0...180).contains($0.cardio) && (0...180).contains($0.lift) }
            && (focus == .cardio || week.contains { $0.lift > 0 })
            && (focus == .lift || week.contains { $0.cardio > 0 })
    }

    func build(calendar: Calendar, routines: [Routine]) -> [TrainingPlan]? {
        guard canSave else { return nil }
        let base = calendar.startOfDay(for: start)
        let group = UUID()
        var output = [TrainingPlan]()
        let available = routines.filter { !$0.items.isEmpty }
        var rotation = 0
        for offset in 0..<(weeks * 7) {
            guard let date = calendar.date(byAdding: .day, value: offset, to: base) else { return nil }
            let slot = slot((calendar.component(.weekday, from: date) + 5) % 7)
            func append(_ name: String, minutes: Int, routine: UUID? = nil, activity: String? = nil) {
                var plan = TrainingPlan(date: date, title: name, remind: false, routineID: routine,
                                        sport: activity, calendar: calendar)
                plan.blockID = group
                plan.minutes = minutes
                output.append(plan)
            }
            if slot.lift > 0 {
                guard !available.isEmpty else { return nil }
                let routine: Routine
                if let id = slot.routineID {
                    guard let chosen = available.first(where: { $0.id == id }) else { return nil }
                    routine = chosen
                } else {
                    routine = available[rotation % available.count]
                    rotation += 1
                }
                append(routine.name, minutes: slot.lift, routine: routine.id)
            }
            if slot.cardio > 0 {
                append(sport, minutes: slot.cardio, activity: sport)
            }
        }
        return output
    }
}

extension TrainingIndex {
    private static func family(_ sport: String) -> String {
        switch sport.lowercased() {
        case "strength", "strength training", "lift", "weightlifting", "weight training", "bodybuilding", "powerlifting": "lift"
        case "run", "running", "treadmill run": "run"
        case "cycling", "indoor cycle": "cycle"
        case "walking", "treadmill walk": "walk"
        case "rowing", "row machine": "row"
        default: sport.lowercased()
        }
    }

    /// Explicit bookings win. Otherwise pick one local-day match, preferring
    /// the same routine or sport and then the nearest scheduled start.
    mutating func match(_ summary: TrainingSummary, routineID: UUID? = nil, calendar: Calendar) {
        guard summary.seconds > 0, !plans.isEmpty,
              !plans.contains(where: { $0.completedID == summary.id }),
              let day = calendar.dateInterval(of: .day, for: summary.start) else { return }
        let key = DayClock(calendar.timeZone).key(summary.start)
        let family = summary.isLift ? "lift" : Self.family(summary.sport)
        var best: (rank: Int, distance: Double, index: Int)?
        for (i, plan) in plans.enumerated() where plan.completedID == nil && plan.validTarget &&
            plan.matches(day: day, key: key) && Self.family(plan.sport ?? "lift") == family {
            let exact = plan.routineID.map { $0 == routineID } ?? (plan.sport == summary.sport)
            let rank = exact ? 0 : 1
            let distance = plan.hasTime ? abs(plan.date.timeIntervalSince(summary.start)) : .infinity
            if let best, (best.rank, best.distance) <= (rank, distance) { continue }
            best = (rank, distance, i)
        }
        if let best { plans[best.index].completedID = summary.id }
    }

    mutating func scheduleBlock(_ additions: [TrainingPlan], calendar: Calendar) -> Bool {
        guard let group = additions.first?.blockID, additions.allSatisfy({ $0.blockID == group }),
              !additions.isEmpty else { return false }
        var next = self
        let occupied = Set(plans.filter { $0.blockID != nil }.map { calendar.startOfDay(for: $0.scheduledDate(in: calendar)) })
        for plan in additions {
            guard !occupied.contains(calendar.startOfDay(for: plan.date)),
                  next.savePlan(plan, replacing: nil) else { return false }
        }
        // Starting today can include a workout recorded before onboarding.
        let first = calendar.startOfDay(for: additions[0].date)
        if let end = calendar.date(byAdding: .day, value: 1, to: first) {
            for summary in workouts(from: first, before: end) { next.match(summary, calendar: calendar) }
        }
        self = next
        return true
    }
}

extension TrainingModel {
    public func matchedPlan(for workout: UUID) -> TrainingPlan? {
        index.plans.first { $0.completedID == workout }
    }
}
