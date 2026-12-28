import ActivityKit
import AppIntents
import NOOPLogic
import SwiftUI
import WidgetKit

@main
struct NOOPWidgets: WidgetBundle {
    var body: some Widget {
        SessionWidget()
        TodayWidget()
        StrainWidget()
        StressWidget()
        CoachWidget()
        HeartWidget()
    }
}

private struct SessionWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionAttributes.self) { context in
            let snapshot = ActivitySnapshot(context)
            ActivityFace(context: snapshot)
                .activityBackgroundTint(Tint.base)
                .activitySystemActionForegroundColor(Tint.ink)
                .widgetURL(snapshot.route)
        } dynamicIsland: { context in
            let snapshot = ActivitySnapshot(context)
            let face = ActivityFace(context: snapshot)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        ActivityMark(context: snapshot, size: 20)
                        Text(snapshot.title).lineLimit(1).privacySensitive()
                    }.font(.subheadline.weight(.medium)).foregroundStyle(Tint.ink)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if snapshot.isTraining { face.clock(large: false) }
                    else if snapshot.kind == .sync && !snapshot.isStale { face.clock(large: false) }
                    else { face.islandTrailing }
                }
                DynamicIslandExpandedRegion(.bottom) { face.islandBottom }
            } compactLeading: {
                ActivityMark(context: snapshot, size: 20, compact: true)
            } compactTrailing: {
                face.islandTrailing
            } minimal: {
                ActivityMark(context: snapshot, size: 19, compact: true, minimal: true)
            }
            .widgetURL(snapshot.route)
            .keylineTint(snapshot.symbolColor)
        }
    }
}

private extension ActivitySnapshot {
    init(_ context: ActivityViewContext<SessionAttributes>) {
        self.init(id: context.attributes.sessionID, kind: context.attributes.kind,
                  state: context.state, isStale: context.isStale)
    }
}

private struct Entry: TimelineEntry {
    let date: Date
    let glance: Glance?
    var state = GlanceState.normal
}

private struct Provider: TimelineProvider {
    let kind: GlanceKind

    func placeholder(in context: Context) -> Entry { Entry(date: Date(), glance: nil, state: .preview) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : current(at: Date()))
    }

    private func current(at now: Date) -> Entry {
        let value = Glance.read(at: now)
        // This is a routing hint only. WidgetCache independently verifies every read.
        if value == nil, let url = Glance.destination,
           !FileManager.default.fileExists(atPath: WidgetCache(url: url).permission.path) {
            return Entry(date: now, glance: nil, state: .setup)
        }
        return Entry(date: now, glance: value)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        if context.isPreview {
            completion(Timeline(entries: [placeholder(in: context)], policy: .never))
            return
        }
        let now = Date()
        let day = DayClock()
        let midnight = day.shifted(day.start(of: now), by: 1)
        let entry = current(at: now)
        let value = entry.glance
        // Expire readings even if WidgetKit delays the next provider invocation.
        var dates: Set<Date> = [now]
        let pulse = kind == .pulse || (kind == .today && context.family == .systemLarge)
        if pulse, let expiry = value?.pulse(at: now)?.at.addingTimeInterval(901), expiry > now, expiry < midnight {
            dates.insert(expiry)
        }
        if kind == .today, value?.bandLevel(at: now) != nil,
           let expiry = value?.batteryAt?.addingTimeInterval(BandBattery.lifetime), expiry < midnight {
            dates.insert(expiry)
        }
        if kind == .coach, let expiry = value?.advice(at: now)?.expiresAt, expiry < midnight {
            dates.insert(expiry)
        }
        var entries = dates.sorted().map { Entry(date: $0, glance: value, state: entry.state) }
        entries.append(Entry(date: midnight, glance: nil, state: entry.state))
        // App writes request fresh timelines. Avoid frequent polling when the band is quiet.
        let interval: TimeInterval = pulse && value?.pulse(at: now) != nil ? 1_800 : 3_600
        completion(Timeline(entries: entries, policy: .after(min(midnight, now.addingTimeInterval(interval)))))
    }
}

private struct WidgetSurface: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    let kind: GlanceKind
    let entry: Entry

    var body: some View {
        GlanceFace(kind: kind, family: family, data: entry.glance, date: entry.date,
                   standBy: family == .systemSmall && !showsBackground && mode != .accented, state: entry.state)
            .privacySensitive()
            .widgetURL(kind.url(for: entry.glance, family: family, state: entry.state, date: entry.date))
            .containerBackground(Tint.base, for: .widget)
    }
}

private struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        glanceWidget(.today, "Today", "Recovery, strain and sleep together. Tap a dial for details.",
                     [.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryInline, .accessoryRectangular])
    }
}

private struct StrainWidget: Widget {
    var body: some WidgetConfiguration {
        glanceWidget(.strain, "Strain", "Today’s strain on your Lock Screen.", [.accessoryCircular])
    }
}

private struct StressWidget: Widget {
    var body: some WidgetConfiguration {
        glanceWidget(.stress, "Stress", "Today’s stress estimate alongside the last two weeks.")
    }
}

private struct CoachWidget: Widget {
    var body: some WidgetConfiguration {
        glanceWidget(.coach, "Coach", "Your daily brief and training target. Tap to open Coach.")
    }
}

private struct HeartWidget: Widget {
    var body: some WidgetConfiguration {
        glanceWidget(.pulse, "Heart rate", "A snapshot of the last hour with the time of your latest reading.")
    }
}

@MainActor private func glanceWidget(_ kind: GlanceKind, _ title: LocalizedStringKey, _ blurb: LocalizedStringKey,
                                    _ families: [WidgetFamily] = [.systemSmall, .systemMedium]) -> some WidgetConfiguration {
    StaticConfiguration(kind: kind.rawValue, provider: Provider(kind: kind)) { entry in
        WidgetSurface(kind: kind, entry: entry)
    }
    .configurationDisplayName(title)
    .description(blurb)
    .supportedFamilies(families)
}
