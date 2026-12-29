import CoreGraphics
import Foundation
import ImageIO

/// A changed picture before and after; a side is nil where the file did not exist.
public struct ImageDiff: Equatable {
    public let before: ImageVersion?
    public let after: ImageVersion?

    /// Whether a side has a picture, or one too large to show. Pointers alone read better as the text they are.
    public var isShown: Bool {
        [before, after].contains { side in
            switch side {
            case .picture, .tooManyBytes, .tooManyPixels: return true
            case .lfsPointer, .notAPicture, nil: return false
            }
        }
    }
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
    private static let extensions: Set = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "ico"]

    static func isNamedLikeOne(_ path: String) -> Bool { extensions.contains((path as NSString).pathExtension.lowercased()) }
}

extension ImageVersion {
    init(_ content: FileContent) throws {
        switch content {
        case .data(let data), .start(let data): try self.init(data)
        case .tooManyBytes(let bytes): self = .tooManyBytes(bytes)
        case .link, .notAFile: self = .notAPicture
        }
    }

    /// A decode cannot be stopped once begun, and a large picture takes a second and hundreds of megabytes. One runs
    /// at a time, so quick clicks through a folder of them leave no pile of decodes nobody waits for.
    private static let decoding = DispatchSemaphore(value: 1)

    init(_ data: Data) throws {
        guard !data.starts(with: Data("version https://git-lfs.github.com/spec/".utf8)) else {
            self = .lfsPointer
            return
        }
        while Self.decoding.wait(timeout: .now() + 0.05) == .timedOut { try Task.checkCancellation() }
        defer { Self.decoding.signal() }
        try Task.checkCancellation()
        self = .notAPicture
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return }
        // A HEIC may hold several pictures and names the one it is shown by.
        let primary = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, primary, nil) as? [CFString: Any],
              var width = properties[kCGImagePropertyPixelWidth] as? Int, var height = properties[kCGImagePropertyPixelHeight] as? Int else { return }
        // Orientations 5 to 8 lie on their side.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        if orientation > 4 { swap(&width, &height) }
        guard width <= Self.pixelLimit / max(height, 1) else {
            self = .tooManyPixels(width: width, height: height)
            return
        }
        // Asked to turn or shrink a HEIC's picture, ImageIO also makes it no larger than the first one in the file,
        // so it is asked only where there is something to do.
        // shortcut: a photo on its side or a very large one still comes out small after a smaller picture in the
        // same file; draw it here if that ever turns up.
        var options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true]
        if orientation != 1 { options[kCGImageSourceCreateThumbnailWithTransform] = true }
        if max(width, height) > Self.shownSide { options[kCGImageSourceThumbnailMaxPixelSize] = Self.shownSide }
        guard Self.isWhole(data, source), let image = CGImageSourceCreateThumbnailAtIndex(source, primary, options as CFDictionary) else { return }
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
