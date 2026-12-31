import SwiftUI
import NOOPLogic
import NOOPBluetooth

struct DayHeader: View {
    @Environment(Hub.self) private var hub
    let tab: SectionTab
    var body: some View {
        let day = hub.dashboard.day
        let date = day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        HStack(alignment: .center, spacing: 8) {
            Button {
                hub.panel = .calendar
            } label: {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        title
                        stamp(date).fixedSize()
                    }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 2) {
                        title
                        stamp(date)
                    }
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(tab.name), \(date)")
            .accessibilityValue(dateProgress)
            .accessibilityHint("Choose a day")
            .accessibilityAction(named: "Refresh") { Task { await hub.refresh() } }
            .accessibilityIdentifier("\(tab.rawValue).dateButton")
            .accessibilityAdjustableAction { direction in
                hub.select(hub.clock.shifted(day, by: direction == .increment ? 1 : -1))
            }
            Spacer(minLength: 0)
            if hub.preferences.value.showCoach {
                Button { hub.panel = .coach } label: {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(.body.weight(.medium))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Coach").accessibilityIdentifier("\(tab.rawValue).coach")
            }
            if tab == .trends {
                Button { hub.panel = .share } label: {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 17, weight: .regular))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Share trends").accessibilityIdentifier("trends.share")
            } else {
                BatteryStatus(tab: tab)
            }
            ProfileButton()
        }
        .padding(.top, 4)
        .foregroundStyle(.primary)
        .gesture(DragGesture(minimumDistance: 45).onEnded { gesture in
            let delta = gesture.translation
            if abs(delta.width) > abs(delta.height) * 2 {
                hub.select(hub.clock.shifted(day, by: delta.width > 0 ? -1 : 1))
            }
        })
        if !hub.dashboard.current {
            HStack {
                Button { hub.select(hub.clock.shifted(day, by: -1)) } label: {
                    Label("Previous day", systemImage: "chevron.left").labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
                Spacer()
                Button { hub.select(Date()) } label: {
                    Text("Back to today").font(.subheadline.weight(.medium))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                Spacer()
                Button { hub.select(hub.clock.shifted(day, by: 1)) } label: {
                    Label("Next day", systemImage: "chevron.right").labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
            }.sectionRule(4)
        }
    }

    private var title: some View {
        Text(tab.name).font(.title.weight(.medium)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
    }

    private var showsDateProgress: Bool {
        tab == .trends || (!hub.wrist.paired && hub.wrist.battery == nil)
    }

    private var dateProgress: String {
        guard showsDateProgress else { return "" }
        if let sync = hub.manualSync { return sync.progress }
        return hub.refreshing ? "Refreshing readings" : ""
    }

    private func stamp(_ date: String) -> some View {
        HStack(spacing: 4) {
            Text(date).font(.caption.weight(.medium))
            let arrow = Image(systemName: "chevron.down").font(.caption2.weight(.medium))
            if showsDateProgress {
                SyncIndicator(active: hub.tab == tab && hub.panel == nil && !hub.training.isPresented &&
                              (hub.refreshing || hub.manualSync != nil), size: 12) {
                    arrow.frame(width: 14)
                }
            } else {
                arrow
            }
        }.foregroundStyle(hub.dashboard.current ? Palette.soft : Palette.ink)
    }
}

private struct ProfileButton: View {
    @Environment(Hub.self) private var hub
    var body: some View {
        Button { hub.panel = .settings } label: {
            Portrait(diameter: 29)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Profile and settings").accessibilityIdentifier("app.settings")
    }
}

struct Portrait: View {
    @Environment(Hub.self) private var hub
    let diameter: CGFloat
    var body: some View {
        ZStack {
            if let image = hub.preferences.portrait {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let initial = hub.preferences.value.title.first(where: { !$0.isWhitespace }) {
                Text(String(initial).uppercased()).font(.system(size: diameter * 0.46, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.6)
            } else {
                Image("NOOPMark").resizable().scaledToFit().frame(width: diameter * 0.72)
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(.circle)
        .overlay(Circle().strokeBorder(Palette.faint, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// A cached level is useful only while its reading is current. Both the
/// header and the device page should lose the live label at the same time.
struct FreshBattery<Content: View>: View {
    let wrist: Wrist
    @ViewBuilder var content: (Int?, StrapPower) -> Content

    var body: some View {
        let power = wrist.power
        let deadlines = [
            wrist.batteryAt?.addingTimeInterval(BandBattery.lifetime),
            power.chargingAt?.addingTimeInterval(StrapPower.lifetime),
            power.pack?.observedAt.addingTimeInterval(StrapPower.lifetime)
        ].compactMap { $0 }.sorted()
        // One redraw at each expiry. No recurring timer or radio read.
        TimelineView(.explicit([Date.distantPast] + deadlines)) { context in
            let now = max(context.date, Date())
            content(wrist.bandLevel(at: now), power.fresh(at: now))
        }
    }
}

struct StrapGauge: View {
    let level: Int
    let charging: Bool
    var body: some View {
        ChargeLevel(level: level)
            .frame(width: 23, height: 11)
            .overlay {
                if charging {
                    Canvas { context, _ in
                        var bolt = Path()
                        bolt.move(to: .init(x: 13, y: 1))
                        bolt.addLine(to: .init(x: 6, y: 9))
                        bolt.addLine(to: .init(x: 10, y: 9))
                        bolt.addLine(to: .init(x: 8, y: 16))
                        bolt.addLine(to: .init(x: 15, y: 7))
                        bolt.addLine(to: .init(x: 11, y: 7))
                        bolt.closeSubpath()
                        context.stroke(bolt, with: .color(Palette.canvas), style: .init(lineWidth: 2, lineJoin: .round))
                        context.fill(bolt, with: .color(Palette.ink))
                    }.frame(width: 23, height: 17)
                }
            }
            .accessibilityHidden(true)
    }
}

private struct BatteryStatus: View {
    @Environment(Hub.self) private var hub
    let tab: SectionTab
    var body: some View {
        FreshBattery(wrist: hub.wrist) { level, power in
            status(hub.wrist, value: level, charging: power.chargingAt != nil)
        }
    }

    private func status(_ wrist: Wrist, value: Int?, charging: Bool) -> some View {
        let available = wrist.connected
        let working = (wrist.busy || hub.manualSync != nil || hub.refreshing) &&
            hub.tab == tab && hub.panel == nil && !hub.training.isPresented
        return Button { hub.panel = .device } label: {
            HStack(spacing: 5) {
                if value != nil || wrist.paired {
                    SyncIndicator(active: working) {
                        if let value {
                            StrapGauge(level: value, charging: charging)
                                .foregroundStyle(available ? (value <= 15 ? Palette.orange : Palette.ink) : Palette.soft)
                        } else {
                            Circle().fill(available ? Palette.soft : Palette.orange).frame(width: 6, height: 6)
                        }
                    }.frame(width: 23, height: 18)
                }
                if let value {
                    Text("\(value)%").font(.caption.weight(.medium)).monospacedDigit()
                } else {
                    Text(wrist.paired ? "WHOOP" : "Pair").font(.caption.weight(.medium))
                        .foregroundStyle(available ? Palette.ink : Palette.soft)
                }
                if !available && wrist.paired && value != nil {
                    Circle().fill(Palette.orange).frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 6).frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityLabel("WHOOP, \(wrist.state)" + (value.map { ", battery \($0) percent" } ?? "") + (charging ? ", charging" : ""))
        .accessibilityValue(hub.manualSync?.progress ?? (hub.refreshing ? "Refreshing readings" : ""))
        .accessibilityHint("Opens device and sync details")
        .accessibilityIdentifier("app.battery")
    }
}

struct DateSelector: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()
    var body: some View {
        VStack(spacing: 16) {
            DatePicker("Day", selection: $date, in: ...Date(), displayedComponents: .date)
                .labelsHidden().datePickerStyle(.graphical)
            HStack {
                Button { hub.select(Date()); dismiss() } label: {
                    Text("Today").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("today.calendar.todayButton")
                Spacer()
                Button("Show day") { hub.select(date); dismiss() }.buttonStyle(PrimaryStyle(compact: true))
            }
        }
        .padding(.horizontal, 20)
        .navigationTitle("Choose a day").navigationBarTitleDisplayMode(.inline)
        .toolbar { CloseButton() }
        .onAppear { date = hub.dashboard.day }
    }
}
