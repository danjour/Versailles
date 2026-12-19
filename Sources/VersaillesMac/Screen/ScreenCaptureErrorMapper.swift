import Foundation
import ScreenCaptureKit
import VersaillesCore

/// Normalizes ScreenCaptureKit errors into the portable error vocabulary.
enum ScreenCaptureErrorMapper {
    static func map(_ error: any Error) -> VersaillesError {
        if let error = error as? VersaillesError { return error }
        let nsError = error as NSError
        let detail = details(for: nsError)
        guard nsError.domain == SCStreamErrorDomain else {
            return .providerUnavailable(detail)
        }

        switch nsError.code {
        case -3801:
            return .permissionDenied(.screenRecording)
        case -3803, -3813, -3814, -3815, -3823:
            return .unsupported(detail)
        case -3812:
            return .invalidInput(detail)
        case -3817, -3821:
            return .cancelled
        default:
            return .providerUnavailable(detail)
        }
    }

    private static func details(for error: NSError) -> String {
        let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = "\(error.domain) code \(error.code)"
        return Redactor.httpBodyPreview(description.isEmpty ? fallback : description, limit: 180)
    }
}
