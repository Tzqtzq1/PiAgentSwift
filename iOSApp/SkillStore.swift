import Foundation
import Compression
import OSLog
import PiAgentKit

/// Skill 管理：从链接下载安装 skill 到沙箱，扫目录发现，每 skill 独立开关。
///
/// 思路照搬 OpenCode 的 skill discovery：**下载文件到约定目录 → 扫目录发现**。
/// 目录结构：Documents/Skills/<name>/SKILL.md（+ 可选 references/scripts 等子文件）。
///
/// 支持三种链接（自动识别）：
///   1. 单个 .md 直链（raw.githubusercontent.com/.../SKILL.md）→ 直接存
///   2. GitHub blob 链接（github.com/u/r/blob/main/SKILL.md）→ 自动转 raw 下载
///   3. .zip 压缩包 / GitHub 仓库链接 → 下载 zip 解压（含子文件）
@MainActor
final class SkillStore: ObservableObject {
    static let shared = SkillStore()

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "PiAgent", category: "SkillStore")
    private let dir: URL
    private let enabledKey = "enabledSkills"

    /// 已启用的 skill 名集合（持久化）。默认新装的 skill 启用。
    @Published var enabledNames: Set<String>
    /// 当前已安装的 skill（扫目录得到）。
    @Published var installed: [Skill] = []
    @Published var status: String = ""

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = docs.appendingPathComponent("Skills", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        enabledNames = Set(UserDefaults.standard.stringArray(forKey: "enabledSkills") ?? [])
        refresh()
    }

    /// 重新扫描已安装的 skill。
    func refresh() {
        installed = SkillRegistry.discover(in: dir).skills
    }

    /// 已启用的 skill（供 agent 加载）。
    func enabledSkills() -> [Skill] {
        installed.filter { enabledNames.contains($0.name) }
    }

    func isEnabled(_ name: String) -> Bool { enabledNames.contains(name) }

    func toggle(_ name: String, on: Bool) {
        if on { enabledNames.insert(name) } else { enabledNames.remove(name) }
        UserDefaults.standard.set(Array(enabledNames), forKey: enabledKey)
    }

    func delete(_ skill: Skill) {
        // skill.location 是 SKILL.md 的路径，删它所在的目录
        if let loc = skill.location {
            let skillDir = URL(fileURLWithPath: loc).deletingLastPathComponent()
            try? FileManager.default.removeItem(at: skillDir)
        }
        enabledNames.remove(skill.name)
        UserDefaults.standard.set(Array(enabledNames), forKey: enabledKey)
        refresh()
    }

    // MARK: 安装

    /// 从链接安装 skill。自动识别 .md / GitHub / .zip。
    func install(from urlString: String) async {
        let raw = urlString.trimmingCharacters(in: .whitespaces)
        guard let url = Self.normalize(raw) else { status = "无效链接"; return }
        status = "下载中…"
        do {
            let (data, resp) = try await URLSession.shared.data(from: url)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                status = "下载失败：HTTP \(http.statusCode)"; return
            }
            let isZip = url.pathExtension.lowercased() == "zip" || data.starts(with: [0x50, 0x4B]) // "PK"
            if isZip {
                try installZip(data)
            } else {
                try installMarkdown(data)
                refresh()
                status = "安装成功"
            }
        } catch {
            Self.logger.error("skill 安装失败：\(error.localizedDescription, privacy: .public)")
            status = "安装失败：\(error.localizedDescription)"
        }
    }

    /// 单个 .md：解析出 name，存到 Skills/<name>/SKILL.md。
    private func installMarkdown(_ data: Data) throws {
        guard let text = String(data: data, encoding: .utf8),
              let skill = SkillRegistry.parse(markdown: text) else {
            throw SkillError.notASkill
        }
        let sub = dir.appendingPathComponent(safeName(skill.name), isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try data.write(to: sub.appendingPathComponent("SKILL.md"))
        enabledNames.insert(skill.name)   // 新装默认启用
        UserDefaults.standard.set(Array(enabledNames), forKey: enabledKey)
    }

    // MARK: zip 多 skill 选择

    /// zip 里发现的一个候选 skill（供用户勾选）。
    struct SkillChoice: Identifiable {
        let id = UUID()
        let name: String
        let description: String
        let sourceDir: URL   // 解压后该 skill 所在目录
    }
    /// 待用户选择的候选（>1 个 skill 时非空，UI 弹选择列表）。
    @Published var pendingChoices: [SkillChoice] = []
    /// 解压 staging 目录（选择期间保留，选完清理）。
    private var stagingDir: URL?

    /// zip：解压 → 扫出**所有** SKILL.md。
    /// - 0 个：报错；1 个：直接装；多个：暴露 pendingChoices 让用户选。
    private func installZip(_ data: Data) throws {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("skillunzip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try MiniUnzip.extract(data: data, to: staging)

        let mds = findAllSkillMD(in: staging)
        var choices: [SkillChoice] = []
        for md in mds {
            guard let text = try? String(contentsOf: md, encoding: .utf8),
                  let skill = SkillRegistry.parse(markdown: text) else { continue }
            choices.append(SkillChoice(name: skill.name, description: skill.description,
                                       sourceDir: md.deletingLastPathComponent()))
        }

        if choices.isEmpty {
            try? FileManager.default.removeItem(at: staging)
            throw SkillError.noSkillInZip
        }
        if choices.count == 1 {
            try copySkill(choices[0])
            try? FileManager.default.removeItem(at: staging)
            refresh()
            status = "安装成功"
            return
        }
        // 多个：保留 staging，弹选择
        stagingDir = staging
        pendingChoices = choices
        status = "发现 \(choices.count) 个 skill，请选择要安装的"
    }

    /// 用户选完后调用：装选中的候选。
    func installChoices(_ selected: [SkillChoice]) {
        for c in selected { try? copySkill(c) }
        if let s = stagingDir { try? FileManager.default.removeItem(at: s) }
        stagingDir = nil
        pendingChoices = []
        refresh()
        status = "已安装 \(selected.count) 个 skill"
    }

    /// 取消选择（清理 staging）。
    func cancelChoices() {
        if let s = stagingDir { try? FileManager.default.removeItem(at: s) }
        stagingDir = nil
        pendingChoices = []
        status = ""
    }

    private func copySkill(_ c: SkillChoice) throws {
        let dest = dir.appendingPathComponent(safeName(c.name), isDirectory: true)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: c.sourceDir, to: dest)
        enabledNames.insert(c.name)
        UserDefaults.standard.set(Array(enabledNames), forKey: enabledKey)
    }

    /// 扫出所有 SKILL.md。
    private func findAllSkillMD(in root: URL) -> [URL] {
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var out: [URL] = []
        for case let u as URL in en where u.lastPathComponent.uppercased() == "SKILL.MD" { out.append(u) }
        return out
    }

    private func safeName(_ n: String) -> String {
        n.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: " ", with: "-")
    }

    /// 链接规范化：GitHub blob → raw；GitHub 仓库根 → 整仓 zip。
    static func normalize(_ s: String) -> URL? {
        var str = s
        // github.com/u/r/blob/main/path → raw.githubusercontent.com/u/r/main/path
        if str.contains("github.com"), str.contains("/blob/") {
            str = str.replacingOccurrences(of: "github.com", with: "raw.githubusercontent.com")
                     .replacingOccurrences(of: "/blob/", with: "/")
        }
        // github.com/u/r （仓库根，无 blob）→ 下载 main 分支 zip
        else if let m = str.range(of: #"^https?://github\.com/([^/]+)/([^/?#]+)/?$"#, options: .regularExpression) {
            let path = String(str[m]).replacingOccurrences(of: "https://github.com/", with: "")
                .replacingOccurrences(of: "http://github.com/", with: "")
            let parts = path.split(separator: "/")
            if parts.count >= 2 {
                str = "https://github.com/\(parts[0])/\(parts[1])/archive/refs/heads/main.zip"
            }
        }
        return URL(string: str)
    }

    enum SkillError: LocalizedError {
        case notASkill, noSkillInZip
        var errorDescription: String? {
            switch self {
            case .notASkill: return "文件不是有效的 skill（缺少 name frontmatter）"
            case .noSkillInZip: return "压缩包里找不到 SKILL.md"
            }
        }
    }
}

/// 最小 zip 解压：iOS 无内置 unzip API，这里自己解析 zip 容器 + Compression 解 deflate。
/// 支持 store(0) 和 deflate(8) 两种压缩方式（覆盖 GitHub zip 和大多数工具生成的 zip）。
enum MiniUnzip {
    static func extract(data: Data, to dest: URL) throws {
        let bytes = [UInt8](data)
        // 从 End Of Central Directory 找 central directory 偏移
        guard let eocd = findEOCD(bytes) else { throw Err.badZip }
        var offset = readUInt32(bytes, eocd + 16)          // central dir 起始偏移
        let count = readUInt16(bytes, eocd + 10)           // entry 数

        let fm = FileManager.default
        for _ in 0..<count {
            guard offset + 46 <= bytes.count, readUInt32(bytes, offset) == 0x02014b50 else { break }
            let method = readUInt16(bytes, offset + 10)
            let compSize = Int(readUInt32(bytes, offset + 20))
            let uncompSize = Int(readUInt32(bytes, offset + 24))
            let nameLen = Int(readUInt16(bytes, offset + 28))
            let extraLen = Int(readUInt16(bytes, offset + 30))
            let commentLen = Int(readUInt16(bytes, offset + 32))
            let localOffset = Int(readUInt32(bytes, offset + 42))
            let name = String(bytes: bytes[(offset+46)..<(offset+46+nameLen)], encoding: .utf8) ?? ""
            offset += 46 + nameLen + extraLen + commentLen

            // 定位 local header 拿真实数据起点
            guard localOffset + 30 <= bytes.count, readUInt32(bytes, localOffset) == 0x04034b50 else { continue }
            let lNameLen = Int(readUInt16(bytes, localOffset + 26))
            let lExtraLen = Int(readUInt16(bytes, localOffset + 28))
            let dataStart = localOffset + 30 + lNameLen + lExtraLen
            guard dataStart + compSize <= bytes.count else { continue }

            let fileURL = dest.appendingPathComponent(name)
            if name.hasSuffix("/") {   // 目录
                try? fm.createDirectory(at: fileURL, withIntermediateDirectories: true)
                continue
            }
            try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            let comp = Array(bytes[dataStart..<dataStart+compSize])
            let out: Data
            if method == 0 {                      // store
                out = Data(comp)
            } else if method == 8 {               // deflate
                out = try inflate(comp, expected: uncompSize)
            } else {
                continue                          // 不支持的压缩方式，跳过
            }
            try? out.write(to: fileURL)
        }
    }

    /// raw deflate 解压（zip 用的是无 zlib 头的 raw deflate）。
    private static func inflate(_ input: [UInt8], expected: Int) throws -> Data {
        let cap = max(expected, input.count * 4, 4096)
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
        defer { dst.deallocate() }
        let n = input.withUnsafeBufferPointer { src in
            compression_decode_buffer(dst, cap, src.baseAddress!, input.count, nil, COMPRESSION_ZLIB)
        }
        guard n > 0 else { throw Err.inflateFailed }
        return Data(bytes: dst, count: n)
    }

    private static func findEOCD(_ b: [UInt8]) -> Int? {
        // EOCD 签名 0x06054b50，从尾部往前找
        guard b.count >= 22 else { return nil }
        var i = b.count - 22
        while i >= 0 {
            if readUInt32(b, i) == 0x06054b50 { return i }
            i -= 1
        }
        return nil
    }

    private static func readUInt16(_ b: [UInt8], _ o: Int) -> Int {
        Int(b[o]) | (Int(b[o+1]) << 8)
    }
    private static func readUInt32(_ b: [UInt8], _ o: Int) -> Int {
        Int(b[o]) | (Int(b[o+1]) << 8) | (Int(b[o+2]) << 16) | (Int(b[o+3]) << 24)
    }

    enum Err: Error { case badZip, inflateFailed }
}
