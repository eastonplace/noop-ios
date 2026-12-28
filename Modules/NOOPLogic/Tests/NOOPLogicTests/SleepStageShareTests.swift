import Testing
@testable import NOOPLogic

@Test func stageSharesRoundTogether() throws {
    let split = try #require(SleepStageShares(seconds: [19, 112, 222, 104].map { Double($0 * 60) }, duration: 457 * 60))
    #expect(split.percentages == [4, 24, 49, 23])
    #expect(split.unstaged == 0)
    let tied = try #require(SleepStageShares(seconds: [1, 1, 1, 0], duration: 3))
    #expect(tied.percentages == [34, 33, 33, 0])
}

@Test func missingSleepRemainsUnstaged() throws {
    let split = try #require(SleepStageShares(seconds: [0, 120, 180, 0], duration: 600))
    #expect(split.percentages == [0, 20, 30, 0])
    #expect(split.unstaged == 50)
    let partly = try #require(SleepStageShares(seconds: [1.5, 1.5, 1.5, 1.5], duration: 6.5))
    #expect(partly.percentages == [23, 23, 23, 23])
    #expect(partly.unstaged == 8)
    let empty = try #require(SleepStageShares(seconds: [0, 0, 0, 0], duration: 600))
    #expect(empty.unstaged == 100)
    #expect(empty.percentages == [0, 0, 0, 0])
}

@Test func invalidStageSharesAreUnavailable() {
    for bad in [Double.nan, .infinity, -1, 101] {
        #expect(SleepStageShares(seconds: [0, 0, bad, 0], duration: 100) == nil)
    }
    #expect(SleepStageShares(seconds: [10, 30, 40, 21], duration: 100) == nil)
    #expect(SleepStageShares(seconds: [0, 0, 0, 0], duration: 0) == nil)
    #expect(SleepStageShares(seconds: [1], duration: 1) == nil)
}

@Test func exactGapsAndSmallStagesKeepTheFullDenominator() throws {
    let split = try #require(SleepStageShares(seconds: [0, 1, 213, 449], duration: 1000))
    #expect(split.percentages == [0, 0, 21, 45])
    #expect(split.unstaged == 34)
    let complete = try #require(SleepStageShares(seconds: [1200, 1200, 2400, 0], duration: 4800))
    #expect(complete.percentages == [25, 25, 50, 0])
    #expect(complete.unstaged == 0)
}
