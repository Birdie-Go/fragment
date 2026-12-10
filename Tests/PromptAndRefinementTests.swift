import Foundation
import XCTest
@testable import FragmentRules

final class PromptAndRefinementTests: XCTestCase {
    func testLegacyHistoryMigratesWithoutChangingActiveTextOrIDs() throws {
        let id = UUID()
        let json = """
        {"entries":[],"drafts":[],"categories":[],"profiles":[],"prompts":["polish",[{"id":"\(id)","text":"旧提示词","date":0}]]}
        """
        var loaded = try JSONDecoder().decode(JournalLibrary.self, from: Data(json.utf8))
        loaded.preparePromptCollections()
        let collection = loaded.promptCollection(for: .polish)
        XCTAssertEqual(collection.selection(for: .polish).revisionID, id)
        XCTAssertEqual(collection.selection(for: .polish).text, "旧提示词")
        let encoded = try JSONEncoder().encode(loaded)
        var reloaded = try JSONDecoder().decode(JournalLibrary.self, from: encoded)
        reloaded.preparePromptCollections()
        XCTAssertEqual(reloaded.promptCollection(for: .polish), collection)
    }

    func testPromptEditsAndActivationDoNotDuplicateHistory() throws {
        var collection = PromptCollection()
        let templateID = try collection.createTemplate(name: "我的模板", copying: "原始")
        let initial = try XCTUnwrap(collection.templates.first?.activeID)
        try collection.startDraft(in: templateID, from: initial)
        XCTAssertThrowsError(try collection.publishDraft(in: templateID, name: "版本 B", note: "", activate: true))
        try collection.updateDraft(in: templateID, text: "新版内容")
        XCTAssertEqual(collection.templates[0].revisions.count, 1)
        try collection.publishDraft(in: templateID, name: "版本 B", note: "测试", activate: true)
        let new = try XCTUnwrap(collection.selection(for: .refinement).revisionID)
        XCTAssertEqual(collection.selection(for: .refinement).text, "新版内容")
        try collection.editVersion(in: templateID, revision: new, name: "精修通用", note: "保留原图")
        XCTAssertEqual(collection.selection(for: .refinement).revisionName, "精修通用")
        try collection.use(template: templateID, revision: initial)
        collection.useFactory()
        XCTAssertEqual(collection.selection(for: .refinement).text, AIAction.refinement.defaultPrompt)
        XCTAssertEqual(collection.templates[0].revisions.count, 2)
    }

    func testRecycleBinStopsDeletingAnActiveVersionAndRestorationDoesNotActivate() throws {
        var collection = PromptCollection()
        let template = try collection.createTemplate(name: "我的模板", copying: "原始")
        let id = try XCTUnwrap(collection.templates.first?.activeID)
        try collection.use(template: template, revision: id)
        XCTAssertThrowsError(try collection.moveToTrash(in: template, revisions: [id]))
        collection.useFactory()
        let now = Date(timeIntervalSince1970: 1_000)
        try collection.moveToTrash(in: template, revisions: [id], now: now)
        XCTAssertTrue(collection.templates[0].available.isEmpty)
        try collection.restore(in: template, revision: id, now: now)
        XCTAssertNil(collection.selection(for: .refinement).revisionID)
        try collection.moveToTrash(in: template, revisions: [id], now: now)
        let expiry = now.addingTimeInterval(PromptCollection.trashLifetime)
        XCTAssertThrowsError(try collection.restore(in: template, revision: id, now: expiry))
        collection.purgeExpired(now: expiry)
        XCTAssertTrue(collection.templates[0].revisions.isEmpty)
    }

    func testRefinementRejectsUnsupportedDuplicateAndOutOfBoundsActions() throws {
        let action = #"{"operation":"highlight_compression","amount":0.20,"evidence":"天空偏亮","effect":"收高光"}"#
        let plan = try RefinementPlan.validated(refinementJSON(action))
        XCTAssertEqual(plan.recipe(strength: .light)[0].amount, 0.11, accuracy: 0.000001)
        XCTAssertEqual(plan.recipe(strength: .medium, safetyFactor: 0.5)[0].amount, 0.10, accuracy: 0.000001)
        XCTAssertThrowsError(try RefinementPlan.validated(refinementJSON(action + "," + action)))
        XCTAssertThrowsError(try RefinementPlan.validated(refinementJSON(action.replacingOccurrences(of: "0.20", with: "0.50"))))
        XCTAssertThrowsError(try RefinementPlan.validated(refinementJSON(action.replacingOccurrences(of: "highlight_compression", with: "crop"))))
        let unsupportedScope = action.replacingOccurrences(of: "\"effect\":", with: "\"scope\":\"sky\",\"effect\":")
        XCTAssertThrowsError(try RefinementPlan.validated(refinementJSON(unsupportedScope)))
    }

    func testRefinementCanKeepTheOriginalAndLegacyPhotosStillUseTheirFile() throws {
        let untouched = #"{"schema_version":1,"status":"no_change","observations":[],"preserve":[],"adjustments":[],"note":"雾气与低对比应保留"}"#
        XCTAssertEqual(try RefinementPlan.validated(untouched).status, .noChange)
        XCTAssertThrowsError(try RefinementPlan.validated(refinementJSON("")))
        let id = UUID()
        let input = #"{"id":"\#(id)","caption":"原图","critique":""}"#
        let photo = try JSONDecoder().decode(JournalPhoto.self, from: Data(input.utf8))
        XCTAssertEqual(photo.displayID, id)
        XCTAssertNil(photo.refinements)
    }

    private func refinementJSON(_ actions: String) -> String {
        #"{"schema_version":1,"status":"apply","observations":["光线偏暖"],"preserve":["暖色"],"adjustments":[\#(actions)]}"#
    }
}
