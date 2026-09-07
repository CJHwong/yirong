import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageIOHelper {
    /// Writes a JPEG. Photographs taken from the camera are far smaller this
    /// way than as PNG, and the gallery holds a lot of them over time.
    @discardableResult
    public static func saveJPEG(_ image: ImageBuffer, to url: URL, quality: Double = 0.9) -> Bool {
        guard let cgImage = image.makeCGImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, cgImage,
                                   [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    public static func load(_ url: URL) -> ImageBuffer? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // Plain CGImageSourceCreateImageAtIndex ignores the EXIF orientation,
        // so a portrait JPEG loads as a rotated buffer: detection can miss and
        // the gallery would show it sideways. Thumbnail creation with the
        // transform applies the orientation, and a max pixel size taken from
        // the image's own dimensions keeps it at full resolution.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
            as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longestSide = max(max(width, height), 1)
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide
        ] as CFDictionary) else {
            return nil
        }
        return ImageBuffer(cgImage: cgImage)
    }

    @discardableResult
    public static func save(_ image: ImageBuffer, to url: URL) -> Bool {
        guard let cgImage = image.makeCGImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, cgImage, nil)
        return CGImageDestinationFinalize(destination)
    }
}
