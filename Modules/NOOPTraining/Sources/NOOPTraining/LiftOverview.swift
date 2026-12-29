#if os(iOS)
import SwiftUI
import NOOPLogic

/// Primary muscle groups from completed sets. The figure is a schematic of
/// the exercise log. No recruitment percentages or inferred secondary work.
struct LiftOverview: View {
    let sets: [TrainingSet]
    @Environment(\.dynamicTypeSize) private var type
    @State private var focus: LiftBreakdown.Group?
    @State private var expanded = false

    var body: some View {
        let data = LiftBreakdown(sets)
        if data.total > 0 {
            TrainingSection {
                HStack(alignment: .firstTextBaseline) {
                    Text("Working sets").font(.headline.weight(.medium)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text("\(data.total) total").font(.subheadline.monospacedDigit()).foregroundStyle(Ink.secondary)
                }
                let layout = type >= .xxLarge || data.groups == [.other]
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                    : AnyLayout(HStackLayout(spacing: 20))
                layout {
                    if data.groups != [.other] {
                        MuscleFigure(groups: Set(data.groups), focus: focus)
                            .frame(maxWidth: type >= .xxLarge ? .infinity : 184)
                            .frame(height: 202)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(data.groups.prefix(expanded ? data.groups.count : 4), id: \.self) { group in
                            let count = data.sets[group] ?? 0
                            let highlight = group == focus
                            Button { focus = highlight ? nil : group } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack {
                                        Text(group.rawValue)
                                        Spacer(minLength: 6)
                                        Text(count.formatted()).monospacedDigit()
                                    }.font(.subheadline)
                                    GeometryReader { box in
                                        Rectangle().fill(NOOPInk.track)
                                        Rectangle().fill(highlight ? Color.white : Ink.secondary)
                                            .frame(width: box.size.width * CGFloat(count) / CGFloat(max(1, data.total)))
                                    }.frame(height: 3).accessibilityHidden(true)
                                }.frame(minHeight: 46)
                                    .foregroundStyle(focus == nil || highlight ? .white : Ink.secondary)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(group.rawValue), \(count) working sets")
                            .accessibilityAddTraits(highlight ? .isSelected : [])
                            .accessibilityIdentifier("workout.muscle." + group.rawValue)
                        }
                        if data.groups.count > 4 {
                            Button(expanded ? "Fewer groups" : "All \(data.groups.count) groups") {
                                focus = nil
                                expanded.toggle()
                            }.font(.footnote).frame(minHeight: 44)
                        }
                    }.frame(maxWidth: .infinity)
                }
                if let focus, let names = data.exercises[focus] {
                    Text(names.joined(separator: " · ")).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("workout.muscle.exercises")
                } else {
                    Text("One primary group per set. Warm-ups excluded.")
                        .font(.footnote).foregroundStyle(Ink.secondary)
                }
            }
        }
    }
}

/// Original bilateral vector drawing. Each path is the right half of one
/// muscle or a neutral joint. SwiftUI parses the fixed geometry only once.
private struct MuscleFigure: View {
    typealias Group = LiftBreakdown.Group
    let groups: Set<Group>
    var focus: Group?

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 216, size.height / 248)
            context.translateBy(x: size.width / 2, y: size.height / 2 - 124 * scale)
            context.scaleBy(x: scale, y: scale)
            for (offset, shapes) in [(-55.0, Self.front), (55.0, Self.back)] {
                for side in [-1.0, 1.0] {
                    var half = context
                    half.translateBy(x: offset, y: 0)
                    half.scaleBy(x: side, y: 1)
                    for piece in Self.shared + shapes {
                        let active = piece.group.map { groups.contains($0) } == true
                        let tint: Color = active && (focus == nil || piece.group == focus) ? .white :
                            active ? NOOPInk.comparison : Color(white: piece.group == nil ? 0.18 : 0.26)
                        half.fill(piece.path, with: .color(tint))
                    }
                }
            }
        }
    }

    private struct Piece {
        let group: Group?
        let path: Path
        init(_ group: Group?, _ data: String) {
            self.group = group
            self.path = Path(data) ?? Path()
        }
    }

    private static let shared: [Piece] = [
        Piece(nil, "0 2 m 10 2 12 7 11 16 c 15 13 12 23 10 22 c 9 27 3 32 0 32 c h"),
        Piece(nil, "0 33 m 3 33 6 30 7 29 c 7 35 l 4 38 3 40 0 42 c h"),
        Piece(.shoulders, "21 41 m 29 39 37 44 37 62 c 31 57 25 56 23 50 c 20 44 l h"),
        Piece(nil, "45 109 m 49 106 l 52 112 53 120 51 125 c 49 127 l 49 119 l 48 126 l 45 128 l 45 118 l 43 122 l 42 120 l 43 114 l h"),
        Piece(nil, "11 228 m 19 227 l 19 231 l 23 237 30 239 29 244 c 26 246 14 245 11 242 c 9 239 10 234 11 228 c h")
    ]
    private static let front: [Piece] = [
        Piece(nil, "6 39 m 8 36 l 21 41 l 18 43 l h"),
        Piece(.chest, "1 44 m 5 40 15 43 19 45 c 22 50 l 26 53 26 57 22 61 c 18 65 9 65 2 61 c 0.6 58 0.6 49 1 44 c h"),
        Piece(.biceps, "27 55 m 34 59 39 62 38 77 c 32 75 25 67 27 55 c h"),
        Piece(.triceps, "26 62 m 26 69 34 74 34 81 c 29 78 25 72 26 62 c h"),
        Piece(.forearms, "35 77 m 38 79 l 40 73 l 46 81 47 99 49 105 c 47 107 l 43 98 38 90 35 77 c h"),
        Piece(.forearms, "33 79 m 38 89 39 96 46 108 c 44 109 l 38 101 31 90 33 79 c h"),
        Piece(.back, "24 62 m 25 70 20 74 19 77 c 10 66 l 17 66 21 65 24 62 c h"),
        Piece(.core, "10 69 m 24 80 l 19 89 l 22 99 l 15 105 11 106 9 111 c 11 95 11 82 10 69 c h"),
        Piece(.core, "1 64 m 9 66 l 9 75 l 1 73 l h"),
        Piece(.core, "1 75 m 9 77 l 9 85 l 1 84 l h"),
        Piece(.core, "1 86 m 9 87 l 9 96 l 1 95 l h"),
        Piece(.core, "1 97 m 9 98 l 7 112 4 114 1 117 c h"),
        Piece(nil, "1 119 m 12 107 l 16 106 l 5 124 l 1 128 l h"),
        Piece(.quads, "22 101 m 28 113 26 148 20 162 c 19 150 23 130 16 117 c 18 108 l h"),
        Piece(.quads, "15 111 m 22 123 18 151 15 165 c 12 154 9 128 10 122 c h"),
        Piece(.quads, "8 123 m 8 143 14 151 12 165 c 6 162 1 150 2 131 c h"),
        Piece(nil, "9 165 m 13 168 18 167 20 164 c 20 178 8 182 9 165 c h"),
        Piece(.calves, "20 173 m 26 188 20 205 18 226 c 16 207 14 187 20 173 c h"),
        Piece(nil, "9 174 m 13 184 17 205 16 226 c 11 227 l 11 214 4 189 9 174 c h")
    ]
    private static let back: [Piece] = [
        Piece(.back, "1 43 m 8 36 l 21 40 l 14 43 9 53 7 60 c 1 70 l h"),
        Piece(.back, "10 57 m 16 42 19 42 22 51 c 24 56 l 19 62 l h"),
        Piece(.back, "9 60 m 19 66 22 58 25 58 c 25 75 14 81 7 95 c 5 78 5 68 9 60 c h"),
        Piece(.back, "1 73 m 5 68 l 5 97 l 1 102 l h"),
        Piece(.core, "20 78 m 19 94 23 98 22 105 c 16 101 10 99 7 100 c 12 88 l h"),
        Piece(.triceps, "26 56 m 38 60 40 65 37 77 c 35 72 l 32 79 l 26 67 l h"),
        Piece(.forearms, "39 75 m 46 79 47 96 49 105 c 44 107 l 41 103 34 85 34 81 c h"),
        Piece(nil, "1 105 m 8 101 l 14 103 l 1 114 l h"),
        Piece(.glutes, "1 116 m 13 107 14 101 22 107 c 28 114 24 124 20 126 c 8 129 4 126 1 124 c h"),
        Piece(.hamstrings, "2 126 m 8 129 l 12 130 l 9 139 9 158 9 167 c 6 159 1 142 2 126 c h"),
        Piece(.hamstrings, "13 130 m 24 126 l 26 136 21 154 20 166 c 15 153 11 144 13 130 c h"),
        Piece(.hamstrings, "11 145 m 17 155 16 162 18 166 c 11 165 l h"),
        Piece(nil, "10 168 m 19 168 l 17 174 l 10 174 l h"),
        Piece(.calves, "10 175 m 14 174 l 14 193 15 196 9 205 c 4 194 7 182 10 175 c h"),
        Piece(.calves, "16 175 m 19 173 l 27 190 20 198 17 202 c 15 194 l h"),
        Piece(nil, "10 206 m 15 197 l 20 204 l 17 226 l 11 226 l h")
    ]
}
#endif
