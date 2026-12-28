import Foundation
import Testing
@testable import NOOPTraining

@Test func resumedLiftOnlyCompletesAnUnambiguousStartDayBooking() throws {
    let routine = UUID(), active = UUID(), booking = UUID(), finished = UUID()
    let calendar = Calendar.current
    let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 3, hour: 23)))
    let end = start.addingTimeInterval(7200)
    func plan(_ id: UUID, _ date: Date, completed: Bool = false) -> String {
        """
        {"id":"\(id)","routineID":"\(routine)","plannedAt":"\(date.ISO8601Format())","note":"",
         "completedSessionID":\(completed ? "\"\(finished)\"" : "null")}
        """
    }
    func resume(_ plans: [String]) throws -> (TrainingIndex, TrainingSession) {
        let data = Data("""
        {"schemaVersion":2,"userExercises":[],"sessions":[],"routines":[
          {"id":"\(routine)","name":"Legs","notes":"","trainingMode":"strength","exerciseIDs":[]}],
         "scheduledWorkouts":[\(plans.joined(separator: ","))],
         "activeSession":{"id":"\(active)","routineID":"\(routine)","title":"Legs",
                          "startedAt":"\(start.ISO8601Format())","sets":[]}}
        """.utf8)
        let (index, session, _) = try LiftUpgrade.convert(data, maxHR: 185)
        return (index, try #require(session))
    }
    let today = plan(booking, start), tomorrow = plan(UUID(), end)
    var (index, session) = try resume([today, tomorrow, plan(UUID(), start, completed: true)])
    #expect(session.planID == booking)
    var record = TrainingRecord(id: active, title: "Legs", sport: "Strength", start: start, end: end, isLift: true)
    record.routineID = session.routine?.id
    index.add(record, planID: session.planID)
    #expect(index.plans.map(\.completedID) == [active, nil, finished])
    #expect(try resume([today, plan(UUID(), start)]).1.planID == nil)
    #expect(try resume([tomorrow]).1.planID == nil)
}
