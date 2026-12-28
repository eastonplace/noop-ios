import NOOPPipeline
import NOOPLogic
import SwiftUI

/// Build the geometry once on receipt. Scrubbing only positions the marker.
struct MovementTrace {
    let data: OvernightMovement
    let shape: Path

    init(_ data: OvernightMovement) {
        self.data = data
        let step = 30 / data.end.timeIntervalSince(data.start)
        var path = Path()
        for (index, sample) in data.relative.enumerated() {
            guard let sample else { continue }
            let x = Double(index) * step
            let height = max(0.035, sample)
            path.addRect(CGRect(x: x, y: 1 - height, width: min(step, 1 - x), height: height))
        }
        shape = path
    }
}

struct MovementStrip: View {
    let trace: MovementTrace
    let cursor: Date?
    let showsTimes: Bool
    let times: StageTimes
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let data = trace.data
        let duration = data.end.timeIntervalSince(data.start)
        let peak = times.stamp(data.peak)
        let labels = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                                             : AnyLayout(HStackLayout(spacing: 8))
        VStack(alignment: .leading, spacing: 6) {
            labels {
                Text("Movement").font(.subheadline.weight(.medium))
                if !type.isAccessibilitySize { Spacer(minLength: 0) }
                Text("Peak near \(peak)").font(.footnote.monospacedDigit()).foregroundStyle(Palette.soft)
            }
            Canvas { context, size in
                context.scaleBy(x: size.width, y: size.height)
                context.fill(trace.shape, with: .color(.white.opacity(0.82)))
            }
            .frame(height: 42)
            .overlay(alignment: .leading) {
                if let cursor, cursor >= data.start, cursor < data.end {
                    GeometryReader { proxy in
                        Rectangle().fill(.white).frame(width: 1)
                            .offset(x: proxy.size.width * cursor.timeIntervalSince(data.start) / duration)
                    }
                }
            }
            .padding(.horizontal, showsTimes ? 0 : 4)
            .environment(\.layoutDirection, .leftToRight)
            if showsTimes {
                HStack {
                    Text(times.stamp(data.start))
                    Spacer()
                    Text(times.stamp(data.end))
                }.font(.caption2.monospacedDigit()).foregroundStyle(Palette.soft)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Movement relative to this night")
        .accessibilityValue("Highest movement near \(peak). Readings in \(data.observed) of \(data.relative.count) half-minute intervals.")
        .accessibilityIdentifier("sleep.movement")
    }
}
