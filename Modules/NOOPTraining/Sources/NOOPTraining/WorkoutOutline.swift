import Foundation
import MapKit

/// A small in-memory drawing, in unit space. There are no street tiles,
/// precise start coordinates, dates or samples in this presentation cache.
struct WorkoutOutline: Sendable {
    let lines: [[CGPoint]]

    static func make(_ record: TrainingRecord) async -> Self? {
        guard record.isOutdoorRun, !Task.isCancelled, record.route.count >= 2,
              let geometry = try? WorkoutRouteGeometry(record), geometry.lines.count <= 64 else { return nil }
        let bounds = geometry.bounds
        let span = max(bounds.width, bounds.height)
        guard span > 0, span.isFinite else { return nil }
        let count = geometry.lines.reduce(0) { $0 + $1.count }
        let strideBy = max(1, (count + 239) / 240)
        var lines: [[CGPoint]] = []
        for line in geometry.lines {
            guard !Task.isCancelled else { return nil }
            func point(_ item: MKMapPoint) -> CGPoint {
                CGPoint(x: 0.5 + (item.x - bounds.midX) / span, y: 0.5 + (item.y - bounds.midY) / span)
            }
            var path = stride(from: 0, to: line.count - 1, by: strideBy).map { point(line[$0]) }
            if let end = line.last { path.append(point(end)) }
            if path.count > 1 { lines.append(path) }
        }
        return lines.isEmpty ? nil : Self(lines: lines)
    }
}

extension TrainingModel {
    func outline(for id: UUID) async -> WorkoutOutline? {
        if let stored = outlines[id] { return stored }
        let generation = historyRevision
        guard !Task.isCancelled, let item = try? await record(id) else { return nil }
        let result = await WorkoutOutline.make(item)
        guard !Task.isCancelled, generation == historyRevision else { return nil }
        if outlines.count >= 24 { outlines.removeAll(keepingCapacity: true) }
        outlines.updateValue(result, forKey: id)
        return result
    }

    /// Only the selected day's summaries can contribute to its rows.
    public func todaySession(_ id: UUID, start: Date, calendar: Calendar) -> SessionCaption? {
        guard isReady, let day = calendar.dateInterval(of: .day, for: start),
              let row = index.workouts(from: day.start, before: day.end).first(where: { $0.id == id }) else { return nil }
        let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if row.isLift && row.sets > 0 {
            let volume = units.weight(row.volumeKg).formatted(.number.precision(.fractionLength(0)))
            let sets = row.sets == 1 ? "1 set" : "\(row.sets) sets"
            return SessionCaption(title: title.isEmpty ? row.sport : title,
                                  detail: row.volumeKg > 0 ? "\(sets) · \(volume) \(units.weightUnit)" : sets, run: false)
        }
        if row.meters >= 10, row.discipline == "run" {
            return SessionCaption(title: title.isEmpty ? row.sport : title,
                                  detail: "\(units.distance(row.meters)) \(units.distanceUnit) · \(units.pace(meters: row.meters, seconds: row.seconds)) /\(units.distanceUnit)",
                                  run: true)
        }
        return nil
    }
}

public struct SessionCaption {
    public let title: String
    public let detail: String
    public let run: Bool
}

#if os(iOS)
import NOOPLogic
import SwiftUI

struct OutlineDrawing: View {
    let trace: WorkoutOutline
    var weight: CGFloat = 2
    var body: some View {
        Canvas { context, size in
            let span = min(size.width, size.height) - 4 * weight
            guard span > 0 else { return }
            var path = Path()
            for line in trace.lines {
                path.addLines(line.map {
                    CGPoint(x: size.width / 2 + span * ($0.x - 0.5), y: size.height / 2 + span * ($0.y - 0.5))
                })
            }
            context.stroke(path, with: .color(.white),
                           style: StrokeStyle(lineWidth: weight, lineCap: .round, lineJoin: .round))
            if let first = trace.lines.first?.first {
                let x = size.width / 2 + span * (first.x - 0.5)
                let y = size.height / 2 + span * (first.y - 0.5)
                let r = weight * 1.45
                let start = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
                context.fill(start, with: .color(.black))
                context.stroke(start, with: .color(.white), lineWidth: weight * 0.85)
            }
        }.accessibilityHidden(true)
    }
}

public struct RunOutlineIcon: View {
    let model: TrainingModel
    let id: UUID
    @State private var trace: WorkoutOutline?
    @State private var resolved: Key?
    private struct Key: Hashable { let generation: UInt64, id: UUID }
    public init(model: TrainingModel, id: UUID) {
        self.model = model
        self.id = id
    }

    public var body: some View {
        let key = Key(generation: model.historyRevision, id: id)
        Group {
            if resolved == key, let trace { OutlineDrawing(trace: trace, weight: 2.15) }
            else { SportArtwork(sport: "Running", dimension: 36) }
        }
        .frame(width: 39, height: 39).privacySensitive().accessibilityHidden(true)
        .task(id: key, priority: .utility) {
            let result = await model.outline(for: id)
            if !Task.isCancelled { trace = result; resolved = key }
        }
    }
}
#endif
