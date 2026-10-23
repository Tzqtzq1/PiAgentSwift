import Foundation
import PiAgentKit
#if canImport(WebKit)
import WebKit
#endif

/// 文档转 Markdown 工具。
/// 用户上传文件(Word/PPT/Excel/PDF/EPUB 等)后，用 anydoc WASM 在 WKWebView 里本地转换，
/// 把得到的 Markdown 文本作为 tool result 回喂给模型。文件不出设备。
@MainActor
struct DocumentConvertTool: Tool {
    let name = "read_document"
    let description = "读取用户上传的文档文件(Word/PPT/Excel/PDF/EPUB/CSV等)，将其转换为文本内容返回。当用户发送了一个文件附件时使用此工具。"
    var exclusive: Bool { true }

    let parametersSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "file_path": .object([
                "type": .string("string"),
                "description": .string("文件的本地路径"),
            ]),
        ]),
        "required": .array([.string("file_path")]),
    ])

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let path = arguments["file_path"]?.stringValue, !path.isEmpty else {
            throw ToolError.missingArgument("file_path")
        }

        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            return ToolResult(text: "文件不存在：\(path)")
        }

        let data = try Data(contentsOf: url)
        let ext = url.pathExtension.lowercased()

        // 对 txt/md 直接读文本
        if ["txt", "md", "markdown", "json", "xml", "html", "css", "js", "swift", "py"].contains(ext) {
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) ?? "[无法解码文件内容]"
            let truncated = text.count > 30000 ? String(text.prefix(30000)) + "\n\n…（内容截断，共 \(text.count) 字符）" : text
            return ToolResult(text: truncated)
        }

        #if canImport(WebKit)
        let markdown = try await convertWithAnydocWASM(data: data, ext: ext)
        let truncated = markdown.count > 30000 ? String(markdown.prefix(30000)) + "\n\n…（内容截断，共 \(markdown.count) 字符）" : markdown
        return ToolResult(text: truncated)
        #else
        return ToolResult(text: "当前平台不支持文档转换")
        #endif
    }

    #if canImport(WebKit)
    private func convertWithAnydocWASM(data: Data, ext: String) async throws -> String {
        let base64 = data.base64EncodedString()

        let html = """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8">
        <script type="module">
        import init, { toMarkdownBytes } from 'https://cdn.jsdelivr.net/npm/@firecrawl/anydoc-wasm@latest/anydoc_wasm.js';

        async function convert() {
            try {
                await init();
                const b64 = document.getElementById('payload').textContent;
                const bytes = Uint8Array.from(atob(b64), c => c.charCodeAt(0));
                const ext = document.getElementById('ext').textContent.trim();
                const md = toMarkdownBytes(bytes, ext || undefined);
                window.webkit.messageHandlers.result.postMessage(JSON.stringify({ok: true, md: md}));
            } catch(e) {
                window.webkit.messageHandlers.result.postMessage(JSON.stringify({ok: false, error: e.message || String(e)}));
            }
        }
        convert();
        </script>
        </head>
        <body>
        <pre id="payload" style="display:none">\(base64)</pre>
        <pre id="ext" style="display:none">\(ext)</pre>
        </body></html>
        """

        return try await withCheckedThrowingContinuation { continuation in
            let config = WKWebViewConfiguration()
            let handler = WASMResultHandler(continuation: continuation)
            config.userContentController.add(handler, name: "result")
            // 允许跨域加载 CDN WASM
            config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")

            let webView = WKWebView(frame: .zero, configuration: config)
            handler.webView = webView
            webView.loadHTMLString(html, baseURL: URL(string: "https://localhost"))

            // 超时兜底
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                handler.timeout()
            }
        }
    }
    #endif
}

#if canImport(WebKit)
@MainActor
private class WASMResultHandler: NSObject, WKScriptMessageHandler {
    private var continuation: CheckedContinuation<String, any Error>?
    var webView: WKWebView?

    init(continuation: CheckedContinuation<String, any Error>) {
        self.continuation = continuation
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let cont = continuation else { return }
        continuation = nil

        guard let body = message.body as? String,
              let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            cont.resume(throwing: DocumentConvertError.parseFailed)
            cleanup()
            return
        }

        if let ok = json["ok"] as? Bool, ok, let md = json["md"] as? String {
            cont.resume(returning: md)
        } else {
            let err = json["error"] as? String ?? "未知转换错误"
            cont.resume(throwing: DocumentConvertError.conversionFailed(err))
        }
        cleanup()
    }

    func timeout() {
        guard let cont = continuation else { return }
        continuation = nil
        cont.resume(throwing: DocumentConvertError.timeout)
        cleanup()
    }

    private func cleanup() {
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "result")
        webView = nil
    }
}

enum DocumentConvertError: Error, LocalizedError {
    case parseFailed
    case conversionFailed(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .parseFailed: return "WASM 返回结果解析失败"
        case .conversionFailed(let msg): return "文档转换失败：\(msg)"
        case .timeout: return "文档转换超时（30秒）"
        }
    }
}
#endif
