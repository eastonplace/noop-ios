#if os(iOS)
import SwiftUI

/// A drawing identifies an activity. Anatomical demonstrations belong to
/// individual exercises in Lift, never to a whole plan, routine or sport.
public struct SportArtwork: View {
    private let artwork: ActivityArtwork
    private let dimension: CGFloat

    public init(sport: String, dimension: CGFloat, routine: String? = nil) {
        artwork = ActivityArtwork(sport: sport, routine: routine)
        self.dimension = dimension
    }

    /// ActivityKit sometimes has only a custom title. Prefer the recorded
    /// sport when it is present, then use a neutral mark if neither is known.
    public init(workoutTitle: String, detail: String, dimension: CGFloat) {
        let recorded = ActivityArtwork(sport: detail)
        artwork = recorded == .other ? ActivityArtwork(sport: workoutTitle) : recorded
        self.dimension = dimension
    }

    public var body: some View {
        Image(artwork.asset, bundle: .module)
            .renderingMode(.original).resizable().scaledToFit()
            .frame(width: dimension, height: dimension)
            .accessibilityHidden(true)
    }
}
#endif

/// Keep a neutral illustration for custom workouts. A plan's display name
/// can refine a strength symbol but never change how the workout is logged.
enum ActivityArtwork: String, CaseIterable {
    case run, walk, treadmill, cycle, climb, hike, row, swim, ski, board
    case lift, bench, bell, rack, interval, elliptical, mat, glove, ball
    case football, baseball, court, paddle, volley, golf, dance, bowling, other
    case plate, bar, pool, spin, erg, lotus, reformer, belt, shuttle, pingpong, pickle, squash, racquet, beltWalk

    var asset: String { "Activity-" + rawValue }

    init(sport: String, routine: String? = nil) {
        let standard = Self.catalog[sport] ?? Self.imported(sport)
        guard let routine, [.lift, .bar, .plate].contains(standard) else {
            self = standard
            return
        }
        let words = Set(routine.lowercased().split { !$0.isLetter })
        if !words.isDisjoint(with: ["upper", "chest", "bench", "push"]) { self = .bench }
        else if !words.isDisjoint(with: ["lower", "legs", "leg", "squat"]) { self = .rack }
        else if !words.isDisjoint(with: ["kettlebell", "full", "conditioning"]) { self = .bell }
        else { self = standard }
    }

    // Exact names cover live sessions, the activity picker and plans. Only
    // unfamiliar imported spellings need normalization.
    private static let catalog: [String: Self] = [
        "Running": .run, "Walking": .walk, "Treadmill run": .treadmill, "Treadmill walk": .beltWalk,
        "Cycling": .cycle, "Indoor cycle": .spin, "Climbing": .climb, "Hiking": .hike,
        "Rowing": .row, "Row machine": .erg, "Pool swim": .pool, "Open-water swim": .swim,
        "Skiing": .ski, "Snowboarding": .board, "Strength": .lift, "Lift": .lift,
        "Bodybuilding": .plate, "Weightlifting": .bar, "HIIT": .interval, "Intervals": .interval,
        "Elliptical": .elliptical, "Yoga": .lotus, "Pilates": .reformer, "Stretching": .mat,
        "Boxing": .glove, "Martial arts": .belt, "Basketball": .ball, "Soccer": .football,
        "Baseball": .baseball, "Badminton": .shuttle, "Tennis": .court, "Squash": .squash,
        "Racquetball": .racquet, "Padel": .paddle, "Pickleball": .pickle, "Table tennis": .pingpong,
        "Volleyball": .volley, "Golf": .golf, "Dancing": .dance, "Bowling": .bowling, "Other": .other,
    ]

    private static func key(_ name: String) -> String {
        name.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    }

    private static let aliases: [String: Self] = {
        var result = Dictionary(uniqueKeysWithValues: catalog.map { (key($0.key), $0.value) })
        for (drawing, names) in [
            (Self.lift, ["strengthtraining", "traditionalstrengthtraining", "functionalstrengthtraining", "weighttraining"]),
            (.run, ["run", "outdoorrun", "outdoorrunning", "trailrun", "trailrunning"]), (.walk, ["walk"]), (.hike, ["hike"]),
            (.cycle, ["ride", "biking", "mountainbiking"]), (.spin, ["indoorcycling", "spinning"]),
            (.swim, ["swimming", "openwaterswimming"]), (.pool, ["poolswimming"]),
            (.interval, ["highintensityintervaltraining"]), (.ski, ["downhillskiing", "crosscountryskiing"]),
            (.dance, ["dance"]), (.mat, ["flexibility"])
        ] {
            for name in names { result[name] = drawing }
        }
        return result
    }()

    private static func imported(_ name: String) -> Self {
        guard !name.isEmpty, name.utf8.prefix(65).count <= 64 else { return .other }
        return aliases[key(name)] ?? .other
    }
}
