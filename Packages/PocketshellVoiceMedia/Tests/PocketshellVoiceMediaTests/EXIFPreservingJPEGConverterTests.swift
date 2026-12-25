import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import PocketshellVoiceMedia

final class EXIFPreservingJPEGConverterTests: XCTestCase {
    private static let allowedImageIOEXIFShadowIPTCKeys: Set<String> = [
        kCGImagePropertyIPTCDateCreated as String,
        kCGImagePropertyIPTCTimeCreated as String,
        kCGImagePropertyIPTCDigitalCreationDate as String,
        kCGImagePropertyIPTCDigitalCreationTime as String
    ]

    private let converter = EXIFPreservingJPEGConverter()

    func testResizesLargeJPEGAndPreservesEXIFDateTimeOriginalAndTIFFTags() throws {
        let expectedTimestamp = "2026:12:22 14:35:00"
        let sourceData = try makeSyntheticImageData(
            width: 3000,
            height: 1500,
            utType: UTType.jpeg.identifier,
            dateTimeOriginal: expectedTimestamp,
            cameraModel: "iPhone 16 Pro",
            orientation: 1
        )

        let payload = try converter.convert(
            imageData: sourceData,
            options: JPEGConversionOptions(quality: 0.85, maxDimension: 2048),
            date: makeUTCDate(year: 2026, month: 12, day: 23, hour: 1, minute: 2, second: 3),
            randomHex: { "a4f1" }
        )

        XCTAssertEqual(payload.filename, "img-20261223-010203-a4f1.jpg")
        XCTAssertEqual(payload.width, 2048)
        XCTAssertEqual(payload.height, 1024)
        XCTAssertEqual(payload.preservedDateTimeOriginal, expectedTimestamp)

        // Decode output JPEG via ImageIO and verify UTType, dimensions, orientation, and EXIF tags.
        let outputSource = try XCTUnwrap(CGImageSourceCreateWithData(payload.jpegData as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(outputSource) as String?, UTType.jpeg.identifier)

        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(outputSource, 0, nil) as? [String: Any]
        )
        XCTAssertEqual((properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue, 2048)
        XCTAssertEqual((properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue, 1024)
        XCTAssertEqual((properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue, 1)

        let exif = try XCTUnwrap(properties[kCGImagePropertyExifDictionary as String] as? [String: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String, expectedTimestamp)

        let tiff = try XCTUnwrap(properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        XCTAssertEqual(tiff[kCGImagePropertyTIFFModel as String] as? String, "iPhone 16 Pro")
    }

    func testConvertsLargePNGToJPEGPreservingEXIFAndScalingProportionally() throws {
        let expectedTimestamp = "2026:12:22 14:35:00"
        let pngData = try makeSyntheticImageData(
            width: 3000,
            height: 1500,
            utType: UTType.png.identifier,
            dateTimeOriginal: expectedTimestamp,
            cameraModel: "PocketshellTestCam",
            orientation: 1
        )

        let payload = try converter.convert(
            imageData: pngData,
            options: JPEGConversionOptions(quality: 0.85, maxDimension: 2048),
            date: makeUTCDate(year: 2026, month: 12, day: 23, hour: 1, minute: 2, second: 3),
            randomHex: { "12ab" }
        )

        XCTAssertEqual(payload.width, 2048)
        XCTAssertEqual(payload.height, 1024)
        XCTAssertEqual(payload.preservedDateTimeOriginal, expectedTimestamp)

        let outputSource = try XCTUnwrap(CGImageSourceCreateWithData(payload.jpegData as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(outputSource) as String?, UTType.jpeg.identifier)

        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(outputSource, 0, nil) as? [String: Any]
        )
        XCTAssertEqual((properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue, 2048)
        XCTAssertEqual((properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue, 1024)

        let exif = try XCTUnwrap(properties[kCGImagePropertyExifDictionary as String] as? [String: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String, expectedTimestamp)
    }

    func testAppliesEXIFOrientationTransformAndResetsOrientationToUpright() throws {
        let expectedTimestamp = "2026:12:22 18:00:00"
        // Orientation 6 = 90 degrees clockwise; a 1600x800 pixel buffer should become 800x1600 upright.
        let rotatedData = try makeSyntheticImageData(
            width: 1600,
            height: 800,
            utType: UTType.jpeg.identifier,
            dateTimeOriginal: expectedTimestamp,
            cameraModel: "iPhone 16",
            orientation: 6
        )

        let payload = try converter.convert(
            imageData: rotatedData,
            options: JPEGConversionOptions(quality: 0.85, maxDimension: 2048)
        )

        XCTAssertEqual(payload.width, 800)
        XCTAssertEqual(payload.height, 1600)
        XCTAssertEqual(payload.preservedDateTimeOriginal, expectedTimestamp)

        let outputSource = try XCTUnwrap(CGImageSourceCreateWithData(payload.jpegData as CFData, nil))
        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(outputSource, 0, nil) as? [String: Any]
        )
        XCTAssertEqual((properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue, 1)
        let exif = try XCTUnwrap(properties[kCGImagePropertyExifDictionary as String] as? [String: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String, expectedTimestamp)
    }

    func testNoDownscaleWhenUnderMaxDimensionOrMaxDimensionNil() throws {
        let smallData = try makeSyntheticImageData(
            width: 640,
            height: 480,
            utType: UTType.png.identifier,
            dateTimeOriginal: "2026:12:22 09:00:00",
            cameraModel: nil,
            orientation: 1
        )

        let payload = try converter.convert(
            imageData: smallData,
            options: JPEGConversionOptions(quality: 0.85, maxDimension: nil)
        )

        XCTAssertEqual(payload.width, 640)
        XCTAssertEqual(payload.height, 480)
    }

    func testInvalidImageDataAndInvalidOptionsThrowExpectedErrors() {
        XCTAssertThrowsError(try converter.convert(imageData: Data())) { error in
            XCTAssertEqual(error as? ImageConversionError, .invalidImageData)
        }

        XCTAssertThrowsError(try converter.convert(imageData: Data("not an image".utf8))) { error in
            XCTAssertEqual(error as? ImageConversionError, .invalidImageData)
        }

        XCTAssertThrowsError(
            try converter.convert(
                imageData: Data([0xFF, 0xD8]),
                options: JPEGConversionOptions(quality: 0.85, maxDimension: 0)
            )
        ) { error in
            if case .invalidOptions = error as? ImageConversionError {
                // expected
            } else {
                XCTFail("Expected invalidOptions error, got \(error)")
            }
        }
    }

    func testFilenameGenerationDeterministicAndDefaultPattern() {
        let fixedDate = makeUTCDate(year: 2026, month: 12, day: 23, hour: 1, minute: 2, second: 3)
        let deterministic = ImageFilenameGenerator.makeFilename(date: fixedDate, randomHex: { "A4F1" })
        XCTAssertEqual(deterministic, "img-20261223-010203-a4f1.jpg")

        let randomName = ImageFilenameGenerator.makeFilename(date: fixedDate)
        let regex = try? NSRegularExpression(pattern: #"^img-20261223-010203-[0-9a-f]{4}\.jpg$"#)
        let range = NSRange(randomName.startIndex..., in: randomName)
        XCTAssertNotNil(regex?.firstMatch(in: randomName, range: range), "Unexpected filename: \(randomName)")
    }

    func testStripsGPSAndIPTCMetadataWhilePreservingEXIFAndTIFF() throws {
        let expectedTimestamp = "2026:12:22 14:35:00"
        let sourceData = try makeSyntheticImageData(
            width: 800,
            height: 600,
            utType: UTType.jpeg.identifier,
            dateTimeOriginal: expectedTimestamp,
            cameraModel: "iPhone 16 Pro",
            orientation: 1,
            includeGPS: true,
            includeIPTC: true
        )

        let sourceRef = try XCTUnwrap(CGImageSourceCreateWithData(sourceData as CFData, nil))
        let sourceProps = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(sourceRef, 0, nil) as? [String: Any]
        )
        XCTAssertNotNil(sourceProps[kCGImagePropertyGPSDictionary as String])
        let sourceIPTC = try XCTUnwrap(sourceProps[kCGImagePropertyIPTCDictionary as String] as? [String: Any])
        XCTAssertNotNil(sourceIPTC[kCGImagePropertyIPTCCaptionAbstract as String])
        XCTAssertNotNil(sourceIPTC[kCGImagePropertyIPTCKeywords as String])

        let payload = try converter.convert(
            imageData: sourceData,
            options: JPEGConversionOptions(quality: 0.85, maxDimension: 2048)
        )

        let outputRef = try XCTUnwrap(CGImageSourceCreateWithData(payload.jpegData as CFData, nil))
        let outputProps = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(outputRef, 0, nil) as? [String: Any]
        )
        XCTAssertNil(outputProps[kCGImagePropertyGPSDictionary as String])
        try assertSourceIPTCStripped(in: outputProps)

        let exif = try XCTUnwrap(outputProps[kCGImagePropertyExifDictionary as String] as? [String: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String, expectedTimestamp)
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeDigitized as String] as? String, expectedTimestamp)

        let tiff = try XCTUnwrap(outputProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        XCTAssertEqual(tiff[kCGImagePropertyTIFFMake as String] as? String, "Apple")
        XCTAssertEqual(tiff[kCGImagePropertyTIFFModel as String] as? String, "iPhone 16 Pro")
        XCTAssertNil(tiff[kCGImagePropertyTIFFImageDescription as String])
    }

    func testCameraCaptureDataBuilderStripsGPSAndIPTCWhilePreservingEXIF() throws {
        let expectedTimestamp = "2026:12:22 19:45:00"
        let cgImage = try makeSyntheticCGImage(width: 400, height: 200)
        let uiImage = UIImage(cgImage: cgImage, scale: 1.0, orientation: .right)
        let metadata: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: expectedTimestamp,
                kCGImagePropertyExifDateTimeDigitized as String: expectedTimestamp
            ],
            kCGImagePropertyTIFFDictionary as String: [
                kCGImagePropertyTIFFMake as String: "Apple",
                kCGImagePropertyTIFFModel as String: "iPhone 16 Pro",
                kCGImagePropertyTIFFImageDescription as String: "Private TIFF caption",
                kCGImagePropertyTIFFArtist as String: "Private Author",
                kCGImagePropertyTIFFCopyright as String: "Private Copyright"
            ],
            kCGImagePropertyGPSDictionary as String: [
                kCGImagePropertyGPSLatitude as String: 37.7749,
                kCGImagePropertyGPSLatitudeRef as String: "N",
                kCGImagePropertyGPSLongitude as String: 122.4194,
                kCGImagePropertyGPSLongitudeRef as String: "W"
            ],
            kCGImagePropertyIPTCDictionary as String: [
                kCGImagePropertyIPTCCaptionAbstract as String: "Private caption"
            ]
        ]

        let capturedData = try XCTUnwrap(
            CameraCaptureDataBuilder.extractImageData(from: [
                .originalImage: uiImage,
                .mediaMetadata: metadata
            ])
        )

        let capturedRef = try XCTUnwrap(CGImageSourceCreateWithData(capturedData as CFData, nil))
        let capturedProps = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(capturedRef, 0, nil) as? [String: Any]
        )
        XCTAssertNil(capturedProps[kCGImagePropertyGPSDictionary as String])
        try assertSourceIPTCStripped(in: capturedProps)
        XCTAssertEqual((capturedProps[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue, 6)

        let capturedExif = try XCTUnwrap(
            capturedProps[kCGImagePropertyExifDictionary as String] as? [String: Any]
        )
        XCTAssertEqual(capturedExif[kCGImagePropertyExifDateTimeOriginal as String] as? String, expectedTimestamp)
        XCTAssertEqual(capturedExif[kCGImagePropertyExifDateTimeDigitized as String] as? String, expectedTimestamp)

        let capturedTIFF = try XCTUnwrap(
            capturedProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        )
        XCTAssertEqual(capturedTIFF[kCGImagePropertyTIFFMake as String] as? String, "Apple")
        XCTAssertEqual(capturedTIFF[kCGImagePropertyTIFFModel as String] as? String, "iPhone 16 Pro")
        XCTAssertNil(capturedTIFF[kCGImagePropertyTIFFImageDescription as String])
        XCTAssertNil(capturedTIFF[kCGImagePropertyTIFFArtist as String])
        XCTAssertNil(capturedTIFF[kCGImagePropertyTIFFCopyright as String])

        let payload = try converter.convert(imageData: capturedData)
        XCTAssertEqual(payload.width, 200)
        XCTAssertEqual(payload.height, 400)
        XCTAssertEqual(payload.preservedDateTimeOriginal, expectedTimestamp)
    }

    func testClipboardImageProviderReadsOnlyPresentPreferredUTIAndStopsOnDeniedPaste() {
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47])
        var queriedTypes: [String] = []
        var imageReads = 0

        let pngResult = SystemClipboardImageProvider.readImageData(
            availableTypes: [UTType.png.identifier],
            readData: { type in
                queriedTypes.append(type)
                return type == UTType.png.identifier ? pngBytes : nil
            },
            hasImages: { true },
            readImage: {
                imageReads += 1
                return pngBytes
            }
        )
        XCTAssertEqual(pngResult, pngBytes)
        XCTAssertEqual(queriedTypes, [UTType.png.identifier])
        XCTAssertEqual(imageReads, 0)

        queriedTypes.removeAll()
        imageReads = 0
        let deniedResult = SystemClipboardImageProvider.readImageData(
            availableTypes: [UTType.heic.identifier, UTType.png.identifier],
            readData: { type in
                queriedTypes.append(type)
                return nil
            },
            hasImages: { true },
            readImage: {
                imageReads += 1
                return pngBytes
            }
        )
        XCTAssertNil(deniedResult)
        XCTAssertEqual(queriedTypes, [UTType.heic.identifier])
        XCTAssertEqual(imageReads, 0)

        queriedTypes.removeAll()
        imageReads = 0
        let fallbackResult = SystemClipboardImageProvider.readImageData(
            availableTypes: ["org.webmproject.webp"],
            readData: { type in
                queriedTypes.append(type)
                return nil
            },
            hasImages: { true },
            readImage: {
                imageReads += 1
                return pngBytes
            }
        )
        XCTAssertEqual(fallbackResult, pngBytes)
        XCTAssertTrue(queriedTypes.isEmpty)
        XCTAssertEqual(imageReads, 1)

        queriedTypes.removeAll()
        imageReads = 0
        let emptyResult = SystemClipboardImageProvider.readImageData(
            availableTypes: [],
            readData: { type in
                queriedTypes.append(type)
                return nil
            },
            hasImages: { false },
            readImage: {
                imageReads += 1
                return pngBytes
            }
        )
        XCTAssertNil(emptyResult)
        XCTAssertTrue(queriedTypes.isEmpty)
        XCTAssertEqual(imageReads, 0)
    }

    // MARK: - Helpers

    private func assertSourceIPTCStripped(
        in properties: [String: Any],
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        // Apple ImageIO may synthesize 4 EXIF-timestamp-derived shadow keys in {IPTC}
        // when reading/writing JPEGs with EXIF DateTimeOriginal/DateTimeDigitized.
        guard let rawIPTC = properties[kCGImagePropertyIPTCDictionary as String] else {
            return
        }
        let iptc = try XCTUnwrap(rawIPTC as? [String: Any], file: file, line: line)
        XCTAssertNil(iptc[kCGImagePropertyIPTCCaptionAbstract as String], file: file, line: line)
        XCTAssertNil(iptc[kCGImagePropertyIPTCKeywords as String], file: file, line: line)
        let unexpectedKeys = Set(iptc.keys).subtracting(Self.allowedImageIOEXIFShadowIPTCKeys)
        XCTAssertTrue(
            unexpectedKeys.isEmpty,
            "Unexpected IPTC keys survived: \(unexpectedKeys.sorted())",
            file: file,
            line: line
        )
    }

    private func makeUTCDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        return calendar.date(from: components)!
    }

    private func makeSyntheticCGImage(width: Int, height: Int) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )

        context.setFillColor(red: 0.04, green: 0.06, blue: 0.08, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.43, green: 0.95, blue: 0.65, alpha: 1.0)
        context.fill(CGRect(x: 20, y: 20, width: width / 3, height: height / 3))

        return try XCTUnwrap(context.makeImage())
    }

    private func makeSyntheticImageData(
        width: Int,
        height: Int,
        utType: String,
        dateTimeOriginal: String,
        cameraModel: String?,
        orientation: Int,
        includeGPS: Bool = false,
        includeIPTC: Bool = false
    ) throws -> Data {
        let cgImage = try makeSyntheticCGImage(width: width, height: height)
        let mutableData = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(mutableData, utType as CFString, 1, nil)
        )

        var properties: [String: Any] = [
            kCGImagePropertyOrientation as String: orientation,
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: dateTimeOriginal,
                kCGImagePropertyExifDateTimeDigitized as String: dateTimeOriginal
            ]
        ]

        if let cameraModel {
            properties[kCGImagePropertyTIFFDictionary as String] = [
                kCGImagePropertyTIFFMake as String: "Apple",
                kCGImagePropertyTIFFModel as String: cameraModel,
                kCGImagePropertyTIFFOrientation as String: orientation
            ]
        }

        if includeGPS {
            properties[kCGImagePropertyGPSDictionary as String] = [
                kCGImagePropertyGPSLatitude as String: 37.7749,
                kCGImagePropertyGPSLatitudeRef as String: "N",
                kCGImagePropertyGPSLongitude as String: 122.4194,
                kCGImagePropertyGPSLongitudeRef as String: "W"
            ]
        }

        if includeIPTC {
            properties[kCGImagePropertyIPTCDictionary as String] = [
                kCGImagePropertyIPTCCaptionAbstract as String: "Private caption",
                kCGImagePropertyIPTCKeywords as String: ["secret"]
            ]
        }

        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return mutableData as Data
    }
}
