import Foundation
import Testing
@testable import NOOPStorage

@Test func standaloneStressIsDisplayOnlyAndDoesNotProtectOrAdvanceScores() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("""
        INSERT INTO metricSeries VALUES
          ('my-whoop','2026-01-01','recovery',81),
          ('my-whoop','2026-01-02','stress',0),
          ('my-whoop','2026-01-02','arbitrary',9),
          ('my-whoop','2026-01-02','weightKg',100),
          ('my-whoop','2026-01-03','stress','0.3'),
          ('my-whoop','2026-01-04','stress',3),
          ('my-whoop','2026-01-05','stress',4),
          ('my-whoop','2026-01-06','stress',-1),
          ('my-whoop','2026-01-07','stress','invalid'),
          ('my-whoop','2026-01-08','sleep_debt_min',30),
          ('my-whoop-noop','2026-01-09','stress',2),
          ('other','2026-01-10','stress',2),
          ('my-whoop','2026-01-11','stress',X'30');
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    let start = "2026-01-01", end = "2026-01-31"
    let original = try await store.days(from: start, through: end, source: token.id)
    #expect(original.map(\.day) == [start])
    let display = try await store.days(from: start, through: end, source: token.id, displayStress: true)
    #expect(display.map(\.day) == [start, "2026-01-02", "2026-01-03", "2026-01-04"])
    #expect(display.dropFirst().allSatisfy { $0.isStandaloneStress })
    #expect(display.dropFirst().map(\.metrics) == [["stress": 0], ["stress": 0.3], ["stress": 3]])
    #expect(try await store.latestDay(source: token.id)?.day == start)
    #expect(try await store.days(from: start, through: end, source: token.id) == original)
    await #expect(throws: StorageError.protectedRecord) {
        try await store.save(DaySummary(day: start, model: "noop3"), for: token)
    }
    var scored = DaySummary(day: "2026-01-02", model: "noop3", recovery: 85)
    try await store.save(scored, for: token)
    let enriched = try await store.days(from: scored.day, through: scored.day, source: token.id, displayStress: true)
    #expect(enriched.first?.isStandaloneStress == false)
    #expect(enriched.first?.recovery == 85)
    #expect(enriched.first?.metrics == ["stress": 0])
    #expect(try await store.latestDay(source: token.id)?.metrics.isEmpty == true)
    scored.metrics["stress"] = 1.75
    try await store.save(scored, for: token)
    let retained = try await store.days(from: scored.day, through: scored.day, source: token.id, displayStress: true)
    #expect(retained.first?.metrics == scored.metrics)
    await store.close()
}
