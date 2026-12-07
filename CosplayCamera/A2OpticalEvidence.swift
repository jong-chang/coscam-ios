import Foundation
import CryptoKit

// Observation only. Unvisited predicates are absent; nil passed marks metadata.
// No clock/property query or persistence is performed by this recorder.
struct A2AttachReadinessDiagnostic: Codable, Equatable, Sendable {
    struct Step: Codable, Equatable, Sendable {
        let name: String
        let passed: Bool?
        let values: [String: Double]
        let labels: [String: String]
        let flags: [String: Bool]
        let invalidNumericFields: [String]
    }
    let schema = "coscam-a2-attach-readiness-v1"
    let attached: Bool
    let firstFailedPredicate: String?
    let steps: [Step]
    let droppedStepCount: Int
}
final class A2AttachReadinessRecorder {
    private let maximumSteps: Int
    init(maximumSteps: Int = 64) { self.maximumSteps = min(128, max(1, maximumSteps)) }
    private var steps: [A2AttachReadinessDiagnostic.Step] = []
    private var firstFailed: String?
    private var dropped = 0
    @discardableResult func check(_ name: String, _ passed: Bool,
        values: [String: Double] = [:], labels: [String: String] = [:]) -> Bool {
        if !passed && firstFailed == nil { firstFailed = String(name.prefix(128)) }
        append(name, passed: passed, values: values, labels: labels, flags: [:])
        return passed
    }
    func note(_ name: String, values: [String: Double] = [:],
        labels: [String: String] = [:], flags: [String: Bool] = [:]) {
        append(name, passed: nil, values: values, labels: labels, flags: flags)
    }
    private func append(_ name: String, passed: Bool?, values: [String: Double],
        labels: [String: String], flags: [String: Bool]) {
        guard steps.count < maximumSteps else { dropped += 1; return }
        let keys = values.keys.sorted().prefix(64)
        let finite = Dictionary(uniqueKeysWithValues: keys.compactMap { key in
            values[key].flatMap { $0.isFinite ? (key, $0) : nil }
        })
        let invalid = keys.filter { values[$0]?.isFinite != true }
        let boundedLabels = Dictionary(uniqueKeysWithValues: labels.keys.sorted().prefix(32).map {
            ($0, String(labels[$0, default: ""].prefix(256)))
        })
        let boundedFlags = Dictionary(uniqueKeysWithValues: flags.keys.sorted().prefix(32).map { ($0, flags[$0]!) })
        steps.append(.init(name: String(name.prefix(128)), passed: passed, values: finite,
            labels: boundedLabels, flags: boundedFlags, invalidNumericFields: Array(invalid)))
    }
    func finish(_ attached: Bool) -> A2AttachReadinessDiagnostic {
        .init(attached: attached, firstFailedPredicate: firstFailed, steps: steps, droppedStepCount: dropped)
    }
}

// A saved acquisition and present transport readiness are different facts.
// This value is diagnostic evidence, never a permit for another write or API.
struct A2PostSaveAssessment: Codable, Equatable, Sendable {
    enum History: String, Codable, Sendable { case verified, attributionIncomplete, invalidHistory }
    let runID: UUID, connection: UUID
    let photoID: Int64?
    let observedHost: Double
    let history: History
    let historyDiagnostic: A2AttachReadinessDiagnostic
    let workflowDiagnostic: A2AttachReadinessDiagnostic
    let primaryClockStatus: String, secondaryClockStatus: String
    let primaryExpiredClockCallback: A2OfficialTransportSession.ExpiredClockCallback?
    let secondaryExpiredClockCallback: A2OfficialTransportSession.ExpiredClockCallback?
    let timingEvidenceStatus: String
    let opticalSynchronizationVerified = false
    let nextCaptureRequiresFreshAdmission = true
    var historyVerified: Bool { history == .verified }
    var workflowCurrent: Bool { workflowDiagnostic.attached }
}
struct A2PostSaveOutcomeSeal: Codable, Equatable, Sendable {
    let assessment: A2PostSaveAssessment
    let sealedHost: Double
    let preparationEpoch: Int
    let photoID: Int64
    let savedAssetID: String
}
struct A2PostCompletionWorkflowEvent: Codable, Equatable, Sendable {
    let host: Double
    let reason: String
}

// Memory-only observations of the existing low-power ACK wait. The clock
// traces report query success, not capture attachment. Retain at most 3 polls.
struct A2LowPowerReadinessObservation: Sendable {
    let host: Double, reason: String
    let ready: Bool, mayWait: Bool
    let clockGuard: A2AttachReadinessDiagnostic
    let terminalGuards: A2AttachReadinessDiagnostic
    let powerQuery: A2AttachReadinessDiagnostic?
    let primary: A2ProjectionClockCapture
    let secondary: A2ProjectionClockCapture?
    struct Report: Encodable {
        let host: Double?, reason: String
        let ready: Bool, mayWait: Bool
        let clockGuard: A2AttachReadinessDiagnostic
        let terminalGuards: A2AttachReadinessDiagnostic
        let powerQuery: A2AttachReadinessDiagnostic?
        let primary: A2ProjectionClockCapture.Evidence
        let secondary: A2ProjectionClockCapture.Evidence?
    }
    var report: Report {
        .init(host: host.isFinite ? host : nil, reason: String(reason.prefix(128)),
            ready: ready, mayWait: mayWait, clockGuard: clockGuard,
            terminalGuards: terminalGuards, powerQuery: powerQuery,
            primary: primary.evidence(at: host), secondary: secondary?.evidence(at: host))
    }
}
struct A2LowPowerReadinessEvidence: Sendable {
    let runID: UUID, expectedConnection: UUID
    let expectedSecondaryConnection: UUID?
    let startedHost: Double, limitHost: Double
    private(set) var firstPoll: A2LowPowerReadinessObservation?
    private(set) var firstFailure: A2LowPowerReadinessObservation?
    private(set) var lastPoll: A2LowPowerReadinessObservation?
    private(set) var evaluationCount = 0
    private(set) var terminalReason: String?
    private(set) var terminalHost: Double?
    mutating func observe(_ poll: A2LowPowerReadinessObservation) {
        evaluationCount += 1
        if firstPoll == nil { firstPoll = poll }
        if !poll.ready && firstFailure == nil { firstFailure = poll }
        lastPoll = poll
    }
    mutating func finish(_ reason: String, at host: Double) {
        terminalReason = String(reason.prefix(128)); terminalHost = host.isFinite ? host : nil
    }
    struct Report: Encodable {
        let schema = "coscam-a2-low-power-readiness-v1"
        let runID: UUID, expectedConnection: UUID, expectedSecondaryConnection: UUID?
        let startedHost: Double?, limitHost: Double?, terminalHost: Double?
        let terminalReason: String?
        let evaluationCount: Int
        let firstPoll: A2LowPowerReadinessObservation.Report?
        let firstFailure: A2LowPowerReadinessObservation.Report?
        let lastPoll: A2LowPowerReadinessObservation.Report?
        let maximumRetainedPolls = 3, maximumEncodedBytes = 262_144
        let clockCopyScope = "value copies after synchronous poll; trace queryHost values identify actual clock queries"
        let observationOnly = true
    }
    func encodedReport() -> Data? {
        let report = Report(runID: runID, expectedConnection: expectedConnection,
            expectedSecondaryConnection: expectedSecondaryConnection,
            startedHost: startedHost.isFinite ? startedHost : nil,
            limitHost: limitHost.isFinite ? limitHost : nil, terminalHost: terminalHost,
            terminalReason: terminalReason, evaluationCount: evaluationCount,
            firstPoll: firstPoll?.report, firstFailure: firstFailure?.report, lastPoll: lastPoll?.report)
        guard let data = try? JSONEncoder().encode(report), data.count <= report.maximumEncodedBytes else { return nil }
        return data
    }
}

enum A2FrameBoundaryAttempt: Sendable {
    case ready(A2FrameBoundarySnapshot), pending(UUID), terminal(String)
}
struct A2BoundaryPreparation: Codable, Equatable, Sendable {
    let observerID: UUID?
    let reason: String
    let values: [String: Double]
}
enum A2ProjectedPreparationResult: Equatable, Sendable {
    case sent, freshReadbackRequired(epoch: Int), stopped
}
// Typed pre-entry observation, not a radio/camera permit. At most first + last
// per epoch are retained. It contains numeric evaluations, never wire payloads.
struct A2PreEntryConsensusObservation: Codable, Equatable, Sendable {
    let runID: UUID, primaryConnection: UUID, secondaryConnection: UUID
    let photoID: Int64, epoch: Int
    let originHost: Double, targetHost: Double, readbackHost: Double
    let captureDeadlineHost: Double, secondaryDeadlineHost: Double
    let primary: A2OfficialTransportSession.PreEntryTakeProbe
    let secondary: A2OfficialTransportSession.PreEntryTakeProbe
    var exactTagDisagreement: Bool {
        primary.outcome != .rejected && secondary.outcome != .rejected &&
        (primary.outcome == .exactTagDisagreement || secondary.outcome == .exactTagDisagreement)
    }
    var ready: Bool { primary.outcome == .ready && secondary.outcome == .ready }
}
enum A2PreEntryAdmissionOutcome: String, Codable, Sendable {
    case ready, capacityPending, rejected
}
struct A2PreEntryAdmission: Equatable, Sendable {
    let outcome: A2PreEntryAdmissionOutcome
    let primaryCapacity: Bool, secondaryCapacity: Bool
    init(nonCapacityReady: Bool, primaryCapacity: Bool, secondaryCapacity: Bool) {
        self.primaryCapacity = primaryCapacity; self.secondaryCapacity = secondaryCapacity
        outcome = nonCapacityReady ? (primaryCapacity && secondaryCapacity ? .ready : .capacityPending) : .rejected
    }
    static let rejected = Self(nonCapacityReady: false, primaryCapacity: false, secondaryCapacity: false)
}
struct A2PreEntryCapacityObservation: Codable, Equatable, Sendable {
    let witnessID: UUID, planID: UUID
    let stage: A2EmissionAdmissionFailure.Stage
    let observedHost: Double
    let primaryCapacity: Bool, secondaryCapacity: Bool
    let consensus: A2PreEntryConsensusObservation
    // Capacity + exact-tag disagreement is terminal, not a new retry class.
    var capacityOnly: Bool { (!primaryCapacity || !secondaryCapacity) && consensus.ready }
}
enum A2PreEntrySendResult: Sendable {
    case completed, exactTagDisagreement(A2PreEntryConsensusObservation)
    case capacityPending(A2PreEntryCapacityObservation), stopped
}
struct A2EmissionAdmissionFailure: Codable, Equatable, Sendable {
    enum Stage: String, Codable, Sendable {
        case preEntryCamera, preEntrySafety, preEntryProbe, preEntryBinding, preEntryConsume
        case postEntryCamera, postEntryAdapter, postEntryProbe, postEntryGroup
        case primaryAuthority, primaryDecision, primaryImmediate, secondaryAuthority, secondaryDecision, completion
    }
    let stage: Stage
    let predicate: String
    let host: Double
    let primaryClockStatus: String
    let secondaryClockStatus: String
    let values: [String: Double]
    let invalidNumericFields: [String]
}
// One immutable host-coordinate plan per camera preparation. Device-clock
// payloads are deliberately absent: each peer still projects this same target
// using its fresh clock and the existing exact-consensus transport policy.
struct A2CommittedPhasePlan: Codable, Equatable, Sendable {
    let planID: UUID, runID: UUID, cameraGeneration: UUID
    let photoID: Int64, epoch: Int
    let primaryID: UUID, secondaryID: UUID
    let primaryConnection: UUID, secondaryConnection: UUID
    let originHost: Double, targetHost: Double, readbackHost: Double
    let captureDeadlineHost: Double, secondaryDeadlineHost: Double
    let phaseBand: A2PhaseBand
    let boundaryPlan: A2FrameBoundaryPlan
    var targetSelection: A2ConsensusTargetPlanner.Plan? = nil
    var targetSelectionRequired: Bool? = nil
    var readbackLimitHost: Double { readbackHost + 0.040 }
    // Geometry is historical evidence after sending. It does not re-estimate
    // clocks or move the selected target/boundary to fit a later observation.
    var targetGeometryValid: Bool {
        guard originHost.isFinite, targetHost.isFinite else { return false }
        guard let selected = targetSelection else { return targetHost == originHost + 0.078 }
        return selected.queryHost == originHost && selected.targetHost == targetHost &&
            selected.boundaryHost == boundaryPlan.boundaryHost &&
            selected.primaryDeadline == captureDeadlineHost && selected.secondaryDeadline == secondaryDeadlineHost &&
            selected.primaryModel.generation == primaryConnection && selected.secondaryModel.generation == secondaryConnection &&
            phaseBand == .early && phaseBand.contains(seconds: selected.boundaryHost - originHost) &&
            targetHost >= selected.boundaryHost + 0.001 && targetHost <= selected.boundaryHost + 0.004 &&
            targetHost <= originHost + 0.078 && targetHost > originHost &&
            targetHost < captureDeadlineHost - 1 && targetHost < secondaryDeadlineHost - 1
    }
}
// Value copies only on the send turn. Serialization and all file I/O happen
// on the capture's existing utility queue, after the radio critical section.
struct A2TargetSelectionObservation: Sendable {
    let epoch: Int
    let stage: String
    let host: Double, originHost: Double, boundaryHost: Double, targetHost: Double
    let selected: A2ConsensusTargetPlanner.Plan?
    let primary: A2ProjectionClockCapture, secondary: A2ProjectionClockCapture
    var selectionStartedHost: Double? = nil
    var selectionCompletedHost: Double? = nil
    struct PeerReport: Encodable {
        let deviceID: UUID?, connection: UUID
        let clock: A2ClockProjection.ObservationEvidence
    }
    struct Report: Encodable {
        let epoch: Int, stage: String
        let host: Double, originHost: Double, boundaryHost: Double, targetHost: Double
        let selectionStartedHost: Double?, selectionCompletedHost: Double?
        let selected: A2ConsensusTargetPlanner.Plan?
        let primary: PeerReport, secondary: PeerReport
    }
    var report: Report {
        // Write histories already have their own transport evidence. Keeping
        // all retained clock samples here is enough to replay this decision.
        .init(epoch: epoch, stage: stage, host: host, originHost: originHost,
            boundaryHost: boundaryHost, targetHost: targetHost,
            selectionStartedHost: selectionStartedHost, selectionCompletedHost: selectionCompletedHost,
            selected: selected,
            primary: .init(deviceID: primary.deviceID, connection: primary.connection,
                clock: primary.clock.observationEvidence(at: host)),
            secondary: .init(deviceID: secondary.deviceID, connection: secondary.connection,
                clock: secondary.clock.observationEvidence(at: host)))
    }
}
struct A2CameraPreparation: Codable, Equatable, Sendable {
    let epoch: Int
    let reservedHost: Double?
    var readbackStartedHost: Double?, readbackCompletedHost: Double?
    var endedHost: Double?, endReason: String?
    var snapshot: A2FrameBoundarySnapshot?
    var boundary: A2BoundaryPreparation?
    var evaluation: A2TakeTagEvaluation?
    var senderEnteredHost: Double?
    var preEntryFirst: A2PreEntryConsensusObservation?
    var preEntryLast: A2PreEntryConsensusObservation?
    var preEntryCount: Int?
    var capacityFirst: A2PreEntryCapacityObservation?
    var capacityLast: A2PreEntryCapacityObservation?
    var capacityCount: Int?
    var firstAdmissionFailure: A2EmissionAdmissionFailure?
    var phaseMiss: A2PrePhaseMissObservation?
    var committedPhasePlan: A2CommittedPhasePlan?
}
protocol A2PreviewEvidenceSink: AnyObject, Sendable {
    func record(_ kind: String, host: Double, values: [String: Double], flags: [String: Bool])
    func close(reason: String)
    func frameBoundarySnapshot(at host: Double) -> A2FrameBoundarySnapshot?
    func frameBoundaryAttempt(at host: Double) -> A2FrameBoundaryAttempt
    func frameBoundaryCurrent(_ snapshot: A2FrameBoundarySnapshot, at host: Double) -> Bool
    func withCurrentFrameBoundary(_ snapshot: A2FrameBoundarySnapshot, at host: Double, commit: () -> Bool) -> Bool
}
extension A2PreviewEvidenceSink {
    func frameBoundarySnapshot(at host: Double) -> A2FrameBoundarySnapshot? { nil }
    func frameBoundaryAttempt(at host: Double) -> A2FrameBoundaryAttempt { .terminal("unsupportedObserver") }
    func frameBoundaryCurrent(_ snapshot: A2FrameBoundarySnapshot, at host: Double) -> Bool { false }
    func withCurrentFrameBoundary(_ snapshot: A2FrameBoundarySnapshot, at host: Double, commit: () -> Bool) -> Bool { false }
}

// One bounded diagnostic record, shared by the camera callback queue and main.
// It never saves/deletes a Photos asset; CameraModel's normal save path owns that.
final class A2OpticalCapture: @unchecked Sendable {
    struct Event: Codable { let kind: String; let host: Double; let values: [String: Double]; let flags: [String: Bool] }
    struct FFE1: Codable, Equatable { let host: Double; let observation: A2FFE1Observation; let matchesTakeUnderBCDUnitHypothesis: Bool }
    struct Original: Codable, Equatable { let filename: String; let bytes: Int; let sha256: String }
    struct StorageStatus: Codable, Sendable {
        let writeFailed: Bool
        let originalCount: Int
        let originalsVerified: Bool
        let manifestVerified: Bool
        var verified: Bool { !writeFailed && originalCount > 0 && originalsVerified && manifestVerified }
    }
    struct DualDeviceTake: Codable, Equatable {
        let deviceID: UUID, connection: UUID
        let primary: Bool
        var evaluation: A2TakeTagEvaluation?
        var requestedHost: Double?, returnedHost: Double?, protocolMilliseconds: UInt32?
        var sent = false
    }
    struct DualTake: Codable, Equatable {
        let schema = "coscam-two-a2-shared-shot-v1"
        var devices: [DualDeviceTake]
        var originHost: Double?, targetHost: Double?, cameraBoundaryHost: Double?
        var commonPhaseReached: Bool?
        var secondaryFFE1: [FFE1] = []
        var sentCount: Int { devices.filter(\.sent).count }
        var partial: Bool { sentCount == 1 }
    }
    struct EmissionDeviceTake: Codable, Equatable {
        let deviceID: UUID, connection: UUID
        let primary: Bool, expected: Bool
        var evaluation: A2TakeTagEvaluation?
        var requestedHost: Double?, returnedHost: Double?, protocolMilliseconds: UInt32?
        var sent = false
        var permitCount = 0, requestCount = 0
        var suppressed = false
    }
    struct EmissionGroup: Codable, Equatable {
        let schema = "coscam-a2-shared-early-emission-v1"
        let permit: A2EmissionComparisonPermit
        var devices: [EmissionDeviceTake]
        var originHost: Double?, targetHost: Double?, cameraBoundaryHost: Double?
        var commonPhaseReached: Bool?
        var admitted = false, terminal = false
        var unknownReceiptCount = 0, unknownTakeWriteRequests = 0
        var invalidNumericFields: [String] = []
        var primaryPermitCount: Int?, secondaryPermitCount: Int?
        var primaryRequestCount: Int?, secondaryRequestCount: Int?
        var failure: String?
        var secondaryFFE1: [FFE1] = []
        var expectedCount: Int { permit.mask.expectedCount }
        var actualTakeWriteRequests: Int { devices.reduce(unknownTakeWriteRequests) { $0 + $1.requestCount } }
        var planSatisfied: Bool {
            admitted && terminal && failure == nil && invalidNumericFields.isEmpty && unknownReceiptCount == 0 && unknownTakeWriteRequests == 0 &&
            originHost != nil && targetHost != nil && devices.count == 2 &&
            devices[0].primary && !devices[1].primary &&
            devices[0].deviceID == permit.primaryID && devices[1].deviceID == permit.secondaryID &&
            devices[0].connection != devices[1].connection &&
            primaryPermitCount == devices[0].permitCount && secondaryPermitCount == devices[1].permitCount &&
            primaryRequestCount == devices[0].requestCount && secondaryRequestCount == devices[1].requestCount &&
            devices[0].expected == permit.mask.includesPrimary && devices[1].expected == permit.mask.includesSecondary &&
            devices.allSatisfy { device in
                device.expected ? (device.sent && !device.suppressed && device.permitCount == 1 && device.requestCount == 1 &&
                    device.evaluation != nil && device.requestedHost != nil && device.returnedHost != nil && device.protocolMilliseconds != nil) :
                    (device.suppressed && !device.sent && device.permitCount == 0 && device.requestCount == 0 &&
                     device.evaluation == nil && device.requestedHost == nil && device.returnedHost == nil && device.protocolMilliseconds == nil)
            }
        }
        var partialFailure: Bool { actualTakeWriteRequests > 0 && !planSatisfied }
    }
    struct Evidence: Codable {
        let schema = "coscam-a2-optical-once-v4"
        let runID: UUID, attempt: UUID, connection: UUID
        let entrySource: A2CaptureEntry
        let comparisonPermitID: UUID?
        let emissionPermit: A2EmissionComparisonPermit?
        let deadlineHost: Double
        let expectedTake: Bool
        let shutterDenominator: Int
        let ordinaryProfilePermit: A2OrdinaryProfilePermit?
        let requestedExposureProfile: A2ExposureProfile?
        let exposureProfileEnforcement: A2ExposureProfile.Enforcement?
        var wbApplication: A2WBApplicationObservation? = nil
        let takeAnchor: A2TakeAnchor
        let apiDelayMilliseconds: Int
        let apiSchedule: A2APISchedule
        let phaseBand: A2PhaseBand?
        var phaseBandActual: A2PhaseBandActual?
        var frameBoundarySnapshot: A2FrameBoundarySnapshot?
        var boundaryPreparation: A2BoundaryPreparation?
        var frameBoundaryPlan: A2FrameBoundaryPlan?
        var committedPhasePlan: A2CommittedPhasePlan?
        var targetSelectionPersistFailed: Bool?
        var targetSelectionPersistFailure: String?
        var frameBoundaryCameraState: A2BoundaryCameraState?
        let requestedRAWChoice: String?
        let takeTagMode: A2TakeTagMode
        let callbackMode: String
        var takeEvaluation: A2TakeTagEvaluation?
        var cameraPreparations: [A2CameraPreparation]?
        var attachReadiness: A2AttachReadinessDiagnostic?
        let captureAnchor = "explicit uncalibrated Take anchor; not a measured exposure start"
        let clockPolicy: String
        let lowPowerEvidence = "exact M/1/128 commands independently associated with official UI; A4/A1 acknowledgments are not setting-value readback"
        let synchronizationQualified = false
        var photoID: Int64?
        var generation: UUID?
        var takeProtocolMilliseconds: UInt32?
        var takeSent = false
        var dualTake: DualTake?
        var emissionGroup: EmissionGroup?
        var takeWriteRequestedHost: Double?
        var referenceWithoutTakeObserved = false
        var preAPIWillCaptureObserved = false
        var captureRequested = false
        var captureFinished = false
        var cancelled = false
        var failure: String?
        var admissionFailure: A2AdmissionFailure?
        var events: [Event] = []
        var ffe1: [FFE1] = []
        var originals: [Original] = []
        var savedAssetID: String?
        var restorationVerified: Bool?
        var postSaveAssessment: A2PostSaveAssessment?
        var postSaveOutcomeSeal: A2PostSaveOutcomeSeal?
        var postCompletionWorkflowEvents: [A2PostCompletionWorkflowEvent]?
        var postCompletionWorkflowEventsDropped: Int?
    }
    let runID: UUID, attempt: UUID, connection: UUID
    let entrySource: A2CaptureEntry
    let comparisonPermitID: UUID?
    let emissionPermit: A2EmissionComparisonPermit?
    let deadlineHost: Double
    let referenceOnly: Bool
    let exposureProfile: A2ExposureProfile
    let wbApplication: A2WBApplicationObservation?
    let ordinaryProfilePermit: A2OrdinaryProfilePermit?
    var shutter: A2OpticalShutter { exposureProfile.shutter }
    let takeAnchor: A2TakeAnchor
    let apiDelay: A2APIDelay
    let apiSchedule: A2APISchedule
    let phaseBand: A2PhaseBand?
    let rawChoice: String?
    let takeTagMode: A2TakeTagMode
    let callbackMode: String
    let folder: URL
    let flashRecord: FlashPhotoRecord
    private let preview: (any A2PreviewEvidenceSink)?
    weak var flash: ExternalFlash?
    private let lock = NSLock()
    private let io = DispatchQueue(label: "a2.optical-evidence", qos: .utility)
    private var gate: A2TakeOnceGate
    private var evidence: Evidence
    private var targetSelectionObservations: [A2TargetSelectionObservation] = [] // at most selection+first failure for each of 2 epochs
    private var ioFailed = false
    private var preAPIStarted = false
    private var preAPIAuthorization: (due: Double, checked: Double)?
    private var preparationEpoch = 1
    // Pure thread-safe flag from the originating preparation task, not the
    // ambient Task of a GCD deadline callback. Never grants a write permit.
    private var originCancellationCheck: (@Sendable () -> Bool)?
    private var completedGroupPreparationEpoch: Int?
    private var pendingFreshReadback = false
    private var preparationObserverID: UUID?
    private var takeSenderEntered = false
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    private var continuousPreparation: A2ContinuousPreparationProof?
    private var continuousIdentity: A2ContinuousCameraBinding?
    private var continuousAPI: PhysicalAPIInvocationCapability?
    private var continuousCommittedHost: Double?
    private var continuousCommitRecorded = false
    enum ContinuousAPIDiagnosticDisposition: String, Sendable {
        case recorded, historyAlreadySealed, eventLimit, missingMarker, foreignFact
    }
    private var continuousDiagnosticDisposition: ContinuousAPIDiagnosticDisposition?
#endif

    init(runID: UUID, attempt: UUID, connection: UUID, deadlineHost: Double,
         folder: URL, flash: ExternalFlash, referenceOnly: Bool = false, shutter: A2OpticalShutter = .quarter,
         takeAnchor: A2TakeAnchor = .willCapture, apiDelay: A2APIDelay = .zero,
         preview: (any A2PreviewEvidenceSink)? = nil, rawChoice: String? = nil,
         takeTagMode: A2TakeTagMode = .connectionClock, callbackMode: String = "main",
         apiSchedule: A2APISchedule = .fixedDelay, phaseBand: A2PhaseBand? = nil,
         entrySource: A2CaptureEntry = .diagnostic, comparisonPermitID: UUID? = nil, emissionPermit: A2EmissionComparisonPermit? = nil, exposureProfile: A2ExposureProfile? = nil,wbApplication: A2WBApplicationObservation? = nil,ordinaryProfilePermit:A2OrdinaryProfilePermit? = nil) throws {
        let profile = exposureProfile ?? (entrySource == .ordinary ? .referenceFixed : .legacy(shutter: shutter))
        guard profile.shutter == shutter, profile.isAdmittedEnvelope,
              (profile.researchEnvelope
                ? (entrySource == .ordinary && comparisonPermitID == nil && emissionPermit?.researchProfile == profile &&
                    emissionPermit?.researchWBApplication == wbApplication && emissionPermit?.structurallyValid == true)
                : (profile.isLegacyEnvelope || (entrySource == .ordinary && comparisonPermitID == nil && emissionPermit == nil))),
              (profile.requiresWBApplicationObservation ? wbApplication?.matches(profile:profile) == true : wbApplication == nil) else {
            throw NSError(domain:"A2ExposureProfile",code:1,userInfo:[NSLocalizedDescriptionKey:"Unadmitted exposure profile"])
        }
        guard ordinaryProfilePermit.map({ entrySource == .ordinary && comparisonPermitID == nil && emissionPermit == nil &&
            $0.matches(runID:runID,profile:profile,wb:wbApplication,expectedCount:$0.selectedIDs.count) }) ??
                (profile.isLegacyEnvelope || profile.researchEnvelope) else {
            throw NSError(domain:"A2OrdinaryProfile",code:1,userInfo:[NSLocalizedDescriptionKey:"Unbound ordinary variable profile"])
        }
        self.ordinaryProfilePermit=ordinaryProfilePermit
        self.runID = runID; self.attempt = attempt; self.connection = connection
        if let emissionPermit {
            let candidate=A2OpticalConfiguration(runID:runID,referenceOnly:referenceOnly,shutter:shutter,
                takeAnchor:takeAnchor,apiDelay:apiDelay,observePreview:preview != nil,rawChoice:rawChoice,
                takeTagMode:takeTagMode,apiSchedule:apiSchedule,phaseBand:phaseBand,entrySource:entrySource,
                comparisonPermitID:comparisonPermitID,emissionPermit:emissionPermit,exposureProfile:profile,wbApplication:wbApplication,ordinaryProfilePermit:ordinaryProfilePermit)
            guard candidate == emissionPermit.configuration,
                  emissionPermit.structurallyValid else {
                throw NSError(domain:"A2EmissionComparison",code:1,userInfo:[NSLocalizedDescriptionKey:"Invalid immutable emission profile"])
            }
        }
        self.entrySource = entrySource; self.comparisonPermitID = comparisonPermitID; self.emissionPermit = emissionPermit
        self.deadlineHost = deadlineHost; self.folder = folder; self.flash = flash
        self.referenceOnly = referenceOnly; self.exposureProfile = profile;self.wbApplication=wbApplication
        self.takeAnchor = takeAnchor; self.apiDelay = apiDelay; self.rawChoice = rawChoice; self.apiSchedule = apiSchedule; self.phaseBand = phaseBand
        self.takeTagMode = takeTagMode; self.callbackMode = callbackMode
        self.preview = preview
        gate = A2TakeOnceGate(connection: connection, deadlineHost: deadlineHost)
        evidence = Evidence(runID: runID, attempt: attempt, connection: connection, entrySource: entrySource, comparisonPermitID: comparisonPermitID, emissionPermit: emissionPermit, deadlineHost: deadlineHost,
                            expectedTake: emissionPermit.map { $0.mask.expectedCount > 0 } ?? !referenceOnly, shutterDenominator: shutter.rawValue, ordinaryProfilePermit:ordinaryProfilePermit, requestedExposureProfile: profile,
                            exposureProfileEnforcement: A2ExposureProfile.enforcement(ordinary: entrySource == .ordinary),
                            takeAnchor: takeAnchor, apiDelayMilliseconds: apiDelay.rawValue, apiSchedule: apiSchedule, phaseBand: phaseBand, requestedRAWChoice: rawChoice,
                            takeTagMode: takeTagMode, callbackMode: callbackMode,
                            clockPolicy: takeTagMode == .connectionClock
                                ? "same connection-generation clock as Sync and Time; no fixed offset"
                                : "experimental device projection at main send evaluation +78 ms; host callback coordinate and target semantics unverified")
        evidence.wbApplication=wbApplication
        flashRecord = FlashPhotoRecord(.init(enabled: emissionPermit.map { $0.mask.expectedCount > 0 } ?? !referenceOnly, requestedStops: 7, appliedStops: nil,
                                             anchor: emissionPermit != nil ? "a2SharedEarlyEmissionComparison" : referenceOnly ? "a2ReferenceNoTake" : (takeAnchor == .preAPI ? "a2PreAPIClock" : "a2WillCaptureClock"), delayMilliseconds: 0))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(evidence).write(to: folder.appendingPathComponent("evidence.json"), options: .withoutOverwriting)
    }
    var photoID: Int64? { lock.lock(); defer { lock.unlock() }; return evidence.photoID }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    var continuousPreparationProof: A2ContinuousPreparationProof? { lock.lock(); defer { lock.unlock() }; return continuousPreparation }
    var continuousCameraBinding: A2ContinuousCameraBinding? { lock.lock(); defer { lock.unlock() }; return continuousIdentity }
    var continuousAPIRequired: Bool { lock.lock(); defer { lock.unlock() }; return continuousPreparation != nil }
    func installContinuousPreparationProof(_ proof: A2ContinuousPreparationProof) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard ordinaryDualProfileEnabledLocked, proof.runID == runID,
              continuousPreparation == nil, evidence.photoID == nil,
              !preAPIStarted, !gate.cancelled, !ioFailed else { return false }
        continuousPreparation=proof; return true
    }
    func bindContinuousCameraIdentity(_ binding: A2ContinuousCameraBinding) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let proof=continuousPreparation, continuousIdentity == nil,
              binding.runID == runID, binding.photoID == evidence.photoID,
              binding.captureGeneration == evidence.generation,
              binding.preparationOwner == proof.workflowOwner,
              binding.workflowOwner.epoch == proof.workflowOwner.epoch,
              binding.workflowOwner.ancestorIDs.contains(proof.workflowOwner.id),
              !preAPIStarted, !evidence.captureRequested, !gate.cancelled, !ioFailed else { return false }
        continuousIdentity=binding; return true
    }
    private func continuousPlanMatchesLocked(_ binding: A2ContinuousCameraBinding,
        api: PhysicalAPIInvocationCapability.Binding) -> Bool {
        guard continuousIdentity === binding, let proof=continuousPreparation,
              binding.preparationOwner == proof.workflowOwner,
              binding.runID == runID, binding.photoID == evidence.photoID,
              binding.captureGeneration == evidence.generation,
              binding.workflowOwner.epoch == binding.preparationOwner.epoch,
              binding.workflowOwner.ancestorIDs.contains(binding.preparationOwner.id),
              api.photoID == binding.photoID, api.captureGeneration == binding.captureGeneration,
              api.candidate == binding.candidate, api.shot.intent.run == runID,
              api.shot.intent.owner == binding.preparationOwner.id,
              api.shot.intent.cameraEpoch == binding.preparationOwner.epoch.configuration,
              let plan=evidence.committedPhasePlan, committedPhaseBindingCurrentLocked(plan),
              api.plan.id == plan.planID, api.plan.cameraEpoch == binding.preparationOwner.epoch.configuration,
              api.plan.origin == plan.originHost, api.plan.readback == plan.readbackHost,
              api.plan.target == plan.targetHost, api.plan.boundary == plan.boundaryPlan.boundaryHost,
              api.plan.framePeriod == plan.boundaryPlan.snapshot.period,
              let dual=evidence.dualTake, dual.devices.count == 2, dual.sentCount == 2,
              dual.devices[0].primary, !dual.devices[1].primary,
              dual.devices[0].deviceID == plan.primaryID, dual.devices[0].connection == plan.primaryConnection,
              dual.devices[1].deviceID == plan.secondaryID, dual.devices[1].connection == plan.secondaryConnection,
              dual.devices.compactMap(\.protocolMilliseconds) == api.plan.tags else { return false }
        return true
    }
    func installContinuousAPICapability(_ capability: PhysicalAPIInvocationCapability,
        binding: A2ContinuousCameraBinding) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard continuousAPI == nil, !evidence.captureRequested, !gate.cancelled, !ioFailed,
              continuousPlanMatchesLocked(binding, api: capability.binding) else { return false }
        continuousAPI=capability; return true
    }
    func continuousAPIHistory() -> (binding: A2ContinuousCameraBinding, capability: PhysicalAPIInvocationCapability)? {
        lock.lock(); defer { lock.unlock() }
        guard let binding=continuousIdentity, let capability=continuousAPI else { return nil }
        return (binding,capability)
    }
    func continuousAPIInvocation() -> (binding: A2ContinuousCameraBinding, capability: PhysicalAPIInvocationCapability)? {
        lock.lock(); defer { lock.unlock() }
        guard let binding=continuousIdentity, let capability=continuousAPI,
              continuousPlanMatchesLocked(binding, api: capability.binding) else { return nil }
        return (binding,capability)
    }
    // Called only by the delegated capability while the actual camera fence is
    // held. Lock order: capability -> context -> frozen observer. No Main call.
    func commitContinuousPhotoAPI(binding: A2ContinuousCameraBinding,
        capability: PhysicalAPIInvocationCapability.Binding, at host: Double) -> Bool {
        lock.lock()
        guard continuousPlanMatchesLocked(binding, api: capability),
              evidence.photoID == binding.photoID, !evidence.captureRequested, !gate.cancelled, !ioFailed,
              host.isFinite, host < deadlineHost-1, preAPIInvocationAllowedLocked(at: host) else { lock.unlock(); return false }
        let commit = { () -> Bool in
            let checked=CaptureTiming.now
            guard checked >= host, checked < self.deadlineHost-1,
                  self.continuousPlanMatchesLocked(binding, api: capability),
                  self.preAPIInvocationAllowedLocked(at: checked) else { return false }
            self.continuousCommittedHost=checked
            self.evidence.captureRequested=true
            return true
        }
        let committed: Bool
        if apiSchedule.usesPreviewBoundary, let snapshot=evidence.frameBoundarySnapshot {
            committed=preview?.withCurrentFrameBoundary(snapshot, at:host, commit:commit) == true
        } else { committed=false } // Continuous ordinary profile never takes fixed-delay fallback.
        lock.unlock()
        return committed
    }
    // Diagnostic observer association is deliberately after the API sink. The
    // committed marker itself was sealed at the real observer decision above.
    var continuousAPIDiagnosticDisposition: ContinuousAPIDiagnosticDisposition? {
        lock.lock(); defer { lock.unlock() }; return continuousDiagnosticDisposition
    }
    @discardableResult func recordContinuousAPICommitAfterReturn(
        _ fact: PhysicalAPIInvocationCapability.Fact? = nil) -> ContinuousAPIDiagnosticDisposition {
        lock.lock()
        if continuousCommitRecorded, let status=continuousDiagnosticDisposition { lock.unlock(); return status }
        guard let host=continuousCommittedHost else { lock.unlock(); return .missingMarker }
        if let fact, fact.capabilityID != continuousAPI?.id || fact.binding != continuousAPI?.binding {
            lock.unlock(); return .foreignFact
        }
        continuousCommitRecorded=true
        // Callback-first/late diagnostics never change accepted save history
        // or enqueue a potentially failing manifest write after its seal.
        guard evidence.postSaveOutcomeSeal == nil else {
            continuousDiagnosticDisposition = .historyAlreadySealed
            lock.unlock(); return .historyAlreadySealed
        }
        var markers=[Event(kind:"apiCommitted",host:host,values:[:],flags:[:])]
        if let fact {
            markers.append(Event(kind:"apiInvocation",host:fact.requestHost,values:[:],flags:[:]))
            if let returned=fact.returnedHost, fact.outcome == .returned {
                markers.append(Event(kind:"apiReturn",host:returned,values:[:],flags:[:]))
            } else {
                markers.append(Event(kind:"continuousAPIOutcomeUnknown",host:fact.requestHost,
                    values:[:],flags:["apiClaimed":true,"returnObserved":false,"noReplay":true]))
            }
        }
        let room=max(0,64-evidence.events.count)
        let accepted=Array(markers.prefix(room))
        let status: ContinuousAPIDiagnosticDisposition = accepted.count == markers.count ? .recorded:.eventLimit
        continuousDiagnosticDisposition=status
        // persistLocked snapshots and io.async-enqueues; it is not sync disk I/O.
        // Even this work is after the sink, never inside atomic API admission.
        if !accepted.isEmpty { evidence.events.append(contentsOf:accepted); persistLocked() }
        lock.unlock()
        // Diagnostic association can drop independently; it is not photo proof.
        for marker in markers {
            preview?.record(marker.kind,host:marker.host,values:marker.values,flags:marker.flags)
        }
        return status
    }
#endif
    var attachReadinessDiagnostic: A2AttachReadinessDiagnostic? {
        lock.lock(); defer { lock.unlock() }; return evidence.attachReadiness
    }
    // The caller's existing prepared/cancel event persists this observation.
    // Recording cannot change attach's Boolean result or start any I/O here.
    func recordAttachReadiness(_ diagnostic: A2AttachReadinessDiagnostic) {
        lock.lock(); defer { lock.unlock() }
        if evidence.attachReadiness == nil { evidence.attachReadiness = diagnostic }
    }
    // Exact ordinary two-A2 capability: no diagnostic/comparison permit is
    // manufactured. The configured role pair remains immutable for this run.
    private var ordinaryDualProfileEnabledLocked: Bool {
        let configuration = A2OpticalConfiguration(runID: runID, referenceOnly: referenceOnly,
            shutter: shutter, takeAnchor: takeAnchor, apiDelay: apiDelay, observePreview: preview != nil,
            rawChoice: rawChoice, takeTagMode: takeTagMode, apiSchedule: apiSchedule, phaseBand: phaseBand,
            entrySource: entrySource, comparisonPermitID: comparisonPermitID, emissionPermit: emissionPermit,exposureProfile:exposureProfile,wbApplication:wbApplication,ordinaryProfilePermit:ordinaryProfilePermit)
        return A2OrdinaryDualCapture.accepts(configuration) && emissionPermit == nil && comparisonPermitID == nil
    }
    var ordinaryDualProfileEnabled: Bool {
        lock.lock(); defer { lock.unlock() }; return ordinaryDualProfileEnabledLocked
    }
    private var ordinaryDualConsensusPreparationEnabledLocked: Bool {
        guard ordinaryDualProfileEnabledLocked,
              evidence.emissionGroup == nil, let dual = evidence.dualTake, dual.devices.count == 2 else { return false }
        let primary = dual.devices[0], secondary = dual.devices[1]
        return primary.primary && !secondary.primary && primary.deviceID != secondary.deviceID &&
            primary.connection == connection && primary.connection != secondary.connection
    }
    var ordinaryDualConsensusPreparationEnabled: Bool {
        lock.lock(); defer { lock.unlock() }; return ordinaryDualConsensusPreparationEnabledLocked
    }
    private var comparisonRecoveryEnabledLocked: Bool {
        if ordinaryDualConsensusPreparationEnabledLocked { return true }
        // Preserve the existing explicitly marked phase-comparison path.
        if entrySource == .ordinary && comparisonPermitID == runID && !referenceOnly &&
            takeAnchor == .preAPI && apiSchedule == .nearestPreviewBoundary &&
            takeTagMode == .projectedDevicePlus78 && (phaseBand == .early || phaseBand == .central) &&
            evidence.dualTake?.devices.count == 2 { return true }
        // Shared-emission recovery retains the exact immutable U profile and
        // configured A/B roles. It never creates a phase-comparison permit.
        guard entrySource == .ordinary, comparisonPermitID == nil, !referenceOnly,
              takeAnchor == .preAPI, apiSchedule == .nearestPreviewBoundary,
              takeTagMode == .projectedDevicePlus78, phaseBand == .early,
              shutter == .thirtieth, apiDelay == .ms90, rawChoice == "bayer", preview != nil,
              let permit = emissionPermit, permit.runID == runID,
              evidence.dualTake == nil, let group = evidence.emissionGroup,
              group.permit == permit, group.devices.count == 2 else { return false }
        let primary = group.devices[0], secondary = group.devices[1]
        return primary.primary && !secondary.primary &&
            primary.deviceID == permit.primaryID && secondary.deviceID == permit.secondaryID &&
            primary.deviceID != secondary.deviceID && primary.connection == connection &&
            primary.connection != secondary.connection &&
            primary.expected == permit.mask.includesPrimary && secondary.expected == permit.mask.includesSecondary
    }
    var comparisonRecoveryEnabled: Bool {
        lock.lock(); defer { lock.unlock() }; return comparisonRecoveryEnabledLocked
    }
    private var emissionPreparationUntouchedLocked: Bool {
        guard let group = evidence.emissionGroup else { return emissionPermit == nil }
        return group.permit == emissionPermit && !group.admitted && !group.terminal &&
            group.originHost == nil && group.targetHost == nil && group.cameraBoundaryHost == nil &&
            group.commonPhaseReached == nil && group.unknownReceiptCount == 0 && group.unknownTakeWriteRequests == 0 &&
            group.invalidNumericFields.isEmpty && group.failure == nil &&
            group.primaryPermitCount == nil && group.secondaryPermitCount == nil &&
            group.primaryRequestCount == nil && group.secondaryRequestCount == nil &&
            group.devices.allSatisfy {
                !$0.sent && !$0.suppressed && $0.permitCount == 0 && $0.requestCount == 0 &&
                $0.evaluation == nil && $0.requestedHost == nil && $0.returnedHost == nil &&
                $0.protocolMilliseconds == nil
            }
    }
    private var preparationUntouchedLocked: Bool {
        !takeSenderEntered && senderPreparationUntouchedLocked
    }
    private var senderPreparationUntouchedLocked: Bool {
        !gate.attempted && !gate.cancelled && !ioFailed &&
        !evidence.captureRequested && !evidence.takeSent && evidence.takeWriteRequestedHost == nil &&
        preAPIAuthorization == nil && evidence.frameBoundaryPlan == nil &&
        evidence.emissionGroup?.admitted != true && evidence.emissionGroup?.terminal != true &&
        emissionPreparationUntouchedLocked &&
        evidence.dualTake?.originHost == nil && evidence.dualTake?.targetHost == nil &&
        evidence.dualTake?.devices.allSatisfy {
            !$0.sent && $0.evaluation == nil && $0.requestedHost == nil && $0.returnedHost == nil
        } != false
    }
    func currentPreparation(_ epoch: Int, awaitingReadback: Bool = false) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return preparationEpoch == epoch && pendingFreshReadback == awaitingReadback &&
            preparationUntouchedLocked
    }
    func bindOriginCancellationCheck(_ check: @escaping @Sendable () -> Bool,
                                     preparationEpoch epoch: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard preparationEpoch == epoch, !pendingFreshReadback, preparationUntouchedLocked,
              originCancellationCheck?() != true, !check() else { return false }
        originCancellationCheck = check
        return true
    }
    // Final admission observes the same preparation after the irreversible
    // sender-entry latch, while all Take/permit/API state is still untouched.
    // This never authorizes another preparation or clears the entry latch.
    func currentSenderPreparation(_ epoch: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return preparationEpoch == epoch && !pendingFreshReadback && takeSenderEntered &&
            senderPreparationUntouchedLocked
    }
    // Read-only post-command proof. It never reopens preparation or grants a
    // wire/API permit. The epoch was frozen with the actual immutable target.
    func completedTakeGroupCurrent(beforePhoto: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return completedTakeGroupCurrentLocked(beforePhoto: beforePhoto)
    }
    private func completedTakeGroupCurrentLocked(beforePhoto: Bool) -> Bool {
        guard entrySource == .ordinary, takeTagMode == .projectedDevicePlus78,
              takeSenderEntered, preAPIStarted, gate.attempted, !pendingFreshReadback,
              completedGroupPreparationEpoch == preparationEpoch,
              !gate.cancelled, !ioFailed, evidence.failure == nil,
              evidence.photoID != nil, evidence.generation != nil else { return false }
        if beforePhoto {
            guard !evidence.captureRequested, !evidence.captureFinished else { return false }
        } else {
            guard evidence.captureRequested, evidence.captureFinished,
                  evidence.savedAssetID?.isEmpty == false else { return false }
        }
        if let group = evidence.emissionGroup {
            guard group.permit == emissionPermit, group.permit.runID == runID, group.planSatisfied,
                  let origin = group.originHost, let target = group.targetHost,
                  origin.isFinite, target.isFinite, targetPlanGeometryCurrentLocked(originHost: origin, targetHost: target),
                  target < deadlineHost - 1,
                  group.devices.first(where: { $0.primary })?.connection == connection else { return false }
            return true // Includes a formally terminal, fully suppressed OFF group.
        }
        guard emissionPermit == nil, let dual = evidence.dualTake,
              dual.devices.count == 2, dual.sentCount == 2, !dual.partial,
              let origin = dual.originHost, let target = dual.targetHost,
              origin.isFinite, target.isFinite, targetPlanGeometryCurrentLocked(originHost: origin, targetHost: target),
              target < deadlineHost - 1, evidence.takeSent,
              dual.devices[0].primary, !dual.devices[1].primary,
              dual.devices[0].connection == connection,
              dual.devices[0].connection != dual.devices[1].connection,
              dual.devices[0].deviceID != dual.devices[1].deviceID else { return false }
        return dual.devices.allSatisfy { device in
            device.sent && device.evaluation != nil && device.protocolMilliseconds != nil &&
                device.requestedHost.map { $0.isFinite && $0 >= origin && $0 < target } == true &&
                device.returnedHost.map { $0.isFinite && $0 >= (device.requestedHost ?? .infinity) } == true
        }
    }
    private var postSavePreparationValidLocked: Bool {
        let reason = evidence.cameraPreparations?.last?.endReason
        return reason == nil || reason == "takeRequested"
    }
    var postSavePreparationValid: Bool {
        lock.lock(); defer { lock.unlock() }; return postSavePreparationValidLocked
    }
    // Retain the diagnostic even when the caller's current condition differs.
    // Recording an assessment cannot seal history or authorize any action.
    @discardableResult func recordPostSaveAssessment(_ assessment: A2PostSaveAssessment) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard evidence.postSaveOutcomeSeal == nil, assessment.runID == runID,
              assessment.connection == connection, assessment.photoID == evidence.photoID,
              assessment.observedHost.isFinite, assessment.observedHost <= CaptureTiming.now else { return false }
        if evidence.postSaveAssessment != assessment { evidence.postSaveAssessment = assessment; persistLocked() }
        return true
    }
    // Called on the coordinator's main turn immediately after live attribution
    // and exact counters were checked. No await or new protocol action occurs.
    @discardableResult func sealPostSaveOutcome(_ assessment: A2PostSaveAssessment) -> Bool {
        lock.lock()
        guard evidence.postSaveOutcomeSeal == nil,
              assessment.runID == runID, assessment.connection == connection,
              assessment.photoID == evidence.photoID, assessment.observedHost.isFinite else {
            lock.unlock(); return false
        }
        evidence.postSaveAssessment = assessment
        guard assessment.historyVerified, assessment.historyDiagnostic.attached,
              assessment.historyDiagnostic.firstFailedPredicate == nil,
              assessment.observedHost <= CaptureTiming.now,
              completedTakeGroupCurrentLocked(beforePhoto: false),
              evidence.emissionGroup?.failure == nil, postSavePreparationValidLocked,
              let photoID = evidence.photoID, let savedAssetID = evidence.savedAssetID,
              !savedAssetID.isEmpty else { persistLocked(); lock.unlock(); return false }
        evidence.postSaveOutcomeSeal = .init(assessment: assessment, sealedHost: CaptureTiming.now,
            preparationEpoch: preparationEpoch, photoID: photoID, savedAssetID: savedAssetID)
        persistLocked(); lock.unlock()
        // Normally already terminal (disabled for OFF or commandSent for ON).
        // Resolve any pending observer; never claim an unobserved physical flash.
        flashRecord.finish(.captureEnded)
        return true
    }
    private var postSaveOutcomeSealedLocked: Bool {
        guard let seal = evidence.postSaveOutcomeSeal, seal.assessment.historyVerified,
              seal.preparationEpoch == preparationEpoch, seal.photoID == evidence.photoID,
              seal.savedAssetID == evidence.savedAssetID else { return false }
        return completedTakeGroupCurrentLocked(beforePhoto: false) && postSavePreparationValidLocked
    }
    var postSaveOutcomeSealed: Bool {
        lock.lock(); defer { lock.unlock() }; return postSaveOutcomeSealedLocked
    }
    var postSaveAssessment: A2PostSaveAssessment? {
        lock.lock(); defer { lock.unlock() }; return evidence.postSaveAssessment
    }
    var postCompletionWorkflowEvents: [A2PostCompletionWorkflowEvent] {
        lock.lock(); defer { lock.unlock() }; return evidence.postCompletionWorkflowEvents ?? []
    }
    func recordInitialPreparationReadback(startedHost: Double, completedHost: Double) {
        lock.lock(); defer { lock.unlock() }
        guard comparisonRecoveryEnabledLocked, preparationEpoch == 1, preparationUntouchedLocked,
              evidence.cameraPreparations == nil, preAPIStarted, evidence.frameBoundaryCameraState != nil,
              startedHost.isFinite, completedHost.isFinite, completedHost >= startedHost,
              completedHost < deadlineHost - 1 else { return }
        evidence.cameraPreparations = [.init(epoch: 1, reservedHost: nil,
            readbackStartedHost: startedHost, readbackCompletedHost: completedHost)]
        persistLocked()
    }
// Failure-only, bounded and memory-only. Cancel/reserve/group completion
    // persists it through existing paths; it never queues I/O before a Take.
    func recordEmissionAdmissionFailure(stage: A2EmissionAdmissionFailure.Stage, predicate: String, at host: Double,
        primaryClockStatus: String, secondaryClockStatus: String, values: [String: Double]) {
        guard host.isFinite else { return }
        let keys = Array(values.keys.sorted().prefix(64))
        let item = A2EmissionAdmissionFailure(stage: stage, predicate: String(predicate.prefix(128)), host: host,
            primaryClockStatus: String(primaryClockStatus.prefix(64)), secondaryClockStatus: String(secondaryClockStatus.prefix(64)),
            values: Dictionary(uniqueKeysWithValues: keys.compactMap { key in
                values[key].flatMap { $0.isFinite ? (key, $0) : nil }
            }), invalidNumericFields: keys.filter { values[$0]?.isFinite != true })
        lock.lock(); defer { lock.unlock() }
        guard emissionPermit != nil || ordinaryDualConsensusPreparationEnabledLocked,
              let count = evidence.cameraPreparations?.count, (1...2).contains(count),
              evidence.cameraPreparations?[count - 1].firstAdmissionFailure == nil else { return }
        evidence.cameraPreparations?[count - 1].firstAdmissionFailure = item
    }
    var committedPhasePlan: A2CommittedPhasePlan? {
        lock.lock(); defer { lock.unlock() }; return evidence.committedPhasePlan
    }
    private var committedPhaseScopeLocked: Bool {
        emissionPermit != nil || ordinaryDualProfileEnabledLocked
    }
    // Geometry is selected exactly once at the common origin. This is memory
    // only; the existing terminal/group/epoch receipt publishes the evidence.
    func commitPhasePlan(photoID: Int64, epoch: Int, originHost: Double, targetHost: Double,
        readbackHost: Double, primaryConnection: UUID, secondaryConnection: UUID,
        secondaryDeadlineHost: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return commitPhasePlanLocked(photoID: photoID, epoch: epoch, originHost: originHost,
            requestedTarget: targetHost, readbackHost: readbackHost, primaryConnection: primaryConnection,
            secondaryConnection: secondaryConnection, secondaryDeadlineHost: secondaryDeadlineHost,
            clocks: nil) != nil
    }
    // Product common entry: computes one boundary and selects one target at the
    // observed, actual origin. Nil selection retains the old target ONLY for
    // the existing typed refusal/repreparation path, never permission to send.
    func commitSelectedPhasePlan(photoID: Int64, epoch: Int, originHost: Double,
        readbackHost: Double, primary: A2ProjectionClockCapture, secondary: A2ProjectionClockCapture,
        secondaryDeadlineHost: Double) -> A2CommittedPhasePlan? {
        lock.lock(); defer { lock.unlock() }
        return commitPhasePlanLocked(photoID: photoID, epoch: epoch, originHost: originHost,
            requestedTarget: nil, readbackHost: readbackHost, primaryConnection: primary.connection,
            secondaryConnection: secondary.connection, secondaryDeadlineHost: secondaryDeadlineHost,
            clocks: (primary, secondary))
    }
    private func commitPhasePlanLocked(photoID: Int64, epoch: Int, originHost: Double, requestedTarget: Double?,
        readbackHost: Double, primaryConnection: UUID, secondaryConnection: UUID,
        secondaryDeadlineHost: Double,
        clocks: (primary: A2ProjectionClockCapture, secondary: A2ProjectionClockCapture)?) -> A2CommittedPhasePlan? {
        guard committedPhaseScopeLocked, preparationUntouchedLocked, !pendingFreshReadback,
              preparationEpoch == epoch, evidence.committedPhasePlan == nil,
              evidence.photoID == photoID, let cameraGeneration = evidence.generation,
              evidence.cameraPreparations?.last?.epoch == epoch,
              evidence.cameraPreparations?.last?.readbackCompletedHost == readbackHost,
              primaryConnection == connection, primaryConnection != secondaryConnection,
              let primaryID = evidence.emissionGroup?.devices.first(where: { $0.primary })?.deviceID ??
                evidence.dualTake?.devices.first(where: { $0.primary })?.deviceID,
              let secondaryID = evidence.emissionGroup?.devices.first(where: { !$0.primary })?.deviceID ??
                evidence.dualTake?.devices.first(where: { !$0.primary })?.deviceID,
              primaryID != secondaryID,
              (evidence.emissionGroup?.devices.first(where: { !$0.primary })?.connection ??
                evidence.dualTake?.devices.first(where: { !$0.primary })?.connection) == secondaryConnection,
              originHost.isFinite, readbackHost.isFinite, originHost >= readbackHost,
              originHost - readbackHost < 0.040, secondaryDeadlineHost.isFinite,
              apiSchedule == .nearestPreviewBoundary, apiDelay == .ms90, let phaseBand,
              let snapshot = evidence.frameBoundarySnapshot, snapshot.sampledHost <= originHost,
              snapshot.frames.allSatisfy({ $0.completedHost <= originHost && $0.sourceCallbackHost <= originHost }),
              let boundary = A2FrameBoundaryPlan(snapshot: snapshot, nominalDueHost: originHost + 0.090,
                now: originHost, deadlineHost: deadlineHost, schedule: apiSchedule),
              phaseBand.contains(seconds: boundary.boundaryHost - originHost),
              preview?.frameBoundaryCurrent(snapshot, at: originHost) == true else { return nil }
        if let clocks {
            guard clocks.primary.deviceID == primaryID, clocks.secondary.deviceID == secondaryID,
                  clocks.primary.clock.generation == primaryConnection,
                  clocks.secondary.clock.generation == secondaryConnection else { return nil }
        }
        let selectionStarted: Double? = clocks == nil ? nil : CaptureTiming.now
        let selected = clocks.flatMap {
            A2ConsensusTargetPlanner.select(primary: $0.primary.clock, secondary: $0.secondary.clock,
                now: originHost, boundary: boundary.boundaryHost,
                primaryDeadline: deadlineHost, secondaryDeadline: secondaryDeadlineHost)
        }
        let selectionCompleted: Double? = clocks == nil ? nil : CaptureTiming.now
        let targetHost = selected?.targetHost ?? requestedTarget ?? (originHost + 0.078)
        var plan = A2CommittedPhasePlan(planID: UUID(), runID: runID, cameraGeneration: cameraGeneration,
            photoID: photoID, epoch: epoch, primaryID: primaryID, secondaryID: secondaryID,
            primaryConnection: primaryConnection, secondaryConnection: secondaryConnection,
            originHost: originHost, targetHost: targetHost, readbackHost: readbackHost,
            captureDeadlineHost: deadlineHost, secondaryDeadlineHost: secondaryDeadlineHost,
            phaseBand: phaseBand, boundaryPlan: boundary)
        plan.targetSelection = selected; plan.targetSelectionRequired = clocks != nil
        guard plan.targetGeometryValid, targetHost < deadlineHost - 1,
              targetHost < secondaryDeadlineHost - 1 else { return nil }
        if let clocks, targetSelectionObservations.count < 4 {
            targetSelectionObservations.append(.init(epoch: epoch,
                stage: selected == nil ? "noFeasibleTarget" : "selected", host: originHost,
                originHost: originHost, boundaryHost: boundary.boundaryHost, targetHost: targetHost,
                selected: selected, primary: clocks.primary, secondary: clocks.secondary,
                selectionStartedHost: selectionStarted.flatMap { $0.isFinite ? $0 : nil },
                selectionCompletedHost: selectionCompleted.flatMap { $0.isFinite ? $0 : nil }))
        }
        evidence.committedPhasePlan = plan
        if let count = evidence.cameraPreparations?.count { evidence.cameraPreparations?[count - 1].committedPhasePlan = plan }
        return plan
    }
    private func targetPlanGeometryCurrentLocked(originHost: Double, targetHost: Double) -> Bool {
        guard committedPhaseScopeLocked else { return originHost.isFinite && targetHost == originHost + 0.078 }
        guard let plan = evidence.committedPhasePlan, committedPhaseBindingCurrentLocked(plan) else { return false }
        return plan.originHost == originHost && plan.targetHost == targetHost && plan.targetGeometryValid
    }
    private var selectedPlanReadyLocked: Bool {
        guard let plan = evidence.committedPhasePlan else { return !committedPhaseScopeLocked }
        return plan.targetSelectionRequired != true || plan.targetSelection != nil
    }
    func targetPlanGeometryCurrent(originHost: Double, targetHost: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return targetPlanGeometryCurrentLocked(originHost: originHost, targetHost: targetHost)
    }
    // This is a pre-write check only. After either write, captured receipts and
    // the immutable plan govern API authorization; a new clock fit cannot revoke
    // history or move the exposure boundary.
    func selectedTargetCurrent(primary: A2ProjectionClockCapture, secondary: A2ProjectionClockCapture,
        at host: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let plan = evidence.committedPhasePlan, committedPhaseBindingCurrentLocked(plan) else { return false }
        guard plan.targetSelectionRequired == true else { return true } // legacy non-selector callers
        let current = primary.connection == plan.primaryConnection && secondary.connection == plan.secondaryConnection &&
            primary.deviceID == plan.primaryID && secondary.deviceID == plan.secondaryID &&
            plan.targetSelection.map {
                A2ConsensusTargetPlanner.recheck($0, primary: primary.clock, secondary: secondary.clock,
                    now: host, primaryDeadline: deadlineHost, secondaryDeadline: plan.secondaryDeadlineHost)
            } == true
        let rejection = plan.targetSelection == nil ? "noSelectionProof" : "liveBindingRejected"
        if !current, host.isFinite, targetSelectionObservations.count < 4,
           !targetSelectionObservations.contains(where: {
               $0.epoch == plan.epoch && ["noSelectionProof", "liveBindingRejected"].contains($0.stage)
           }) {
            targetSelectionObservations.append(.init(epoch: plan.epoch, stage: rejection, host: host,
                originHost: plan.originHost, boundaryHost: plan.boundaryPlan.boundaryHost, targetHost: plan.targetHost,
                selected: plan.targetSelection, primary: primary, secondary: secondary))
        }
        return current
    }
    var selectedSecondaryTargetTag: UInt32? {
        lock.lock(); defer { lock.unlock() }
        return evidence.committedPhasePlan?.targetSelection?.secondaryTag
    }
    func selectedTargetPayloadMatches(_ payload: Data, evaluation: A2TakeTagEvaluation, primary: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let plan = evidence.committedPhasePlan, committedPhaseBindingCurrentLocked(plan) else { return false }
        guard plan.targetSelectionRequired == true else { return true }
        guard let selected = plan.targetSelection else { return false }
        let tag = primary ? selected.primaryTag : selected.secondaryTag
        // Exactly the formatter in A2OfficialTransport.takeOnceDecision. The
        // independent metadata claim cannot substitute for the bytes sent.
        return evaluation.values["targetTagMs"] == Double(tag) && payload == Data("\(tag),Take".utf8)
    }
    // Called only with the capture lock held. No callbacks into ExternalFlash,
    // no clock estimation, and no new fitting of a later preview grid.
    private func committedPhaseBindingCurrentLocked(_ plan: A2CommittedPhasePlan) -> Bool {
        committedPhaseScopeLocked && !gate.cancelled && !ioFailed && !pendingFreshReadback &&
        plan.runID == runID && plan.photoID == evidence.photoID && plan.cameraGeneration == evidence.generation &&
        plan.epoch == preparationEpoch && plan.primaryConnection == connection &&
        plan.captureDeadlineHost == deadlineHost && plan.phaseBand == phaseBand &&
        plan.boundaryPlan.snapshot == evidence.frameBoundarySnapshot &&
        plan.boundaryPlan.schedule == apiSchedule && plan.boundaryPlan.nominalDueHost == plan.originHost + 0.090 &&
        plan.targetGeometryValid &&
        evidence.cameraPreparations?.last?.epoch == plan.epoch &&
        evidence.cameraPreparations?.last?.readbackCompletedHost == plan.readbackHost &&
        evidence.cameraPreparations?.last?.committedPhasePlan == plan &&
        (evidence.emissionGroup?.devices.first(where: { $0.primary })?.connection ??
            evidence.dualTake?.devices.first(where: { $0.primary })?.connection) == plan.primaryConnection &&
        (evidence.emissionGroup?.devices.first(where: { $0.primary })?.deviceID ??
            evidence.dualTake?.devices.first(where: { $0.primary })?.deviceID) == plan.primaryID &&
        (evidence.emissionGroup?.devices.first(where: { !$0.primary })?.deviceID ??
            evidence.dualTake?.devices.first(where: { !$0.primary })?.deviceID) == plan.secondaryID &&
        (evidence.emissionGroup?.devices.first(where: { !$0.primary })?.connection ??
            evidence.dualTake?.devices.first(where: { !$0.primary })?.connection) == plan.secondaryConnection
    }
    func committedPhasePlanCurrent(originHost: Double, targetHost: Double, readbackHost: Double,
        epoch: Int, at host: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let plan = evidence.committedPhasePlan, committedPhaseBindingCurrentLocked(plan),
              plan.epoch == epoch, plan.originHost == originHost, plan.targetHost == targetHost,
              plan.readbackHost == readbackHost, host.isFinite, host >= originHost, host >= readbackHost,
              host < plan.readbackLimitHost, host < targetHost, host < plan.boundaryPlan.boundaryHost,
              host < deadlineHost - 1, host < plan.secondaryDeadlineHost - 1,
              plan.boundaryPlan.snapshot.validForFreeze(at: host),
              plan.phaseBand.contains(seconds: plan.boundaryPlan.boundaryHost - plan.originHost) else { return false }
        return preview?.frameBoundaryCurrent(plan.boundaryPlan.snapshot, at: host) == true
    }
    private func committedBoundaryDueLocked(nominalDue: Double, at host: Double, written: Double?) -> Double? {
        guard let plan = evidence.committedPhasePlan, committedPhaseBindingCurrentLocked(plan),
              evidence.frameBoundaryPlan == nil, completedGroupPreparationEpoch == plan.epoch,
              nominalDue == plan.boundaryPlan.nominalDueHost,
              (evidence.emissionGroup?.originHost ?? evidence.dualTake?.originHost) == plan.originHost,
              (evidence.emissionGroup?.targetHost ?? evidence.dualTake?.targetHost) == plan.targetHost,
              host.isFinite, host >= plan.originHost, host < plan.boundaryPlan.boundaryHost,
              host < deadlineHost - 1, host < plan.secondaryDeadlineHost - 1,
              plan.boundaryPlan.snapshot.validForFreeze(at: host),
              preview?.frameBoundaryCurrent(plan.boundaryPlan.snapshot, at: host) == true else { return nil }
        if let written {
            guard written.isFinite, written >= plan.originHost, written <= host,
                  written < plan.targetHost, written - plan.readbackHost < 0.040 else { return nil }
        } else if emissionPermit == nil { return nil }
        let boundary = plan.boundaryPlan.recordingTakeWriteReceipt(written)
        evidence.frameBoundaryPlan = boundary
        if emissionPermit != nil {
            evidence.emissionGroup?.cameraBoundaryHost = boundary.boundaryHost
            evidence.emissionGroup?.commonPhaseReached = true
        } else {
            evidence.dualTake?.cameraBoundaryHost = boundary.boundaryHost
            evidence.dualTake?.commonPhaseReached = true
            if let written { evidence.phaseBandActual = .init(band: plan.phaseBand, writeHost: written, delayOrigin: host, targetHost: boundary.boundaryHost) }
        }
        persistLocked(); return boundary.boundaryHost
    }
    private func committedAPIPlanMatchesLocked() -> Bool {
        guard committedPhaseScopeLocked else { return true }
        guard let plan = evidence.committedPhasePlan, committedPhaseBindingCurrentLocked(plan),
              let actual = evidence.frameBoundaryPlan else { return false }
        let expectedWritten = emissionPermit != nil ? nil : evidence.takeWriteRequestedHost
        return actual == plan.boundaryPlan.recordingTakeWriteReceipt(expectedWritten)
    }
    // Pre-entry evidence is memory-only on the send turn, then persisted by the
    // existing stop/reserve/completion receipt. The global entry latch is never
    // reset. Binding is rechecked under the same lock as admission/reservation.
    private func preEntryObservationCurrentLocked(_ observation: A2PreEntryConsensusObservation) -> Bool {
        guard emissionPermit != nil || ordinaryDualConsensusPreparationEnabledLocked, comparisonRecoveryEnabledLocked,
              preparationEpoch == observation.epoch, !pendingFreshReadback, preparationUntouchedLocked,
              observation.runID == runID, observation.photoID == evidence.photoID,
              observation.primaryConnection == connection,
              (evidence.emissionGroup?.devices.first(where: { !$0.primary })?.connection ??
                evidence.dualTake?.devices.first(where: { !$0.primary })?.connection) == observation.secondaryConnection,
              observation.captureDeadlineHost == deadlineHost,
              observation.originHost.isFinite, targetPlanGeometryCurrentLocked(originHost: observation.originHost, targetHost: observation.targetHost),
              observation.targetHost < deadlineHost - 1,
              observation.targetHost < observation.secondaryDeadlineHost - 1,
              observation.readbackHost.isFinite, observation.originHost >= observation.readbackHost,
              observation.originHost - observation.readbackHost < 0.040,
              evidence.cameraPreparations?.last?.readbackCompletedHost == observation.readbackHost,
              evidence.cameraPreparations?.last?.epoch == observation.epoch else { return false }
        guard let plan = evidence.committedPhasePlan, committedPhaseBindingCurrentLocked(plan),
              plan.originHost == observation.originHost, plan.targetHost == observation.targetHost,
              plan.readbackHost == observation.readbackHost,
              plan.secondaryDeadlineHost == observation.secondaryDeadlineHost else { return false }
        return true
    }
    @discardableResult func recordPreEntryConsensus(_ observation: A2PreEntryConsensusObservation) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard preEntryObservationCurrentLocked(observation), let count = evidence.cameraPreparations?.count, count > 0 else { return false }
        if evidence.cameraPreparations?[count - 1].preEntryFirst == nil {
            evidence.cameraPreparations?[count - 1].preEntryFirst = observation
        }
        evidence.cameraPreparations?[count - 1].preEntryLast = observation
        let nextCount = (evidence.cameraPreparations?[count - 1].preEntryCount ?? 0) + 1
        evidence.cameraPreparations?[count - 1].preEntryCount = nextCount
        return true
    }
    // Atomic one-time consume of the synchronous ready observation. No plan
    // registry or escaping callback is needed: the caller sends immediately.
    func enterPreparedEmissionSender(_ observation: A2PreEntryConsensusObservation, at host: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard observation.ready, selectedPlanReadyLocked, preEntryObservationCurrentLocked(observation),
              evidence.cameraPreparations?.last?.preEntryLast == observation,
              host.isFinite, host >= observation.originHost, host < observation.targetHost,
              host - observation.readbackHost < 0.040, host < deadlineHost - 1,
              host < observation.secondaryDeadlineHost - 1 else { return false }
        takeSenderEntered = true
        if let count = evidence.cameraPreparations?.count { evidence.cameraPreparations?[count - 1].senderEnteredHost = host }
        return true
    }
    func reserveSecondPreparation(after observation: A2PreEntryConsensusObservation, at host: Double) -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard observation.exactTagDisagreement, preEntryObservationCurrentLocked(observation),
              evidence.cameraPreparations?.last?.preEntryLast == observation,
              host.isFinite, host >= observation.originHost, host < observation.targetHost,
              host - observation.readbackHost < 0.040,
              host < observation.secondaryDeadlineHost - 1 else { return nil }
        return reserveSecondPreparationLocked(reason: "preEntryExactTagDisagreement", at: host)
    }
    // Capture in memory on the send turn, bound to the untouched epoch/plan.
    // The existing reserve/stop/completion receipt subsequently persists it.
    @discardableResult func recordPreEntryCapacity(_ observation: A2PreEntryCapacityObservation) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard capacityObservationCurrentLocked(observation, at: observation.observedHost),
              let count = evidence.cameraPreparations?.count, (1...2).contains(count) else { return false }
        if evidence.cameraPreparations?[count - 1].capacityFirst == nil {
            evidence.cameraPreparations?[count - 1].capacityFirst = observation
        }
        evidence.cameraPreparations?[count - 1].capacityLast = observation
        let nextCount = (evidence.cameraPreparations?[count - 1].capacityCount ?? 0) + 1
        evidence.cameraPreparations?[count - 1].capacityCount = nextCount
        return true
    }
    private func capacityObservationCurrentLocked(_ observation: A2PreEntryCapacityObservation, at host: Double) -> Bool {
        let value = observation.consensus
        let allowedStage: Bool
        switch observation.stage {
        case .preEntryCamera, .preEntrySafety, .preEntryProbe, .preEntryConsume: allowedStage = true
        default: allowedStage = false
        }
        return allowedStage && observation.capacityOnly && preEntryObservationCurrentLocked(value) &&
            evidence.committedPhasePlan?.planID == observation.planID &&
            observation.observedHost.isFinite && observation.observedHost >= value.originHost &&
            host.isFinite && host >= observation.observedHost && host < value.targetHost &&
            host >= value.readbackHost && host - value.readbackHost < 0.040 &&
            host < deadlineHost - 1 && host < value.secondaryDeadlineHost - 1
    }
    func reserveSecondPreparation(afterCapacity observation: A2PreEntryCapacityObservation, at host: Double) -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard capacityObservationCurrentLocked(observation, at: host),
              evidence.cameraPreparations?.last?.capacityLast == observation else { return nil }
        // Common epoch1 -> 2 budget. The archived witness cannot be consumed
        // again after epoch/plan changes; the global sender latch is untouched.
        return reserveSecondPreparationLocked(reason: "preEntryCapacityOnly_" + observation.stage.rawValue, at: host)
    }
    // Reserve only before every sender/permit/API entry. Nothing is cancelled,
    // reconnected or re-authorized, and the original camera state is retained.
    func reserveSecondPreparation(reason: String, at host: Double) -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard !ordinaryDualConsensusPreparationEnabledLocked,
              ["phaseGate_adapter_canSendWithoutResponse", "phaseGateOutsideBand"].contains(reason) else { return nil }
        return reserveSecondPreparationLocked(reason: reason, at: host)
    }
    // A single typed late opportunity may share the existing epoch1 -> 2
    // budget. The adapter has just checked the same live, unconsumed role
    // bindings/counters. This lock rechecks the capture state and archives the
    // witness atomically with reservation; the generic reason path is unchanged.
    func reserveSecondPreparation(afterPhaseMiss observation: A2PrePhaseMissObservation, at host: Double) -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard ordinaryDualConsensusPreparationEnabledLocked, emissionPermit == nil, comparisonPermitID == nil,
              observation.validLateMiss(at: host), observation.runID == runID,
              observation.photoID == evidence.photoID, observation.cameraGeneration == evidence.generation,
              observation.epoch == preparationEpoch, preparationEpoch == 1, !pendingFreshReadback,
              observation.primary.generation == connection,
              observation.captureDeadlineHost == deadlineHost,
              evidence.cameraPreparations?.count == 1, evidence.cameraPreparations?[0].epoch == 1,
              evidence.cameraPreparations?[0].phaseMiss == nil,
              evidence.cameraPreparations?[0].readbackCompletedHost == observation.plan.originalReadbackHost,
              evidence.frameBoundarySnapshot == observation.plan.snapshot,
              phaseBand == observation.plan.band, evidence.committedPhasePlan == nil,
              evidence.failure == nil, preparationUntouchedLocked,
              let dual=evidence.dualTake, dual.devices.count == 2,
              dual.devices[0].primary, !dual.devices[1].primary,
              dual.devices[0].deviceID == observation.primary.deviceID,
              dual.devices[0].connection == observation.primary.generation,
              dual.devices[1].deviceID == observation.secondary.deviceID,
              dual.devices[1].connection == observation.secondary.generation,
              dual.cameraBoundaryHost == nil, dual.commonPhaseReached == nil,
              dual.secondaryFFE1.isEmpty,
              dual.devices.allSatisfy({ $0.protocolMilliseconds == nil }) else { return nil }
        evidence.cameraPreparations?[0].phaseMiss = observation
        guard let epoch=reserveSecondPreparationLocked(reason: "prePhaseOpportunityMiss", at: host) else {
            evidence.cameraPreparations?[0].phaseMiss = nil
            return nil
        }
        return epoch
    }
    private func reserveSecondPreparationLocked(reason: String, at host: Double) -> Int? {
        guard comparisonRecoveryEnabledLocked, preparationEpoch == 1, !pendingFreshReadback,
              preparationUntouchedLocked, preAPIStarted,
              host.isFinite, host < deadlineHost - 1,
              evidence.cameraPreparations?.count == 1,
              let firstReadback = evidence.cameraPreparations?[0].readbackCompletedHost,
              host >= firstReadback, let snapshot = evidence.frameBoundarySnapshot,
              evidence.frameBoundaryCameraState != nil,
              preview?.frameBoundaryCurrent(snapshot, at: host) == true else { return nil }
        let archivedBoundary = evidence.boundaryPreparation, archivedEvaluation = evidence.takeEvaluation
        evidence.cameraPreparations?[0].endedHost = host
        evidence.cameraPreparations?[0].endReason = reason
        evidence.cameraPreparations?[0].snapshot = snapshot
        evidence.cameraPreparations?[0].boundary = archivedBoundary
        evidence.cameraPreparations?[0].evaluation = archivedEvaluation
        preparationObserverID = snapshot.observerID
        evidence.committedPhasePlan = nil // Epoch 1 copy stays in cameraPreparations.
        preparationEpoch = 2; pendingFreshReadback = true
        evidence.cameraPreparations?.append(.init(epoch: 2, reservedHost: host))
        persistLocked(); return 2
    }
    func completeFreshPreparationReadback(epoch: Int, startedHost: Double, completedHost: Double,
                                          state: A2BoundaryCameraState) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard epoch == 2, preparationEpoch == epoch, pendingFreshReadback,
              comparisonRecoveryEnabledLocked, preparationUntouchedLocked,
              evidence.cameraPreparations?.count == 2,
              let reserved = evidence.cameraPreparations?[1].reservedHost,
              let previous = evidence.cameraPreparations?[0].readbackCompletedHost,
              startedHost.isFinite, completedHost.isFinite, startedHost >= reserved,
              completedHost >= startedHost, completedHost > previous,
              completedHost - startedHost < 0.040, completedHost < deadlineHost - 1,
              evidence.frameBoundaryCameraState?.agrees(with: state) == true else { return false }
        evidence.cameraPreparations?[1].readbackStartedHost = startedHost
        evidence.cameraPreparations?[1].readbackCompletedHost = completedHost
        // These are the current preparation view; immutable first evidence is
        // archived above. Take/API gates, owner, identity and deadline stay put.
        evidence.frameBoundarySnapshot = nil
        evidence.boundaryPreparation = nil
        evidence.takeEvaluation = nil
        pendingFreshReadback = false
        persistLocked(); return true
    }
    func enterTakeSender(at host: Double) {
        lock.lock(); defer { lock.unlock() }
        takeSenderEntered = true // Monotonic even if preflight returns unwritten.
        if host.isFinite, let count = evidence.cameraPreparations?.count, count > 0,
           evidence.cameraPreparations?[count - 1].senderEnteredHost == nil {
            evidence.cameraPreparations?[count - 1].senderEnteredHost = host
        }
        // Memory only. Existing sender receipts publish after the paired writes.
    }
    var generation: UUID? { lock.lock(); defer { lock.unlock() }; return evidence.generation }
    var dualTakeEvidence: DualTake? { lock.lock(); defer { lock.unlock() }; return evidence.dualTake }
    var dualGroupOriginHost: Double? { lock.lock(); defer { lock.unlock() }; return evidence.dualTake?.originHost }
    var dualTakePartial: Bool { lock.lock(); defer { lock.unlock() }; return evidence.dualTake?.partial == true }
    func configureDualTake(primaryID: UUID, secondaryID: UUID, secondaryConnection: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard emissionPermit == nil, entrySource == .ordinary, !referenceOnly, primaryID != secondaryID,
              connection != secondaryConnection, evidence.dualTake == nil,
              !evidence.takeSent, !gate.cancelled, !ioFailed else { return false }
        evidence.dualTake = .init(devices: [.init(deviceID: primaryID, connection: connection, primary: true),
            .init(deviceID: secondaryID, connection: secondaryConnection, primary: false)])
        persistLocked(); return true
    }
    func dualGroupOriginEligible(at origin: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if ordinaryDualConsensusPreparationEnabledLocked {
            guard let plan = evidence.committedPhasePlan, committedPhaseBindingCurrentLocked(plan) else { return false }
            return origin == plan.originHost && plan.phaseBand.contains(seconds: plan.boundaryPlan.boundaryHost - origin)
        }
        guard evidence.dualTake != nil, !gate.cancelled, !ioFailed, let phaseBand,
              let snapshot = evidence.frameBoundarySnapshot,
              let plan = A2FrameBoundaryPlan(snapshot: snapshot, nominalDueHost: origin + 0.090,
                  now: origin, deadlineHost: deadlineHost, schedule: .nearestPreviewBoundary) else { return false }
        return phaseBand.contains(seconds: plan.boundaryHost - origin)
    }
    func beginDualTake(originHost: Double, targetHost: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard selectedPlanReadyLocked, evidence.dualTake != nil, evidence.dualTake?.originHost == nil,
              originHost.isFinite, targetHost.isFinite, targetHost > originHost,
              !gate.cancelled, !ioFailed else { return false }
        if ordinaryDualConsensusPreparationEnabledLocked {
            guard let plan = evidence.committedPhasePlan, committedPhaseBindingCurrentLocked(plan),
                  plan.originHost == originHost, plan.targetHost == targetHost else { return false }
        }
        completedGroupPreparationEpoch = preparationEpoch
        evidence.dualTake?.originHost = originHost; evidence.dualTake?.targetHost = targetHost
        return true // Caller publishes once the two non-atomic writes have ended.
    }
    func recordDualDeviceTake(deviceID: UUID, connection: UUID, evaluation: A2TakeTagEvaluation,
                              payload: Data?, requestedHost: Double?, returnedHost: Double?) {
        lock.lock(); defer { lock.unlock() }
        guard var dual = evidence.dualTake, let index = dual.devices.firstIndex(where: {
            $0.deviceID == deviceID && $0.connection == connection
        }), dual.devices[index].evaluation == nil else { return }
        dual.devices[index].evaluation = evaluation
        dual.devices[index].requestedHost = requestedHost
        dual.devices[index].returnedHost = returnedHost
        if let payload, let requestedHost, let returnedHost, requestedHost.isFinite,
           returnedHost.isFinite, returnedHost >= requestedHost {
            dual.devices[index].sent = true
            let text = String(data: payload, encoding: .ascii) ?? ""
            dual.devices[index].protocolMilliseconds = text.hasSuffix(",Take") ? UInt32(text.dropLast(5)) : nil
        }
        evidence.dualTake = dual // Memory only: never queue evidence work between the two writes.
    }
    func publishDualTakeReceipt() {
        lock.lock(); defer { lock.unlock() }
        guard evidence.dualTake != nil else { return }
        persistLocked()
    }
    var emissionGroupEvidence: EmissionGroup? { lock.lock(); defer { lock.unlock() }; return evidence.emissionGroup }
    var emissionGroupOriginHost: Double? { lock.lock(); defer { lock.unlock() }; return evidence.emissionGroup?.originHost }
    var emissionActualTakeWriteRequests: Int { lock.lock(); defer { lock.unlock() }; return evidence.emissionGroup?.actualTakeWriteRequests ?? 0 }
    private var emissionPlanSatisfiedLocked: Bool {
        emissionPermit != nil && !gate.cancelled && !ioFailed && evidence.emissionGroup?.planSatisfied == true
    }
    var emissionPlanSatisfied: Bool { lock.lock(); defer { lock.unlock() }; return emissionPlanSatisfiedLocked }
    func configureEmissionGroup(primaryID: UUID, secondaryID: UUID, secondaryConnection: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let permit=emissionPermit, permit.runID == runID, permit.primaryID == primaryID,
              permit.secondaryID == secondaryID, primaryID != secondaryID, connection != secondaryConnection,
              comparisonPermitID == nil, evidence.dualTake == nil, evidence.emissionGroup == nil,
              !gate.attempted, !gate.cancelled, !ioFailed, !evidence.captureRequested else { return false }
        evidence.emissionGroup = .init(permit:permit,devices:[
            .init(deviceID:primaryID,connection:connection,primary:true,expected:permit.mask.includesPrimary),
            .init(deviceID:secondaryID,connection:secondaryConnection,primary:false,expected:permit.mask.includesSecondary)])
        persistLocked(); return true
    }
    private func emissionGroupOriginEligibleLocked(at origin: Double) -> Bool {
        guard let group=evidence.emissionGroup, group.permit == emissionPermit, !group.admitted, !group.terminal,
              !gate.attempted, !gate.cancelled, !ioFailed, preAPIStarted,
              phaseBand == .early, apiSchedule == .nearestPreviewBoundary,
              origin.isFinite, origin < deadlineHost-1, let snapshot=evidence.frameBoundarySnapshot,
              snapshot.sampledHost <= origin,
              snapshot.frames.allSatisfy({ $0.completedHost <= origin && $0.sourceCallbackHost <= origin }),
              let plan = evidence.committedPhasePlan, committedPhaseBindingCurrentLocked(plan),
              plan.originHost == origin, plan.boundaryPlan.snapshot == snapshot else { return false }
        return A2PhaseBand.early.contains(seconds: plan.boundaryPlan.boundaryHost - origin)
    }
    func emissionGroupOriginEligible(at origin: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }; return emissionGroupOriginEligibleLocked(at:origin)
    }
    // One admitted group, including OFF, owns the existing one-use camera gate.
    // The group origin is a scheduling coordinate and is never a write receipt.
    func beginEmissionGroup(photoID: Int64, callbackHost: Double, originHost: Double, targetHost: Double,
                            foreground: Bool, cameraReadbackValid: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard selectedPlanReadyLocked, emissionGroupOriginEligibleLocked(at:originHost), targetHost.isFinite,
              targetPlanGeometryCurrentLocked(originHost: originHost, targetHost: targetHost), targetHost < deadlineHost-1,
              originHost >= callbackHost, originHost-callbackHost < 0.040,
              gate.consume(photoID:photoID,connection:connection,callbackHost:callbackHost,now:originHost,
                foreground:foreground,cameraReadbackValid:cameraReadbackValid) else { return false }
        completedGroupPreparationEpoch = preparationEpoch
        evidence.emissionGroup?.originHost=originHost; evidence.emissionGroup?.targetHost=targetHost
        evidence.emissionGroup?.admitted=true; return true
    }
    private func failEmissionLocked(_ reason: String) {
        gate.cancel()
        if evidence.emissionGroup?.failure == nil { evidence.emissionGroup?.failure=reason }
        evidence.cancelled=true
        if evidence.failure == nil { evidence.failure=reason }
    }
    // Memory only until the sender's entire critical section has ended.
    func recordEmissionDeviceTake(deviceID: UUID, connection: UUID, evaluation: A2TakeTagEvaluation,
        payload: Data?, requestedHost: Double?, returnedHost: Double?, permitCount: Int) {
        lock.lock(); defer { lock.unlock() }
        guard var group=evidence.emissionGroup else {
            failEmissionLocked("Emission write receipt without a configured group"); return
        }
        // Keep original receipt presence for request accounting, but never let
        // a malformed number prevent the failure/counters from reaching disk.
        var invalidFields: [String] = []
        if requestedHost.map({ !$0.isFinite }) == true { invalidFields.append("requestedHost") }
        if returnedHost.map({ !$0.isFinite }) == true { invalidFields.append("returnedHost") }
        if evaluation.values.values.contains(where: { !$0.isFinite }) { invalidFields.append("evaluation.values") }
        group.invalidNumericFields=Array(Set(group.invalidNumericFields+invalidFields)).sorted()
        guard group.admitted, !group.terminal else {
            group.unknownReceiptCount += 1
            if requestedHost != nil { group.unknownTakeWriteRequests += 1 }
            evidence.emissionGroup=group
            failEmissionLocked("Emission write receipt outside admitted group"); return
        }
        guard let index=group.devices.firstIndex(where: { $0.deviceID == deviceID && $0.connection == connection }) else {
            group.unknownReceiptCount += 1
            if requestedHost != nil { group.unknownTakeWriteRequests += 1 }
            evidence.emissionGroup=group
            failEmissionLocked("Unknown emission write receipt"); return
        }
        guard group.devices[index].evaluation == nil else {
            group.unknownReceiptCount += 1
            if requestedHost != nil { group.devices[index].requestCount += 1 }
            group.devices[index].permitCount=max(group.devices[index].permitCount,permitCount)
            evidence.emissionGroup=group
            failEmissionLocked("Duplicate emission write receipt"); return
        }
        let expected=group.devices[index].expected && !group.devices[index].suppressed
        group.devices[index].evaluation = .init(mode:evaluation.mode,reason:evaluation.reason,
            values:evaluation.values.filter { $0.value.isFinite })
        group.devices[index].permitCount=permitCount
        group.devices[index].requestedHost=requestedHost.flatMap { $0.isFinite ? $0:nil }
        group.devices[index].returnedHost=returnedHost.flatMap { $0.isFinite ? $0:nil }
        group.devices[index].requestCount=requestedHost == nil ? 0 : 1
        let text=payload.flatMap { String(data:$0,encoding:.ascii) } ?? ""
        group.devices[index].protocolMilliseconds=text.hasSuffix(",Take") ? UInt32(text.dropLast(5)) : nil
        let valid=invalidFields.isEmpty && permitCount == 1 && payload != nil && group.devices[index].protocolMilliseconds != nil &&
            requestedHost.map { $0.isFinite && $0 >= (group.originHost ?? .infinity) && $0 < (group.targetHost ?? -.infinity) } == true &&
            returnedHost.map { $0.isFinite && $0 >= (requestedHost ?? .infinity) } == true
        group.devices[index].sent=valid
        evidence.emissionGroup=group
        if !expected { failEmissionLocked("Suppressed peer received an emission write; no retry") }
        else if !invalidFields.isEmpty { failEmissionLocked("Nonfinite emission receipt values; no retry") }
        else if !valid { failEmissionLocked("Emission peer write incomplete; no retry") }
    }
    func recordEmissionSuppression(deviceID: UUID, connection: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard var group=evidence.emissionGroup, group.admitted, !group.terminal,
              let index=group.devices.firstIndex(where: { $0.deviceID == deviceID && $0.connection == connection }),
              !group.devices[index].expected, !group.devices[index].suppressed,
              group.devices[index].evaluation == nil, group.devices[index].requestCount == 0,
              group.devices[index].permitCount == 0 else {
            evidence.emissionGroup?.unknownReceiptCount += 1
            failEmissionLocked("Invalid emission suppression receipt"); return
        }
        group.devices[index].suppressed=true; evidence.emissionGroup=group
    }
    @discardableResult func finishEmissionGroup(primaryPermitCount: Int, secondaryPermitCount: Int,
        primaryRequestCount: Int, secondaryRequestCount: Int) -> Bool {
        lock.lock()
        guard var group=evidence.emissionGroup, group.admitted, !group.terminal else {
            failEmissionLocked("Emission group completion repeated or unadmitted"); lock.unlock(); return false
        }
        group.terminal=true
        group.primaryPermitCount=primaryPermitCount; group.secondaryPermitCount=secondaryPermitCount
        group.primaryRequestCount=primaryRequestCount; group.secondaryRequestCount=secondaryRequestCount
        evidence.emissionGroup=group
        guard !gate.cancelled, !ioFailed, group.planSatisfied else {
            failEmissionLocked("Emission expected and actual masks or counts differ; no retry"); lock.unlock(); return false
        }
        lock.unlock()
        // Every intended write has ended. The dedicated event is not a fictitious
        // Take, and OFF never supplies a flash-command or write timestamp.
        if let written=group.devices.compactMap({ $0.requestedHost }).min() {
            flashRecord.timing.mark(.flashCommand,at:written); flashRecord.finish(.commandSent)
        }
        event("emissionGroupCompleted",host:CaptureTiming.now,
            values:["expectedTakeWriteRequests":Double(group.expectedCount),"actualTakeWriteRequests":Double(group.actualTakeWriteRequests)],
            flags:["plannedNoSend":group.permit.mask == .off])
        return true
    }
    func publishEmissionGroupReceipt() {
        lock.lock(); defer { lock.unlock() }
        guard evidence.emissionGroup != nil else { return }; persistLocked()
    }
    private func emissionBoundaryDueLocked(nominalDue: Double, at host: Double) -> Double? {
        if committedPhaseScopeLocked {
            guard emissionPlanSatisfiedLocked else { return nil }
            return committedBoundaryDueLocked(nominalDue: nominalDue, at: host, written: nil)
        }
        guard emissionPlanSatisfiedLocked, apiSchedule == .nearestPreviewBoundary, phaseBand == .early,
              evidence.frameBoundaryPlan == nil, let origin=evidence.emissionGroup?.originHost,
              nominalDue == origin+0.090, let snapshot=evidence.frameBoundarySnapshot,
              snapshot.sampledHost <= origin,
              snapshot.frames.allSatisfy({ $0.completedHost <= origin && $0.sourceCallbackHost <= origin }),
              let plan=A2FrameBoundaryPlan(snapshot:snapshot,nominalDueHost:nominalDue,now:host,
                deadlineHost:deadlineHost,schedule:apiSchedule),
              preview?.frameBoundaryCurrent(snapshot,at:host) == true else { return nil }
        let reached=A2PhaseBand.early.contains(seconds:plan.boundaryHost-origin)
        evidence.emissionGroup?.cameraBoundaryHost=plan.boundaryHost
        evidence.emissionGroup?.commonPhaseReached=reached
        guard reached else { persistLocked(); return nil }
        evidence.frameBoundaryPlan=plan
        persistLocked(); return plan.boundaryHost
    }
    func receiveSecondaryFFE1(_ data: Data, at host: Double, generation: UUID) {
        guard host.isFinite, let observation = A2FFE1Observation.parse(data) else { return }
        lock.lock(); defer { lock.unlock() }
        if var group=evidence.emissionGroup {
            guard group.secondaryFFE1.count < 8,
                  let peer=group.devices.first(where: { !$0.primary && $0.connection == generation }) else { return }
            group.secondaryFFE1.append(.init(host:host,observation:observation,
                matchesTakeUnderBCDUnitHypothesis:peer.sent && peer.requestedHost.map { host >= $0 } == true &&
                    (peer.protocolMilliseconds.map { observation.secondBCDValue == UInt64($0)*1000 } ?? false)))
            evidence.emissionGroup=group; persistLocked(); return
        }
        guard var dual = evidence.dualTake, dual.secondaryFFE1.count < 8,
              let peer = dual.devices.first(where: { !$0.primary && $0.connection == generation }) else { return }
        dual.secondaryFFE1.append(.init(host: host, observation: observation,
            matchesTakeUnderBCDUnitHypothesis: peer.sent && peer.requestedHost.map { host >= $0 } == true &&
                (peer.protocolMilliseconds.map { observation.secondBCDValue == UInt64($0) * 1000 } ?? false)))
        evidence.dualTake = dual; persistLocked()
    }
    var healthy: Bool {
        lock.lock(); defer { lock.unlock() }
        return !ioFailed && !gate.cancelled && originCancellationCheck?() != true
    }
    var takeSent: Bool { lock.lock(); defer { lock.unlock() }; return evidence.takeSent }
    var takeWriteRequestedHost: Double? { lock.lock(); defer { lock.unlock() }; return evidence.takeWriteRequestedHost }
    var referenceObserved: Bool { lock.lock(); defer { lock.unlock() }; return evidence.referenceWithoutTakeObserved }
    var referenceVerified: Bool { lock.lock(); defer { lock.unlock() }; return referenceOnly && evidence.referenceWithoutTakeObserved && !gate.cancelled && !ioFailed && !evidence.takeSent }
    var willCaptureHandled: Bool {
        lock.lock(); defer { lock.unlock() }
        return evidence.referenceWithoutTakeObserved || (takeAnchor == .preAPI ? evidence.preAPIWillCaptureObserved : evidence.takeSent)
    }
    var hasFFE1: Bool { lock.lock(); defer { lock.unlock() }; return !evidence.ffe1.isEmpty }
    var savedAssetID: String? { lock.lock(); defer { lock.unlock() }; return evidence.savedAssetID }
    var acquisitionStarted: Bool { lock.lock(); defer { lock.unlock() }; return evidence.captureRequested }
    // Cancellation and API commit share this lock. Once true, no future commit
    // can start acquisition, so dropping only the registry reference is safe.
    var cancelledBeforeAPI: Bool { lock.lock(); defer { lock.unlock() }; return gate.cancelled && !evidence.captureRequested }
    var failureReason: String? { lock.lock(); defer { lock.unlock() }; return evidence.failure }
    var acquisitionPending: Bool { lock.lock(); defer { lock.unlock() }; return evidence.captureRequested && !evidence.captureFinished }
    var acquisitionFinished: Bool { lock.lock(); defer { lock.unlock() }; return evidence.captureRequested && evidence.captureFinished }
    func bindBoundaryCameraState(_ state: A2BoundaryCameraState) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard apiSchedule.usesPreviewBoundary, state.finite, !gate.cancelled, !ioFailed,
              !evidence.takeSent, evidence.frameBoundaryCameraState == nil else { return false }
        evidence.frameBoundaryCameraState = state; persistLocked(); return true
    }
    func boundaryCameraMatches(_ state: A2BoundaryCameraState?, diagnostic: A2AdmissionFailureRecorder? = nil) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if apiSchedule == .fixedDelay { return true }
        guard let state else { diagnostic?("currentStatePresent",[:],[:],[:]); return false }
        guard let frozen=evidence.frameBoundaryCameraState else { diagnostic?("frozenStatePresent",[:],[:],[:]); return false }
        return frozen.agrees(with: state, diagnostic: diagnostic)
    }
    func freezeFrameBoundary(at host: Double) -> Bool {
        guard apiSchedule.usesPreviewBoundary, let snapshot = preview?.frameBoundarySnapshot(at: host),
              snapshot.validForFreeze(at: host) else { return false }
        lock.lock(); defer { lock.unlock() }
        guard !gate.cancelled, !ioFailed, !evidence.takeSent, !evidence.captureRequested,
              evidence.frameBoundarySnapshot == nil, evidence.frameBoundaryCameraState != nil, evidence.photoID != nil, evidence.generation != nil else { return false }
        evidence.frameBoundarySnapshot = snapshot; persistLocked(); return true
    }
    // The observer returns and freezes one exact snapshot under its own lock.
    // Pending returns no snapshot. Never query readiness and then reread a grid.
    func attemptFreezeFrameBoundary(at host: Double, expectedObserverID: UUID?, preparationEpoch epoch: Int = 1) -> A2FrameBoundaryAttempt {
        lock.lock()
        let retainedObserver = preparationObserverID
        let allowed = preparationEpoch == epoch && !pendingFreshReadback && preparationUntouchedLocked &&
            apiSchedule.usesPreviewBoundary && !gate.cancelled && !ioFailed && !evidence.takeSent &&
            !evidence.captureRequested && evidence.frameBoundarySnapshot == nil &&
            evidence.frameBoundaryCameraState != nil && evidence.photoID != nil && evidence.generation != nil
        lock.unlock()
        guard allowed, let preview else { return .terminal("contextUnavailable") }
        switch preview.frameBoundaryAttempt(at: host) {
        case .pending(let observerID):
            guard currentPreparation(epoch) else { return .terminal("preparationChanged") }
            guard expectedObserverID == nil || expectedObserverID == observerID else { return .terminal("observerChanged") }
            guard retainedObserver == nil || retainedObserver == observerID else { return .terminal("observerChanged") }
            return .pending(observerID)
        case .terminal(let reason): return .terminal(reason)
        case .ready(let snapshot):
            guard expectedObserverID == nil || expectedObserverID == snapshot.observerID else { return .terminal("observerChanged") }
            guard retainedObserver == nil || retainedObserver == snapshot.observerID else { return .terminal("observerChanged") }
            guard snapshot.validForFreeze(at: CaptureTiming.now) else { return .terminal("snapshotInvalid") }
            lock.lock(); defer { lock.unlock() }
            guard preparationEpoch == epoch, !pendingFreshReadback, preparationUntouchedLocked,
                  !gate.cancelled, !ioFailed, !evidence.takeSent, !evidence.captureRequested,
                  evidence.frameBoundarySnapshot == nil, evidence.frameBoundaryCameraState != nil,
                  evidence.photoID != nil, evidence.generation != nil else { return .terminal("contextBindInvalid") }
            if epoch == 2 {
                guard let readback = evidence.cameraPreparations?.last?.readbackCompletedHost,
                      snapshot.sampledHost >= readback else { return .terminal("snapshotBeforeFreshReadback") }
            }
            evidence.frameBoundarySnapshot = snapshot
            if let count = evidence.cameraPreparations?.count { evidence.cameraPreparations?[count - 1].snapshot = snapshot }
            persistLocked()
            return .ready(snapshot)
        }
    }
    func recordBoundaryPreparation(observerID: UUID?, reason: String, values: [String: Double], preparationEpoch epoch: Int? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard epoch == nil || (preparationEpoch == epoch && !pendingFreshReadback) else { return }
        guard evidence.boundaryPreparation == nil else { return }
        evidence.boundaryPreparation = .init(observerID: observerID, reason: reason, values: values.filter { $0.value.isFinite })
        let recordedBoundary = evidence.boundaryPreparation
        if let count = evidence.cameraPreparations?.count { evidence.cameraPreparations?[count - 1].boundary = recordedBoundary }
        persistLocked()
    }
    func boundaryDue(nominalDue: Double, at host: Double) -> Double? {
        lock.lock(); defer { lock.unlock() }
        if emissionPermit != nil { return emissionBoundaryDueLocked(nominalDue:nominalDue,at:host) }
        if ordinaryDualConsensusPreparationEnabledLocked {
            guard evidence.takeSent else { return nil }
            return committedBoundaryDueLocked(nominalDue: nominalDue, at: host, written: evidence.takeWriteRequestedHost)
        }
        guard apiSchedule.usesPreviewBoundary, !gate.cancelled, !ioFailed, evidence.takeSent,
              evidence.frameBoundaryPlan == nil, let snapshot = evidence.frameBoundarySnapshot,
              let written = evidence.takeWriteRequestedHost, snapshot.sampledHost <= written,
              snapshot.frames.allSatisfy({ $0.completedHost <= written && $0.sourceCallbackHost <= written }),
              let plan = A2FrameBoundaryPlan(snapshot: snapshot, nominalDueHost: nominalDue, now: host, deadlineHost: deadlineHost, schedule: apiSchedule, takeWriteRequestedHost: written),
              preview?.frameBoundaryCurrent(snapshot, at: host) == true else { return nil }
        // Dual mode keeps the nominal 90ms and phase window at the common
        // origin; the second peripheral write cannot restart the camera delay.
        if let origin = evidence.dualTake?.originHost, let phaseBand {
            let reached = phaseBand.contains(seconds: plan.boundaryHost - origin)
            evidence.dualTake?.cameraBoundaryHost = plan.boundaryHost
            evidence.dualTake?.commonPhaseReached = reached
            if !reached { persistLocked(); return nil }
        }
        evidence.frameBoundaryPlan = plan
        if let phaseBand { evidence.phaseBandActual = .init(band:phaseBand,writeHost:written,delayOrigin:host,targetHost:plan.boundaryHost) }
        persistLocked(); return plan.boundaryHost
    }
    func phaseGatePlan(at host:Double, readbackHost:Double) -> A2PhaseGatePlan? {
        lock.lock(); defer {lock.unlock()}
        guard let phaseBand, apiSchedule == .nearestPreviewBoundary, !gate.cancelled, !ioFailed,
              !evidence.takeSent, let snapshot=evidence.frameBoundarySnapshot else { return nil }
        return A2PhaseGatePlan(snapshot:snapshot,band:phaseBand,at:host,readbackHost:readbackHost,deadlineHost:deadlineHost)
    }
    var phaseBandReached: Bool {
        lock.lock(); defer { lock.unlock() }
        if let group=evidence.emissionGroup { return group.commonPhaseReached == true }
        if let dual = evidence.dualTake { return dual.commonPhaseReached == true }
        return evidence.phaseBandActual?.reached == true
    }
    var phaseBandActual:A2PhaseBandActual? {lock.lock();defer{lock.unlock()};return evidence.phaseBandActual}
    var frameBoundaryPlan: A2FrameBoundaryPlan? { lock.lock(); defer { lock.unlock() }; return evidence.frameBoundaryPlan }
    func frameBoundaryCurrent(at host: Double) -> Bool {
        if apiSchedule == .fixedDelay { return true }
        lock.lock(); let snapshot = evidence.frameBoundarySnapshot; let active = !gate.cancelled && !ioFailed; lock.unlock()
        guard active, let snapshot else { return false }
        return preview?.frameBoundaryCurrent(snapshot, at: host) == true
    }
    func beginPreAPI(photoID: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard takeAnchor == .preAPI, evidence.photoID == photoID, !preAPIStarted,
              !gate.cancelled, !ioFailed else { return false }
        preAPIStarted = true; return true
    }
    func authorizePreAPI(dueHost: Double, checkedHost: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard preAPIStarted, !gate.cancelled, !ioFailed, preAPIAuthorization == nil,
              dueHost.isFinite, checkedHost.isFinite, checkedHost >= dueHost,
              checkedHost - dueHost < 0.050, checkedHost < deadlineHost - 1,
              (emissionPermit != nil ? emissionPlanSatisfiedLocked : referenceOnly ? !evidence.takeSent : evidence.takeSent) else { return false }
        if apiSchedule.usesPreviewBoundary {
            guard committedAPIPlanMatchesLocked(), let plan = evidence.frameBoundaryPlan, plan.boundaryHost == dueHost,
                  plan.invocationAllowed(at: checkedHost) else { return false }
        }
        preAPIAuthorization = (dueHost, checkedHost); return true
    }
    func preAPIInvocationAllowed(at now: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return preAPIInvocationAllowedLocked(at: now)
    }
    private func preAPIInvocationAllowedLocked(at now: Double) -> Bool {
        if takeAnchor == .willCapture { return true }
        guard !gate.cancelled, !ioFailed, committedAPIPlanMatchesLocked(), let authorization = preAPIAuthorization else { return false }
        if apiSchedule.usesPreviewBoundary, evidence.frameBoundaryPlan?.invocationAllowed(at: now) != true { return false }
        return now.isFinite && now >= authorization.due && now - authorization.due < 0.050 &&
            now >= authorization.checked && now - authorization.checked < 0.050 && now < deadlineHost - 1 &&
            (emissionPermit != nil ? emissionPlanSatisfiedLocked : referenceOnly ? !evidence.takeSent : evidence.takeSent)
    }
    // This is the irreversible API admission point, serialized with cancel.
    // Mark acquisition pending before releasing the lock, so cleanup waits even
    // if cancellation arrives before the following framework call. No lock is
    // held across that call or synchronous/asynchronous delegate callbacks.
    func commitPhotoAPI(photoID: Int64, at host: Double) -> Bool {
        lock.lock()
        guard evidence.photoID == photoID, !evidence.captureRequested, !gate.cancelled, !ioFailed,
              host.isFinite, host < deadlineHost - 1, preAPIInvocationAllowedLocked(at: host) else { lock.unlock(); return false }
        var committedHost = host
        let commit = { () -> Bool in
            if self.apiSchedule.usesPreviewBoundary {
                // This closure runs with context and observer locks held. Do not
                // reuse the earlier caller time after waiting for either lock.
                let checked = CaptureTiming.now
                guard checked >= host, checked < self.deadlineHost-1,
                      self.preAPIInvocationAllowedLocked(at: checked) else { return false }
                committedHost = checked
            }
            self.evidence.captureRequested = true
            if self.evidence.events.count < 64 {
                self.evidence.events.append(Event(kind: "apiCommitted", host: committedHost, values: [:], flags: [:]))
            }
            self.persistLocked(); return true
        }
        let committed: Bool
        if apiSchedule.usesPreviewBoundary, let snapshot = evidence.frameBoundarySnapshot {
            // Lock order: context -> observer. The observer never calls a context
            // while holding its lock. Drop/close and API commit linearize here.
            committed = preview?.withCurrentFrameBoundary(snapshot, at: host, commit: commit) == true
        } else { committed = apiSchedule == .fixedDelay && commit() }
        lock.unlock()
        if committed { preview?.record("apiCommitted", host: committedHost, values: [:], flags: [:]) }
        return committed
    }
    @discardableResult func bind(photoID: Int64, generation: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard gate.bind(photoID: photoID), !ioFailed else { return false }
        evidence.photoID = photoID; evidence.generation = generation; persistLocked(); return true
    }
    func event(_ kind: String, host: Double = CaptureTiming.now,
               values: [String: Double] = [:], flags: [String: Bool] = [:]) {
        guard host.isFinite else { return }
        lock.lock()
        if kind == "apiInvocation" { evidence.captureRequested = true }
        if kind == "captureFinished" { evidence.captureFinished = true }
        if kind == "preAPIWillCaptureObserved", flags["valid"] == true { evidence.preAPIWillCaptureObserved = true }
        if evidence.events.count < 64 {
            evidence.events.append(Event(kind: kind, host: host,
                values: values.filter { $0.value.isFinite }, flags: flags))
            persistLocked()
        }
        lock.unlock()
        preview?.record(kind, host: host, values: values, flags: flags)
    }
    func claimTake(photoID: Int64, callbackHost: Double, now: Double,
                   foreground: Bool, cameraReadbackValid: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return emissionPermit == nil && !referenceOnly && !ioFailed && gate.consume(photoID: photoID, connection: connection,
            callbackHost: callbackHost, now: now, foreground: foreground, cameraReadbackValid: cameraReadbackValid)
    }
    func observeReference(photoID: Int64, callbackHost: Double, now: Double,
                          foreground: Bool, cameraReadbackValid: Bool) -> Bool {
        lock.lock()
        guard referenceOnly, !ioFailed, gate.consume(photoID: photoID, connection: connection,
            callbackHost: callbackHost, now: now, foreground: foreground, cameraReadbackValid: cameraReadbackValid) else {
            lock.unlock(); return false
        }
        evidence.referenceWithoutTakeObserved = true; persistLocked(); lock.unlock()
        event("referenceTakeSuppressed", host: now, values: ["callbackHost": callbackHost], flags: ["expectedTake": false])
        return true
    }
    var takeEvaluation: A2TakeTagEvaluation? { lock.lock(); defer { lock.unlock() }; return evidence.takeEvaluation }
    func recordTakeEvaluation(_ evaluation: A2TakeTagEvaluation, requestedHost: Double? = nil, returnedHost: Double? = nil, preparationEpoch epoch: Int? = nil) {
        var values = evaluation.values
        if let requestedHost { values["writeRequestedHost"] = requestedHost }
        if let returnedHost { values["writeReturnedHost"] = returnedHost }
        if phaseBand != nil, let requestedHost, let readback=values["callbackHost"] {
            values["actualTakeReadbackAgeMs"]=(requestedHost-readback)*1000
            values["actualTakeExceededOriginal40ms"] = requestedHost-readback >= 0.040 ? 1:0
            if let checked=values["phaseGateFinalCheckHost"] {values["phaseGateFinalCheckToTakeMs"]=(requestedHost-checked)*1000}
        }
        lock.lock(); defer { lock.unlock() }
        guard epoch == nil || (preparationEpoch == epoch && !pendingFreshReadback) else { return }
        guard evidence.takeEvaluation == nil else { return }
        evidence.takeEvaluation = .init(mode: evaluation.mode, reason: evaluation.reason,
            values: values.filter { $0.value.isFinite })
        let recordedEvaluation = evidence.takeEvaluation, recordedSnapshot = evidence.frameBoundarySnapshot
        if let count = evidence.cameraPreparations?.count {
            evidence.cameraPreparations?[count - 1].evaluation = recordedEvaluation
            evidence.cameraPreparations?[count - 1].snapshot = recordedSnapshot
        }
        persistLocked()
    }
    func sentTake(payload: Data, at host: Double) {
        let text = String(data: payload, encoding: .ascii) ?? ""
        lock.lock()
        guard emissionPermit == nil, evidence.dualTake == nil || evidence.dualTake?.sentCount == 2 else {
            lock.unlock(); cancel("Two-A2 Take incomplete; partial writes cannot be undone or retried"); return
        }
        evidence.takeSent = true
        evidence.takeWriteRequestedHost = host
        evidence.takeProtocolMilliseconds = text.hasSuffix(",Take") ? UInt32(text.dropLast(5)) : nil
        if let count = evidence.cameraPreparations?.count {
            evidence.cameraPreparations?[count - 1].endedHost = host
            evidence.cameraPreparations?[count - 1].endReason = "takeRequested"
        }
        persistLocked(); lock.unlock()
        flashRecord.timing.mark(.flashCommand, at: host)
        flashRecord.finish(.commandSent)
        event("takeWriteRequested", host: host)
    }
    func cancel(_ reason: String, admissionFailure: A2AdmissionFailure? = nil) {
        lock.lock()
        if evidence.postSaveOutcomeSeal != nil {
            // API and send latches are already consumed. Cleanup/late user
            // cancellation cannot rewrite the sealed acquisition's history.
            if (evidence.postCompletionWorkflowEvents?.count ?? 0) < 16 {
                if evidence.postCompletionWorkflowEvents == nil { evidence.postCompletionWorkflowEvents = [] }
                evidence.postCompletionWorkflowEvents?.append(.init(host: CaptureTiming.now,
                    reason: String(reason.prefix(256))))
            } else { evidence.postCompletionWorkflowEventsDropped = (evidence.postCompletionWorkflowEventsDropped ?? 0) + 1 }
            persistLocked(); lock.unlock()
            preview?.close(reason: "postCompletionWorkflowEvent")
            return
        }
        gate.cancel(); evidence.cancelled = true
        if evidence.emissionGroup != nil, evidence.emissionGroup?.failure == nil { evidence.emissionGroup?.failure=reason }
        if let count = evidence.cameraPreparations?.count, evidence.cameraPreparations?[count - 1].endReason == nil {
            evidence.cameraPreparations?[count - 1].endedHost = CaptureTiming.now
            evidence.cameraPreparations?[count - 1].endReason = reason
        }
        if evidence.failure == nil { evidence.failure = reason; evidence.admissionFailure = admissionFailure }
        if evidence.events.count < 64 {
            evidence.events.append(Event(kind: "cancellation", host: CaptureTiming.now,
                values: [:], flags: ["afterAPICommit": evidence.captureRequested]))
        }
        persistLocked(); lock.unlock()
        flashRecord.finish(.cancelled)
        preview?.close(reason: "cancelled")
    }
    func receiveFFE1(_ data: Data, at host: Double, requireCurrentTake: Bool = false) {
        guard let observation = A2FFE1Observation.parse(data) else {
            event("ffe1Unrecognized", host: host, values: ["byteCount": Double(data.count)]); return
        }
        lock.lock()
        guard evidence.ffe1.count < 8 else { lock.unlock(); return }
        let protocolTime = evidence.emissionGroup?.devices.first(where: { $0.primary && $0.sent })?.protocolMilliseconds ?? evidence.takeProtocolMilliseconds
        let matches = protocolTime.map { observation.secondBCDValue == UInt64($0) * 1000 } ?? false
        if requireCurrentTake {
            guard matches, let request = evidence.takeWriteRequestedHost, host >= request else {
                lock.unlock(); return
            }
        }
        evidence.ffe1.append(FFE1(host: host, observation: observation,
            matchesTakeUnderBCDUnitHypothesis: matches))
        persistLocked(); lock.unlock()
        preview?.record("ffe1", host: host, values: ["firstBCD": Double(observation.firstBCDValue),
            "secondBCD": Double(observation.secondBCDValue)], flags: ["physicalMeaningVerified": false])
    }
    func preserveOriginal(_ data: Data, fileExtension: String, raw: Bool) {
        let ext = ["jpg", "jpeg", "heic", "heif", "dng"].contains(fileExtension) ? fileExtension : "bin"
        let name = "original-" + (raw ? "raw." : "processed.") + ext
        io.async { [self] in
            do {
                try data.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
                let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                lock.lock(); evidence.originals.append(Original(filename: name, bytes: data.count, sha256: hash))
                persistLocked(); lock.unlock()
            } catch { lock.lock(); ioFailed = true; lock.unlock() }
        }
    }
    func saved(assetID: String) {
        lock.lock(); defer { lock.unlock() }
        guard !assetID.isEmpty else {
            evidence.failure = evidence.failure ?? "Photos returned an empty asset identifier"
            persistLocked(); return
        }
        evidence.savedAssetID = assetID; persistLocked()
    }
    func restored(_ success: Bool) {
        lock.lock(); evidence.restorationVerified = success; persistLocked(); lock.unlock()
    }
    // Original copying queues its updated manifest after the copy completes.
    // The second barrier also drains that nested manifest write.
    func flush() { io.sync {}; io.sync {} }
    // Call off the main/BLE queue. Photos success is independent of this copy
    // and manifest verification; a failure never deletes the acquired asset.
    func storageVerification() -> StorageStatus {
        flush()
        lock.lock(); let snapshot = evidence; let failed = ioFailed; lock.unlock()
        let originalsValid = !snapshot.originals.isEmpty && snapshot.originals.allSatisfy { original in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(original.filename)),
                  data.count == original.bytes else { return false }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == original.sha256
        }
        let manifest = (try? Data(contentsOf: folder.appendingPathComponent("evidence.json")))
            .flatMap { try? JSONDecoder().decode(Evidence.self, from: $0) }
        let manifestValid = manifest.map {
            $0.runID == snapshot.runID && $0.photoID == snapshot.photoID && $0.takeSent == snapshot.takeSent &&
            $0.entrySource == snapshot.entrySource && $0.comparisonPermitID == snapshot.comparisonPermitID &&
            $0.emissionPermit == snapshot.emissionPermit && $0.emissionGroup == snapshot.emissionGroup &&
            $0.expectedTake == snapshot.expectedTake && $0.shutterDenominator == snapshot.shutterDenominator &&
            $0.ordinaryProfilePermit == snapshot.ordinaryProfilePermit &&
            $0.requestedExposureProfile == snapshot.requestedExposureProfile &&
            ($0.requestedExposureProfile == nil || $0.requestedExposureProfile?.shutter.rawValue == $0.shutterDenominator) &&
            $0.exposureProfileEnforcement == snapshot.exposureProfileEnforcement &&
            $0.wbApplication == snapshot.wbApplication &&
            $0.takeAnchor == snapshot.takeAnchor && $0.apiDelayMilliseconds == snapshot.apiDelayMilliseconds &&
            $0.apiSchedule == snapshot.apiSchedule && $0.phaseBand == snapshot.phaseBand && $0.phaseBandActual == snapshot.phaseBandActual &&
            $0.frameBoundarySnapshot == snapshot.frameBoundarySnapshot &&
            $0.boundaryPreparation == snapshot.boundaryPreparation &&
            $0.frameBoundaryPlan == snapshot.frameBoundaryPlan && $0.frameBoundaryCameraState == snapshot.frameBoundaryCameraState &&
            $0.requestedRAWChoice == snapshot.requestedRAWChoice &&
            $0.takeTagMode == snapshot.takeTagMode && $0.callbackMode == snapshot.callbackMode &&
            $0.takeEvaluation == snapshot.takeEvaluation && $0.dualTake == snapshot.dualTake &&
            $0.cameraPreparations == snapshot.cameraPreparations &&
            $0.attachReadiness == snapshot.attachReadiness &&
            $0.takeWriteRequestedHost == snapshot.takeWriteRequestedHost &&
            $0.referenceWithoutTakeObserved == snapshot.referenceWithoutTakeObserved &&
            $0.savedAssetID == snapshot.savedAssetID && $0.originals == snapshot.originals &&
            $0.restorationVerified == snapshot.restorationVerified && $0.failure == snapshot.failure &&
            $0.admissionFailure == snapshot.admissionFailure &&
            $0.postSaveAssessment == snapshot.postSaveAssessment && $0.postSaveOutcomeSeal == snapshot.postSaveOutcomeSeal &&
            $0.postCompletionWorkflowEvents == snapshot.postCompletionWorkflowEvents &&
            $0.postCompletionWorkflowEventsDropped == snapshot.postCompletionWorkflowEventsDropped
        } ?? false
        return StorageStatus(writeFailed: failed, originalCount: snapshot.originals.count,
                             originalsVerified: originalsValid, manifestVerified: manifestValid)
    }
    private func persistLocked() {
        let snapshot = evidence
        let selectionSnapshots = targetSelectionObservations
        io.async { [self] in
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var core = snapshot
            // Carry a previously observed nonfatal diagnostic failure into
            // queued snapshots as well; queue order must not erase that fact.
            lock.lock()
            if evidence.targetSelectionPersistFailed == true {
                core.targetSelectionPersistFailed = true
                core.targetSelectionPersistFailure = evidence.targetSelectionPersistFailure
            }
            lock.unlock()
            let coreURL = folder.appendingPathComponent("evidence.json")
            do {
                // Core receipt preservation retains its existing fatal policy.
                try encoder.encode(core).write(to: coreURL, options: .atomic)
            } catch {
                lock.lock(); ioFailed = true; lock.unlock(); return
            }
            guard !selectionSnapshots.isEmpty else { return }
            var diagnosticFailure = "selectionReportEncoding"
            do {
                let data = try encoder.encode(selectionSnapshots.map { $0.report })
                diagnosticFailure = "selectionReportExceeds262144Bytes"
                guard data.count <= 262_144 else { throw CocoaError(.fileWriteUnknown) }
                diagnosticFailure = "selectionReportWrite"
                try data.write(to: folder.appendingPathComponent("target-selection.json"), options: .atomic)
            } catch {
                // This optional sidecar must never revoke an already committed
                // send/API. Keep the failure in memory and annotate the already
                // written core receipt best-effort, independently of ioFailed.
                lock.lock()
                evidence.targetSelectionPersistFailed = true
                evidence.targetSelectionPersistFailure = diagnosticFailure
                lock.unlock()
                core.targetSelectionPersistFailed = true
                core.targetSelectionPersistFailure = diagnosticFailure
                try? encoder.encode(core).write(to: coreURL, options: .atomic)
            }
        }
    }
}

// Retain only the one explicitly admitted photo context. Cancellation keeps it
// available for late photo processing and normal original preservation.
final class A2OpticalCaptureRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var current: A2OpticalCapture?
    var occupied: Bool { lock.lock(); defer { lock.unlock() }; return current != nil }
    func bind(_ context: A2OpticalCapture, photoID: Int64, generation: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard current == nil, context.bind(photoID: photoID, generation: generation) else { return false }
        current = context; return true
    }
    func context(for photoID: Int64) -> A2OpticalCapture? {
        lock.lock(); defer { lock.unlock() }
        return current?.photoID == photoID ? current : nil
    }
    func cancel(_ reason: String) {
        lock.lock(); let context = current; lock.unlock(); context?.cancel(reason)
    }
    // Preserve all committed acquisitions until saving/finalization completes.
    // A cancelled, never-committed context may leave after its failure evidence
    // is finalized; !acquisitionPending by itself is never sufficient.
    @discardableResult func retire(_ context: A2OpticalCapture, normalSaveCompleted: Bool,
                                   storageVerified: Bool, resultSaved: Bool, manifestVerified: Bool = false) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let saved = normalSaveCompleted && storageVerified && context.acquisitionFinished && !context.acquisitionPending
        let stoppedBeforeAPI = manifestVerified && context.cancelledBeforeAPI
        guard current === context, resultSaved, saved || stoppedBeforeAPI else { return false }
        current = nil
        return true
    }
}

// A before-API stop has no original to save. Keep manifest/write failures visible
// without labelling an intentionally absent original as a failed photo save.
enum A2OpticalFinalization {
    static func storageFailureRequiresWarning(acquisitionStarted: Bool, storage: A2OpticalCapture.StorageStatus) -> Bool {
        if acquisitionStarted || storage.originalCount > 0 { return !storage.verified }
        return storage.writeFailed || !storage.manifestVerified
    }
}

// Pure failure projection used by the real session finalization owner. Saved
// facts stay true; only end-to-end completion/readiness are revoked.
extension A2OrdinaryCaptureOutcome {
    var failedSessionFinalization: Self {
        .init(takeSent:takeSent,apiStarted:apiStarted,photosSaved:photosSaved,
            originalVerified:originalVerified,bandReached:bandReached,restored:restored,
            finalized:false,nextShotReady:false,failureFree:false)
    }
}
