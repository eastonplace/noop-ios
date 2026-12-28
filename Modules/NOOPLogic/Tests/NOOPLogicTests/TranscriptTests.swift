import Testing
@testable import NOOPVoice

@Test func reviewedWordsPreserveTheCurrentDraft() {
    #expect(DictationTarget.journal.appending("  Café ☕️  ", to: "Typed  ") == "Typed  Café ☕️")
    #expect(DictationTarget.journal.appending("Words", to: "First line") == "First line\nWords")
    #expect(DictationTarget.journal.appending("Words", to: "First line\n") == "First line\nWords")
    #expect(DictationTarget.coach.appending("next", to: "Ask") == "Ask next")
    #expect(DictationTarget.coach.appending("  \n", to: "Ask") == nil)
    let long = String(repeating: "a", count: 1198)
    #expect(DictationTarget.coach.appending("x", to: long) == long + " x")
    #expect(DictationTarget.coach.appending("xy", to: long) == nil)
    let large = String(repeating: "👩🏽‍🚀", count: 500)
    #expect(DictationTarget.coach.appending(large, to: "") == nil)
    #expect(DictationTarget.journal.appending(large, to: "") == large)
}

@Test func cancelledPermissionsAndLateCallbacksCannotStartOrRewriteAnotherTake() throws {
    var take = Transcript()
    let oldToken = take.begin()
    let old = try #require(oldToken)
    let rejected = take.begin()
    #expect(rejected == nil)
    take.stop("Cancelled")
    take.authorize(old)
    take.listen()
    #expect(take.phase == .review)
    let currentToken = take.begin()
    let current = try #require(currentToken)
    take.authorize(old)
    #expect(take.phase == .requesting)
    take.authorize(current)
    take.listen()
    take.receive("partial", id: current)
    take.receive("late result", id: old)
    #expect(take.text == "partial")
    take.finish(limit: false)
    take.receive("final words", id: current)
    take.stop()
    take.text = "edited"
    take.receive("stale", id: current)
    #expect(take.text == "edited")
    let retry = take.begin()
    #expect(retry == nil)
}

@Test func interruptionsAndTimeoutsPreserveRecognizedTextForReview() throws {
    for timedOut in [true, false] {
        var take = Transcript()
        let idToken = take.begin()
        let id = try #require(idToken)
        take.authorize(id)
        take.listen()
        take.receive("Some words", id: id)
        if timedOut { take.finish(limit: true) }
        take.receive("", id: id)
        take.stop(timedOut ? nil : "Interrupted")
        #expect(take.phase == .review)
        #expect(take.notice != nil)
        #expect(take.text == "Some words")
    }
}
