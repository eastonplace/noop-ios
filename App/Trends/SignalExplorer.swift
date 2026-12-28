import SwiftUI
import NOOPLogic
import NOOPPipeline
import NOOPStorage

struct SignalExplorer: View {
    @Environment(Hub.self) private var hub
    @State private var zoom: SignalZoom
    @State private var center: Date?
    @State private var refresh = 0
    @State private var picked: Int?
    @State private var snapshot: Snapshot?
    @State private var failed: Query?

    private let tab: SectionTab?

    init(focus: Date? = nil, tab: SectionTab? = nil) {
        self.tab = tab
        _zoom = State(initialValue: focus == nil ? .day : .quarter)
        _center = State(initialValue: focus)
    }

    private struct Query: Equatable {
        let token: SourceToken?
        let store: ObjectIdentifier?
        let day: Date
        let zone: TimeZone
        let zoom: SignalZoom
        let center: Date?
        let refresh: Int
    }
    private struct Snapshot {
        let query: Query
        let data: SignalTimeline
        let sleep, training: [DateInterval]
    }
    private var query: Query {
        Query(token: hub.source?.token, store: hub.source.map { ObjectIdentifier($0.store) },
              day: hub.dashboard.day, zone: hub.clock.calendar.timeZone, zoom: zoom, center: center, refresh: refresh)
    }

    var body: some View {
        let key = query
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    Button { moveDay(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                        .accessibilityLabel("Previous day")
                    Spacer()
                    Text(key.day, format: .dateTime.weekday(.abbreviated).month().day().year())
                        .font(.body.weight(.medium)).environment(\.timeZone, key.zone)
                    Spacer()
                    Button { moveDay(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                        .accessibilityLabel("Next day").disabled(hub.dashboard.current)
                }
                // Keep the selector mounted while changing scales. Read the
                // cursor only on selection, so scrubbing stays in the viewport.
                TrendRangeTabs(values: SignalZoom.allCases, selection: zoom,
                               label: { $0.title }, spoken: { $0.spoken }) { scale in
                    if let snapshot, snapshot.query == key, !hub.changingSource {
                        let data = snapshot.data
                        let index = picked ?? key.center.map { data.index(at: $0) } ?? data.latest
                        center = data.date(at: index)
                    }
                    zoom = scale
                }
                .accessibilityIdentifier("signals.range")
                .disabled(hub.changingSource)
                if let snapshot, snapshot.query == key, !hub.changingSource {
                    SignalViewport(data: snapshot.data, zone: key.zone, focus: key.center, picked: $picked,
                                   fahrenheit: hub.units.fahrenheit, sleep: snapshot.sleep, training: snapshot.training) {
                        zoom = $0
                        center = $1
                    }.id(snapshot.data.id)
                } else if failed == key {
                    TrendNotice(title: "Signals unavailable", detail: "Couldn’t load this period.") { refresh += 1 }
                } else {
                    ProgressView("Reading signals").padding(.top, 48)
                }
            }.padding(.horizontal, 20).padding(.bottom, 28)
        }
        .customScroll().tint(.white).buttonStyle(.plain)
        .navigationTitle("Signal explorer").navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("signals.explorer")
        .plainBackButton()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { refresh += 1 } label: {
                    PlainBarIcon("arrow.clockwise", label: "Refresh")
                }
            }.plainChrome()
        }
        .onChange(of: key) { _, _ in picked = nil }
        .background {
            if snapshot?.query != key && failed != key && !hub.changingSource {
                VisibleTask(tab: tab, id: key) { await load(key) }
            }
        }
    }

    private func moveDay(_ delta: Int) {
        center = nil
        zoom = .day
        hub.select(hub.clock.shifted(hub.dashboard.day, by: delta))
    }

    private func load(_ key: Query) async {
        failed = nil
        guard let session = hub.source, key == query else { failed = key; return }
        do {
            let data = try await session.signalTimeline(on: key.day, clock: DayClock(key.zone),
                                                        zoom: key.zoom, focus: key.center)
            try await session.check()
            guard !Task.isCancelled, key == query else { return }
            let page = hub.dashboard.page
            func clip(_ start: Date, _ end: Date) -> DateInterval? {
                let a = max(data.start, start), b = min(data.end, end)
                return a < b ? DateInterval(start: a, end: b) : nil
            }
            let current = page?.key == hub.clock.key(key.day) ? page : nil
            snapshot = Snapshot(query: key, data: data,
                sleep: current?.nights.compactMap { clip($0.adjustedStart ?? $0.start, $0.end) } ?? [],
                training: current?.sessions.compactMap { clip($0.start, $0.end) } ?? [])
        } catch {
            if !Task.isCancelled && key == query { failed = key }
        }
    }
}

private extension StrapSignal {
    var name: String {
        switch self {
        case .pulse: "Heart rate"
        case .rr: "Beat intervals"
        case .motion: "Wrist movement"
        case .skin: "Skin temperature"
        case .breathing: "Respiratory rate"
        case .oxygen: "Blood oxygen"
        }
    }
    var tint: Color {
        switch self {
        case .pulse: Palette.coral
        case .rr, .skin: .white
        case .motion: Palette.blue
        case .oxygen, .breathing: Palette.sleep
        }
    }
    func unit(_ fahrenheit: Bool) -> String {
        switch self {
        case .pulse: "bpm"
        case .rr: "ms"
        case .motion: "g"
        case .skin: fahrenheit ? "°F" : "°C"
        case .breathing: "br/min"
        case .oxygen: "%"
        }
    }
    func value(_ raw: Double?, _ fahrenheit: Bool) -> String {
        guard let raw else { return "—" }
        let value = self == .skin && fahrenheit ? raw * 1.8 + 32 : raw
        let digits = self == .motion ? 3 : (self == .skin || self == .breathing ? 1 : 0)
        return value.formatted(.number.precision(.fractionLength(digits)))
    }
}

private extension SignalZoom {
    var spoken: String {
        switch self {
        case .day: "Full day"
        case .hour: "1 hour"
        case .quarter: "15 minutes"
        case .five: "5 minutes"
        }
    }

    var title: String {
        switch self {
        case .day: "Day"
        case .hour: "1 hr"
        case .quarter: "15 min"
        case .five: "5 min"
        }
    }
}

private struct SignalViewport: View {
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    let data: SignalTimeline
    let zone: TimeZone
    let focus: Date?
    @Binding var picked: Int?
    let fahrenheit: Bool
    let sleep, training: [DateInterval]
    let update: (SignalZoom, Date) -> Void
    private var index: Int { picked ?? focus.map { data.index(at: $0) } ?? data.latest }
    private var time: Date { data.date(at: index) }
    private func stamp(_ date: Date, precise: Bool = false) -> String {
        var style = Date.FormatStyle.dateTime.hour().minute()
        if precise { style = style.second() }
        style.timeZone = zone
        return date.formatted(style.showingTime(in: locale))
    }

    var body: some View {
        VStack(spacing: 16) {
            if data.zoom != .day, data.canGoBack || data.canGoForward {
                SignalPan(data: data, zone: zone) { update(data.zoom, $0) }
            }
            HStack {
                if data.canGoBack || data.canGoForward { arrow(-1) }
                Spacer()
                VStack(spacing: 3) {
                    Text(stamp(time, precise: data.zoom != .day))
                        .numeric(23, relativeTo: .title3)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text("\(zone.abbreviation(for: time) ?? zone.identifier) · \(data.zoom.resolution == 60 ? "1 min" : "\(data.zoom.resolution) sec") intervals")
                        .font(.caption).foregroundStyle(Palette.soft)
                }
                Spacer()
                if data.canGoBack || data.canGoForward { arrow(1) }
            }
            if data.tracks.isEmpty {
                TrendNotice(title: "No WHOOP readings", detail: "Try another time or check your sync.")
            } else {
                if !sleep.isEmpty || !training.isEmpty {
                    HStack(spacing: 18) {
                        if !sleep.isEmpty { key("Sleep", Palette.sleep) }
                        if !training.isEmpty { key("Workout", Palette.blue) }
                        Spacer()
                    }.font(.caption)
                }
                ForEach(data.tracks) { track in
                    row(track).sectionRule()
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Tap or drag to inspect a time. Pinch to change the range. Gaps have no usable readings.")
                    if data.tracks.contains(where: { $0.id == .motion }) {
                        Text("Movement uses strap acceleration or changes in gravity, capped at 1 g.")
                    }
                }.font(.footnote).foregroundStyle(Palette.soft).sectionRule()
            }
        }
    }

    private func key(_ label: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Rectangle().fill(color.opacity(0.18)).frame(width: 19, height: 11)
                .overlay(alignment: .top) { Rectangle().fill(color).frame(height: 2) }
                .accessibilityHidden(true)
            Text(label)
        }.foregroundStyle(Palette.soft)
    }

    private func arrow(_ delta: Int) -> some View {
        Button {
            let midpoint = data.start.addingTimeInterval(data.duration / 2)
            update(data.zoom, midpoint.addingTimeInterval(Double(delta) * data.duration))
        } label: {
            Image(systemName: delta < 0 ? "backward.end" : "forward.end").frame(width: 44, height: 44)
        }
        .accessibilityLabel(delta < 0 ? "Previous window" : "Next window")
        .disabled(delta < 0 ? !data.canGoBack : !data.canGoForward)
    }

    private func row(_ track: SignalTrack) -> some View {
        let signal = track.id
        let bin = track.samples[index]
        let value = signal.value(bin?.mean, fahrenheit), unit = signal.unit(fahrenheit)
        let number = { (value: Double) in signal.value(value, fahrenheit) }
        let detail: String
        if let bin, bin.count > 1 {
            if bin.values.isEmpty {
                detail = "Selected interval · \(number(bin.low))–\(number(bin.high)) \(unit) · \(bin.count) readings"
            } else {
                let prefix = bin.values.count > 8 ? "First 8 intervals" : "Beat intervals"
                detail = prefix + " · " + bin.values.prefix(8).map(number).joined(separator: " · ") + " ms"
            }
        } else {
            detail = bin == nil ? "No reading in the selected interval" : "Selected interval · 1 reading"
        }
        return VStack(alignment: .leading, spacing: 9) {
            FlexibleRow(spacing: 6) {
                Text(signal.name).font(.body.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(value).numeric(23, relativeTo: .title3).foregroundStyle(signal.tint)
                    Text(unit).captionLabel()
                }
            }
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let x = time.timeIntervalSince(data.start) / data.duration * width
                ZStack(alignment: .topLeading) {
                    SignalPath(revision: data.id, track: track, start: data.start, duration: data.duration,
                               sleep: sleep, training: training).equatable()
                    Rectangle().fill(.white.opacity(0.65)).frame(width: 1).offset(x: x)
                    if let bin {
                        Circle().fill(signal.tint).frame(width: 9, height: 9)
                            .overlay(Circle().stroke(.white, lineWidth: 1.5))
                            .position(x: x, y: track.y(bin.mean, height: proxy.size.height))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { point in scrub(point.x / width) }
                .simultaneousGesture(DragGesture(minimumDistance: 5).onChanged { move in
                    if abs(move.translation.width) > abs(move.translation.height) { scrub(move.location.x / width) }
                })
                .simultaneousGesture(MagnifyGesture().onEnded { gesture in
                    guard abs(gesture.magnification - 1) > 0.12 else { return }
                    let step = gesture.magnification > 1 ? 1 : -1
                    if let scale = SignalZoom(rawValue: data.zoom.rawValue + step) { update(scale, time) }
                })
            }
            .frame(height: data.tracks.count == 1 ? 208 : 98)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(signal.name) timeline")
            .accessibilityAdjustableAction { direction in
                picked = min(data.count - 1, max(0, index + (direction == .increment ? 1 : -1)))
            }
            .accessibilityValue(Text(verbatim: stamp(time, precise: true) + ", " + (bin == nil ? "no reading" : value + " " + unit)))
            .accessibilityIdentifier("signals.track.\(signal.rawValue)")
            HStack {
                Text(stamp(data.start))
                if type < .xxLarge {
                    Spacer()
                    Text(stamp(data.start.addingTimeInterval(data.duration / 2)))
                }
                Spacer()
                Text(stamp(data.end))
            }.font(.caption2).monospacedDigit().foregroundStyle(Palette.soft)
                .lineLimit(1).minimumScaleFactor(0.75).accessibilityHidden(true)
            FlexibleRow(spacing: 8) {
                Stat(title: "Range", value: "\(number(track.total.low))–\(number(track.total.high))")
                Stat(title: "Average", value: number(track.total.mean))
                Stat(title: "Readings", value: track.total.count.formatted())
            }.padding(.vertical, 3)
            Text(detail).font(.caption.monospacedDigit()).foregroundStyle(Palette.soft)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func scrub(_ position: CGFloat) {
        let next = data.index(at: data.start.addingTimeInterval(min(1, max(0, position)) * data.duration))
        if index != next { picked = next }
    }
}

/// Move the visible range along the civil day. A drag only previews its
/// destination. Releasing it causes exactly one new timeline request.
private struct SignalPan: View {
    let data: SignalTimeline
    let zone: TimeZone
    let move: (Date) -> Void
    @GestureState private var proposed: Double?

    var body: some View {
        let length = data.dayEnd.timeIntervalSince(data.dayStart)
        let fraction = data.duration / length
        let position = data.start.timeIntervalSince(data.dayStart) / length + fraction / 2
        let midpoint = min(1 - fraction / 2, max(fraction / 2, proposed ?? position))
        let preview = data.dayStart.addingTimeInterval(midpoint * length)
        GeometryReader { proxy in
            let w = max(1, proxy.size.width)
            let thumb = min(w, max(20, w * fraction))
            ZStack {
                Capsule().fill(Palette.raised).frame(height: 4)
                Capsule().fill(.white).frame(width: thumb, height: 5)
                    .position(x: min(w - thumb / 2, max(thumb / 2, midpoint * w)), y: proxy.size.height / 2)
                if proposed != nil {
                    Text(preview, format: .dateTime.hour().minute().second())
                        .environment(\.timeZone, zone)
                        .font(.caption2.monospacedDigit()).offset(y: -14)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($proposed) { event, value, _ in value = event.location.x / w }
                .onEnded { event in
                    let next = min(1 - fraction / 2, max(fraction / 2, event.location.x / w))
                    move(data.dayStart.addingTimeInterval(length * next))
                })
        }
        .frame(height: 44).padding(.vertical, -8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Move window through the day")
        .accessibilityValue(Text(preview, format: .dateTime.hour().minute()))
        .accessibilityAdjustableAction { direction in
            move(preview.addingTimeInterval((direction == .increment ? 1 : -1) * data.duration / 2))
        }
    }
}

private extension SignalTrack {
    func y(_ value: Double, height: CGFloat) -> CGFloat {
        let range = total.high - total.low
        return range == 0 ? height / 2 : 6 + (height - 12) * (total.high - value) / range
    }
}

private struct SignalPath: View, Equatable {
    let revision: UUID
    let track: SignalTrack
    let start: Date
    let duration: Double
    let sleep, training: [DateInterval]

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.revision == b.revision && a.track.id == b.track.id
    }

    var body: some View {
        Canvas { context, size in
            func x(_ date: Date) -> CGFloat { size.width * date.timeIntervalSince(start) / duration }
            for (intervals, tint) in [(sleep, Palette.sleep), (training, Palette.blue)] {
                for span in intervals {
                    let width = max(1, x(span.end) - x(span.start))
                    context.fill(Path(CGRect(x: x(span.start), y: 0, width: width, height: size.height)),
                                 with: .color(tint.opacity(0.11)))
                    context.fill(Path(CGRect(x: x(span.start), y: 0, width: width, height: 2)), with: .color(tint))
                }
            }
            var grid = Path()
            for i in 0...2 {
                let y = CGFloat(i) * size.height / 2
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(Palette.divider), lineWidth: 0.6)
            var path = Path()
            for group in track.segments {
                for (i, point) in group.enumerated() {
                    let p = CGPoint(x: x(point.at), y: track.y(point.value, height: size.height))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    if group.count == 1 {
                        context.fill(Path(ellipseIn: CGRect(x: p.x-2, y: p.y-2, width: 4, height: 4)),
                                     with: .color(track.id.tint))
                    }
                }
            }
            context.stroke(path, with: .color(track.id.tint), style: .init(lineWidth: 1.65, lineCap: .round, lineJoin: .round))
        }.accessibilityHidden(true)
    }
}
