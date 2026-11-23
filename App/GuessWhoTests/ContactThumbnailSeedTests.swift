import Foundation
import Testing
import UIKit
@testable import GuessWho

/// The seed photo the launch cache keeps per row
/// (docs/research/contacts-startup-cache.md): at most 128 px, JPEG unless the
/// rendering has transparency, and it must decode back to what was shown.
@Suite("Contact thumbnail seed")
struct ContactThumbnailSeedTests {
    private static func image(width: Int, height: Int, transparentCorner: Bool = false) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemBlue.setFill()
            var rect = CGRect(origin: .zero, size: size)
            if transparentCorner { rect = rect.insetBy(dx: CGFloat(width) / 4, dy: 0).offsetBy(dx: CGFloat(width) / 4, dy: 0) }
            context.fill(rect)
        }
    }

    private static let jpegMagic: [UInt8] = [0xFF, 0xD8]
    private static let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47]

    @Test("An opaque photo becomes a JPEG no larger than 128 px, keeping its shape")
    func opaqueBecomesSmallJPEG() throws {
        let data = try #require(ContactThumbnailSeed.encode(Self.image(width: 256, height: 128)))
        #expect(Array(data.prefix(2)) == Self.jpegMagic)
        let decoded = try #require(ContactThumbnailSeed.decode(data))
        let cg = try #require(decoded.cgImage)
        #expect(cg.width == 128)
        #expect(cg.height == 64)
    }

    @Test("A photo with transparent pixels becomes a PNG, so they stay transparent")
    func transparencyBecomesPNG() throws {
        let data = try #require(ContactThumbnailSeed.encode(Self.image(width: 200, height: 200, transparentCorner: true)))
        #expect(Array(data.prefix(4)) == Self.pngMagic)
        let decoded = try #require(ContactThumbnailSeed.decode(data))
        #expect(decoded.cgImage?.width == 128)
    }

    @Test("A photo already under the limit is not enlarged")
    func smallPhotoKeepsItsSize() throws {
        let data = try #require(ContactThumbnailSeed.encode(Self.image(width: 40, height: 30)))
        let cg = try #require(ContactThumbnailSeed.decode(data)?.cgImage)
        #expect(cg.width == 40)
        #expect(cg.height == 30)
    }

    @Test("The same photo encodes to the same bytes, so an unchanged seed is never rewritten")
    func encodingIsDeterministic() throws {
        let image = Self.image(width: 300, height: 300)
        #expect(ContactThumbnailSeed.encode(image) == ContactThumbnailSeed.encode(image))
    }

    @Test("Bytes that aren't an image decode to nothing")
    func garbageDecodesToNil() {
        #expect(ContactThumbnailSeed.decode(Data([1, 2, 3, 4])) == nil)
    }
}
