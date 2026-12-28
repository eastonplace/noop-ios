import SwiftUI
import NOOPInsights
import NOOPLogic
import NOOPMetrics
import NOOPPipeline
import NOOPStorage

/// Keep history reads with the visible Train tab. Only retain a preview
/// while refreshing the same day and source in the same open store.
struct TrainingLoadLink: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type
    let day: Date
    @State private var result: Snapshot?
    private typealias Snapshot = (key: Query, data: TrainingLoadSeries)

    struct Query: Equatable {
        let day: Date
        let zone: TimeZone
        let revision: Int
        let dashboardFailed: Bool
        let token: SourceToken?
        let store: ObjectIdentifier?

        func canDisplay(whileRefreshing next: Self) -> Bool {
            !dashboardFailed && !next.dashboardFailed && token != nil && store != nil &&
                token == next.token && store == next.store && day == next.day && zone == next.zone
        }
    }

    var body: some View {
        Reader(day: day, result: $result) { data in
            // Keep the link mounted during a sync. The destination observes
            // the current revision even while this row is off screen.
            NavigationLink {
                Reader(day: day, result: $result) { current in
                    if let current {
                        TrainingLoadDetail(series: current, units: hub.units)
                    } else {
                        Color.clear.frame(height: 74)
                    }
                }
                .plainBackButton()
            } label: {
                if let data { summary(data) }
                else { Color.clear.frame(height: 74) }
            }
            .buttonStyle(.plain)
            .disabled(data == nil)
            .accessibilityHidden(data == nil)
            .accessibilityHint("Show your six-week chart and daily strain")
            .accessibilityIdentifier("train.load")
        }
    }

    private struct Reader<Content: View>: View {
        @Environment(Hub.self) private var hub
        let day: Date
        @Binding var result: Snapshot?
        @ViewBuilder let content: (TrainingLoadSeries?) -> Content
        @State private var failed: Query?

        private var query: Query {
            Query(day: hub.clock.start(of: day), zone: hub.clock.calendar.timeZone,
                  revision: hub.dashboard.revision, dashboardFailed: hub.dashboard.error != nil,
                  token: hub.source?.token, store: hub.source.map { ObjectIdentifier($0.store) })
        }

        var body: some View {
            let key = query
            if !hub.changingSource, let session = hub.source, hub.dashboard.day == key.day {
                // Dashboard publishes its page and revision together on the
                // main actor. Never carry pinned data into a separate cache.
                let pinned = key.dashboardFailed ? nil :
                    hub.dashboard.page?.trainingLoad(for: session, through: key.day, clock: hub.clock)
                let current = pinned ?? (result?.key == key ? result?.data : nil)
                let retained = failed != key && result?.key.canDisplay(whileRefreshing: key) == true
                let data = current ?? (retained ? result?.data : nil)
                content(data)
                    .onChange(of: pinned != nil, initial: true) { _, isPinned in
                        // Unpinning must not revive a fallback from before the pin.
                        if isPinned, result != nil { result = nil }
                    }
                    .overlay {
                        if data == nil, failed == key {
                            Button("Retry training load") { failed = nil }
                                .font(.subheadline).frame(minHeight: 44)
                        }
                    }
                    .background {
                        if current == nil, failed != key, !waitingForPinnedDay {
                            VisibleTask(tab: .train, id: key) {
                                do {
                                    let data = try await session.trainingLoadSeries(through: key.day, clock: DayClock(key.zone))
                                    try Task.checkCancellation()
                                    guard !hub.changingSource, key == query, hub.dashboard.day == key.day else { return }
                                    result = (key, data)
                                    failed = nil
                                } catch {
                                    guard !Task.isCancelled, !hub.changingSource, key == query,
                                          hub.dashboard.day == key.day, result?.key != key else { return }
                                    result = nil
                                    failed = key
                                }
                            }
                        }
                    }
            }
        }

        private var waitingForPinnedDay: Bool {
            // A cancelled dashboard read can leave an empty page without
            // an error. Only defer the fallback while a read is in flight.
            hub.dashboard.loading && hub.preferences.value.tiles.contains(.trainingLoad)
        }
    }

    private func summary(_ series: TrainingLoadSeries) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Training load").font(.headline.weight(.medium))
                Spacer(minLength: 0)
                if let ratio = series.current.load?.ratio {
                    Text(ratio.formatted(.number.precision(.fractionLength(2))) + "×")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(Palette.soft)
                        .accessibilityLabel("\(ratio.formatted(.number.precision(.fractionLength(2)))) times baseline")
                }
                Chev()
            }
            if let value = series.current.load {
                let layout = type.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                    : AnyLayout(HStackLayout(spacing: 20))
                layout {
                    reading("7 days", value.acute, tint: Palette.blue)
                    reading("42 days", value.chronic, tint: Palette.ink)
                    sparkline(series).frame(maxWidth: .infinity)
                }
            } else {
                Text(progress(series)).font(.subheadline).foregroundStyle(Palette.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .padding(.bottom, 15).overlay(alignment: .bottom) { Hairline() }
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private func progress(_ series: TrainingLoadSeries) -> String {
        switch series.state {
        case .missingDay: "No strain recorded for this day"
        case .gap: "\(series.measuredDays) of 14 days since the gap"
        default: "\(series.measuredDays) of 14 strain days recorded"
        }
    }

    private func reading(_ title: String, _ value: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(hub.units.value(value, .trainingLoad)).font(.title3.monospacedDigit()).foregroundStyle(tint)
            Text(title).font(.caption).foregroundStyle(Palette.soft)
        }.fixedSize(horizontal: true, vertical: true)
    }

    private func sparkline(_ series: TrainingLoadSeries) -> some View {
        let days = series.days
        return Canvas { context, size in
            let values = days.compactMap(\.load)
            guard let latest = values.last else { return }
            var minY = latest.acute, maxY = minY
            for point in values {
                minY = min(minY, point.acute, point.chronic)
                maxY = max(maxY, point.acute, point.chronic)
            }
            let mid = (maxY + minY) / 2, span = max(2, maxY - minY)
            for recent in [false, true] {
                var path = Path(), previous: CGPoint?
                let tint = recent ? Palette.blue : Palette.ink.opacity(0.75)
                for (i, day) in days.enumerated() {
                    guard let load = day.load else { previous = nil; continue }
                    let value = recent ? load.acute : load.chronic
                    let point = CGPoint(x: 3 + Double(i) / Double(days.count - 1) * (size.width - 6),
                                        y: size.height / 2 + (mid - value) / span * (size.height - 8))
                    if previous == nil {
                        path.move(to: point)
                        context.fill(Path(ellipseIn: CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3)), with: .color(tint))
                    } else { path.addLine(to: point) }
                    previous = point
                }
                context.stroke(path, with: .color(tint), style: .init(lineWidth: recent ? 1.7 : 1.1,
                              lineCap: .round, lineJoin: .round, dash: recent ? [] : [3, 4]))
                if let p = previous {
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)), with: .color(tint))
                }
            }
        }
        .frame(height: 44)
        .accessibilityHidden(true)
    }
}
