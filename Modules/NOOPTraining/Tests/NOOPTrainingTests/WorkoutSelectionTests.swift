import Testing
@testable import NOOPTraining

@Test func changingActivitiesAppliesRouteDefaultsBeforeDismissal() {
    var selection = TrainingLaunch()
    selection.gps = false
    selection.selectSport("Running")
    #expect(!selection.gps)
    for sport in Sports.indoor + ["Custom class"] {
        selection.selectSport("Hiking")
        #expect(selection.gps)
        selection.selectSport(sport)
        #expect(selection.sport == sport)
        #expect(!selection.gps)
    }
    for sport in Sports.outdoor {
        selection.selectSport(sport)
        #expect(selection.gps)
        selection.gps = false
        selection.selectSport(sport)
        #expect(!selection.gps)
    }
}
