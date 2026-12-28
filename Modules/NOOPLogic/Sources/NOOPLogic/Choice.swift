#if os(iOS)
import SwiftUI

private struct ChooseAction: EnvironmentKey {
    typealias Handler = @MainActor (@escaping @MainActor () -> Void) -> Void
    static let defaultValue: Handler? = nil
}

private extension EnvironmentValues {
    var chooseAction: ChooseAction.Handler? {
        get { self[ChooseAction.self] }
        set { self[ChooseAction.self] = newValue }
    }
}

/// An action can start another presentation (a workout, confirmation, or editor).
/// Wait for dismissal instead of racing the next controller against this one.
public struct NOOPMenu<Options: View, Label: View>: View {
    private let title: String
    private let options: () -> Options
    private let label: () -> Label
    @Environment(\.isEnabled) private var enabled
    @State private var showing = false
    @State private var pending: (@MainActor () -> Void)?

    public init(_ title: String, @ViewBuilder content: @escaping () -> Options,
                @ViewBuilder label: @escaping () -> Label) {
        self.title = title
        self.options = content
        self.label = label
    }

    public var body: some View {
        Button { showing = true } label: { label() }
            .buttonStyle(.plain)
            .sheet(isPresented: $showing, onDismiss: {
                let action = pending
                pending = nil
                if enabled { action?() }
            }) {
                OptionsSheet(title: title, options: options)
                    .environment(\.chooseAction) { action in
                        guard showing, pending == nil, enabled else { return }
                        pending = action
                        showing = false
                    }
            }
            .onChange(of: enabled) { _, next in
                if !next { pending = nil; showing = false }
            }
    }
}

private struct OptionsSheet<Options: View>: View {
    let title: String
    @ViewBuilder let options: () -> Options
    @Environment(\.dismiss) private var dismiss
    @State private var height: CGFloat = 300
    private let background = Color(white: 0.045)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    Text(title).font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Close options")
                    .padding(.trailing, -10)
                }
                .padding(.vertical, 10)
                Divider()
                options()
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20).padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityAction(.escape) { dismiss() }
        .preferredColorScheme(.dark).foregroundStyle(.white).tint(.white)
        .presentationBackground(background)
        .presentationCornerRadius(22)
        .presentationDragIndicator(.hidden)
        .presentationDetents([.height(height)])
    }
}

public struct NOOPOption: View {
    @Environment(\.chooseAction) private var choose
    @Environment(\.isEnabled) private var enabled
    private let title: String
    private let detail: String?
    private let selected: Bool
    private let role: ButtonRole?
    private let action: @MainActor () -> Void

    public init(_ title: String, detail: String? = nil, selected: Bool = false,
                role: ButtonRole? = nil, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.detail = detail
        self.selected = selected
        self.role = role
        self.action = action
    }

    public var body: some View {
        Button(role: role) {
            if let choose { choose(action) } else { action() }
        } label: {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(selected ? .medium : .regular))
                        .foregroundStyle(role == .destructive ? Color.red : .white)
                    if let detail, !detail.isEmpty {
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark").font(.subheadline.weight(.medium)).accessibilityHidden(true)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 10).frame(minHeight: 51)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

public struct NOOPChoice<Value: Hashable>: View {
    private let title: String
    @Binding private var selection: Value
    private let options: [Value]
    private let name: (Value) -> String
    @Environment(\.dynamicTypeSize) private var type

    public init(_ title: String, selection: Binding<Value>, options: [Value],
                name: @escaping (Value) -> String) {
        self.title = title
        _selection = selection
        self.options = options
        self.name = name
    }

    public var body: some View {
        NOOPMenu(title) {
            ForEach(options, id: \.self) { value in
                NOOPOption(name(value), selected: value == selection) {
                    if selection != value { selection = value }
                }
            }
        } label: {
            HStack(spacing: 8) {
                let layout = type.isAccessibilitySize ?
                    AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) :
                    AnyLayout(HStackLayout(spacing: 8))
                layout {
                    Text(title).foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(name(selection)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Image(systemName: "chevron.down").font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading).frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityValue(name(selection))
        .disabled(options.isEmpty)
    }
}
#endif
