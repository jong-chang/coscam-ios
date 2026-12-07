import Foundation

// Pure, offline candidate. No camera, BLE, timer, file I/O, product registry
// mutation or command-time output. Existing QualifiedCameraKey/Epoch are reused.
struct TimingStudyContext: Equatable, Sendable {
    let camera: QualifiedCameraKey
    let epoch: QualifiedEpoch
    let hostClockEpoch: UUID
    let launch: UUID
    let connection: UUID
    // Advance after background, interruption, recovery, pressure/thermal change.
    let recoveryGeneration: UUID
    let appBuild: String
}

struct TimingStudyInstant: Sendable {
    let seconds: Double
    let clockEpoch: UUID
}

struct TimingStudySample: Sendable {
    enum Outcome: Sendable { case saved, abortedBeforeCapture, failed, unknown }
    let attempt: UUID
    let context: TimingStudyContext
    let recordedAt: TimingStudyInstant
    let captureAPI: TimingStudyInstant?
    let photoPTS: TimingStudyInstant?
    let photosCommit: TimingStudyInstant?
    let outcome: Outcome
}

struct TimingStudyReceipt: Sendable {
    let completePlanAttested: Bool
    let droppedEvents: Int
    let pendingEvents: Int
    let evidenceSHA256: String
}

struct TimingStudyPolicy: Sendable {
    // Explicit study criteria, NOT measured physical bounds or product defaults.
    let minimumCapturedSamples: Int
    let maximumAgeSeconds: Double
    let maximumObservedSpanSeconds: Double
    let maximumObservedMADSeconds: Double
    var valid: Bool {
        minimumCapturedSamples >= 2 &&
        [maximumAgeSeconds, maximumObservedSpanSeconds, maximumObservedMADSeconds]
            .allSatisfy { $0.isFinite && $0 > 0 }
    }
}

struct TimingStudyDistribution: Equatable, Sendable {
    let count: Int
    let minimum: Double
    let median: Double
    let p95: Double
    let maximum: Double
    let medianAbsoluteDeviation: Double
    static func describe(_ values: [Double]) -> Self? {
        guard !values.isEmpty, values.allSatisfy(\.isFinite) else { return nil }
        let ordered = values.sorted()
        func median(_ a: [Double]) -> Double {
            let m = a.count / 2
            return a.count % 2 == 1 ? a[m] : a[m - 1] / 2 + a[m] / 2
        }
        let middle = median(ordered)
        let mad = median(ordered.map { abs($0 - middle) }.sorted())
        guard mad.isFinite else { return nil }
        return .init(count: ordered.count, minimum: ordered[0], median: middle,
                     p95: ordered[max(0, Int(ceil(0.95 * Double(ordered.count))) - 1)],
                     maximum: ordered.last!, medianAbsoluteDeviation: mad)
    }
}

struct TimingStudyAssessment: Sendable {
    enum Decision: String, Sendable { case rejected, insufficient, cameraLatencyStudyCandidate }
    let decision: Decision
    let reasons: [String]
    let plannedAttempts: Int
    let capturedSamples: Int
    let preCaptureAborts: Int
    let requestToPhoto: TimingStudyDistribution?
    let requestToSave: TimingStudyDistribution?
    // Intentionally no sync correction or receiver command timestamp.
}

enum TimingEvidenceAssessment {
    static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }
    static func assess(samples: [TimingStudySample], plannedAttempts: [UUID],
                       receipt: TimingStudyReceipt, current: TimingStudyContext,
                       now: TimingStudyInstant, policy: TimingStudyPolicy) -> TimingStudyAssessment {
        var reasons = Set<String>(), latencies: [Double] = [], saves: [Double] = []
        var aborted = 0
        if !policy.valid { reasons.insert("invalidStudyPolicy") }
        if !current.camera.isComplete || current.appBuild.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            reasons.insert("incompleteCameraIdentity")
        }
        if !receipt.completePlanAttested || receipt.droppedEvents != 0 || receipt.pendingEvents != 0 ||
            !validDigest(receipt.evidenceSHA256) { reasons.insert("incompleteCollectionReceipt") }
        if plannedAttempts.isEmpty || Set(plannedAttempts).count != plannedAttempts.count ||
            Set(samples.map(\.attempt)).count != samples.count ||
            Set(samples.map(\.attempt)) != Set(plannedAttempts) { reasons.insert("attemptPlanMismatch") }
        if now.clockEpoch != current.hostClockEpoch || !now.seconds.isFinite || now.seconds < 0 {
            reasons.insert("invalidCurrentClock")
        }
        func valid(_ t: TimingStudyInstant) -> Bool {
            t.clockEpoch == current.hostClockEpoch && t.seconds.isFinite && t.seconds >= 0
        }
        for sample in samples {
            if sample.context != current { reasons.insert("contextChanged") }
            let instants = [sample.captureAPI, sample.photoPTS, sample.photosCommit].compactMap { $0 }
            if !valid(sample.recordedAt) || !instants.allSatisfy(valid) {
                reasons.insert("clockOrUnitsUnverified"); continue
            }
            if sample.recordedAt.seconds > now.seconds ||
                instants.contains(where: { $0.seconds > sample.recordedAt.seconds }) {
                reasons.insert("futureOrCausalClockMismatch")
            }
            if now.seconds - sample.recordedAt.seconds > policy.maximumAgeSeconds {
                reasons.insert("observationExpired")
            }
            switch sample.outcome {
            case .abortedBeforeCapture:
                aborted += 1
                if !instants.isEmpty { reasons.insert("abortHasCaptureEvidence") }
            case .failed, .unknown:
                reasons.insert("captureOutcomeUnresolvedOrFailed")
            case .saved:
                guard let request = sample.captureAPI, let photo = sample.photoPTS,
                      let save = sample.photosCommit else {
                    reasons.insert("missingCapturedTimestampOrSaveReceipt"); continue
                }
                // Negative photo PTS relative to API entry is valid evidence.
                // Photos commit must follow both; no callback is a save proxy.
                if save.seconds < max(request.seconds, photo.seconds) {
                    reasons.insert("savePrecedesCaptureEvidence"); continue
                }
                if now.seconds - min(request.seconds, photo.seconds) > policy.maximumAgeSeconds {
                    reasons.insert("captureEvidenceExpired")
                }
                latencies.append(photo.seconds - request.seconds)
                saves.append(save.seconds - request.seconds)
            }
        }
        let photo = TimingStudyDistribution.describe(latencies)
        let save = TimingStudyDistribution.describe(saves)
        if let photo, photo.maximum - photo.minimum > policy.maximumObservedSpanSeconds ||
            photo.medianAbsoluteDeviation > policy.maximumObservedMADSeconds {
            reasons.insert("observedSpreadExceedsStudyPolicy")
        }
        if latencies.count > 0 && (photo == nil || save == nil) { reasons.insert("nonfiniteDistribution") }
        let decision: TimingStudyAssessment.Decision
        if !reasons.isEmpty { decision = .rejected }
        else if latencies.count < policy.minimumCapturedSamples {
            decision = .insufficient; reasons.insert("insufficientCapturedSamples")
        } else { decision = .cameraLatencyStudyCandidate }
        return .init(decision: decision, reasons: reasons.sorted(), plannedAttempts: plannedAttempts.count,
                     capturedSamples: latencies.count, preCaptureAborts: aborted,
                     requestToPhoto: photo, requestToSave: save)
    }
}

// Capability attestation is per identified device/firmware/connection. A local
// host timer or an observed BLE "Sync" command does not imply receiver scheduling.
struct FlashTransportAttestation: Sendable {
    enum Scheduling: Sendable { case unknown, immediateWriteOnly, receiverClockScheduled }
    let peripheral: UUID
    let model: String
    let firmware: String
    let connection: UUID
    let scheduling: Scheduling
    let protocolEvidenceSHA256: String?
    let rejectsLateCommands: Bool
    let deduplicatesShotIDs: Bool
}

struct ReceiverClockAttestation: Sendable {
    let hostClockEpoch: UUID
    let connection: UUID
    let recoveryGeneration: UUID
    let firmware: String
    let measuredAtHost: Double
    let validUntilHost: Double
    let uncertaintySeconds: Double
    let evidenceSHA256: String
}

struct ReceiverSchedulingAssessment: Sendable {
    let structurallyEligibleForSeparateQualification: Bool
    let reasons: [String]
    // No automatic fallback, clock transform, payload or fire time is returned.
}

enum ReceiverSchedulingGate {
    static func assess(transport: FlashTransportAttestation, mapping: ReceiverClockAttestation?,
                       expectedPeripheral: UUID, expectedModel: String, expectedFirmware: String,
                       currentConnection: UUID, currentHostClock: UUID, currentRecoveryGeneration: UUID, nowHost: Double,
                       maximumAttestedUncertainty: Double) -> ReceiverSchedulingAssessment {
        var reasons = Set<String>()
        if [transport.model, transport.firmware, expectedModel, expectedFirmware].contains(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) { reasons.insert("unknownHardwareOrFirmware") }
        if transport.peripheral != expectedPeripheral || transport.model != expectedModel ||
            transport.firmware != expectedFirmware || transport.connection != currentConnection {
            reasons.insert("deviceFirmwareOrConnectionChanged")
        }
        if transport.scheduling != .receiverClockScheduled { reasons.insert("receiverSchedulingUnproven") }
        if !(transport.protocolEvidenceSHA256.map(TimingEvidenceAssessment.validDigest) ?? false) {
            reasons.insert("missingProtocolEvidence")
        }
        if !transport.rejectsLateCommands || !transport.deduplicatesShotIDs {
            reasons.insert("lateOrDuplicateHandlingUnproven")
        }
        if !nowHost.isFinite || nowHost < 0 || !maximumAttestedUncertainty.isFinite || maximumAttestedUncertainty <= 0 {
            reasons.insert("invalidClockPolicy")
        }
        if let mapping {
            if mapping.hostClockEpoch != currentHostClock || mapping.connection != currentConnection ||
                mapping.recoveryGeneration != currentRecoveryGeneration ||
                mapping.firmware != expectedFirmware { reasons.insert("clockMappingIdentityChanged") }
            if ![mapping.measuredAtHost, mapping.validUntilHost, mapping.uncertaintySeconds].allSatisfy(\.isFinite) ||
                mapping.measuredAtHost < 0 || mapping.measuredAtHost > nowHost ||
                mapping.validUntilHost < nowHost || mapping.validUntilHost <= mapping.measuredAtHost ||
                mapping.uncertaintySeconds < 0 || mapping.uncertaintySeconds > maximumAttestedUncertainty ||
                !TimingEvidenceAssessment.validDigest(mapping.evidenceSHA256) {
                reasons.insert("clockMappingExpiredOrUnbounded")
            }
        } else { reasons.insert("clockMappingUnavailable") }
        return .init(structurallyEligibleForSeparateQualification: reasons.isEmpty, reasons: reasons.sorted())
    }
}
