import XCTest
@testable import PiAgentKit

final class MemoryTests: XCTestCase {

    private func freshStore() -> MemoryStore {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pimem-\(UUID().uuidString)")
        return MemoryStore(userId: "tester", directory: tmp)
    }

    func testAppendAndLoadFacts() {
        let store = freshStore()
        store.appendFact("喜欢用 Swift")
        store.appendFact("- 在做端侧推理")
        let facts = store.loadFacts()
        XCTAssertEqual(facts.count, 2)
        XCTAssertTrue(facts.contains("- 喜欢用 Swift"))   // 自动补 "- " 前缀
        XCTAssertTrue(facts.contains("- 在做端侧推理"))
    }

    func testFactDeduplication() {
        let store = freshStore()
        store.appendFact("喜欢用 Swift")
        store.appendFact("喜欢用 Swift")   // 重复
        store.appendFact("- 喜欢用 Swift") // 加了前缀的同一条
        XCTAssertEqual(store.loadFacts().count, 1, "重复事实应去重")
    }

    func testRemoveFact() {
        let store = freshStore()
        store.appendFact("事实A")
        store.appendFact("事实B")
        store.removeFact("- 事实A")
        let facts = store.loadFacts()
        XCTAssertEqual(facts.count, 1)
        XCTAssertTrue(facts.contains("- 事实B"))
        XCTAssertFalse(facts.contains("- 事实A"))
    }

    func testReplaceFacts() {
        let store = freshStore()
        store.appendFact("旧1")
        store.appendFact("旧2")
        store.replaceFacts(["新1", "- 新2"])
        let facts = store.loadFacts()
        XCTAssertEqual(facts.count, 2)
        XCTAssertTrue(facts.contains("- 新1"))
        XCTAssertTrue(facts.contains("- 新2"))
        XCTAssertFalse(facts.contains("- 旧1"))
    }

    func testUserProfileRoundTrip() {
        let store = freshStore()
        store.saveUserProfile("端侧 AI 工程师，关注座舱多模态")
        XCTAssertEqual(store.loadUserProfile(), "端侧 AI 工程师，关注座舱多模态")
    }

    func testMemoryBlockInjection() {
        let store = freshStore()
        XCTAssertEqual(store.buildMemoryBlock(), "", "空记忆应返回空块")

        store.saveUserProfile("端侧工程师")
        store.appendFact("在用 PiAgentSwift")
        let block = store.buildMemoryBlock()
        XCTAssertTrue(block.contains("<memory>"))
        XCTAssertTrue(block.contains("端侧工程师"))
        XCTAssertTrue(block.contains("在用 PiAgentSwift"))
    }

    func testClear() {
        let store = freshStore()
        store.saveUserProfile("x")
        store.appendFact("y")
        store.clear()
        XCTAssertEqual(store.loadUserProfile(), "")
        XCTAssertEqual(store.loadFacts().count, 0)
    }

    // MARK: Reviewer

    func testReviewerExtractsFacts() async {
        // 假模型：返回两条事实
        final class FactLLM: LLMClient {
            func stream(systemPrompt: String, messages: [Message], tools: [any Tool],
                        onTextDelta: @Sendable (String) -> Void) async throws -> Message {
                Message(role: .assistant,
                        content: [.text("- 用户是端侧推理工程师\n- 正在开发 iOS agent")],
                        stopReason: .endTurn)
            }
        }
        let store = freshStore()
        let reviewer = MemoryReviewer()
        let added = await reviewer.review(
            recentMessages: [.user("我是做端侧推理的，在写一个 iOS agent")],
            using: FactLLM(), into: store)
        XCTAssertEqual(added.count, 2)
        XCTAssertEqual(store.loadFacts().count, 2)
        XCTAssertTrue(store.loadFacts().contains("- 用户是端侧推理工程师"))
    }

    func testReviewerRespectsNONE() async {
        // 假模型：判定没啥可记
        final class NoneLLM: LLMClient {
            func stream(systemPrompt: String, messages: [Message], tools: [any Tool],
                        onTextDelta: @Sendable (String) -> Void) async throws -> Message {
                Message(role: .assistant, content: [.text("NONE")], stopReason: .endTurn)
            }
        }
        let store = freshStore()
        let added = await MemoryReviewer().review(
            recentMessages: [.user("今天天气不错")],
            using: NoneLLM(), into: store)
        XCTAssertTrue(added.isEmpty)
        XCTAssertEqual(store.loadFacts().count, 0, "闲聊不应写入记忆")
    }

    // MARK: Consolidator（记忆整合）

    func testConsolidationSkippedWhenFew() async {
        let store = freshStore()
        for i in 0..<5 { store.appendFact("事实\(i)") }
        let consolidator = MemoryConsolidator(triggerFactCount: 15, keepRecentFacts: 5)
        XCTAssertFalse(consolidator.shouldConsolidate(store))
        let did = await consolidator.consolidate(store, using: EchoLLM())
        XCTAssertFalse(did, "未超阈值不应整合")
        XCTAssertEqual(store.loadFacts().count, 5)
    }

    func testConsolidationMergesIntoProfile() async {
        // 假模型：把零散事实归纳成一句画像
        final class ProfileLLM: LLMClient {
            func stream(systemPrompt: String, messages: [Message], tools: [any Tool],
                        onTextDelta: @Sendable (String) -> Void) async throws -> Message {
                Message(role: .assistant,
                        content: [.text("端侧 AI 工程师，偏好 Swift，正在开发 iOS agent。")],
                        stopReason: .endTurn)
            }
        }
        let store = freshStore()
        for i in 0..<20 { store.appendFact("事实\(i)") }   // 超过阈值 15
        let consolidator = MemoryConsolidator(triggerFactCount: 15, keepRecentFacts: 5)
        XCTAssertTrue(consolidator.shouldConsolidate(store))

        let did = await consolidator.consolidate(store, using: ProfileLLM())
        XCTAssertTrue(did)
        // 画像被写入
        XCTAssertTrue(store.loadUserProfile().contains("端侧 AI 工程师"))
        // facts 被压缩到只剩最近 5 条
        XCTAssertEqual(store.loadFacts().count, 5, "整合后应只保留最近 5 条 facts")
        XCTAssertTrue(store.loadFacts().contains("- 事实19"), "最近的 fact 应保留")
        XCTAssertFalse(store.loadFacts().contains("- 事实0"), "早期 fact 应已归纳进画像并移除")
    }

    // MARK: 记忆搜索（参考 Osaurus）

    func testMemorySearchRanksByHits() {
        let facts = ["- 用户喜欢 Swift 和 Rust", "- 用户在做端侧推理", "- 用户养了一只猫"]
        let profile = "端侧 AI 工程师，关注座舱多模态"
        // 查询命中越多分越高
        let r1 = SearchMemoryTool.search(query: "Swift", profile: profile, facts: facts)
        XCTAssertEqual(r1.first, "- 用户喜欢 Swift 和 Rust")

        let r2 = SearchMemoryTool.search(query: "端侧 推理", profile: profile, facts: facts)
        // "端侧 推理" 两词都命中的那条排最前
        XCTAssertEqual(r2.first, "- 用户在做端侧推理")

        let r3 = SearchMemoryTool.search(query: "不存在的东西xyz", profile: profile, facts: facts)
        XCTAssertTrue(r3.isEmpty)
    }
}
