#if os(iOS)
import SwiftUI

/// A compact, single-selection control for a few named choices on black.
public struct ChoiceRow<Value: Hashable>: View {
    private let label: String
    private let options: [Value]
    @Binding private var selection: Value
    private let title: (Value) -> String
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.isEnabled) private var enabled
    @Environment(\.displayScale) private var scale

    public init(_ label: String, options: [Value], selection: Binding<Value>, title: @escaping (Value) -> String) {
        self.label = label
        self.options = options
        self._selection = selection
        self.title = title
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            if !type.isAccessibilitySize {
                HStack(spacing: 8) { choices(stacked: false) }
            }
            VStack(alignment: .leading, spacing: 4) { choices(stacked: true) }
        }
        .opacity(enabled ? 1 : 0.5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: label))
    }

    private func choices(stacked: Bool) -> some View {
        ForEach(options, id: \.self) { option in
            let selected = option == selection
            Button { selection = option } label: {
                Text(verbatim: title(option))
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(stacked ? .leading : .center)
                    .fixedSize(horizontal: !stacked, vertical: true)
                    .foregroundStyle(Color(white: selected ? 1 : 0.69))
                    .padding(.vertical, 6)
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, alignment: stacked ? .leading : .center)
                    .overlay(alignment: .bottom) {
                        Color(white: selected ? 1 : 0.22).frame(height: selected ? 1.5 : 1 / scale)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}
#endif
