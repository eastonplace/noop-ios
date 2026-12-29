#if targetEnvironment(simulator)
import Testing
import UIKit
@testable import NOOPTraining

struct WorkoutArtworkTests {
    @MainActor @Test func receiptOmitsLocationAndPrivateNotes() throws {
        let start = Date(timeIntervalSince1970: 1_734_504_000)
        let units = Units(metric: false)
        let pulses = ExampleRun.pulses(start: start, seconds: ExampleRun.duration)
        var run = try ExampleRun.completed(start: start, pulses: pulses)
        #expect(!run.route.isEmpty)
        run.strain = 10.7
        run.note = "Private note"
        let first = try ReceiptImage(record: run, units: units).render()
        let rendered = try #require(UIImage(data: first)?.cgImage)
        #expect(rendered.width == 1146)
        run.route.removeAll()
        run.note = ""
        let redacted = try ReceiptImage(record: run, units: units).render()
        #expect(first == redacted)
        Attachment.record(first, named: "NOOP-example-receipt.png")
    }

    @MainActor @Test func monthImageUsesOnlyAnonymousTotals() throws {
        let calendar = Calendar(identifier: .gregorian)
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 8)))
        var history = TrainingIndex()
        for i in 0..<28 where i % 6 != 2 {
            let day = try #require(calendar.date(byAdding: .day, value: i, to: start))
            let seconds = 1330 + Double(i * 237 % 1560)
            let lift = i % 2 == 1
            var row = TrainingRecord(id: UUID(), title: "Private title", sport: lift ? "Strength" : "Running",
                                     start: day, end: day.addingTimeInterval(seconds), meters: lift ? 0 : seconds * 2.7,
                                     note: "Private note", isLift: lift)
            if lift {
                row.sets = try (0..<8).map { n in
                    try #require(TrainingSet.imported(exercise: "Bench press", kg: 54 + Double(n),
                                                      reps: 8, rpe: nil, warmup: false, at: day, note: "Private set note"))
                }
            }
            history.add(row, planID: nil)
        }
        let month = TrainingMonth(history, month: start, calendar: calendar)
        let snapshot = MonthSnapshot(month, units: Units(metric: false))
        let first = try snapshot.render()
        let rendered = try #require(UIImage(data: first)?.cgImage)
        #expect(rendered.width == 1224)
        #expect(rendered.height > 1000)
        #expect(snapshot.times.count == 31)
        #expect(snapshot.workouts == history.summaries.count)
        #expect(snapshot.distance != nil && snapshot.volume != nil)
        #expect(!String(reflecting: snapshot).contains("Private"))
        Attachment.record(first, named: "NOOP-example-month.png")
    }
}
#endif
