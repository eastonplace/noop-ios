import Foundation
import NOOPPipeline
import NOOPStorage

enum ScopeHours: Int, CaseIterable { case one = 1, six = 6, day = 24 }

/// Storage availability only. Multiple transports in one minute count once.
struct SignalCoverage: Sendable {
    let end: Date
    let minutes: Int
    let heart, intervals, gravity: Lane
    var start: Date { end.addingTimeInterval(-60 * Double(minutes)) }

    struct Lane: Sendable {
        let bins: [Int]
        let covered: Int
        let longestGap: Range<Int>
        init(minutes: Int, occupied: [Int]) {
            var seen = [Bool](repeating: false, count: minutes)
            for index in occupied where seen.indices.contains(index) { seen[index] = true }
            var bins = [Int](repeating: 0, count: 12)
            var gap = 0..<0, start = 0
            for (minute, available) in seen.enumerated() {
                if available {
                    bins[minute * bins.count / minutes] += 1
                    start = minute + 1
                } else if minute - start + 1 > gap.count {
                    gap = start..<(minute + 1)
                }
            }
            self.bins = bins
            covered = bins.reduce(0, +)
            longestGap = gap
        }
    }

    static func read(_ scope: ScopeHours, in session: SourceSession, at date: Date) async throws -> Self {
        let end = Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / 60) * 60)
        let minutes = scope.rawValue * 60
        let start = end.addingTimeInterval(-60 * Double(minutes))
        func lane(_ kind: SampleKind) async throws -> Lane {
            try Task.checkCancellation()
            try await session.check()
            let rows = try await session.store.buckets(kind, from: start, to: end, interval: 60, source: session.id)
            return Lane(minutes: minutes, occupied: rows.map { Int($0.start.timeIntervalSince(start) / 60) })
        }
        let result = try await Self(end: end, minutes: minutes, heart: lane(.heartRate),
                                    intervals: lane(.rr), gravity: lane(.gravity))
        try await session.check()
        return result
    }
}

#if os(iOS)
import SwiftUI
import NOOPLogic

struct SignalCoverageView: View {
    @Environment(\.locale) private var locale
    let tools: DeviceTools
    @State private var hours = ScopeHours.six
    @State private var coverage: SignalCoverage?
    @State private var failed = false
    @State private var selected = 11
    @State private var revision = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                ChoiceRow("Time range", options: ScopeHours.allCases, selection: $hours) {
                    $0 == .one ? "1 hour" : "\($0.rawValue) hours"
                }
                if let data = coverage {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Minutes with readings").font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
                        Text(range(data.start, data.end, date: true)).toolsNote()
                    }
                    lane("Heart rate", data.heart, data, Ink.pulse)
                    lane("Beat intervals", data.intervals, data, .white)
                    lane("Gravity", data.gravity, data, Color(red: 72/255, green: 181/255, blue: 1))
                    Divider()
                    let width = data.minutes / 12
                    let from = data.start.addingTimeInterval(Double(selected * width * 60))
                    let to = from.addingTimeInterval(Double(width * 60))
                    HStack {
                        step(-1)
                        Text(range(from, to, date: !Calendar.current.isDate(data.start, inSameDayAs: data.end)))
                            .font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
                        step(1)
                    }
                    VStack(spacing: 10) {
                        ForEach([("Heart rate", data.heart), ("Beat intervals", data.intervals),
                                 ("Gravity", data.gravity)], id: \.0) { label, lane in
                            LabeledContent(label, value: "\(lane.bins[selected]) / \(width) min")
                        }
                    }
                    Text("Tap a column to inspect that time. Each completed minute with a saved reading counts once.").toolsNote()
                    Text("Gaps can reflect pending sync or an unsupported signal. Coverage doesn’t measure accuracy or connection time.").toolsNote()
                } else if failed {
                    DiagnosticMessage(title: "Coverage unavailable",
                                      detail: "Check your selected WHOOP and refresh. Coverage uses readings saved on this iPhone.")
                } else {
                    ProgressView("Checking saved readings").frame(maxWidth: .infinity, minHeight: 120)
                }
            }.padding(20).monospacedDigit()
        }
        .toolsPage("Signal coverage")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { revision += 1 } label: { PlainBarIcon("arrow.clockwise", label: "Refresh") }
            }.plainChrome()
        }
        .task(id: "\(tools.bound)-\(hours.rawValue)-\(revision)") {
            let owner = tools.bound
            coverage = nil
            failed = false
            selected = 11
            do {
                let result = try await tools.coverage(hours)
                guard !Task.isCancelled, tools.bound == owner else { return }
                coverage = result
            } catch {
                if !Task.isCancelled && tools.bound == owner { failed = true }
            }
        }
    }

    private func step(_ delta: Int) -> some View {
        Button { selected = min(11, max(0, selected + delta)) } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.subheadline.weight(.medium)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(delta < 0 ? "Previous interval" : "Next interval")
        .disabled(!(0...11).contains(selected + delta))
    }

    private func range(_ start: Date, _ end: Date, date: Bool = false) -> String {
        let crossing = !Calendar.current.isDate(start, inSameDayAs: end)
        let clock = Date.FormatStyle.dateTime.hour().minute().showingTime(in: locale)
        let stamp = clock.month(.abbreviated).day()
        return start.formatted(date || crossing ? stamp : clock) + " – " + end.formatted(crossing ? stamp : clock)
    }

    private func lane(_ name: String, _ lane: SignalCoverage.Lane, _ data: SignalCoverage, _ color: Color) -> some View {
        let width = data.minutes / 12
        return VStack(alignment: .leading, spacing: 8) {
            LabeledContent(name, value: "\(lane.covered) / \(data.minutes) min").font(.subheadline)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(lane.bins.indices, id: \.self) { index in
                    let start = data.start.addingTimeInterval(Double(index * width * 60))
                    Button {
                        selected = index
                    } label: {
                        Rectangle().fill(Ink.track)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(color).frame(height: 48 * CGFloat(lane.bins[index]) / CGFloat(width))
                            }
                            .frame(height: 48)
                            .opacity(selected == index ? 1 : 0.65)
                            .overlay(alignment: .bottom) {
                                if selected == index { Rectangle().fill(.white).frame(height: 2).offset(y: 4) }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name + " " + range(start, start.addingTimeInterval(Double(width * 60)), date: true))
                    .accessibilityValue("\(lane.bins[index]) of \(width) minutes")
                    .accessibilityAddTraits(selected == index ? .isSelected : [])
                }
            }
            if lane.covered == 0 {
                Text("No readings saved").font(.caption).foregroundStyle(Ink.soft)
            } else if !lane.longestGap.isEmpty {
                let gap = lane.longestGap
                let start = data.start.addingTimeInterval(Double(gap.lowerBound * 60))
                let end = data.start.addingTimeInterval(Double(gap.upperBound * 60))
                Text("Longest gap · \(gap.count) min · \(range(start, end))")
                    .font(.caption).foregroundStyle(Ink.soft)
            }
        }
    }
}
#endif
