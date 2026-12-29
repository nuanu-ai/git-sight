import CoreGraphics
import Foundation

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
    /// Git LFS keeps the picture elsewhere; git holds a line of text that names it.
    case lfsPointer
    case notAPicture

    public static let byteLimit = 20_000_000
    public static let pixelLimit = 100_000_000
}
