import SwiftUI
import NOOPLogic

enum Palette {
    static let canvas = Color.black
    static let panel = Color(hex: 0x121214)
    static let raised = Color(hex: 0x212124)
    static let soft = Color(hex: 0xB1B5BB)
    static let faint = Color(hex: 0x888E96)
    static let ink = Color.white
    static let blue = Color(hex: 0x009EFE)
    static let sleep = Color(hex: 0x86ABC8)
    static let coral = Color(hex: 0xFF2342)
    static let orange = Color(hex: 0xEEA943)
    static let yellow = Color(hex: 0xFFDE0A)
    static let highRecovery = Color(hex: 0x20D54A)
    static let divider = Color.white.opacity(0.145)

    static func recovery(_ value: Double?) -> Color {
        switch RecoveryBand(value) {
        case .low: coral
        case .moderate: yellow
        case .high: highRecovery
        case nil: faint
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 255)/255, green: Double((hex >> 8) & 255)/255, blue: Double(hex & 255)/255)
    }
}

extension Measure {
    var tint: Color {
        switch self {
        case .recovery, .hrv, .steps, .mood: Palette.ink
        case .strain, .trainingLoad: Palette.blue
        case .respiratoryRate, .oxygen, .hydration: Palette.sleep
        case .sleep, .sleepMinutes, .efficiency, .deep, .rem, .sleepNeed, .sleepDebt: Palette.sleep
        case .heartRate, .restingHR: Palette.coral
        case .stress, .temperature, .energy, .weight, .caffeine: Palette.ink
        }
    }

    var headline: String {
        switch self {
        case .recovery: "Recovery"
        case .strain: "Strain"
        case .sleep: "Sleep"
        default: label
        }
    }

    func color(for value: Double?) -> Color { self == .recovery ? Palette.recovery(value) : tint }
}

extension View {
    /// All four tabs share a flat, full-bleed surface with one-pixel section rules.
    func sectionRule(_ padding: CGFloat = 14) -> some View {
        self.frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, padding)
            .overlay(alignment: .top) { Hairline() }
    }

    func canvas() -> some View {
        self.background(Palette.canvas.ignoresSafeArea())
            .toolbarBackground(.hidden, for: .navigationBar)
    }

    /// A grouped Form inside a sheet paints another gray background and
    /// rounded sections. Keep the native row and accessibility behaviors.
    func settingsRows() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Palette.canvas.ignoresSafeArea())
            .environment(\.defaultMinListRowHeight, 49)
            .toolbarBackground(Palette.canvas, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toggleStyle(SwitchToggleStyle(tint: Color(white: 0.55)))
    }

    func customScroll() -> some View {
        self.scrollIndicators(.hidden).scrollContentBackground(.hidden)
            .background(Palette.canvas.ignoresSafeArea())
    }

    func numeric(_ size: CGFloat = 29, relativeTo style: Font.TextStyle = .title2) -> some View {
        self.modifier(NumericFont(base: size, relativeTo: style))
    }

    func captionLabel() -> some View {
        self.font(.caption).foregroundStyle(Palette.soft)
    }
}

private struct NumericFont: ViewModifier {
    @ScaledMetric var size: CGFloat
    init(base: CGFloat, relativeTo style: Font.TextStyle) { _size = ScaledMetric(wrappedValue: base, relativeTo: style) }
    func body(content: Content) -> some View {
        content.font(.system(size: size)).monospacedDigit()
    }
}

struct Hairline: View {
    @Environment(\.displayScale) private var scale
    var body: some View {
        Rectangle().fill(Palette.divider).frame(height: 1 / max(scale, 1)).accessibilityHidden(true)
    }
}

struct PrimaryStyle: ButtonStyle {
    var compact = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? .subheadline.weight(.medium) : .body.weight(.medium))
            .padding(.horizontal, compact ? 16 : 20)
            .padding(.vertical, compact ? 9 : 14)
            .frame(maxWidth: compact ? nil : .infinity)
            .foregroundStyle(Palette.canvas)
            .background(Palette.ink, in: Capsule())
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}

struct StrapDrawing: View {
    let height: CGFloat
    var body: some View {
        Image("Strap").resizable().scaledToFit().frame(height: height)
            .frame(maxWidth: .infinity).accessibilityHidden(true)
    }
}

struct SurfaceTitle: View {
    let text: String
    var symbol: String?
    var color = Palette.soft
    var arrow = false
    init(_ text: String, symbol: String? = nil, color: Color = Palette.soft, arrow: Bool = false) {
        self.text = text; self.symbol = symbol; self.color = color; self.arrow = arrow
    }
    var body: some View {
        HStack(spacing: 7) {
            if let symbol {
                Image(systemName: symbol).foregroundStyle(color).font(.caption.weight(.medium))
                    .accessibilityHidden(true)
            }
            Text(text).font(.footnote.weight(.medium)).foregroundStyle(Color(white: 0.83))
            if arrow { Chev() }
        }
    }
}

struct Chev: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(Palette.faint)
            .accessibilityHidden(true)
    }
}

struct CloseButton: ToolbarContent {
    @Environment(\.dismiss) private var dismiss
    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button { dismiss() } label: {
                PlainBarIcon("xmark", label: "Close")
            }.accessibilityIdentifier("sheet.close")
        }.plainChrome()
    }
}

struct EmptyState: View {
    let title: String
    let detail: String
    let symbol: String
    var label: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Palette.ink)
            Text(title).font(.title3.weight(.medium))
            Text(detail).font(.subheadline).foregroundStyle(Palette.soft).fixedSize(horizontal: false, vertical: true)
            if let label, let action {
                Button(label, action: action).buttonStyle(PrimaryStyle(compact: true)).padding(.top, 4)
            }
        }.sectionRule(20)
    }
}

struct Reading: View {
    @Environment(Hub.self) private var hub
    let metric: Measure
    let value: Double?
    var size: CGFloat = 27
    var color = Color.primary
    var body: some View {
        let units = hub.units
        let unit = units.unit(metric)
        let amount = units.value(value, metric)
        let spoken = amount == "—" ? "Unavailable" : amount + (unit.isEmpty || unit == "%" ? "" : " ") + unit
        HStack(alignment: .firstTextBaseline, spacing: unit == "%" ? 1 : 4) {
            Text(verbatim: amount).numeric(size).foregroundStyle(color)
            if amount != "—" && !unit.isEmpty {
                Text(unit).font(.subheadline.weight(.medium)).foregroundStyle(Palette.soft)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.65)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }
}

struct Stat: View {
    let title: String
    let value: String
    var color = Color.primary
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(Palette.soft)
            Text(value).numeric(19, relativeTo: .headline).foregroundStyle(color)
        }.lineLimit(1).minimumScaleFactor(0.65).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: value == "—" ? "Unavailable" : value))
    }
}

struct FlexibleRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    var spacing: CGFloat = 12
    @ViewBuilder var content: Content
    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
                                              : AnyLayout(HStackLayout(spacing: spacing))
        layout { content }
    }
}


/// Only an outstanding read observes the selected tab. Cached charts need
/// neither a task nor an observation when the person switches tabs.
struct VisibleTask<ID: Equatable>: View {
    @Environment(Hub.self) private var hub
    let tab: SectionTab?
    let id: ID
    let action: @MainActor @Sendable () async -> Void

    var body: some View {
        if tab == nil || hub.tab == tab {
            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                .task(id: id) { await action() }
        }
    }
}

/// List rows retain their own system background inside a sheet, even
/// when the scroll background is hidden. Set the row surface explicitly.
struct SettingsList<Rows: View>: View {
    @ViewBuilder var rows: Rows
    var body: some View {
        List {
            rows.listRowBackground(Palette.canvas)
                .listRowSeparatorTint(Palette.divider)
                .listSectionSeparator(.hidden)
        }
            .settingsRows()
    }
}

struct SettingsHint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.footnote).foregroundStyle(Palette.soft).fixedSize(horizontal: false, vertical: true) }
}
