import Foundation
import OSLog

/// 本地 GGUF 模型管理：下载到沙箱、列出、删除。
///
/// 目录约定：Documents/Models/<name>.gguf —— 与 makeLLM() 里加载路径一致。
/// 下载用 URLSessionDownloadTask（后台流式写盘 + 进度回调），gguf 动辄数百 MB，
/// 不能整包读进内存，也不能用 AsyncBytes 逐字节（太慢）。
@MainActor
final class ModelStore: NSObject, ObservableObject {
    static let shared = ModelStore()

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "PiAgent", category: "ModelStore")
    private let dir: URL

    /// 已安装的本地模型（文件名，不含 .gguf 后缀）。
    @Published var installed: [InstalledModel] = []
    /// 下载状态：nil = 空闲；否则携带进度。
    @Published var downloading: DownloadState?
    @Published var status: String = ""

    private var session: URLSession!
    private var task: URLSessionDownloadTask?
    private var pendingName: String = ""

    struct InstalledModel: Identifiable, Equatable {
        var id: String { name }
        let name: String        // 不含后缀，= config.localModelId
        let sizeBytes: Int64
        var sizeText: String { ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file) }
    }

    struct DownloadState: Equatable {
        var name: String
        var received: Int64
        var total: Int64        // 0 = 未知
        var fraction: Double { total > 0 ? Double(received) / Double(total) : 0 }
        var receivedText: String { ByteCountFormatter.string(fromByteCount: received, countStyle: .file) }
        var totalText: String { total > 0 ? ByteCountFormatter.string(fromByteCount: total, countStyle: .file) : "?" }
    }

    /// 一些常用的小模型直链（HuggingFace resolve 直链，适合手机跑）。
    struct Preset: Identifiable {
        var id: String { name }
        let name: String        // 落地文件名（不含 .gguf）
        let title: String       // 展示名
        let note: String        // 大小/说明
        let url: String
    }
    let presets: [Preset] = [
        Preset(name: "qwen2.5-0.5b-instruct-q4km",
               title: "Qwen2.5 0.5B Instruct (Q4_K_M)",
               note: "约 400 MB · 最轻，几乎任意 iPhone 都能跑",
               url: "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf"),
        Preset(name: "qwen2.5-1.5b-instruct-q4km",
               title: "Qwen2.5 1.5B Instruct (Q4_K_M)",
               note: "约 1 GB · 质量更好，需较新机型",
               url: "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf"),
        Preset(name: "gemma-2-2b-it-q4km",
               title: "Gemma 2 2B Instruct (Q4_K_M)",
               note: "约 1.7 GB · 更强，需 6GB+ 内存机型",
               url: "https://huggingface.co/bartowski/gemma-2-2b-it-GGUF/resolve/main/gemma-2-2b-it-Q4_K_M.gguf"),
    ]

    private override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = docs.appendingPathComponent("Models", isDirectory: true)
        super.init()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForResource = 3600   // 大文件，给 1 小时
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        refresh()
    }

    /// 重新扫描已安装的 .gguf。
    func refresh() {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        installed = items
            .filter { $0.pathExtension.lowercased() == "gguf" }
            .map { url in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return InstalledModel(name: url.deletingPathExtension().lastPathComponent, sizeBytes: Int64(size))
            }
            .sorted { $0.name < $1.name }
    }

    func delete(_ model: InstalledModel) {
        let url = dir.appendingPathComponent("\(model.name).gguf")
        try? FileManager.default.removeItem(at: url)
        refresh()
    }

    func modelPath(for name: String) -> URL {
        dir.appendingPathComponent("\(name).gguf")
    }

    // MARK: 下载

    /// 从直链下载 gguf。name 为落地文件名（不含 .gguf）；为空则用 URL 末段。
    func startDownload(from urlString: String, name suggested: String? = nil) {
        guard downloading == nil else { status = "已有下载进行中"; return }
        let raw = urlString.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: raw), url.scheme?.hasPrefix("http") == true else {
            status = "无效链接"; return
        }
        var name = suggested ?? url.deletingPathExtension().lastPathComponent
        name = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: " ", with: "_")
        if name.isEmpty { name = "model" }

        pendingName = name
        status = ""
        downloading = DownloadState(name: name, received: 0, total: 0)
        Self.logger.info("开始下载模型 \(name, privacy: .public)")

        let t = session.downloadTask(with: url)
        task = t
        t.resume()
    }

    func cancelDownload() {
        task?.cancel()
        task = nil
        downloading = nil
        status = "已取消"
    }
}

// MARK: URLSessionDownloadDelegate

extension ModelStore: URLSessionDownloadDelegate {
    /// 进度回调（后台线程）。切回主线程更新 UI。
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        Task { @MainActor in
            guard var d = downloading else { return }
            d.received = totalBytesWritten
            d.total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : 0
            downloading = d
        }
    }

    /// 下载完成：delegate 给的临时文件必须在此回调内同步移动走（回调返回后即删）。
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        let fm = FileManager.default
        // 同步把临时文件挪到我们自己的临时位置（此时还不知道最终 dir 需切主线程，但先保命）
        let staged = fm.temporaryDirectory.appendingPathComponent("ggufdl-\(UUID().uuidString)")
        try? fm.moveItem(at: location, to: staged)
        Task { @MainActor in
            self.finishDownload(staged: staged, response: downloadTask.response)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }   // 成功由 didFinishDownloadingTo 处理
        Task { @MainActor in
            if (error as NSError).code == NSURLErrorCancelled {
                self.status = "已取消"
            } else {
                self.status = "下载失败：\(error.localizedDescription)"
                Self.logger.error("模型下载失败：\(error.localizedDescription, privacy: .public)")
            }
            self.downloading = nil
            self.task = nil
        }
    }

    private func finishDownload(staged: URL, response: URLResponse?) {
        let fm = FileManager.default
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? fm.removeItem(at: staged)
            downloading = nil
            task = nil
            status = "下载失败：HTTP \(http.statusCode)"
            return
        }
        let dest = dir.appendingPathComponent("\(pendingName).gguf")
        try? fm.removeItem(at: dest)
        do {
            try fm.moveItem(at: staged, to: dest)
            status = "下载完成：\(pendingName)"
            Self.logger.info("模型下载完成 \(self.pendingName, privacy: .public)")
        } catch {
            try? fm.removeItem(at: staged)
            status = "保存失败：\(error.localizedDescription)"
        }
        downloading = nil
        task = nil
        refresh()
    }
}
