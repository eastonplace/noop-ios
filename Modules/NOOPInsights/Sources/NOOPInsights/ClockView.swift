#if os(iOS)
import SwiftUI
import NOOPPipeline
import NOOPLogic

struct ClockView: View {
    @Environment(\.locale) private var locale
    let data: InsightSnapshot
    let session: SourceSession
    @State private var estimate: ClockEstimate?
    @State private var loading = true
    @State private var failed = false

    private func hour(_ instant: Date) -> Double { Double(data.clock.minute(instant)) / 60 }
    private func time(_ value: Double) -> String {
        let minute = Int((ClockEstimate.wrap(value) * 60).rounded()) % 1440
        guard let time = data.clock.occurrence(minute, on: Date(timeIntervalSince1970: 1_800_000_000)) else { return "—" }
        return time.formatted(.dateTime.hour().minute().showingTime(in: locale))
    }

    var body: some View {
        let recent = data.days.dropLast().suffix(14).compactMap(\.night)
        let typical = ClockEstimate.typicalHour(recent.map { hour($0.end) })
        let night = data.current.night
        DetailPage(title: "Body clock") {
            VStack(alignment: .leading, spacing: 15) {
                Text(data.current.date.formatted(date: .complete, time: .omitted)).note()
                if let night {
                    let bed = hour(night.start), wake = hour(night.end)
                    Dial(bed: bed, wake: wake, estimated: estimate?.wake)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                    Reading("Sleep window", time(bed) + " – " + time(wake), Ink.sleep)
                    if let estimate {
                        let offset = ClockEstimate.offset(from: estimate.wake, to: wake)
                        let minutes = Int(abs(offset * 60).rounded())
                        Reading("Estimated wake", time(estimate.wake), Color.white)
                        Text(minutes == 0 ? "Your wake time matched the estimate." :
                                "Your wake time was \(minutes) min \(offset > 0 ? "later" : "earlier") than the estimate.").note()
                    }
                } else {
                    Text("No sleep window for this night").figure()
                }
                if let typical { Reading("Recent usual wake", time(typical)) }
                if let estimate {
                    Reading("Heart rate rhythm peak", time(estimate.peak))
                    Reading("Days in estimate", "\(estimate.days) of 14")
                } else if loading {
                    ProgressView("Checking heart rate coverage")
                } else if failed {
                    Text("Couldn’t read heart rate history. Reopen this page to retry.").note()
                } else {
                    Text("The last two weeks need seven days with readings across all parts of the day and a clear daily pattern.").note()
                }
            }
            .panel()
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Recent sleep windows").font(.subheadline.weight(.medium))
                    ForEach(recent.suffix(7).reversed(), id: \.end) { window in
                        Reading(window.end.formatted(.dateTime.month(.abbreviated).day()),
                                time(hour(window.start)) + " – " + time(hour(window.end)))
                    }
                }
                .panel()
            }
            if night != nil && estimate != nil {
                Text("The inner arc shows recorded sleep. The outer arc keeps that duration and ends at the estimated wake time.").note()
            }
            Text("The estimated wake time falls 9½ hours before the peak of a fitted 24-hour heart rate rhythm. Activity, travel and gaps in wear can move this estimate.").note()
        }
        .task {
            do {
                let result = try await ClockEstimate.load(session, before: data.current.date, clock: data.clock)
                guard !Task.isCancelled else { return }
                estimate = result
                loading = false
            } catch {
                if !Task.isCancelled { failed = true; loading = false }
            }
        }
    }
}

private struct Dial: View {
    let bed, wake: Double
    let estimated: Double?

    var body: some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) / 2
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            func position(_ hour: Double, radius: Double) -> CGPoint {
                let angle = hour * .pi / 12
                return .init(x: center.x + radius * sin(angle), y: center.y - radius * cos(angle))
            }
            for index in 0..<48 {
                var tick = Path()
                let h = Double(index) / 2
                tick.move(to: position(h, radius: radius))
                tick.addLine(to: position(h, radius: radius - (index.isMultiple(of: 6) ? 10 : 5)))
                context.stroke(tick, with: .color(Ink.muted.opacity(index.isMultiple(of: 6) ? 0.9 : 0.45)), lineWidth: 1)
            }
            func arc(waking: Double, at r: Double, color: Color) {
                let length = ClockEstimate.wrap(wake - bed)
                let frame = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
                context.stroke(Path(ellipseIn: frame), with: .color(.white.opacity(0.09)), lineWidth: 6)
                var segment = Path()
                segment.addArc(center: center, radius: r, startAngle: .degrees((waking - length) * 15 - 90),
                               endAngle: .degrees(waking * 15 - 90), clockwise: false)
                context.stroke(segment, with: .color(color), style: .init(lineWidth: 6, lineCap: .round))
                let end = position(waking, radius: r)
                context.fill(Path(ellipseIn: .init(x: end.x - 2, y: end.y - 2, width: 4, height: 4)), with: .color(Ink.background))
            }
            if let estimated { arc(waking: estimated, at: radius - 23, color: Color.white) }
            arc(waking: wake, at: radius - 38, color: Ink.sleep)
            for hour in [0,6,12,18] {
                let label = Text(String(format: "%02d", hour)).font(.caption).foregroundStyle(Ink.muted)
                context.draw(label, at: position(Double(hour), radius: radius - 66))
            }
        }
        .frame(width: 222, height: 222)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}
#endif
