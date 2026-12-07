import Foundation

// One session-queue worker consumes the latest requested position. Intermediate
// drag events must not queue a long series of obsolete camera configurations.
enum CameraContinuousControl: Sendable {
    case zoom, exposureCompensation
}

struct CameraControlUpdate: Sendable, Equatable {
    let control: CameraContinuousControl
    let value: Double
    var qualifiedWork: QualifiedWorkOwner? = nil
}

final class CameraControlUpdates: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: CameraControlUpdate?
    private var scheduled = false

    func submit(_ update: CameraControlUpdate) -> Bool {
        lock.lock(); defer { lock.unlock() }
        pending = update
        guard !scheduled else { return false }
        scheduled = true
        return true
    }

    func next() -> CameraControlUpdate? {
        lock.lock(); defer { lock.unlock() }
        guard let update = pending else { scheduled = false; return nil }
        pending = nil
        return update
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        pending = nil
        // The existing worker must drain before another one is scheduled.
    }
}
