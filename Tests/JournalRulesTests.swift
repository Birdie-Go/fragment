import Foundation
import XCTest
@testable import FragmentRules

final class JournalRulesTests: XCTestCase {
    func testOccurrenceDateUsesRecordedTimeZone() {
        let instant = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(Occurrence(instant: instant, zoneID: "Asia/Shanghai").day, "1970-01-01")
        XCTAssertEqual(Occurrence(instant: instant, zoneID: "America/Los_Angeles").day, "1969-12-31")
    }

    func testDailySourcesExcludeDraftsTrashAndGeneratedDiaries() {
        let date = Occurrence(instant: Date(timeIntervalSince1970: 0), zoneID: "Asia/Shanghai")
        let original = JournalEntry(occurrence: date, body: "正文")
        let generated = JournalEntry(occurrence: date, body: "日记", diaryDay: date.day)
        let removed = JournalEntry(occurrence: date, body: "已删除", deletedAt: .now)
        let anotherDay = JournalEntry(occurrence: Occurrence(instant: date.instant.addingTimeInterval(86_400), zoneID: date.zoneID),
                                      body: "次日")
        let draft = JournalDraft(entry: JournalEntry(occurrence: date, body: "草稿"), savedAt: .now)
        let library = JournalLibrary(entries: [removed, original, anotherDay, generated], drafts: [draft])
        XCTAssertEqual(library.diarySources(on: date.day).map(\.id), [original.id])
    }

    func testDiaryMaterialRequiresExplicitCaptionOptInAndNeverIncludesPrivateNote() throws {
        let entry = JournalEntry(body: "公开正文", privateNote: "独有私密内容",
                                 photos: [JournalPhoto(caption: "照片说明")])
        let normal = try XCTUnwrap(DiaryMaterial(entry, includeCaptions: false))
        let included = try XCTUnwrap(DiaryMaterial(entry, includeCaptions: true))
        XCTAssertNil(normal.captions)
        XCTAssertEqual(included.captions, ["照片说明"])
        for value in [normal, included] {
            let encoded = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
            XCTAssertFalse(encoded.contains("独有私密内容"))
        }
        XCTAssertNil(DiaryMaterial(JournalEntry(privateNote: "私人记录"), includeCaptions: true))
    }

    func testSearchPrivacyAndNormalizedTags() {
        let entry = JournalEntry(body: "读完 SwiftUI", privateNote: "私人想法",
                                 photos: [JournalPhoto(caption: "书架一角")])
        var filter = EntryFilter()
        XCTAssertTrue(filter.contains(entry, query: "swiftui", names: [:]))
        XCTAssertTrue(filter.contains(entry, query: "书架", names: [:]))
        XCTAssertFalse(filter.contains(entry, query: "私人想法", names: [:]))
        filter.includePrivate = true
        XCTAssertTrue(filter.contains(entry, query: "私人想法", names: [:]))
        XCTAssertEqual("#散步、SwiftUI, swiftui  日常".journalTags, ["散步", "SwiftUI", "日常"])
    }
}
