import Foundation

enum FlashCaptureAnchor: String, CaseIterable {
    case preparation, shutter

    var title: String {
        switch self {
        case .preparation: return "早め（撮影準備時）"
        case .shutter: return "従来（撮影通知時）"
        }
    }
}

// Main-queue state for exactly one shutter press. Times are monotonic uptime.
// A camera notification is an experimental timing anchor, not a sensor-sync API.
final class FlashCaptureRequest {
    let id = UUID()
    let photoID: Int64
    let connection: UUID
    let anchor: FlashCaptureAnchor
    let delay: Double
    let expiresAt: Double
    private(set) var dueAt: Double?
    private(set) var finished = false

    init(photoID: Int64, connection: UUID, delay: Double, now: Double, anchor: FlashCaptureAnchor = .shutter) {
        self.photoID = photoID
        self.connection = connection
        self.anchor = anchor
        self.delay = delay.isFinite ? min(0.2, max(0, delay)) : 0
        expiresAt = now + 5
    }

    func schedule(photoID: Int64, notificationTime: Double, anchor: FlashCaptureAnchor = .shutter) -> Double? {
        guard !finished, dueAt == nil, self.photoID == photoID,
              self.anchor == anchor,
              notificationTime.isFinite, notificationTime < expiresAt else { return nil }
        let due = notificationTime + delay
        guard due < expiresAt else { cancel(); return nil }
        dueAt = due
        return due
    }

    func consume(now: Double, connection: UUID) -> Bool {
        guard !finished, let dueAt else { return false }
        // A stalled queue must never produce a late, surprising flash.
        guard connection == self.connection, now.isFinite, now < expiresAt,
              now <= dueAt + 0.08 else { cancel(); return false }
        guard now >= dueAt else { return false }
        finished = true
        return true
    }

    func cancel() { finished = true }
}
