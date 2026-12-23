import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PocketshellVoiceMedia

final class EXIFPreservingJPEGConverterTests: XCTestCase {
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

    // MARK: - Helpers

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

    private func makeSyntheticImageData(
        width: Int,
        height: Int,
        utType: String,
        dateTimeOriginal: String,
        cameraModel: String?,
        orientation: Int
    ) throws -> Data {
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

        let cgImage = try XCTUnwrap(context.makeImage())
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

        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return mutableData as Data
    }
}
