import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// 把本地图片压成视觉 API 能吃的 JPEG data URL。
/// DeepSeek / OpenAI 兼容接口要求 `image_url.url` 为 `data:image/jpeg;base64,...` 或 https 链接。
public enum ImagePayload {
    public static let maxPixelSize = 1536
    public static let jpegQuality: CGFloat = 0.72

    /// `data:image/jpeg;base64,...`；读失败返回 nil。
    public static func dataURL(fromPath path: String) -> String? {
        guard let jpeg = jpegData(fromPath: path), !jpeg.isEmpty else { return nil }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }

    public static func jpegData(fromPath path: String) -> Data? {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        let destData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            destData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let destOpts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: jpegQuality]
        CGImageDestinationAddImage(dest, cg, destOpts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return destData as Data
    }
}
