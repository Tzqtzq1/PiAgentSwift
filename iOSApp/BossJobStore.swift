import Foundation
import Combine
#if canImport(UIKit)
import UIKit
#endif

/// Boss 岗位累积存储：agent 从 Boss 页面抓到的岗位不断累加，去重，最多保留 44 条。
///
/// 为什么这样设计：Boss 无公开 API，岗位靠 agent 在浏览器里 browser_eval 抓下来。
/// 每次搜到的新岗位回填到这里，招聘页展示累积结果，而不是每次清空重来。
/// 持久化到 UserDefaults，App 重开仍在。
@MainActor
final class BossJobStore: ObservableObject {
    static let shared = BossJobStore()

    @Published private(set) var jobs: [JobItem] = []
    private let key = "bossJobs"
    static let maxCount = 44

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([JobItem].self, from: data) {
            jobs = saved
        }
    }

    /// 累加一批新抓到的岗位：按 id（无 id 时按 标题+公司）去重，新岗位插到最前，超 44 条截断。
    func merge(_ incoming: [JobItem]) {
        guard !incoming.isEmpty else { return }
        var seen = Set(jobs.map(Self.dedupKey))
        var fresh: [JobItem] = []
        for j in incoming {
            let k = Self.dedupKey(j)
            if !seen.contains(k) { seen.insert(k); fresh.append(j) }
        }
        guard !fresh.isEmpty else { return }
        jobs = Array((fresh + jobs).prefix(Self.maxCount))   // 新的在前
        persist()
    }

    func clear() { jobs = []; persist() }

    private static func dedupKey(_ j: JobItem) -> String {
        j.url.isEmpty ? "\(j.title)@\(j.company)" : j.url
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(jobs) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// 把用户选的聊天照片拷进沙箱，会话恢复时还能读到。
enum ImageAttachmentStore {
    static var directory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PiAgentImages", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func save(data: Data, fileExtension: String = "jpg") -> String? {
        let ext = fileExtension.isEmpty ? "jpg" : fileExtension.lowercased()
        let dest = directory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        do {
            try data.write(to: dest, options: .atomic)
            return dest.path
        } catch {
            return nil
        }
    }

    /// 相册/文件挑来的图统一转 JPEG，避免 HEIC 扩展名和内容不一致。
    static func savePickedImage(data: Data) -> String? {
        #if canImport(UIKit)
        if let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.85) {
            return save(data: jpeg, fileExtension: "jpg")
        }
        #endif
        return save(data: data, fileExtension: "jpg")
    }

    #if canImport(UIKit)
    static func saveJPEG(from image: UIImage, quality: CGFloat = 0.85) -> String? {
        guard let data = image.jpegData(compressionQuality: quality) else { return nil }
        return save(data: data, fileExtension: "jpg")
    }
    #endif
}
