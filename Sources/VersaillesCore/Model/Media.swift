import Foundation

/// Encoded image bytes plus enough metadata to interpret them.
public struct ImagePayload: Hashable, Codable, Sendable {
    public var data: Data
    public var mimeType: String
    public var pixelWidth: Int
    public var pixelHeight: Int

    public init(data: Data, mimeType: String, pixelWidth: Int, pixelHeight: Int) {
        self.data = data
        self.mimeType = mimeType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

/// The PCM format used for live audio chunks.
public struct AudioFormat: Hashable, Codable, Sendable {
    /// A supported PCM encoding.
    public enum Encoding: String, Hashable, Codable, Sendable {
        case pcmFloat32
        case pcmInt16
    }

    public var sampleRate: Double
    public var channelCount: Int
    public var encoding: Encoding

    public init(sampleRate: Double, channelCount: Int, encoding: Encoding) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.encoding = encoding
    }
}

/// One chunk of live audio, timestamped in host time.
public struct AudioChunk: Hashable, Codable, Sendable {
    public var format: AudioFormat
    public var data: Data
    public var hostTimeNanos: UInt64

    public init(format: AudioFormat, data: Data, hostTimeNanos: UInt64) {
        self.format = format
        self.data = data
        self.hostTimeNanos = hostTimeNanos
    }
}

/// A complete encoded audio payload used as evidence.
public struct AudioPayload: Hashable, Codable, Sendable {
    public var data: Data
    public var mimeType: String

    public init(data: Data, mimeType: String) {
        self.data = data
        self.mimeType = mimeType
    }
}

/// One captured screen frame, with geometry in points and pixels in the image payload.
public struct ScreenFrame: Hashable, Codable, Sendable {
    public var id: UInt64
    public var display: DisplayID
    public var capturedAt: Date
    public var frameInPoints: Rect
    public var scale: Double
    public var image: ImagePayload
    public var changeRatio: Double?

    public init(
        id: UInt64,
        display: DisplayID,
        capturedAt: Date,
        frameInPoints: Rect,
        scale: Double,
        image: ImagePayload,
        changeRatio: Double? = nil
    ) {
        self.id = id
        self.display = display
        self.capturedAt = capturedAt
        self.frameInPoints = frameInPoints
        self.scale = scale
        self.image = image
        self.changeRatio = changeRatio
    }
}
