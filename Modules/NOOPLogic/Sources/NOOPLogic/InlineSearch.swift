#if os(iOS)
import SwiftUI

/// One solid row across training lists and settings. Clearing keeps the
/// keyboard in place so another search can start immediately.
private struct InlineSearch: View {
    @Binding var query: String
    let prompt: String
    let id: String
    @Environment(\.dynamicTypeSize) private var type
    @FocusState private var searching: Bool

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color(white: 0.68))
                .frame(width: 32).padding(.trailing, 12).frame(minHeight: 44)
                .contentShape(.rect).onTapGesture { searching = true }.accessibilityHidden(true)
            TextField(prompt, text: $query, prompt: Text(type >= .xLarge ? "Search" : prompt).foregroundColor(Color(white: 0.68)))
                .textFieldStyle(.plain).focused($searching)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search).onSubmit { searching = false }
                .accessibilityLabel(prompt).accessibilityIdentifier(id)
                .frame(minHeight: 48)
            if !query.isEmpty {
                Button { query = ""; searching = true } label: {
                    Image(systemName: "xmark").font(.subheadline)
                        .frame(width: 44, height: 44).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityLabel("Clear search")
                    .accessibilityIdentifier(id + ".clear")
            }
        }
        .frame(minHeight: 54).padding(.horizontal, 16)
        .background(Color.black).overlay(alignment: .bottom) { Divider() }
    }
}

public extension View {
    func inlineSearch(_ prompt: String, text: Binding<String>, id: String) -> some View {
        scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .top, spacing: 0) { InlineSearch(query: text, prompt: prompt, id: id) }
    }
}
#endif
