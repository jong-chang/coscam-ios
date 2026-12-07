import Foundation

// A diagnostic classification, never a Take/API/camera permission. Actual
// close deferral additionally requires the live physical owner's typed proof.
enum A2NoPhotoFailurePolicy {
    enum Reason: String, Sendable { case phaseGateOutsideBand }
    static func reason(_ failure: String?) -> Reason? {
        failure == "Projected Take preparation stopped: phaseGateOutsideBand" ? .phaseGateOutsideBand : nil
    }
    static func primaryFailure(_ original: String?, fallback: String,
        cancelledBeforeAPI: Bool, apiPending: Bool, anyTake: Bool) -> String {
        guard cancelledBeforeAPI, !apiPending, !anyTake, reason(original) != nil else { return fallback }
        return "撮影タイミングの待機が遅れたため、発光指示・撮影APIの前に中止しました（phaseGateOutsideBand）"
    }
    static func previewCaptureEventsRequired(acquisitionStarted: Bool, originalCount: Int) -> Bool {
        acquisitionStarted || originalCount > 0
    }
}
