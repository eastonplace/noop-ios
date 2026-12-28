import Foundation
import Testing

@testable import NOOPTraining

private func csv(_ text: String, id: UUID = UUID()) throws -> RoutineImport {
    try RoutineImport.preview([PlanTable.csv(Data(text.utf8))], sourceID: id, index: TrainingIndex())
}

@Test func quotedPlansPreserveUnitsAndMetadata() throws {
    let input =
        "\u{feff}Routine,Exercise,Sets,Reps,Rest,Weight,RPE,Notes,Unknown\r\n"
        + "A,\"Synthetic, movement\",4,6–9,1.5 min,100 lb,8.5,\"Across\n\"\"lines\"\"\",x\r\n"
        + "B,Second synthetic exercise,3,10,180s,60 kg,6,,y\r\n"
    let result = try csv(input)
    #expect(result.plans.count == 2)
    #expect(result.movements.count == 2)
    let item = try #require(result.plans.first?.items.first)
    #expect(item.move.name == "Synthetic, movement")
    #expect(item.sets == 4)
    #expect(item.note == "Across\n\"lines\"")
    #expect(item.reps == "6–9")
    #expect(item.restSeconds == 90)
    #expect(item.targetKg == 100 * Units.kgPerPound)
    #expect(result.warnings.contains { $0.contains("Unknown") })
    #expect(result.plans[1].items[0].targetKg == 60)
}

@Test func badPlanRejectsEntirePreview() {
    for bad in [
        "Exercise,Sets\nX,2.5", "Exercise,Reps\nX,9-2", "Exercise,Weight kg\nX,55 lb",
        "Exercise,Weight,Unit\nX,100,stones", "Exercise,Rest\nX,50000 min", "Movement,Lift\nX,Y",
        "Exercise,RPE\nX,11", "Exercise,Rest\nX,Foo", "Exercise,Weight\nX,nan",
        "Exercise\nX\nX", "Exercise\n\"unfinished", "Exercise\nX,Y", "Exercise,kg,lbs\nX,10,22",
        "Routine,Exercise,Mode\nA,x,Strength\nA,y,Endurance", "Exercise\n" + String(repeating: "a", count: 4001),
    ] {
        #expect(throws: PlanProblem.self) { try csv(bad) }
    }
}

private func workbookFixture() -> [String: Data] {
    [
        "xl/workbook.xml": #"<workbook xmlns:r="r"><sheets><sheet name="Tuesday" r:id="rId1"/></sheets></workbook>"#,
        "xl/_rels/workbook.xml.rels":
            #"<Relationships><Relationship Id="rId1" Type="test/worksheet" Target="/xl/worksheets/sheet1.xml"/></Relationships>"#,
        "xl/sharedStrings.xml":
            #"<sst><si><t>Exercise</t></si><si><r><t>Workout </t></r><r><t>example</t></r></si></sst>"#,
        "xl/worksheets/sheet1.xml":
            #"<worksheet><sheetData><row><c r="A1" t="s"><v>0</v></c><c r="C1" t="inlineStr"><is><t>Sets</t></is></c></row><row><c r="A2" t="s"><v>1</v></c><c r="C2"><v>5</v></c></row></sheetData></worksheet>"#,
    ].mapValues { Data($0.utf8) }
}

@Test func spreadsheetReadsSharedStringsSparseColumnsAndRejectsUnsupportedInput() throws {
    let files = workbookFixture()
    let plan = try RoutineImport.preview(PlanTable.workbook(files), sourceID: UUID(), index: TrainingIndex())
    let first = try #require(plan.plans.first)
    #expect(first.name == "Tuesday")
    #expect(first.items.first?.sets == 5)
    #expect(first.items.first?.move.name == "Workout example")
    for xml in [
        "<sheet><row><c><f>1+1</f></c></row></sheet>", "<!DOCTYPE sheet><sheet/>",
        "<sheet><row><c r=\"ZZ999\"/></row></sheet>", "\u{0}<sheet/>",
    ] {
        var broken = files
        broken["xl/worksheets/sheet1.xml"] = Data(xml.utf8)
        #expect(throws: PlanProblem.self) { try PlanTable.workbook(broken) }
    }
}

@MainActor @Test func onlyExplicitReviewWritesPlansAndNeverModifiesHistory() async throws {
    let disk = Fixture()
    let host = TrainingModel()
    disk.connect(host)
    await host.restore()
    let count = host.savedRoutines.count
    let draft = try csv("Exercise,Routine\nReview test,Routine test", id: host.configurationID)
    #expect(host.savedRoutines.count == count)
    #expect(await host.accept(draft))
    #expect(host.savedRoutines.count == count + 1)
    #expect(!(await host.accept(draft)))
    let another = try csv("Exercise,Routine\nSecond review,Another plan", id: host.configurationID)
    disk.connect(host)
    await host.restore()
    #expect(!(await host.accept(another)))
    #expect(host.savedRoutines.count == count + 1)
    #expect(host.recentWorkoutCount == 0)
    #expect(await disk.completions == 0)
}
