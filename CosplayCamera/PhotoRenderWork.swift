import Foundation

/// Cancellation crosses the Task/DispatchQueue boundary. Queued obsolete previews
/// skip their expensive work; an already executing GPU operation finishes safely.
final class PhotoRenderWork: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func checkCancellation() throws {
        lock.lock(); let stopped = cancelled; lock.unlock()
        if stopped { throw CancellationError() }
    }
    static func run<T>(on queue: DispatchQueue, _ body: @escaping (PhotoRenderWork) throws -> T) async throws -> T {
        let work = PhotoRenderWork()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    // Only this closure resumes the continuation, including cancellation.
                    let result: Result<T, Error> = autoreleasepool {
                        Result { try work.checkCancellation(); return try body(work) }
                    }
                    continuation.resume(with: result)
                }
            }
        } onCancel: { work.cancel() }
    }
}
