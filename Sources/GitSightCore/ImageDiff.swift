import CoreGraphics
import Foundation
import ImageIO

/// A changed picture before and after; a side is nil where the file did not exist.
public struct ImageDiff: Equatable {
    public let before: ImageVersion?
    public let after: ImageVersion?
}

/// One version of a file named like a picture.
public enum ImageVersion: Equatable {
    /// The image is scaled down for the screen; the width and height are the picture's own, in pixels.
    case picture(CGImage, width: Int, height: Int, bytes: Int)
    /// Larger than `byteLimit`, so it was not read.
    case tooManyBytes(Int)
    /// Larger than `pixelLimit`, so it was not decoded.
    case tooManyPixels(width: Int, height: Int)
    /// Git LFS keeps the picture elsewhere; git holds a few lines of text that name it.
    case lfsPointer
    case notAPicture

    public static let byteLimit = 20_000_000
    /// ImageIO decodes some formats whole before scaling them down, a GIF at 8 bytes a pixel.
    public static let pixelLimit = 100_000_000
    /// The longest side kept in memory, about as many pixels as the pane has on a large screen.
    private static let shownSide = 3072

    /// The formats shown as pictures. An SVG is text, and its diff says more.
    static let extensions: Set = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "ico"]
}

extension ImageVersion {
    /// The picture in a worktree's folder; nil where there is no file. A symbolic link is not followed:
    /// git holds only its path, and its target may be anywhere on the disk.
    init?(fileAt url: URL) throws {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        guard attributes[.type] as? FileAttributeType == .typeRegular, let size = attributes[.size] as? Int else {
            self = .notAPicture
            return
        }
        self = size > Self.byteLimit ? .tooManyBytes(size) : Self(try Data(contentsOf: url))
    }

    init(_ data: Data) {
        guard !data.starts(with: Data("version https://git-lfs.github.com/spec/".utf8)) else {
            self = .lfsPointer
            return
        }
        self = .notAPicture
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = properties[kCGImagePropertyPixelWidth] as? Int, var height = properties[kCGImagePropertyPixelHeight] as? Int else { return }
        // Orientations 5 to 8 lie on their side.
        if properties[kCGImagePropertyOrientation] as? Int ?? 1 > 4 { swap(&width, &height) }
        guard width <= Self.pixelLimit / max(height, 1) else {
            self = .tooManyPixels(width: width, height: height)
            return
        }
        guard Self.isWhole(data, source), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.shownSide
        ] as CFDictionary) else { return }
        self = .picture(image, width: width, height: height, bytes: data.count)
    }

    /// ImageIO draws what is left of a file cut short and does not say so. A PNG and a JPEG mark their end after
    /// the last of their pixels.
    /// shortcut: a HEIC, TIFF or BMP cut short still shows its remains; check their lengths if that misleads anyone.
    private static func isWhole(_ data: Data, _ source: CGImageSource) -> Bool {
        let (pixels, end): (Data, Data)
        switch CGImageSourceGetType(source) as String? {
        case "public.png": (pixels, end) = (Data("IDAT".utf8), Data("IEND".utf8))
        case "public.jpeg": (pixels, end) = (Data([0xFF, 0xDA]), Data([0xFF, 0xD9]))
        default: return true
        }
        guard let last = data.range(of: pixels, options: .backwards) else { return false }
        return data.range(of: end, in: last.upperBound..<data.endIndex) != nil
    }
}
