import Foundation

enum QualifiedOriginalDisposition {
    static func shouldSave(preserveQualified: Bool, assessmentWouldSave: Bool) -> Bool {
        preserveQualified || assessmentWouldSave
    }
}

struct QualifiedPhotoTimingRecord: Codable, Equatable {
    let profileID: String
    let framing: String
    let evidence: QualifiedEvidence
    let actualKey: QualifiedCameraKey
    let targetHostPTS: Double
    let plannedCaptureHost: Double
    let plannedCommandHost: Double
    let captureAPIPhaseMS: Double
    let commandPhaseMS: Double
    let manualDeltaMS: Double
    let deltaWasPhysicallyEvaluated: Bool
    let hostClockID: String
    // No claim of simultaneous actions or physical light/exposure timing.
    let executorsAreNonAtomic: Bool
    // Qualified-path originals are never discarded by optical assessment.
    // This immutable policy makes preservation independent of cancel/save races.
    let alwaysPreserveAcquiredOriginal: Bool
    var cancelled: Bool
    init(_ plan: QualifiedShotPlan) {
        profileID = plan.profile.id; framing = plan.profile.framing.rawValue
        evidence = plan.profile.evidence; actualKey = plan.readback.key
        targetHostPTS = plan.targetHostPTS; plannedCaptureHost = plan.captureHost
        plannedCommandHost = plan.commandHost; captureAPIPhaseMS = plan.profile.captureAPIPhaseMS
        commandPhaseMS = plan.profile.commandPhaseMS; manualDeltaMS = plan.manualDeltaMS
        deltaWasPhysicallyEvaluated = plan.hasPhysicallyEvaluatedDelta
        hostClockID = plan.reference.hostClockID; executorsAreNonAtomic = true
        alwaysPreserveAcquiredOriginal = true; cancelled = false
    }
}
