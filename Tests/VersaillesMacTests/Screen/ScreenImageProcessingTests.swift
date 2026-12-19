import CoreGraphics
import Foundation
import ScreenCaptureKit
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform


@Test func screenCaptureErrorMapperNormalizesFrameworkErrors() {
    let declined = ScreenCaptureErrorMapper.map(NSError(
        domain: SCStreamErrorDomain,
        code: -3801,
        userInfo: [NSLocalizedDescriptionKey: "The user declined screen capture"]
    ))
    #expect(declined == .permissionDenied(.screenRecording))

    let invalidParameter = ScreenCaptureErrorMapper.map(NSError(
        domain: SCStreamErrorDomain,
        code: -3812,
        userInfo: [NSLocalizedDescriptionKey: "Invalid capture parameter"]
    ))
    guard case .invalidInput = invalidParameter else {
        Issue.record("Expected invalidInput, got \(invalidParameter)")
        return
    }

    let unsupported = ScreenCaptureErrorMapper.map(NSError(
        domain: SCStreamErrorDomain,
        code: -3823,
        userInfo: [NSLocalizedDescriptionKey: "Unsupported capture operation"]
    ))
    guard case .unsupported = unsupported else {
        Issue.record("Expected unsupported, got \(unsupported)")
        return
    }

    let internalError = ScreenCaptureErrorMapper.map(NSError(
        domain: SCStreamErrorDomain,
        code: -3811,
        userInfo: [NSLocalizedDescriptionKey: "Capture source failed"]
    ))
    guard case .providerUnavailable = internalError else {
        Issue.record("Expected providerUnavailable, got \(internalError)")
        return
    }

    let foreign = ScreenCaptureErrorMapper.map(NSError(
        domain: "com.example.foreign",
        code: 42,
        userInfo: [NSLocalizedDescriptionKey: "Foreign framework failure"]
    ))
    guard case .providerUnavailable = foreign else {
        Issue.record("Expected providerUnavailable for foreign error, got \(foreign)")
        return
    }
}

@Test func outputSizeUsesNativePixelsAndNeverUpscales() throws {
    let retina = try #require(ScreenImageProcessing.outputSize(
        pointWidth: 1440,
        pointHeight: 900,
        nativeScale: 2,
        maxDimension: 1280
    ))
    #expect(retina.width == 1280)
    #expect(retina.height == 800)

    let uncapped = try #require(ScreenImageProcessing.outputSize(
        pointWidth: 1440,
        pointHeight: 900,
        nativeScale: 2,
        maxDimension: 4096
    ))
    #expect(uncapped.width == 2880)
    #expect(uncapped.height == 1800)

    #expect(ScreenImageProcessing.outputSize(
        pointWidth: 1440,
        pointHeight: 900,
        nativeScale: 2,
        maxDimension: 0
    ) == nil)
}

@Test func coordinateConverterUsesTopLeftGlobalPointsAndRejectsEmptyRects() {
    let rect = ScreenCoordinateConverter.rect(from: CGRect(x: -1440, y: 120, width: 1440, height: 900))
    #expect(rect == Rect(x: -1440, y: 120, width: 1440, height: 900))
    #expect(ScreenCoordinateConverter.rect(from: CGRect(x: 0, y: 0, width: 0, height: 10)) == nil)

    let fallback = ScreenCoordinateConverter.displayRect(
        cgBounds: .null,
        screenCaptureKitFrame: .null,
        widthPoints: 1512,
        heightPoints: 982
    )
    #expect(fallback == Rect(x: 0, y: 0, width: 1512, height: 982))
}

@Test func resizingAndEncodingProduceExpectedPayloads() throws {
    let image = try #require(makeSyntheticImage(width: 640, height: 400, centerMarker: false))
    let resized = try #require(ScreenImageProcessing.resize(image, maxDimension: 128))
    #expect(resized.width == 128)
    #expect(resized.height == 80)

    let jpeg = try #require(ScreenImageProcessing.encode(resized, format: .jpeg(quality: 0.8)))
    #expect(jpeg.mimeType == "image/jpeg")
    #expect(jpeg.pixelWidth == 128)
    #expect(jpeg.pixelHeight == 80)
    #expect(jpeg.data.count > 100)
    #expect(Array(jpeg.data.prefix(2)) == [0xFF, 0xD8])

    let png = try #require(ScreenImageProcessing.encode(resized, format: .png))
    #expect(png.mimeType == "image/png")
    #expect(Array(png.data.prefix(4)) == [0x89, 0x50, 0x4E, 0x47])
}

@Test func reducedFrameDiffIsZeroForSameImageAndPositiveForLocalizedChange() throws {
    let baseImage = try #require(makeSyntheticImage(width: 320, height: 200, centerMarker: false))
    let sameImage = try #require(makeSyntheticImage(width: 320, height: 200, centerMarker: false))
    let changedImage = try #require(makeSyntheticImage(width: 320, height: 200, centerMarker: true))

    let base = try #require(ScreenImageProcessing.reducedSamples(from: baseImage))
    let same = try #require(ScreenImageProcessing.reducedSamples(from: sameImage))
    let changed = try #require(ScreenImageProcessing.reducedSamples(from: changedImage))

    #expect(ScreenImageProcessing.compare(same, base) == 0)
    #expect(ScreenImageProcessing.compare(changed, base) > 0.005)
}

@Test func captureValidationHappensBeforePermissionDependentWork() async {
    let source = ScreenCaptureKitSource()
    let invalid = CaptureConfiguration(
        maxDimension: 0,
        format: .jpeg(quality: 0.8),
        idleFPS: 1,
        activeFPS: 2,
        changeThreshold: 0,
        excludeOwnWindows: true,
        showsCursor: false
    )

    var threwInvalidInput = false
    do {
        _ = try await source.capture(invalid)
    } catch VersaillesError.invalidInput {
        threwInvalidInput = true
    } catch {
        threwInvalidInput = false
    }
    #expect(threwInvalidInput)

    let nonFiniteQuality = CaptureConfiguration(
        maxDimension: 128,
        format: .jpeg(quality: .nan),
        idleFPS: 1,
        activeFPS: 2,
        changeThreshold: 0,
        excludeOwnWindows: true,
        showsCursor: false
    )
    var threwInvalidQuality = false
    do {
        _ = try await source.capture(nonFiniteQuality)
    } catch VersaillesError.invalidInput {
        threwInvalidQuality = true
    } catch {
        threwInvalidQuality = false
    }
    #expect(threwInvalidQuality)
}

private func makeSyntheticImage(width: Int, height: Int, centerMarker: Bool) -> CGImage? {
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: bitmapInfo.rawValue
    ) else {
        return nil
    }

    context.setFillColor(CGColor(red: 0.12, green: 0.18, blue: 0.28, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(red: 0.8, green: 0.8, blue: 0.8, alpha: 1))
    for x in stride(from: 0, to: width, by: 16) {
        context.fill(CGRect(x: x, y: 0, width: 1, height: height))
    }
    if centerMarker {
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(
            x: Double(width) * 0.45,
            y: Double(height) * 0.45,
            width: Double(width) * 0.10,
            height: Double(height) * 0.10
        ))
    }
    return context.makeImage()
}
