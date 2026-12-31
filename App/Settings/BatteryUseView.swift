import SwiftUI
import Charts
import NOOPLogic
import NOOPPipeline
import NOOPStorage

extension SourceSession {
    var supportsBatteryUse: Bool {
        source.brand.uppercased() == "WHOOP" && ["liveBLE", "historyBLE"].contains(source.kind)
            && id != "apple-health" && !id.hasSuffix("-noop")
    }

    /// A single bounded store read when the detail opens. Never request BLE
    /// measurements or combine a linked legacy device with new strap readings.
    func batteryUse(at now: Date) async throws -> BatteryUse? {
        try await check()
        guard supportsBatteryUse, try await store.activeSource() == source else { throw StorageError.staleSource }
        let legacy = try await store.hasLegacySource(id)
        let rows = try await store.samples(.battery, from: now.addingTimeInterval(-BatteryUse.lookback),
                                           to: now, source: id, limit: BatteryUse.limit + 1)
        guard rows.count <= BatteryUse.limit else { throw StorageError.invalid("Battery sample limit") }
        try await check()
        let readings = rows.compactMap { sample -> BatteryUse.Reading? in
            guard sample.transport == "event" || (legacy && sample.transport == "legacy") else { return nil }
            return .init(source: id, transport: sample.transport, date: sample.timestamp,
                         percent: sample.suspect == true || sample.ordinal != 0 ? nil : sample.value,
                         chargeFlag: sample.tertiary)
        }
        let result = BatteryUse(readings: readings, source: id, now: now)
        try await check()
        return result
    }
}

struct BatteryUseView: View {
    let session: SourceSession
    @Environment(Hub.self) private var hub
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .largeTitle) private var levelSize = 52.0
    @State private var result: BatteryUse?
    @State private var loading = true
    @State private var failed = false

    private var active: Bool {
        hub.ready && !hub.changingSource && hub.source?.store === session.store && hub.source?.token == session.token
    }

    var body: some View {
        Group {
            if !active {
                noHistory("WHOOP changed", detail: "Close this view to see the current WHOOP.")
            } else if loading {
                ProgressView("Reading battery history…")
            } else if let result, let last = result.chart.last {
                history(result, last: last)
            } else {
                noHistory(failed ? "Battery history unavailable" : "No readings this week",
                          detail: failed ? "Reopen Battery Use to try again."
                              : "Connect this WHOOP to collect battery readings.")
            }
        }
        .canvas()
        .navigationTitle("Battery Use")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: active) {
            result = nil
            failed = false
            loading = true
            guard active else { return }
            do {
                let snapshot = try await session.batteryUse(at: Date())
                guard active, !Task.isCancelled else { return }
                result = snapshot
            } catch {
                guard active, !Task.isCancelled else { return }
                failed = true
            }
            loading = false
        }
    }

    private func noHistory(_ title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            StrapDrawing(height: 112)
            Text(title).font(.title2.weight(.medium))
            Text(detail).foregroundStyle(Palette.soft)
        }.multilineTextAlignment(.center).padding(24)
    }

    private func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute().showingTime(in: locale))
    }

    private func history(_ data: BatteryUse, last: BatteryUse.Point) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Last reading").font(.subheadline.weight(.medium)).foregroundStyle(Palette.soft)
                    HStack(spacing: 13) {
                        Text(last.percent > 0 && last.percent < 1 ? "<1%" : "\(Int(last.percent.rounded()))%")
                            .font(.system(size: levelSize)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                        ChargeLevel(level: Int(last.percent.rounded())).frame(width: 50, height: 23)
                            .foregroundStyle(Palette.soft)
                    }
                    Text(stamp(last.id) + (last.charging == true ? " · Charging" : ""))
                        .font(.callout).foregroundStyle(Palette.soft)
                }.accessibilityElement(children: .combine)
                if data.chart.count > 1 { levelChart(data) }
                VStack(alignment: .leading, spacing: 14) {
                    Text("Daily use").font(.body.weight(.medium))
                    if let recent = data.recent {
                        FlexibleRow(spacing: 18) {
                            rate("Latest", recent)
                            if let previous = data.previous {
                                rate("Previous", previous)
                            }
                        }
                        if let days = data.remainingDays {
                            FlexibleRow(spacing: 6) {
                                Text("Estimated time left").frame(maxWidth: .infinity, alignment: .leading)
                                Text(days < 1 ? "Under a day" : "About \(Int(days.rounded())) \(days < 1.5 ? "day" : "days")")
                                    .monospacedDigit().foregroundStyle(Palette.soft)
                            }.accessibilityElement(children: .combine)
                            SettingsHint("Based on the last reading and the past day’s rate.")
                        }
                        if data.previous == nil {
                            SettingsHint("A comparison needs another full day immediately before this one.")
                        }
                        SettingsHint("Percentage points used per 24 hours, based on readings within 30 minutes of a full day.")
                    } else if last.charging == true {
                        SettingsHint("The last reading reported charging. A rate needs a full day after charging ends.")
                    } else {
                        SettingsHint("A rate needs a day of readings with at least three percentage points of gradual decline. The latest reading must be within 90 minutes.")
                    }
                }.sectionRule(20)
                VStack(alignment: .leading, spacing: 8) {
                    Text(data.legacy ? "Earlier WHOOP history" : "This WHOOP").font(.subheadline.weight(.medium))
                    SettingsHint("The line breaks while charging, when levels rise or drop suddenly, and across gaps over 90 minutes. Some readings omit charge status.")
                }.sectionRule(18)
            }
            .padding(.horizontal, 20).padding(.vertical, 18)
        }
    }

    private func rate(_ label: String, _ window: BatteryUse.Window) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline).foregroundStyle(Palette.soft)
            Text("\(window.pointsPerDay) pts").font(.title2.monospacedDigit())
                .accessibilityLabel("\(window.pointsPerDay) percentage points per day")
            Text(stamp(window.start.id) + " –\n" + stamp(window.end.id))
                .font(.footnote).monospacedDigit().foregroundStyle(Palette.soft)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func levelChart(_ data: BatteryUse) -> some View {
        let points = data.chart
        let charging = points.contains { $0.charging == true }
        return VStack(alignment: .leading, spacing: 12) {
            FlexibleRow {
                Text("Last 7 days").font(.body.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                if charging {
                    HStack(spacing: 7) {
                        Rectangle().fill(Palette.sleep).frame(width: 6, height: 6).rotationEffect(.degrees(45))
                        Text("Charging").font(.footnote).foregroundStyle(Palette.soft)
                    }
                }
            }
            Chart(points.indices, id: \.self) { i in
                let point = points[i]
                let before = i > 0 && points[i - 1].segment == point.segment
                let after = i + 1 < points.count && points[i + 1].segment == point.segment
                let x = PlottableValue.value("Reading", point.id)
                let y = PlottableValue.value("Battery percentage", point.percent)
                if before || after {
                    LineMark(x: x, y: y, series: .value("Segment", point.segment))
                        .lineStyle(StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(Palette.ink)
                } else if point.charging == true {
                    PointMark(x: x, y: y).symbol(.diamond).symbolSize(24).foregroundStyle(Palette.sleep)
                        .accessibilityLabel("Charging")
                } else {
                    PointMark(x: x, y: y).symbolSize(12).foregroundStyle(Palette.ink)
                }
            }
            .chartXScale(domain: data.asOf.addingTimeInterval(-BatteryUse.lookback)...data.asOf)
            .chartYScale(domain: 0.0...100.0)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0.0, 25, 50, 75, 100]) { tick in
                    AxisGridLine().foregroundStyle(Palette.divider)
                    if let value = tick.as(Double.self) {
                        AxisValueLabel { Text("\(Int(value))%").foregroundStyle(Palette.soft) }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: type.isAccessibilitySize ? 4 : 2)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                        .foregroundStyle(Palette.soft)
                }
            }
            .frame(height: 176)
            .accessibilityLabel("Recorded WHOOP battery percentages over seven days")
            .accessibilityIdentifier("device.batteryChart")
        }
    }
}
