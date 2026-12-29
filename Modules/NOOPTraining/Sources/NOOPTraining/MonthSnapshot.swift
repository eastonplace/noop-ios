#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import NOOPLogic

/// Share only aggregates. No workout ID, exercise title, street, note,
/// medical measurement or route can enter the image renderer.
struct MonthSnapshot: Transferable {
    let start: Date
    let duration: String
    let activeDays, workouts: Int
    let times: [Double]
    let distance, volume: String?

    init(_ data: TrainingMonth, units: Units) {
        start = data.start
        duration = TrainingMonth.duration(data.seconds)
        workouts = data.sessions.count
        activeDays = data.activeDays
        times = data.days.map(\.seconds)
        distance = data.runMeters > 0 ? "\(units.distance(data.runMeters)) \(units.distanceUnit) running" : nil
        let weight = units.weight(data.volumeKg).formatted(.number.precision(.fractionLength(0)))
        volume = data.volumeKg > 0 ? "\(weight) \(units.weightUnit) lifted" : nil
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in try await item.render() }
            .suggestedFileName { _ in "NOOP-month.png" }
    }

    @MainActor func render() throws -> Data {
        let content = VStack(alignment: .leading, spacing: 22) {
            HStack {
                Image("NOOPMark").resizable().scaledToFit().frame(width: 66)
                Spacer()
                Text(start, format: .dateTime.month(.wide).year()).font(.title3.weight(.medium))
            }
            Divider()
            MonthNumbers(snapshot: self)
            MonthBars(totals: times).frame(height: 175).padding(.top, 15)
            HStack {
                Text("1")
                Spacer()
                Text("Active time by day")
                Spacer()
                Text(times.count.formatted())
            }.font(.footnote.monospacedDigit()).foregroundStyle(Ink.secondary)
        }.padding(26).frame(width: 408)
            .background(Ink.canvas).foregroundStyle(.white).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 3
        guard let bytes = renderer.uiImage?.pngData() else { throw CocoaError(.fileWriteUnknown) }
        return bytes
    }
}
#endif
