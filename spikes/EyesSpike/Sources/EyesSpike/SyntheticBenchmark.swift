import CoreGraphics
import CoreVideo
import Foundation

/// Synthetic in-memory image pipeline benchmark. It uses generated pixels only and requires no TCC permission.
enum SyntheticBenchmark {
    private static let inputWidth = 2880
    private static let inputHeight = 1800
    private static let streamWidth = 1280
    private static let streamHeight = 800
    private static let diffIterations = 30

    static func run(jpegQuality: Double) -> SyntheticBenchmarkReport? {
        guard let image = makeSyntheticImage(width: inputWidth, height: inputHeight) else { return nil }
        let jpeg = CaptureBenchmark.benchmarkJPEG(image: image, quality: jpegQuality)
        let cgImageDiff = CaptureBenchmark.benchmarkCGImageChangeRatio(image: image)
        let directDiff = measureDirectPixelBufferDiff()
        return SyntheticBenchmarkReport(
            inputWidthPixels: inputWidth,
            inputHeightPixels: inputHeight,
            jpegQuality: jpegQuality,
            imageDescription: "deterministic generated gradient, grid, rectangles and high-frequency detail; no screen content",
            jpeg: jpeg,
            cgImageChangeRatio: cgImageDiff,
            directBGRAStreamDiff: directDiff
        )
    }

    private static func makeSyntheticImage(width: Int, height: Int) -> CGImage? {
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

        context.setFillColor(CGColor(red: 0.12, green: 0.14, blue: 0.18, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        for y in stride(from: 0, to: height, by: 12) {
            let shade = 0.10 + 0.35 * Double(y) / Double(height)
            context.setFillColor(CGColor(red: shade, green: shade * 0.8, blue: 0.25 + shade * 0.4, alpha: 1))
            context.fill(CGRect(x: 0, y: y, width: width, height: 6))
        }

        context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
        context.setLineWidth(2)
        for x in stride(from: 0, through: width, by: 120) {
            context.move(to: CGPoint(x: x, y: 0))
            context.addLine(to: CGPoint(x: x, y: height))
        }
        for y in stride(from: 0, through: height, by: 120) {
            context.move(to: CGPoint(x: 0, y: y))
            context.addLine(to: CGPoint(x: width, y: y))
        }
        context.strokePath()

        for index in 0..<90 {
            let x = Double((index * 167) % max(1, width - 360))
            let y = Double((index * 211) % max(1, height - 180))
            let w = 120 + Double((index * 37) % 240)
            let h = 60 + Double((index * 29) % 120)
            let red = Double((index * 53) % 180) / 255.0 + 0.15
            let green = Double((index * 97) % 180) / 255.0 + 0.15
            let blue = Double((index * 131) % 180) / 255.0 + 0.15
            context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 0.72))
            context.fill(CGRect(x: x, y: y, width: w, height: h))
        }

        for y in stride(from: 24, to: height, by: 48) {
            for x in stride(from: 24, to: width, by: 96) {
                let white = ((x + y) / 48) % 2 == 0 ? 0.85 : 0.20
                context.setFillColor(CGColor(red: white, green: white, blue: white, alpha: 0.35))
                context.fill(CGRect(x: x, y: y, width: 24, height: 8))
            }
        }

        return context.makeImage()
    }

    private static func measureDirectPixelBufferDiff() -> DirectBGRADiffBenchmark? {
        guard let baselineBuffer = makeSyntheticPixelBuffer(width: streamWidth, height: streamHeight, modified: false),
              let unchangedBuffer = makeSyntheticPixelBuffer(width: streamWidth, height: streamHeight, modified: false),
              let modifiedBuffer = makeSyntheticPixelBuffer(width: streamWidth, height: streamHeight, modified: true),
              let baseline = ImageProcessing.reducedSamples(fromBGRA: baselineBuffer, targetWidth: ImageProcessing.reducedDiffWidth) else {
            return nil
        }

        var durations: [Double] = []
        var unchangedRatio = 0.0
        for _ in 0..<diffIterations {
            let start = MonotonicClock.nowNanos()
            guard let reduced = ImageProcessing.reducedSamples(fromBGRA: unchangedBuffer, targetWidth: ImageProcessing.reducedDiffWidth) else {
                return nil
            }
            unchangedRatio = ImageProcessing.compare(reduced, baseline)
            let end = MonotonicClock.nowNanos()
            durations.append(MonotonicClock.elapsedMillis(from: start, to: end))
        }

        var modifiedRatio = 1.0
        if let modified = ImageProcessing.reducedSamples(fromBGRA: modifiedBuffer, targetWidth: ImageProcessing.reducedDiffWidth) {
            modifiedRatio = ImageProcessing.compare(modified, baseline)
        }

        return DirectBGRADiffBenchmark(
            inputWidthPixels: streamWidth,
            inputHeightPixels: streamHeight,
            reducedWidth: baseline.width,
            reducedHeight: baseline.height,
            thresholdOutOf255: ImageProcessing.diffThresholdOutOf255,
            iterations: diffIterations,
            computeMs: LatencyStats(samplesMs: durations),
            unchangedRatio: unchangedRatio,
            modifiedRatio: modifiedRatio
        )
    }

    private static func makeSyntheticPixelBuffer(width: Int, height: Int, modified: Bool) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess,
              let pixelBuffer = buffer else {
            return nil
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

        for y in 0..<height {
            let row = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let pixel = row.advanced(by: x * 4)
                let inMarker = modified
                    && x >= width * 45 / 100 && x < width * 55 / 100
                    && y >= height * 45 / 100 && y < height * 55 / 100
                if inMarker {
                    pixel[0] = 20
                    pixel[1] = 30
                    pixel[2] = 240
                    pixel[3] = 255
                } else {
                    let checker = ((x / 16) + (y / 16)) % 2
                    pixel[0] = UInt8((30 + x / 11 + checker * 35) % 256)
                    pixel[1] = UInt8((50 + y / 7 + checker * 20) % 256)
                    pixel[2] = UInt8((80 + (x + y) / 17) % 256)
                    pixel[3] = 255
                }
            }
        }
        return pixelBuffer
    }
}
