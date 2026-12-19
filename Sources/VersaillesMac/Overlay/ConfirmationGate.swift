import Foundation
import VersaillesCore

/// One independently identified presentation at a time, even if callers reuse a request ID.
@MainActor
final class ConfirmationGate {
    private struct Pending {
        let token: UUID
        let expiresAt: Date
        let continuation: CheckedContinuation<Bool, Never>
        let timer: Task<Void, Never>
    }

    private var pending: Pending?
    var token: UUID? { pending?.token }

    func ask(_ request: ConfirmationRequest, present: (UUID) -> Void) async -> Bool {
        let token = UUID()
        let accepted = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                cancel()
                let delay = request.expiresAt.timeIntervalSinceNow
                guard delay.isFinite, delay > 0, !Task.isCancelled,
                      request.risk != .blocked, request.step.risk != .blocked,
                      !request.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continuation.resume(returning: false)
                    return
                }
                let timer = Task { [weak self] in
                    // Bound the sleep even for distant deadlines and recheck wall time after wake.
                    while !Task.isCancelled {
                        let remaining = request.expiresAt.timeIntervalSinceNow
                        if remaining <= 0 { break }
                        try? await Task.sleep(for: .seconds(min(remaining, 1)))
                    }
                    self?.answer(false, token: token)
                }
                pending = Pending(token: token, expiresAt: request.expiresAt,
                                  continuation: continuation, timer: timer)
                present(token)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.answer(false, token: token) }
        }
        return accepted && !Task.isCancelled
    }

    func cancel() {
        if let token { answer(false, token: token) }
    }

    func answer(_ accepted: Bool, token: UUID) {
        guard let pending, pending.token == token else { return }
        self.pending = nil
        pending.timer.cancel()
        pending.continuation.resume(returning: accepted && pending.expiresAt > Date())
    }
}
