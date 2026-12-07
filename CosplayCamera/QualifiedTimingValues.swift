import Foundation

// The product registry is empty; no measured or synthetic candidate is adopted.
// A framing name is descriptive, never a substitute for the actual device key.
enum QualifiedFraming: String, Sendable { case ultraWide, main1, main28, main35, main2, telephoto }

struct QualifiedPhotoSemantics: Codable, Equatable, Sendable {
    let rawFormat: UInt32
    let rawCodec: String
    let processedCodec: String
    let quality: Int
    let width: Int32
    let height: Int32
    let rawQuality: Double
    let rawThumbnailCodec: String
    let rawThumbnailWidth: Int
    let rawThumbnailHeight: Int
    let silent: Bool
    let flashMode: Int
    // AVCapturePhotoSettings.uniqueID is deliberately excluded.
}

struct QualifiedCameraKey: Codable, Equatable, Sendable {
    struct Exact: Codable, Equatable, Sendable {
        let hardwareMachine: String
        let osVersion: String
        let deviceUniqueID: String
        let deviceType: String
        let activeFormatIndex: Int
        let activeFormatMediaSubtype: UInt32
        let activeFormatVideoWidth: Int32
        let activeFormatVideoHeight: Int32
        let photoWidth: Int32
        let photoHeight: Int32
        let proRAWEnabled: Bool
        let maximumPhotoQuality: Int
        let rawPixelFormats: [UInt32]
        let focusMode: Int
        let whiteBalanceMode: Int
        let exposureMode: Int
        let preparedSettings: [QualifiedPhotoSemantics]
        let captureSettings: QualifiedPhotoSemantics
        let zeroShutterLagEnabled: Bool
        let responsiveCaptureEnabled: Bool
        let fastCapturePrioritizationEnabled: Bool
        // These extra identity fields prevent accidental pipeline transfer.
        let sessionPreset: String
        let colorSpace: Int
        let mirrored: Bool
        let requestedFlashPower: Int
        let appliedFlashPower: Int
        let flashPeripheralID: UUID
        // nil is an explicit unmeasured limitation, not a wildcard for a known revision.
        let flashFirmwareRevision: String?
    }
    struct Measured: Codable, Equatable, Sendable {
        let nativeZoom: Double
        let connectionCrop: Double
        let minimumFrameDuration: Double
        let maximumFrameDuration: Double
        let photoRotation: Double
        let exposureDuration: Double
        let iso: Double
        let aperture: Double
        let whiteBalanceTemperature: Double
        let whiteBalanceTint: Double
        let redGain: Double
        let greenGain: Double
        let blueGain: Double
    }
    let exact: Exact
    let measured: Measured

    var isComplete: Bool {
        let e = exact, m = measured
        return !e.hardwareMachine.isEmpty && !e.osVersion.isEmpty && !e.deviceUniqueID.isEmpty &&
            !e.deviceType.isEmpty && e.activeFormatIndex >= 0 && e.activeFormatMediaSubtype != 0 &&
            e.activeFormatVideoWidth > 0 && e.activeFormatVideoHeight > 0 &&
            e.photoWidth > 0 && e.photoHeight > 0 && !e.sessionPreset.isEmpty &&
            (0...8).contains(e.appliedFlashPower) && e.requestedFlashPower == e.appliedFlashPower &&
            (e.flashFirmwareRevision.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true) &&
            [m.nativeZoom, m.connectionCrop, m.minimumFrameDuration, m.maximumFrameDuration,
             m.exposureDuration, m.iso, m.aperture, m.whiteBalanceTemperature,
             m.redGain, m.greenGain, m.blueGain].allSatisfy { $0.isFinite && $0 > 0 } &&
            [m.photoRotation, m.whiteBalanceTint].allSatisfy(\.isFinite) &&
            m.minimumFrameDuration <= m.maximumFrameDuration
    }
}

struct QualifiedReadback: Sendable {
    let key: QualifiedCameraKey
    let epoch: QualifiedEpoch
    let preparationID: UUID
    let configurationBoundaryHost: Double
    let preparationCompletedHost: Double
    let host: Double
    let running: Bool
    let interrupted: Bool
    let zoomRamping: Bool
    let customExposure: Bool
    let lockedWhiteBalance: Bool
    let adjustingExposure: Bool
    let adjustingWhiteBalance: Bool
    let nominalThermal: Bool
    let nominalPressure: Bool
    let readyForCapture: Bool

    var admitted: Bool {
        key.isComplete && running && !interrupted && !zoomRamping && customExposure &&
        lockedWhiteBalance && !adjustingExposure && !adjustingWhiteBalance &&
        nominalThermal && nominalPressure && readyForCapture &&
        [configurationBoundaryHost, preparationCompletedHost, host].allSatisfy { $0.isFinite && $0 > 0 } &&
        configurationBoundaryHost <= preparationCompletedHost && preparationCompletedHost <= host
    }
}

struct QualifiedEpoch: Equatable, Sendable {
    let session: UUID
    let device: UUID
    let configuration: UUID
    init(session: UUID = UUID(), device: UUID = UUID(), configuration: UUID = UUID()) {
        self.session = session; self.device = device; self.configuration = configuration
    }
    func next(sessionChanged: Bool = false, deviceChanged: Bool = false) -> Self {
        .init(session: sessionChanged ? UUID() : session, device: deviceChanged ? UUID() : device)
    }
}

// Profile matching follows the frozen qualification template. During one armed
// shot, exact equality against its own readback is intentionally stricter.
struct QualifiedLimits: Sendable {
    let reference: QualifiedCameraKey
    func contains(_ actual: QualifiedCameraKey) -> Bool {
        guard reference.isComplete, actual.isComplete, actual.exact == reference.exact else { return false }
        let a = actual.measured, b = reference.measured
        return abs(a.nativeZoom-b.nativeZoom) <= 0.001 &&
            abs(a.connectionCrop-b.connectionCrop) <= 0.00001 &&
            abs(a.minimumFrameDuration-b.minimumFrameDuration) <= 0.00001 &&
            abs(a.maximumFrameDuration-b.maximumFrameDuration) <= 0.00001 &&
            abs(a.photoRotation-b.photoRotation) <= 0.001 &&
            abs(a.exposureDuration-b.exposureDuration) <= b.exposureDuration * 0.005 &&
            abs(a.iso-b.iso) <= b.iso * 0.01 && abs(a.aperture-b.aperture) <= 0.01 &&
            abs(a.whiteBalanceTemperature-b.whiteBalanceTemperature) <= 10 &&
            abs(a.whiteBalanceTint-b.whiteBalanceTint) <= 0.25 &&
            abs(a.redGain-b.redGain) <= 0.01 && abs(a.greenGain-b.greenGain) <= 0.01 &&
            abs(a.blueGain-b.blueGain) <= 0.01
    }
}

struct QualifiedEvidence: Codable, Equatable, Sendable {
    let criteriaVersion: String
    let criteriaSHA256: String
    let calibrationManifestSHA256: String
    let guardsManifestSHA256: String
    let holdoutManifestSHA256: String
    let independentReviewSHA256: String
    let admittedCalibrationOriginals: Int
    let assignedGuards: Int
    let passingGuards: Int
    let assignedHoldouts: Int
    let passingHoldouts: Int
    let all400BandsAndWholeImagesAndActualConfigurationPass: Bool
    let flashFirmwareWasUnmeasured: Bool

    // Structural admission is not an independent proof of image quality. The
    // reviewer must verify the immutable manifests before adding a product entry.
    var complete: Bool {
        criteriaVersion == "per-profile-independent-qualification-v1" &&
        [criteriaSHA256, calibrationManifestSHA256, guardsManifestSHA256,
         holdoutManifestSHA256, independentReviewSHA256].allSatisfy {
            $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        } && admittedCalibrationOriginals == 13 && assignedGuards == 4 && passingGuards == 4 &&
        assignedHoldouts == 10 && passingHoldouts == 10 && all400BandsAndWholeImagesAndActualConfigurationPass
    }
}

struct QualifiedFramePolicy: Sendable {
    // All fields are explicit per profile. There is no global .12/.18 default.
    let planningLead: Double
    let maximumReferenceAge: Double
    let maximumPlanningHorizon: Double
    let periodTolerance: Double
    let maximumActionLateness: Double
    var valid: Bool {
        [planningLead, maximumReferenceAge, maximumPlanningHorizon].allSatisfy { $0.isFinite && $0 > 0 } &&
        maximumPlanningHorizon >= planningLead && periodTolerance.isFinite && periodTolerance >= 0 &&
        maximumActionLateness.isFinite && (0...0.002).contains(maximumActionLateness)
    }
}

struct QualifiedTimingProfile: Sendable {
    let id: String
    let framing: QualifiedFraming
    let evidence: QualifiedEvidence
    let limits: QualifiedLimits
    // Both are relative to the same future preview host PTS. API phase means
    // the actual output.capturePhoto invocation, never a wrapper invocation.
    let captureAPIPhaseMS: Double
    let commandPhaseMS: Double
    let policy: QualifiedFramePolicy
}

struct QualifiedTimingRegistry: Sendable {
    let entries: [QualifiedTimingProfile]
    static let product = Self(entries: [])
    var isEmpty: Bool { entries.isEmpty }

    func matching(_ key: QualifiedCameraKey) -> QualifiedTimingProfile? {
        let matches = entries.filter {
            !$0.id.isEmpty && $0.evidence.complete &&
            $0.evidence.flashFirmwareWasUnmeasured == ($0.limits.reference.exact.flashFirmwareRevision == nil) && $0.policy.valid &&
            $0.captureAPIPhaseMS.isFinite && $0.commandPhaseMS.isFinite && $0.limits.contains(key)
        }
        return matches.count == 1 ? matches[0] : nil
    }

    // Call synchronously at the existing dispatch site. Empty means literally
    // no new queue hop, readback, lease, epoch capture, or new timer requirement.
    func withNonemptyRegistry<T>(existing: () -> T, consider: (Self) -> T) -> T {
        if isEmpty { return existing() }
        return consider(self)
    }
}

struct QualifiedPreviewReference: Sendable {
    let epoch: QualifiedEpoch
    let preparationID: UUID
    let hostPTS: Double
    let arrivalHost: Double
    let period: Double
    let hostClockID: String
}

struct QualifiedShotPlan: Sendable {
    let id: UUID
    let photoID: Int64
    let generation: UUID
    let readback: QualifiedReadback
    let profile: QualifiedTimingProfile
    let reference: QualifiedPreviewReference
    let plannedHost: Double
    let targetHostPTS: Double
    let captureHost: Double
    let commandHost: Double
    let manualDeltaMS: Double
    var hasPhysicallyEvaluatedDelta: Bool { manualDeltaMS == 0 }

    static func make(profile: QualifiedTimingProfile, readback: QualifiedReadback,
                     reference: QualifiedPreviewReference, expectedEpoch: QualifiedEpoch,
                     photoID: Int64, generation: UUID, manualDeltaMS: Double,
                     now: Double, hostClockID: String) -> Self? {
        let p = profile.policy
        guard profile.evidence.complete,
              profile.evidence.flashFirmwareWasUnmeasured == (profile.limits.reference.exact.flashFirmwareRevision == nil),
              p.valid, profile.limits.contains(readback.key),
              readback.admitted, readback.epoch == expectedEpoch, reference.epoch == expectedEpoch,
              reference.preparationID == readback.preparationID,
              !hostClockID.isEmpty, reference.hostClockID == hostClockID,
              photoID > 0, now.isFinite, now >= readback.host,
              manualDeltaMS.isFinite, (-30...30).contains(manualDeltaMS),
              [reference.hostPTS, reference.arrivalHost, reference.period].allSatisfy({ $0.isFinite && $0 > 0 }),
              reference.hostPTS >= readback.preparationCompletedHost,
              reference.arrivalHost >= reference.hostPTS, now >= reference.arrivalHost,
              now-reference.hostPTS <= p.maximumReferenceAge,
              now-reference.arrivalHost <= p.maximumReferenceAge,
              abs(reference.period-readback.key.measured.minimumFrameDuration) <= p.periodTolerance,
              abs(reference.period-readback.key.measured.maximumFrameDuration) <= p.periodTolerance,
              profile.captureAPIPhaseMS.isFinite, profile.commandPhaseMS.isFinite,
              profile.captureAPIPhaseMS >= 0, profile.captureAPIPhaseMS/1000 < reference.period else { return nil }
        let target = reference.hostPTS + ceil((now+p.planningLead-reference.hostPTS)/reference.period)*reference.period
        let capture = target + profile.captureAPIPhaseMS/1000
        let command = target + (profile.commandPhaseMS+manualDeltaMS)/1000
        guard [target,capture,command].allSatisfy(\.isFinite), target > now,
              command > now, capture > command, capture-now <= p.maximumPlanningHorizon else { return nil }
        return .init(id: UUID(), photoID: photoID, generation: generation, readback: readback,
            profile: profile, reference: reference, plannedHost: now, targetHostPTS: target,
            captureHost: capture, commandHost: command, manualDeltaMS: manualDeltaMS)
    }
}
