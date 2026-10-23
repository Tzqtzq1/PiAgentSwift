import XCTest
@testable import PiAgentKit

final class SERPSearchTests: XCTestCase {

    func testCollectQueriesFromArray() {
        let args: [String: JSONValue] = [
            "queries": .array([.string("Swift"), .string("  WKWebView  "), .string("")]),
        ]
        XCTAssertEqual(SERPSearch.collectQueries(from: args), ["Swift", "WKWebView"])
    }

    func testCollectQueriesAcceptsLegacyQuery() {
        let args: [String: JSONValue] = ["query": .string("必应搜索")]
        XCTAssertEqual(SERPSearch.collectQueries(from: args), ["必应搜索"])
    }

    func testCollectQueriesMergesAndDedupes() {
        let args: [String: JSONValue] = [
            "queries": .array([.string("Swift"), .string("swift")]),
            "query": .string("Swift"),
        ]
        XCTAssertEqual(SERPSearch.collectQueries(from: args), ["Swift"])
    }

    func testCollectQueriesCapsAtMax() {
        let many = (1...8).map { JSONValue.string("q\($0)") }
        let args: [String: JSONValue] = ["queries": .array(many)]
        let got = SERPSearch.collectQueries(from: args)
        XCTAssertEqual(got.count, SERPSearch.maxQueries)
        XCTAssertEqual(got.first, "q1")
        XCTAssertEqual(got.last, "q5")
    }

    func testParseDDGExtractsRealURLAndSnippet() {
        let html = """
        <div class="result">
          <a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fswift.org&amp;rut=abc">The <b>Swift</b> Language</a>
          <a class="result__snippet">Apple's programming language.</a>
        </div>
        <div class="result">
          <a class="result__a" href="https://developer.apple.com/swift/">Swift.org — Apple Developer</a>
          <a class="result__snippet">Download Swift.</a>
        </div>
        """
        let items = SERPSearch.parseDDG(html, limit: 8)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].title, "The Swift Language")
        XCTAssertEqual(items[0].url, "https://swift.org")
        XCTAssertEqual(items[0].snippet, "Apple's programming language.")
        XCTAssertEqual(items[1].url, "https://developer.apple.com/swift/")
        XCTAssertEqual(items[1].snippet, "Download Swift.")
    }

    func testParseBingExtractsAlgoResults() {
        let html = """
        <ol id="b_results">
          <li class="b_algo">
            <h2><a href="https://example.com/swift" h="ID=SERP,5003">Swift 编程语言</a></h2>
            <div class="b_caption"><p>苹果在 2014 年发布的语言。</p></div>
          </li>
          <li class="b_algo">
            <h2><a href="https://swift.org">Swift.org</a></h2>
            <div class="b_algoSlug">官方站点</div>
          </li>
        </ol>
        """
        let items = SERPSearch.parseBing(html, limit: 8)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].title, "Swift 编程语言")
        XCTAssertEqual(items[0].url, "https://example.com/swift")
        XCTAssertTrue(items[0].snippet.contains("2014"))
        XCTAssertEqual(items[1].url, "https://swift.org")
        XCTAssertEqual(items[1].snippet, "官方站点")
    }

    func testParseBaiduExtractsHeadings() {
        let html = """
        <div id="content_left">
          <div class="result c-container">
            <h3 class="t"><a href="http://www.baidu.com/link?url=abc">百度标题<em>Swift</em></a></h3>
            <span class="c-abstract">这是摘要。</span>
          </div>
        </div>
        """
        let items = SERPSearch.parseBaidu(html, limit: 8)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].title, "百度标题 Swift")
        XCTAssertEqual(items[0].url, "http://www.baidu.com/link?url=abc")
        XCTAssertEqual(items[0].snippet, "这是摘要。")
    }

    func testParseRespectsLimit() {
        var html = ""
        for i in 1...6 {
            html += """
            <div class="result">
              <a class="result__a" href="https://example.com/\(i)">Title \(i)</a>
              <a class="result__snippet">Snippet \(i)</a>
            </div>
            """
        }
        XCTAssertEqual(SERPSearch.parseDDG(html, limit: 3).count, 3)
    }

    func testFormatEmptyAndHits() {
        let empty = SERPQueryResult(query: "xyz", engine: "", items: [], note: "超时")
        let hit = SERPQueryResult(
            query: "Swift",
            engine: "Bing",
            items: [SERPItem(title: "T", url: "https://t.example", snippet: "S")]
        )
        let text = SERPSearch.format([empty, hit])
        XCTAssertTrue(text.contains("「xyz」没有搜到结果（超时）"))
        XCTAssertTrue(text.contains("「Swift」的搜索结果（来源：Bing）"))
        XCTAssertTrue(text.contains("https://t.example"))
    }

    func testJSONValueArrayValue() {
        let v = JSONValue.array([.string("a"), .string("b")])
        XCTAssertEqual(v.arrayValue?.count, 2)
        XCTAssertEqual(v.arrayValue?.first?.stringValue, "a")
        XCTAssertNil(JSONValue.string("x").arrayValue)
    }
}
