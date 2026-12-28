import Testing
@testable import NOOPLogic
@testable import NOOPTraining

@Test func everyCatalogSportHasMatchingArtwork() {
    let specific = Sports.all.filter { $0 != "Other" }.map { ActivityArtwork(sport: $0) }
    #expect(!specific.contains(.other))
    #expect(Set(specific).count == specific.count)
    #expect(Set(specific) == Set(ActivityArtwork.allCases).subtracting([.other, .bench, .rack, .bell]))
    #expect(ActivityArtwork(sport: "Other") == .other)
    #expect(ActivityArtwork(sport: "Evening class") == .other)
}

@Test func routineArtworkOnlyRefinesStrengthAndMatchesWholeWords() {
    #expect(ActivityArtwork(sport: "Lift", routine: "UPPER body") == .bench)
    #expect(ActivityArtwork(sport: "Weightlifting", routine: "Lower · A") == .rack)
    #expect(ActivityArtwork(sport: "Strength", routine: "Full-body") == .bell)
    #expect(ActivityArtwork(sport: "Strength", routine: "Push • 2") == .bench)
    #expect(ActivityArtwork(sport: "Lift", routine: "College") == .lift)
    #expect(ActivityArtwork(sport: "Running", routine: "Full effort") == .run)
    #expect(ActivityArtwork(sport: "Lift") == .lift)
}

@Test func importedSportSpellingsUseTheSameArtworkWithoutGuessingFromACustomTitle() {
    for sport in ["Strength Training", "Strength training", "strength_training",
                  "TraditionalStrengthTraining", "Functional Strength Training"] {
        #expect(ActivityArtwork(sport: sport) == .lift)
        #expect(ActivityArtwork(sport: sport, routine: "Lower body") == .rack)
    }
    #expect(ActivityArtwork(sport: "Swimming") == .swim)
    #expect(ActivityArtwork(sport: "open water swimming") == .swim)
    #expect(ActivityArtwork(sport: "Pool Swimming") == .pool)
    #expect(ActivityArtwork(sport: "HighIntensityIntervalTraining") == .interval)
    #expect(ActivityArtwork(sport: "trail running") == .run)
    #expect(ActivityArtwork(sport: "Running club at the pool") == .other)
    #expect(ActivityArtwork(sport: "Ride", routine: "Legs") == .cycle)
}
