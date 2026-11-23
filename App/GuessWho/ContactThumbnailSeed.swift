import CoreGraphics
import UIKit

/// The small photo the launch cache keeps for a People row, so the row's
/// photo can paint with the cached list before Contacts answers. See
/// docs/research/contacts-startup-cache.md.
///
/// A seed is the row's displayed thumbnail re-rendered at most 128 px on its
/// longer side (list avatars are 28 pt): JPEG, or PNG when the rendering has
/// any transparent pixel (a crop reaching past the photo's edge), since JPEG
/// would turn transparency black.
enum ContactThumbnailSeed {
    static let maximumPixelSize = 128

    /// The seed bytes for `image`, or nil when it can't be rendered.
    nonisolated static func encode(_ image: UIImage) -> Data? {
        guard let source = image.cgImage, source.width > 0, source.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let scale = min(1, Double(maximumPixelSize) / Double(max(source.width, source.height)))
        let width = max(1, Int((Double(source.width) * scale).rounded()))
        let height = max(1, Int((Double(source.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let rendered = context.makeImage(), let pixels = context.data else { return nil }
        let bytes = pixels.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var transparent = false
        for offset in stride(from: 3, to: width * height * 4, by: 4) where bytes[offset] != 255 {
            transparent = true
            break
        }
        let seed = UIImage(cgImage: rendered)
        return transparent ? seed.pngData() : seed.jpegData(compressionQuality: 0.8)
    }

    /// A seed decoded and ready to draw, so the main thread doesn't decode it.
    nonisolated static func decode(_ data: Data) -> UIImage? {
        UIImage(data: data)?.preparingForDisplay()
    }
}
