import NOOPHealth
import NOOPJournal
import NOOPPipeline

@MainActor
func journalHealthComparison(_ bridge: HealthBridge?, session: SourceSession) -> JournalHealthComparison? {
    guard let bridge else { return nil }
    return { [weak bridge] measure, day, clock in
        bridge?.intakeReader(measure, on: day, clock: clock, for: session.token)
    }
}
