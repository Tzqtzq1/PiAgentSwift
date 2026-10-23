import XCTest
@testable import PiAgentKit

final class CareerProfileTests: XCTestCase {

    private func freshStore() -> CareerProfileStore {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("picareer-\(UUID().uuidString)")
        return CareerProfileStore(userId: "tester", directory: tmp)
    }

    func testEmptyPromptWarnsNotToInvent() {
        let store = freshStore()
        let block = store.buildPromptBlock()
        XCTAssertTrue(block.contains("<career_profile>"))
        XCTAssertTrue(block.contains("空"))
        XCTAssertTrue(block.contains("不要编造"))
    }

    func testRoundTripAndPromptOmitsEmpty() {
        let store = freshStore()
        var profile = CareerProfile(fullName: "张三", phone: "13800138000", email: "a@b.com")
        profile.education = [EducationEntry(school: "清华", major: "计算机", degree: "本科", start: "2018", end: "2022")]
        profile.skills = ["Swift", "Python"]
        store.save(profile)

        let loaded = store.load()
        XCTAssertEqual(loaded.fullName, "张三")
        XCTAssertEqual(loaded.education.first?.school, "清华")
        XCTAssertEqual(loaded.skills, ["Swift", "Python"])

        let block = store.buildPromptBlock()
        XCTAssertTrue(block.contains("张三"))
        XCTAssertTrue(block.contains("清华"))
        XCTAssertFalse(block.contains("- 离职原因："))
        XCTAssertTrue(block.contains("【待补全】"))
        XCTAssertTrue(block.contains("update_career_profile"))
    }

    func testMergeKeepsUntouchedFields() throws {
        let store = freshStore()
        store.save(CareerProfile(fullName: "张三", phone: "111", email: "old@x.com", city: "北京"))
        let updated = try store.update(patchJSON: """
        {"email":"new@x.com","skills":["Swift"]}
        """)
        XCTAssertEqual(updated.fullName, "张三")
        XCTAssertEqual(updated.phone, "111")
        XCTAssertEqual(updated.email, "new@x.com")
        XCTAssertEqual(updated.city, "北京")
        XCTAssertEqual(updated.skills, ["Swift"])
    }

    func testMergeIgnoresEmptyScalar() throws {
        let store = freshStore()
        store.save(CareerProfile(fullName: "张三", phone: "111"))
        let updated = try store.update(patchJSON: #"{"fullName":"","phone":"222"}"#)
        XCTAssertEqual(updated.fullName, "张三")
        XCTAssertEqual(updated.phone, "222")
    }

    func testEducationWithoutIdDecodes() throws {
        let json = #"{"education":[{"school":"北大","degree":"硕士"}]}"#
        let store = freshStore()
        let updated = try store.update(patchJSON: json)
        XCTAssertEqual(updated.education.count, 1)
        XCTAssertEqual(updated.education[0].school, "北大")
        XCTAssertFalse(updated.education[0].id.uuidString.isEmpty)
    }

    func testInvalidPatch() {
        let store = freshStore()
        XCTAssertThrowsError(try store.update(patchJSON: "not-json"))
        XCTAssertThrowsError(try store.update(patchJSON: "   "))
    }

    func testGetToolEmptyAndFilled() async throws {
        let store = freshStore()
        let tool = GetCareerProfileTool(store: store)
        let empty = try await tool.execute(arguments: [:])
        XCTAssertTrue(empty.text.contains("空"))

        store.save(CareerProfile(fullName: "李四", email: "l@x.com"))
        let filled = try await tool.execute(arguments: [:])
        XCTAssertTrue(filled.text.contains("李四"))
        XCTAssertTrue(filled.text.contains("```json"))
    }

    func testUpdateTool() async throws {
        let store = freshStore()
        let tool = UpdateCareerProfileTool(store: store)
        XCTAssertEqual(tool.permission, .allow)
        let result = try await tool.execute(arguments: [
            "patch": .string(#"{"fullName":"王五","city":"上海"}"#)
        ])
        XCTAssertTrue(result.text.contains("王五"))
        XCTAssertEqual(store.load().city, "上海")

        let bad = try await tool.execute(arguments: ["patch": .string("{")])
        XCTAssertTrue(bad.text.contains("失败"))
    }

    func testCompleteness() {
        XCTAssertEqual(CareerProfile().completeness, 0, accuracy: 0.001)
        var p = CareerProfile(fullName: "a", phone: "1", email: "e")
        XCTAssertGreaterThan(p.completeness, 0.3)
        p.education = [EducationEntry(school: "X")]
        p.work = [WorkEntry(company: "Y")]
        XCTAssertGreaterThan(p.completeness, 0.7)
    }

    func testGapLabels() {
        XCTAssertTrue(CareerProfile().gapLabels().contains("姓名"))
        XCTAssertTrue(CareerProfile().gapLabels().contains("手机"))
        let p = CareerProfile(fullName: "张三", phone: "1", email: "e@x.com")
        XCTAssertFalse(p.gapLabels().contains("姓名"))
        XCTAssertTrue(p.asMarkdown().contains("【待补全】"))
        let store = freshStore()
        XCTAssertTrue(store.buildPromptBlock().contains("提问"))
    }
}
