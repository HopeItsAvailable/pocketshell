import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Configuration for EXIF-preserving JPEG conversion.
public struct JPEGConversionOptions: Equatable, Sendable {
    /// JPEG lossy compression quality in `0.0...1.0` (default `0.85`).
    public var quality: CGFloat
    /// Optional maximum pixel length for the longest edge (default `2048`). `nil` disables downscaling.
    public var maxDimension: Int?

    public init(quality: CGFloat = 0.85, maxDimension: Int? = 2048) {
        self.quality = quality
        self.maxDimension = maxDimension
    }
}

/// Output of `EXIFPreservingJPEGConverter`.
public struct ConvertedImagePayload: Equatable, Sendable {
    public let jpegData: Data
    public let filename: String
    public let width: Int
    public let height: Int
    public let preservedDateTimeOriginal: String?

    public init(
        jpegData: Data,
        filename: String,
        width: Int,
        height: Int,
        preservedDateTimeOriginal: String?
    ) {
        self.jpegData = jpegData
        self.filename = filename
        self.width = width
        self.height = height
        self.preservedDateTimeOriginal = preservedDateTimeOriginal
    }
}

/// Errors thrown while decoding or re-encoding images to EXIF-preserving JPEG.
public enum ImageConversionError: Error, Equatable, Sendable, LocalizedError {
    case invalidImageData
    case failedToDecodeImage
    case failedToEncodeJPEG
    case invalidOptions(String)

    public var errorDescription: String? {
        switch self {
        case .invalidImageData:
            return "The selected image data is empty or unreadable."
        case .failedToDecodeImage:
            return "Could not decode the selected image."
        case .failedToEncodeJPEG:
            return "Could not encode the image as JPEG."
        case let .invalidOptions(reason):
            return "Invalid JPEG conversion options: \(reason)"
        }
    }
}

/// Generates collision-free POSIX-safe image upload filenames: `img-YYYYMMDD-HHMMSS-<4hex>.jpg`.
public enum ImageFilenameGenerator {
    public static func makeFilename(
        date: Date = .now,
        randomHex: () -> String = defaultRandomHex
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        let second = components.second ?? 0
        let suffix = randomHex().lowercased()

        return String(
            format: "img-%04d%02d%02d-%02d%02d%02d-%@.jpg",
            year,
            month,
            day,
            hour,
            minute,
            second,
            suffix
        )
    }

    public static func defaultRandomHex() -> String {
        String(format: "%04x", UInt16.random(in: 0...UInt16.max))
    }
}

/// Converts HEIC, PNG, JPEG, and other ImageIO-supported images into upright JPEG files
/// while strictly preserving EXIF (`DateTimeOriginal`, `DateTimeDigitized`, camera tags)
/// and camera/device TIFF metadata (normalizing orientation to upright), and stripping GPS and source IPTC metadata.
public struct EXIFPreservingJPEGConverter: Sendable {
    private static let preservedTIFFKeys: [String] = [
        kCGImagePropertyTIFFMake as String,
        kCGImagePropertyTIFFModel as String,
        kCGImagePropertyTIFFSoftware as String,
        kCGImagePropertyTIFFDateTime as String,
        kCGImagePropertyTIFFXResolution as String,
        kCGImagePropertyTIFFYResolution as String,
        kCGImagePropertyTIFFResolutionUnit as String
    ]

    public init() {}

    public func convert(
        imageData: Data,
        options: JPEGConversionOptions = .init(),
        date: Date = .now,
        randomHex: () -> String = ImageFilenameGenerator.defaultRandomHex
    ) throws -> ConvertedImagePayload {
        guard !imageData.isEmpty else {
            throw ImageConversionError.invalidImageData
        }

        if let maxDimension = options.maxDimension, maxDimension <= 0 {
            throw ImageConversionError.invalidOptions("maxDimension must be greater than zero.")
        }

        let clampedQuality = min(max(options.quality.isFinite ? options.quality : 0.85, 0.0), 1.0)

        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            throw ImageConversionError.invalidImageData
        }

        let sourceProperties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let sourceWidth = (sourceProperties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue
        let sourceHeight = (sourceProperties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue
        let sourceOrientation = (sourceProperties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1

        let outputCGImage = try decodeAndOrientImage(
            from: source,
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            sourceOrientation: sourceOrientation,
            maxDimension: options.maxDimension
        )

        let preservedDateTimeOriginal =
            (sourceProperties[kCGImagePropertyExifDictionary as String] as? [String: Any])?[
                kCGImagePropertyExifDateTimeOriginal as String
            ] as? String

        let destinationProperties = Self.sanitizedDestinationProperties(
            from: sourceProperties,
            orientation: 1,
            compressionQuality: Double(clampedQuality),
            outputPixelSize: (width: outputCGImage.width, height: outputCGImage.height)
        )

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageConversionError.failedToEncodeJPEG
        }

        CGImageDestinationAddImage(destination, outputCGImage, destinationProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ImageConversionError.failedToEncodeJPEG
        }

        let filename = ImageFilenameGenerator.makeFilename(date: date, randomHex: randomHex)
        return ConvertedImagePayload(
            jpegData: mutableData as Data,
            filename: filename,
            width: outputCGImage.width,
            height: outputCGImage.height,
            preservedDateTimeOriginal: preservedDateTimeOriginal
        )
    }

    static func sanitizedDestinationProperties(
        from sourceProperties: [String: Any],
        orientation: Int,
        compressionQuality: Double,
        outputPixelSize: (width: Int, height: Int)? = nil
    ) -> [String: Any] {
        // CGImageDestinationAddImage starts with empty metadata, so omitting GPS and IPTC
        // strips them cleanly without triggering ImageIO CFNull/EXIF timestamp corruption.
        var destinationProperties: [String: Any] = [
            kCGImageDestinationLossyCompressionQuality as String: compressionQuality,
            kCGImagePropertyOrientation as String: orientation
        ]

        // Preserve EXIF dictionary (DateTimeOriginal, DateTimeDigitized, exposure/camera tags).
        if var exifDict = sourceProperties[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            if let outputPixelSize {
                if exifDict[kCGImagePropertyExifPixelXDimension as String] != nil {
                    exifDict[kCGImagePropertyExifPixelXDimension as String] = outputPixelSize.width
                }
                if exifDict[kCGImagePropertyExifPixelYDimension as String] != nil {
                    exifDict[kCGImagePropertyExifPixelYDimension as String] = outputPixelSize.height
                }
            }
            destinationProperties[kCGImagePropertyExifDictionary as String] = exifDict
        }

        if let exifAuxDict = sourceProperties[kCGImagePropertyExifAuxDictionary as String] as? [String: Any] {
            destinationProperties[kCGImagePropertyExifAuxDictionary as String] = exifAuxDict
        }

        // Keep only camera/device TIFF keys so ImageIO never carries over IPTC-mirrored fields
        // (such as ImageDescription/Artist/Copyright) that re-synthesize {IPTC} on encode.
        if let sourceTIFF = sourceProperties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            var sanitizedTIFF: [String: Any] = [:]
            for key in preservedTIFFKeys {
                if let value = sourceTIFF[key] {
                    sanitizedTIFF[key] = value
                }
            }
            sanitizedTIFF[kCGImagePropertyTIFFOrientation as String] = orientation
            destinationProperties[kCGImagePropertyTIFFDictionary as String] = sanitizedTIFF
        }

        return destinationProperties
    }

    private func decodeAndOrientImage(
        from source: CGImageSource,
        sourceWidth: Int?,
        sourceHeight: Int?,
        sourceOrientation: Int,
        maxDimension: Int?
    ) throws -> CGImage {
        let longestEdge: Int
        if let sourceWidth, let sourceHeight, sourceWidth > 0, sourceHeight > 0 {
            longestEdge = max(sourceWidth, sourceHeight)
        } else if let direct = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            longestEdge = max(direct.width, direct.height)
            let needsResize = maxDimension.map { longestEdge > $0 } ?? false
            if !needsResize && sourceOrientation == 1 {
                return direct
            }
        } else {
            throw ImageConversionError.failedToDecodeImage
        }

        let needsResize = maxDimension.map { longestEdge > $0 } ?? false
        let needsTransform = sourceOrientation != 1

        if needsResize || needsTransform {
            let targetMaxSize = min(longestEdge, maxDimension ?? longestEdge)
            let thumbnailOptions: [String: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                kCGImageSourceCreateThumbnailWithTransform as String: true,
                kCGImageSourceShouldCacheImmediately as String: true,
                kCGImageSourceThumbnailMaxPixelSize as String: targetMaxSize
            ]
            guard let transformed = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                thumbnailOptions as CFDictionary
            ) else {
                throw ImageConversionError.failedToDecodeImage
            }
            return transformed
        }

        guard let fullImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ImageConversionError.failedToDecodeImage
        }
        return fullImage
    }
}
