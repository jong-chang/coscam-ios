import Foundation

// Serializable evidence only. Construction/decoding of this value cannot
// install a final observation or grant owner, transport, or capture authority.
struct A2GroupFinalObservationProof: Equatable, Codable, Sendable {
    let attemptID: UUID
    let snapshotID: UUID
    let observationStartHost: Double
    let sampledHost: Double
    let completedHost: Double
    let r0SnapshotID: UUID
    let opportunityID: UUID
    let selectionID: UUID
    let ownerID: UUID
    let runID: UUID
    let cameraEpoch: UUID
    let photoID: Int64
    let preparationEpoch: Int
    let candidate: String
    let originalRequestHost: Double
    let settingsEvidenceIDs: [UUID]

    var valid: Bool {
        [observationStartHost, sampledHost, completedHost, originalRequestHost].allSatisfy(\.isFinite) &&
            snapshotID != r0SnapshotID &&
            originalRequestHost >= 0 && observationStartHost >= originalRequestHost &&
            sampledHost >= observationStartHost && completedHost >= sampledHost &&
            photoID > 0 && preparationEpoch > 0 && !candidate.isEmpty && candidate.utf8.count <= 128 &&
            !settingsEvidenceIDs.isEmpty && Set(settingsEvidenceIDs).count == settingsEvidenceIDs.count
    }

    func matches(opportunity: A2GroupBoundaryOpportunity) -> Bool {
        valid && opportunity.valid && r0SnapshotID == opportunity.readbackSnapshotID &&
            opportunityID == opportunity.opportunityID && observationStartHost >= opportunity.wakeHost
    }

    func admitsPlanning(at host: Double, opportunity: A2GroupBoundaryOpportunity) -> Bool {
        guard matches(opportunity: opportunity), host.isFinite, host >= completedHost,
              host >= opportunity.wakeHost, host < sampledHost + A2GroupFreshReadbackTiming.maximumReadbackAgeSeconds,
              host < opportunity.boundaryHost else { return false }
        let lower = max(opportunity.boundaryHost + 0.001, host.nextUp)
        let upper = min(opportunity.boundaryHost + 0.004, host + 0.078)
        return lower.isFinite && upper.isFinite && lower <= upper
    }
}

// Explicit units: the physical deadline margin is ONE SECOND. It is distinct
// from the one-millisecond target-return lead retained by the V3 envelope.
enum A2GroupFreshReadbackTiming {
    static let minimumBoundaryReturnLeadSeconds = 0.034
    static let minimumTargetReturnLeadSeconds = 0.001
    static let maximumReadbackAgeSeconds = 0.040
    static let physicalDeadlineMarginSeconds = 1.0
    enum LimitTerm: String, Codable, Sendable {
        case boundaryReturnLead, targetReturnLead, finalReadbackAge, policyTargetReturnLead
    }
    private static func terms(boundaryHost: Double, targetHost: Double, finalReadbackHost: Double,
        requiredBeforeTargetSeconds: Double) -> [(LimitTerm, Double)] {
        [(.boundaryReturnLead, (boundaryHost - minimumBoundaryReturnLeadSeconds).nextDown),
         (.targetReturnLead, (targetHost - minimumTargetReturnLeadSeconds).nextDown),
         (.finalReadbackAge, (finalReadbackHost + maximumReadbackAgeSeconds).nextDown),
         (.policyTargetReturnLead, (targetHost - requiredBeforeTargetSeconds).nextDown)]
    }
    static func finishLimit(boundaryHost: Double, targetHost: Double, finalReadbackHost: Double,
        requiredBeforeTargetSeconds: Double = minimumTargetReturnLeadSeconds) -> Double {
        terms(boundaryHost: boundaryHost, targetHost: targetHost, finalReadbackHost: finalReadbackHost,
            requiredBeforeTargetSeconds: requiredBeforeTargetSeconds).map(\.1).min() ?? .nan
    }
    static func bindingTerms(boundaryHost: Double, targetHost: Double, finalReadbackHost: Double,
        requiredBeforeTargetSeconds: Double = minimumTargetReturnLeadSeconds) -> [LimitTerm] {
        let values = terms(boundaryHost: boundaryHost, targetHost: targetHost, finalReadbackHost: finalReadbackHost,
            requiredBeforeTargetSeconds: requiredBeforeTargetSeconds)
        guard let limit = values.map(\.1).min(), limit.isFinite else { return [] }
        return values.filter { $0.1 == limit }.map(\.0)
    }
}
