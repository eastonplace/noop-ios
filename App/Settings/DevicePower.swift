import SwiftUI
import NOOPBluetooth
import NOOPLogic

struct DevicePower: View {
    let wrist: Wrist
    let lastReading: Date?
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        FreshBattery(wrist: wrist) { level, power in
            VStack(spacing: 20) {
                VStack(spacing: 6) {
                    DeviceDrawing(attached: power.pack != nil)
                        .frame(height: type.isAccessibilitySize ? 132 : 211)
                    Text(wrist.name).font(.title2.weight(.medium))
                    HStack(spacing: 6) {
                        if wrist.busy && wrist.status != .scanning {
                            ReadProgress(wrist.state, showsTitle: false, size: 16).accessibilityHidden(true)
                        }
                        Text(connection).font(.subheadline).foregroundStyle(Palette.soft)
                    }
                }
                .multilineTextAlignment(.center)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                if wrist.battery != nil || power.pack != nil || power.chargingAt != nil {
                    FlexibleRow(spacing: 24) {
                        gauge(level == nil && wrist.battery != nil ? "Last battery level" : "Strap",
                              level: level ?? wrist.battery, time: wrist.batteryAt,
                              charging: power.chargingAt != nil, stale: level == nil)
                            .accessibilityIdentifier("device.strapLevel")
                        if let pack = power.pack {
                            gauge("PowerPack", level: pack.level, time: pack.level == nil ? nil : pack.observedAt)
                                .accessibilityIdentifier("device.packLevel")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 8)
        }
    }

    private var connection: String {
        let state = wrist.status == .scanning ? "Disconnected" : wrist.state
        if let sync = wrist.syncAt { return state + " · Last sync " + stamp(sync) }
        if let lastReading { return state + " · Last reading " + stamp(lastReading) }
        return state
    }

    private func stamp(_ date: Date) -> String {
        let time = Date.FormatStyle.dateTime.hour().minute().showingTime(in: locale)
        return date.formatted(Calendar.current.isDateInToday(date) ? time : time.month().day())
    }

    private func gauge(_ name: String, level: Int?, time: Date?, charging: Bool = false, stale: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(name).font(.body.weight(.medium))
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(level.map(String.init) ?? "—").numeric(40, relativeTo: .largeTitle)
                if level != nil { Text("%").font(.title3).foregroundStyle(Palette.soft) }
                if charging {
                    Image(systemName: "bolt.fill").font(.body).accessibilityHidden(true)
                }
            }.foregroundStyle(stale ? Palette.soft : Palette.ink)
            Capsule().fill(NOOPInk.track).frame(height: 4)
                .overlay(alignment: .leading) {
                    if let level {
                        GeometryReader { proxy in
                            Capsule().fill(stale ? Palette.faint : level <= 15 ? Palette.orange : Palette.ink)
                                .frame(width: proxy.size.width * CGFloat(level) / 100)
                        }
                    }
                }
            Text(time.map { (charging ? "Charging · " : "Updated ") + stamp($0) }
                 ?? (charging ? "Charging" : "Awaiting reading"))
                .font(.footnote).foregroundStyle(Palette.soft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue([level.map { "\($0) percent" } ?? "Awaiting reading",
                             charging ? "Charging" : nil, time.map { "Updated " + stamp($0) }]
            .compactMap { $0 }.joined(separator: ", "))
    }
}

/// Both drawings share the same projection. Only the upper layer changes on attach.
private struct DeviceDrawing: View {
    let attached: Bool
    var body: some View {
        ZStack(alignment: .bottom) {
            Image("Strap").resizable().scaledToFit()
            if attached {
                Image("PowerPack").resizable().scaledToFit()
            }
        }
        .aspectRatio(attached ? 432.0 / 540 : 432.0 / 424, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
