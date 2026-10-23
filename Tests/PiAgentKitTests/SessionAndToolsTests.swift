import XCTest
@testable import PiAgentKit

final class SessionAndToolsTests: XCTestCase {

    /// 验证会话保存后能原样恢复（含 assistant 的 tool call 和 toolResult）。
    func testSessionRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pi-test-\(UUID().uuidString)")
        let store = SessionStore(directory: tmp)
        let sid = "s1"

        let messages: [Message] = [
            .user("算一下 (12+8)*3"),
            Message(role: .assistant,
                    content: [.toolCall(ToolCall(id: "c1", name: "calculate",
                                                 arguments: ["expression": .string("(12+8)*3")]))],
                    stopReason: .toolCalls),
            Message(role: .toolResult, text: "(12+8)*3 = 60", toolCallId: "c1", toolName: "calculate"),
            Message(role: .assistant, content: [.text("结果是 60")], stopReason: .endTurn),
        ]

        try store.save(sessionId: sid, messages: messages)
        let loaded = try store.load(sessionId: sid)

        XCTAssertEqual(loaded.count, 4)
        XCTAssertEqual(loaded[0].role, .user)
        XCTAssertEqual(loaded[0].text, "算一下 (12+8)*3")
        // tool call 恢复正确
        XCTAssertEqual(loaded[1].toolCalls.first?.name, "calculate")
        XCTAssertEqual(loaded[1].toolCalls.first?.arguments["expression"]?.stringValue, "(12+8)*3")
        // toolResult 恢复正确
        XCTAssertEqual(loaded[2].role, .toolResult)
        XCTAssertEqual(loaded[2].toolCallId, "c1")
        // 最终答案恢复正确
        XCTAssertEqual(loaded[3].assistantText, "结果是 60")
        XCTAssertEqual(loaded[3].stopReason, .endTurn)

        XCTAssertTrue(store.listSessions().contains(sid))
        try store.delete(sessionId: sid)
        XCTAssertFalse(store.listSessions().contains(sid))
    }

    /// 用户消息里的本地图片只存路径，不把 base64 写进会话文件。
    func testSessionRoundTripWithImagePart() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pi-test-\(UUID().uuidString)")
        let store = SessionStore(directory: tmp)
        let sid = "img1"
        let img = ImageContent(path: "/tmp/job-shot.jpg", mimeType: "image/jpeg")
        try store.save(sessionId: sid, messages: [.user("看图识岗", images: [img])])
        let loaded = try store.load(sessionId: sid)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].images.count, 1)
        XCTAssertEqual(loaded[0].images.first?.path, "/tmp/job-shot.jpg")
        XCTAssertEqual(loaded[0].images.first?.mimeType, "image/jpeg")
        XCTAssertEqual(loaded[0].text, "看图识岗")
        let raw = try Data(contentsOf: tmp.appendingPathComponent("\(sid).json"))
        let json = String(data: raw, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("base64"), "会话不应内嵌图片数据")
        XCTAssertTrue(json.contains("job-shot.jpg"))
    }

    func testImageContentMimeType() {
        XCTAssertEqual(ImageContent.mimeType(forPath: "/a/b.PNG"), "image/png")
        XCTAssertEqual(ImageContent.mimeType(forPath: "/a/b.heic"), "image/heic")
        XCTAssertEqual(ImageContent.mimeType(forPath: "/a/b.webp"), "image/webp")
        XCTAssertEqual(ImageContent.mimeType(forPath: "/a/b.jpg"), "image/jpeg")
    }

    /// 1×1 PNG 压成 JPEG data URL，供视觉接口使用。
    func testImagePayloadJPEGFromTinyPNG() throws {
        let png = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pi-img-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("t.png").path
        try png.write(to: URL(fileURLWithPath: path))
        let jpeg = ImagePayload.jpegData(fromPath: path)
        XCTAssertNotNil(jpeg)
        XCTAssertGreaterThan(jpeg?.count ?? 0, 0)
        let dataURL = try XCTUnwrap(ImagePayload.dataURL(fromPath: path))
        XCTAssertTrue(dataURL.hasPrefix("data:image/jpeg;base64,"))
        XCTAssertNil(ImagePayload.jpegData(fromPath: "/no/such/file.png"))
    }

    /// 验证 agent 能从已有历史恢复后继续。
    func testAgentResumeFromHistory() async {
        let history: [Message] = [.user("之前的问题"), Message(role: .assistant, content: [.text("之前的回答")], stopReason: .endTurn)]
        let agent = Agent(llm: EchoLLM(), systemPrompt: "t", tools: [], history: history)
        let exported = await agent.exportHistory()
        XCTAssertEqual(exported.count, 2)
    }

    func testHTMLStrip() {
        let html = "<html><head><style>body{color:red}</style></head><body><h1>标题</h1><script>alert(1)</script><p>正文&amp;内容</p></body></html>"
        let text = HTTPFetchTool.stripHTML(html)
        XCTAssertTrue(text.contains("标题"))
        XCTAssertTrue(text.contains("正文&内容"))
        XCTAssertFalse(text.contains("alert"), "script 内容应被移除")
        XCTAssertFalse(text.contains("color:red"), "style 内容应被移除")
        XCTAssertFalse(text.contains("<"), "标签应被移除")
    }

    func testFetchRejectsNonHTTP() async {
        let tool = HTTPFetchTool()
        do {
            _ = try await tool.execute(arguments: ["url": .string("file:///etc/passwd")])
            XCTFail("应拒绝 file:// 协议")
        } catch {
            // 预期抛错
        }
    }
}

/// 一个啥也不做、直接回一句固定话的假模型，用于恢复测试。
final class EchoLLM: LLMClient {
    func stream(systemPrompt: String, messages: [Message], tools: [any Tool],
                onTextDelta: @Sendable (String) -> Void) async throws -> Message {
        Message(role: .assistant, content: [.text("ok")], stopReason: .endTurn)
    }
}
