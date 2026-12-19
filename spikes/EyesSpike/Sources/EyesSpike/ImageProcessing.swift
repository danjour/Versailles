import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// Reduced grayscale frame used only for cheap frame-to-frame change detection.
struct ReducedFrame: Sendable {
    let width: Int
    let height: Int
    let samples: [UInt8]
}

/// Result of reducing one frame and comparing it with the previous reduced frame.
struct DiffComputation: Sendable {
    let reduced: ReducedFrame
    let changeRatio: Double?
    let elapsedMs: Double
}

/// In-memory image helpers. No image produced here is written to disk by the spike.
enum ImageProcessing {
    static let reducedDiffWidth = 96
    static let diffThresholdOutOf255 = 12

    static func resize(_ image: CGImage, maxDimension: Int) -> CGImage? {
        let inputWidth = image.width
        let inputHeight = image.height
        guard inputWidth > 0, inputHeight > 0, maxDimension > 0 else { return nil }
        let scale = min(1.0, Double(maxDimension) / Double(max(inputWidth, inputHeight)))
        let outputWidth = max(1, Int((Double(inputWidth) * scale).rounded()))
        let outputHeight = max(1, Int((Double(inputHeight) * scale).rounded()))
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let context = CGContext(
            data: nil,
            width: outputWidth,
            height: outputHeight,
            bitsPerComponent: 8,
            bytesPerRow: outputWidth * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight))
        return context.makeImage()
    }

    static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            "public.jpeg" as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    static func imageWithCenterMarker(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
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
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        let marker = CGRect(
            x: Double(width) * 0.45,
            y: Double(height) * 0.45,
            width: Double(width) * 0.10,
            height: Double(height) * 0.10
        )
        context.fill(marker)
        return context.makeImage()
    }

    /// Reduces a CGImage to a small grayscale representation using CoreGraphics.
    /// The timing includes the downsample, because that is the practical cost for screenshot-produced images.
    static func reducedSamples(from image: CGImage, targetWidth: Int = reducedDiffWidth) -> ReducedFrame? {
        guard image.width > 0, image.height > 0, targetWidth > 0 else { return nil }
        let targetHeight = max(1, Int((Double(targetWidth) * Double(image.height) / Double(image.width)).rounded()))
        guard let graySpace = CGColorSpace(name: CGColorSpace.linearGray) ?? CGColorSpaceCreateDeviceGray() as CGColorSpace? else {
            return nil
        }
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: targetWidth,
            space: graySpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        guard let data = context.data else { return nil }
        let pointer = data.assumingMemoryBound(to: UInt8.self)
        let samples = Array(UnsafeBufferPointer(start: pointer, count: targetWidth * targetHeight))
        return ReducedFrame(width: targetWidth, height: targetHeight, samples: samples)
    }

    static func compare(_ current: ReducedFrame, _ previous: ReducedFrame, threshold: Int = diffThresholdOutOf255) -> Double {
        guard current.width == previous.width,
              current.height == previous.height,
              current.samples.count == previous.samples.count,
              !current.samples.isEmpty else {
            return 1.0
        }
        var changed = 0
        for index in 0..<current.samples.count {
            let delta = abs(Int(current.samples[index]) - Int(previous.samples[index]))
            if delta >= threshold {
                changed += 1
            }
        }
        return Double(changed) / Double(current.samples.count)
    }

    static func computeDiff(pixelBuffer: CVPixelBuffer, previous: ReducedFrame?) -> DiffComputation? {
        let start = MonotonicClock.nowNanos()
        guard let reduced = reducedSamples(fromBGRA: pixelBuffer, targetWidth: reducedDiffWidth) else { return nil }
        let ratio = previous.map { compare(reduced, $0, threshold: diffThresholdOutOf255) }
        let end = MonotonicClock.nowNanos()
        return DiffComputation(
            reduced: reduced,
            changeRatio: ratio,
            elapsedMs: MonotonicClock.elapsedMillis(from: start, to: end)
        )
    }

    /// Samples a BGRA pixel buffer directly at reduced-grid positions. This avoids a full-image copy
    /// and is representative of the cheap diff the production ring buffer can perform per frame.
    static func reducedSamples(fromBGRA pixelBuffer: CVPixelBuffer, targetWidth: Int) -> ReducedFrame? {
        guard !CVPixelBufferIsPlanar(pixelBuffer),
              CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
            return nil
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0, targetWidth > 0 else { return nil }
        let targetHeight = max(1, Int((Double(targetWidth) * Double(height) / Double(width)).rounded()))

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard bytesPerRow >= width * 4 else { return nil }

        var samples = [UInt8]()
        samples.reserveCapacity(targetWidth * targetHeight)
        for y in 0..<targetHeight {
            let sourceY = min(height - 1, Int((Double(y) + 0.5) * Double(height) / Double(targetHeight)))
            let row = baseAddress.advanced(by: sourceY * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<targetWidth {
                let sourceX = min(width - 1, Int((Double(x) + 0.5) * Double(width) / Double(targetWidth)))
                let pixel = row.advanced(by: sourceX * 4)
                let blue = Int(pixel[0])
                let green = Int(pixel[1])
                let red = Int(pixel[2])
                samples.append(UInt8((77 * red + 150 * green + 29 * blue) >> 8))
            }
        }
        return ReducedFrame(width: targetWidth, height: targetHeight, samples: samples)
    }
}
