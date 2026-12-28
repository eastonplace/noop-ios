import Foundation
import Testing
@testable import NOOPStorage

@Test func legacyWhoopZonesPreserveMissingAndZero() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let json = #"{"z1":20,"zone3":0,"z4":30.25}"#
    try box.seed("""
        INSERT INTO workout(deviceId,startTs,endTs,sport,source,durationS,zonesJSON)
        VALUES ('my-whoop',100,700,'Running','whoop',600,'\(json)');
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let rows = try await store.workouts(from: at(100), to: at(101), source: "my-whoop", includePayload: false)
    var row = try #require(rows.first)
    #expect(row.zoneSplit == .whoopPercentages([20, nil, 0, 30.25, nil]))
    #expect(row.zonesJSON == json)
    row.origin = "manual"
    #expect(row.zoneSplit == nil)
    row.origin = "whoop"
    for invalid in ["{}", #"{"z1":-1}"#, #"{"z1":101}"#, #"{"z1":1,"zone1":2}"#, #"{"z1":true}"#, "[0,2,3]"] {
        row.zonesJSON = invalid
        #expect(row.zoneSplit == nil)
    }
    row.zonesJSON = "[0,10,20,30,40,0]"
    #expect(row.zoneSplit == .seconds([0, 10, 20, 30, 40, 0]))
    await store.close()
}
