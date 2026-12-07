import Foundation
import CoreMedia
import CoreVideo

// Timing metadata is independent of the passive brightness scan. This witness
// never supplies a completed frame, changes a frozen grid, or renews its age.
struct A2PendingPreviewTiming: Sendable {
    let observerID: UUID
    let sequence: Int
    let pts: Double, callbackHost: Double, validatedHost: Double
    let clockIdentity: String
    let pixelFormat: UInt32
    let width: Int, height: Int
    func current(for frozen: A2FrameBoundarySnapshot, after completed: A2CompletedPreviewFrame,
                 observerID expectedObserver: UUID, sequence expectedSequence: Int,
                 queryHost: Double, checkedHost: Double, deadline: Double) -> Bool {
        let tolerance = max(0.001, frozen.period * 0.05)
        guard observerID == expectedObserver, observerID == frozen.observerID,
              sequence > 0, sequence == expectedSequence,
              [pts, callbackHost, validatedHost, queryHost, checkedHost, deadline, frozen.period].allSatisfy(\.isFinite),
              frozen.period > 0, checkedHost >= queryHost, checkedHost < deadline,
              pts >= frozen.startedHost, pts <= callbackHost, callbackHost <= queryHost,
              callbackHost <= validatedHost, validatedHost <= checkedHost,
              queryHost-callbackHost < 0.15, checkedHost-callbackHost < 0.15,
              checkedHost-completed.sourceCallbackHost < 0.15, callbackHost-pts < 0.25,
              clockIdentity == frozen.clockIdentity, !clockIdentity.isEmpty,
              pixelFormat == completed.pixelFormat, width == completed.width, height == completed.height,
              width >= 64, height >= 64,
              pts > completed.pts, callbackHost > completed.sourceCallbackHost,
              abs((pts-completed.pts)-frozen.period) <= tolerance else { return false }
        let cycles = (pts-frozen.referencePTS)/frozen.period
        return cycles.isFinite && cycles.rounded() >= 1 &&
            abs(cycles-cycles.rounded())*frozen.period <= tolerance
    }
    // Diagnostic only. Admission continues to use the unchanged current() guard.
    // A nil result on a rejected call is retained as explicitly unclassified.
    func rejectionReason(for frozen: A2FrameBoundarySnapshot, after completed: A2CompletedPreviewFrame,
                         observerID expectedObserver: UUID, sequence expectedSequence: Int,
                         queryHost: Double, checkedHost: Double, deadline: Double) -> String? {
        let tolerance = max(0.001, frozen.period * 0.05)
        if observerID != expectedObserver || observerID != frozen.observerID { return "observerMismatch" }
        if sequence <= 0 || sequence != expectedSequence { return "sequenceMismatch" }
        if ![pts, callbackHost, validatedHost, queryHost, checkedHost, deadline, frozen.period].allSatisfy(\.isFinite) { return "nonfiniteTiming" }
        if frozen.period <= 0 { return "invalidPeriod" }
        if checkedHost < queryHost { return "checkBeforeQuery" }
        if checkedHost >= deadline { return "deadlineExpired" }
        if pts < frozen.startedHost { return "ptsBeforeObserver" }
        if pts > callbackHost { return "ptsAfterCallback" }
        if callbackHost > queryHost { return "callbackAfterQuery" }
        if callbackHost > validatedHost { return "validationBeforeCallback" }
        if validatedHost > checkedHost { return "validationAfterCheck" }
        if queryHost-callbackHost >= 0.15 { return "pendingStaleAtQuery" }
        if checkedHost-callbackHost >= 0.15 { return "pendingStaleAtCheck" }
        if checkedHost-completed.sourceCallbackHost >= 0.15 { return "completedStaleAtCheck" }
        if callbackHost-pts >= 0.25 { return "pendingPTSArrivalGap" }
        if clockIdentity != frozen.clockIdentity || clockIdentity.isEmpty { return "clockMismatch" }
        if pixelFormat != completed.pixelFormat || width != completed.width || height != completed.height { return "pixelGeometryMismatch" }
        if width < 64 || height < 64 { return "pixelGeometryTooSmall" }
        if pts <= completed.pts || callbackHost <= completed.sourceCallbackHost { return "pendingNotAfterCompleted" }
        if abs((pts-completed.pts)-frozen.period) > tolerance { return "pendingPeriodMismatch" }
        let cycles = (pts-frozen.referencePTS)/frozen.period
        if !cycles.isFinite || cycles.rounded() < 1 { return "invalidFrozenCycle" }
        if abs(cycles-cycles.rounded())*frozen.period > tolerance { return "pendingFrozenGridMismatch" }
        return nil
    }

}


// Bounded numeric provenance for rejected pending checks. This ledger cannot
// admit a frame or change a deadline, and performs no I/O or asynchronous work.
struct A2PendingTimingRejectionLedger {
    static let maximumEntries = 16
    private(set) var entries: [[String: Any]] = []
    private(set) var dropped = 0
    var complete: Bool { dropped == 0 }
    mutating func append(ordinal: Int, observerID: UUID, frozen: A2FrameBoundarySnapshot,
                         current: A2FrameBoundarySnapshot, pending: A2PendingPreviewTiming?,
                         expectedSequence: Int?, queryHost: Double, checkedHost: Double, deadline: Double) {
        guard entries.count < Self.maximumEntries else { dropped += 1; return }
        let completed = current.frames.last
        let reason: String
        if !current.validForFreeze(at: checkedHost) { reason = "completedCohortInvalidAtCheck" }
        else if pending == nil { reason = "pendingTimingMissing" }
        else if let pending, let completed {
            reason = pending.rejectionReason(for: frozen, after: completed, observerID: observerID,
                sequence: expectedSequence ?? -1, queryHost: queryHost, checkedHost: checkedHost,
                deadline: deadline) ?? "unclassifiedPendingValidationRejection"
        } else { reason = "completedFrameMissing" }
        var value: [String: Any] = ["ordinal": ordinal, "kind": "rejectedPendingValidation",
            "reason": reason, "scope": "diagnosticOnly_noAdmission",
            "observerID": observerID.uuidString, "frozenObserverID": frozen.observerID.uuidString,
            "frozenClockIdentity": frozen.clockIdentity, "currentClockIdentity": current.clockIdentity,
            "expectedSequence": expectedSequence.map { $0 as Any } ?? NSNull(),
            "pendingSequence": pending.map { $0.sequence as Any } ?? NSNull(),
            "pendingObserverID": pending.map { $0.observerID.uuidString as Any } ?? NSNull(),
            "pendingClockIdentity": pending.map { $0.clockIdentity as Any } ?? NSNull(),
            "pendingPixelFormat": pending.map { $0.pixelFormat as Any } ?? NSNull(),
            "pendingWidth": pending.map { $0.width as Any } ?? NSNull(),
            "pendingHeight": pending.map { $0.height as Any } ?? NSNull(),
            "completedPixelFormat": completed.map { $0.pixelFormat as Any } ?? NSNull(),
            "completedWidth": completed.map { $0.width as Any } ?? NSNull(),
            "completedHeight": completed.map { $0.height as Any } ?? NSNull()]
        var invalidNumericFields: [String] = []
        func numeric(_ key: String, _ number: Double?) {
            if let number, number.isFinite { value[key] = number }
            else { value[key] = NSNull(); if number != nil { invalidNumericFields.append(key) } }
        }
        numeric("queryHost", queryHost); numeric("checkedHost", checkedHost); numeric("deadlineHost", deadline)
        numeric("frozenStartedHost", frozen.startedHost); numeric("frozenSampledHost", frozen.sampledHost)
        numeric("frozenPeriod", frozen.period); numeric("frozenReferencePTS", frozen.referencePTS)
        numeric("currentPeriod", current.period); numeric("currentReferencePTS", current.referencePTS)
        numeric("currentSampledHost", current.sampledHost)
        numeric("completedPTS", completed?.pts); numeric("completedSourceCallbackHost", completed?.sourceCallbackHost)
        numeric("completedHost", completed?.completedHost)
        numeric("pendingPTS", pending?.pts); numeric("pendingCallbackHost", pending?.callbackHost)
        numeric("pendingValidatedHost", pending?.validatedHost)
        numeric("pendingAgeAtQuery", pending.map { queryHost-$0.callbackHost })
        numeric("pendingAgeAtCheck", pending.map { checkedHost-$0.callbackHost })
        numeric("completedAgeAtCheck", completed.map { checkedHost-$0.sourceCallbackHost })
        numeric("pendingIntervalFromCompleted", pending.flatMap { witness in completed.map { witness.pts-$0.pts } })
        numeric("pendingFrozenGridResidual", pending.map { witness in
            let cycles = (witness.pts-frozen.referencePTS)/frozen.period
            return abs(cycles-cycles.rounded())*frozen.period
        })
        value["invalidNumericFields"] = invalidNumericFields
        entries.append(value)
    }
}

// A private, passive probe for one explicitly authorized A2 photo. No detector
// is armed and no existing probe/latest file is used. Only numeric statistics
// leave the sample buffer. One retained sample bounds processing and memory.
final class A2PreviewObservation: A2PreviewEvidenceSink, @unchecked Sendable {
    static let maximumSeconds = 15.0
    static let maximumBytes = 8 * 1024 * 1024
    private let lock = NSLock()
    private let worker: DispatchQueue
    private let completed = DispatchGroup()
    private let probe: FlashOpticalProbe
    private let root: URL
    private let started: Double
    private let deadline: Double
    private let expectedTake: Bool
    private let emissionMask: A2EmissionMask?
    private var timer: DispatchWorkItem?
    private var closed = false, samplePending = false
    private var pendingTiming: A2PendingPreviewTiming?
    private var pendingSequence: Int?
    private var pendingTimingAdmissions = 0, pendingTimingRejections = 0
    private var pendingTimingRejectionLedger = A2PendingTimingRejectionLedger()
    private var boundaryDecisions: [[String: Any]] = []
    private var boundaryDecisionDrops = 0
    private var boundaryAssociations: [[String: Any]] = []
    private var atomicCommitDecisionOrdinal: Int?
    private var atomicCommitSucceeded = false
    private var lastBoundaryDecisionOrdinal: Int?
    private var atomicCommitDecisionDropped = false
    private var offered = 0, processed = 0, overloadDrops = 0, sourceDrops = 0
    private var invalidClock = 0, invalidPixels = 0, markerCount = 0, markerDrops = 0
    private var eventKinds = Set<String>()
    private var photoPTSObserved = false
    private var maximumQueueDelay = 0.0, maximumScanSeconds = 0.0
    private var finalStatus: [String: Any]?
    private let boundaryObserverID = UUID()
    private var boundaryFrames: [A2CompletedPreviewFrame] = []
    private var boundaryCadence = FlashFrameCadence()
    // Strong retention prevents ObjectIdentifier reuse while this grid lives.
    private var boundaryClock: CMClock?
    private var boundaryInvalidReason: String?
    private var boundaryHasFrozen = false

    // Call off main/camera queues; directory creation and begin() perform I/O.
    init(folder: URL, shutter: A2OpticalShutter, expectedTake: Bool,
         anchor: A2TakeAnchor, delay: A2APIDelay, emissionMask: A2EmissionMask? = nil,
         worker: DispatchQueue = DispatchQueue(label: "a2.preview-numeric", qos: .utility),
         exposureProfile: A2ExposureProfile? = nil, entrySource: A2CaptureEntry = .diagnostic,wbApplication:A2WBApplicationObservation? = nil,researchAdmission:A2ResearchEnvelope.Admission? = nil,ordinaryProfilePermit:A2OrdinaryProfilePermit? = nil) throws {
        let profile = exposureProfile ?? (entrySource == .ordinary ? .referenceFixed : .legacy(shutter: shutter))
        guard profile.shutter == shutter, profile.isAdmittedEnvelope,
              (profile.isLegacyEnvelope || entrySource == .ordinary),
              (profile.requiresWBApplicationObservation ? wbApplication?.matches(profile:profile) == true : wbApplication == nil),
              (profile.researchEnvelope
                ? (researchAdmission?.isStructurallyValid == true && researchAdmission?.request == profile.researchRequest &&
                    researchAdmission?.matchesWBApplication(wbApplication,profile:profile) == true &&
                    emissionMask == (researchAdmission?.mask == .off ? A2EmissionMask.off : A2EmissionMask.ab))
                : (researchAdmission == nil && (!profile.requiresISOExposureAssessment || emissionMask == nil))) else { throw CocoaError(.coderInvalidValue) }
        guard ordinaryProfilePermit.map({ entrySource == .ordinary && emissionMask == nil && researchAdmission == nil &&
            $0.runID.uuidString.lowercased() == folder.lastPathComponent.lowercased() &&
            $0.matches(runID:$0.runID,profile:profile,wb:wbApplication,expectedCount:$0.selectedIDs.count) }) ??
                (profile.isLegacyEnvelope || profile.researchEnvelope) else { throw CocoaError(.coderInvalidValue) }
        self.worker = worker
        self.expectedTake = expectedTake; self.emissionMask = emissionMask
        root = folder.appendingPathComponent("Preview", isDirectory: true)
        guard !FileManager.default.fileExists(atPath: root.path) else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        started = CaptureTiming.now; deadline = started + Self.maximumSeconds
        // Reserve 256 KiB for bounded per-run decisions/status/latest.
        probe = FlashOpticalProbe(root: root, maximumRecordingBytes: Self.maximumBytes - 262144)
        var configuration: [String: Any] = ["schema": profile.researchEnvelope ? "a2-passive-preview-v12-research-envelope" : profile.isLegacyEnvelope ? "a2-passive-preview-v9" : profile.requiresWBApplicationObservation ? "a2-passive-preview-v10-experimental-wb" : "a2-passive-preview-v11-experimental-iso", "startedHost": started,
            "deadlineHost": deadline, "frameBoundaryObserverID": boundaryObserverID.uuidString, "maximumBytes": Self.maximumBytes, "maximumRetainedSamples": 1,
            "maximumMarkers": 128, "requestedExposure": profile.shutter.exposureSeconds, "requestedISO": profile.iso,
            "requiredWBKelvin": entrySource == .ordinary ? profile.whiteBalanceKelvin as Any : NSNull(),
            "requiredWBTint": entrySource == .ordinary ? profile.whiteBalanceTint as Any : NSNull(),
            "requiredNominalAperture": entrySource == .ordinary ? profile.nominalAperture as Any : NSNull(),
            "requestedFlashPower": profile.flashPower, "wbSetByA2": false,
            "wbRequirementChecked": entrySource == .ordinary, "nominalApertureRequirementChecked": entrySource == .ordinary,
            "settingValueReadback": false, "rechargeVerified": false, "selectedFrameSettingsVerified": false,
            "expectedTake": expectedTake, "emissionComparisonMask": emissionMask?.rawValue as Any? ?? NSNull(), "takeAnchor": anchor.rawValue, "apiDelayMilliseconds": delay.rawValue,
            "pixelsSaved": false, "detectorArmed": false,
            "clockPolicy": "sample PTS converted through session synchronization clock; source callback and worker times recorded separately",
            "interpretation": "coarse preview sampling; missing light is not proof of no emission; no exposure or flash-time qualification"]
        if !profile.isLegacyEnvelope {configuration["profileStatus"]=profile.researchEnvelope ? "research_envelope_unqualified" : profile.requiresWBApplicationObservation ? "experimentalWB5600_unqualified" : "experimentalISO200_unqualified"}
        if let ordinaryProfilePermit {
            configuration["ordinaryProfilePermit"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(ordinaryProfilePermit))
            configuration["normalProfileBindingIsTimingQualification"]=false
        }
        if let researchAdmission {
            configuration["researchAdmission"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(researchAdmission))
            configuration["capabilityIsTimingQualification"]=false
            configuration["researchContractRevision"]=2
        }
        if let wbApplication {
            configuration["wbApplication"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(wbApplication))
        }
        try JSONSerialization.data(withJSONObject: configuration, options: [.sortedKeys])
            .write(to: root.appendingPathComponent("configuration.json"), options: .withoutOverwriting)
        _ = probe.begin()
        completed.enter()
        let work = DispatchWorkItem { [weak self] in self?.close(reason: "deadline") }
        timer = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.maximumSeconds, execute: work)
    }

    static func captureEventsComplete(expectedTake:Bool,emissionMask:A2EmissionMask?,eventKinds:Set<String>,photoPTSObserved:Bool) -> Bool {
        eventKinds.contains("apiInvocation") && photoPTSObserved &&
            eventKinds.contains(emissionMask != nil ? "emissionGroupCompleted" : expectedTake ? "takeWriteRequested" : "referenceTakeSuppressed")
    }

    // No scan, encoding, flush or wait on the video callback queue.
    func offer(_ sample: CMSampleBuffer, clock: CMClock?, callbackHost: Double) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        guard callbackHost.isFinite, callbackHost >= started, callbackHost < deadline, CaptureTiming.now < deadline else {
            lock.unlock(); close(reason: "deadline"); return
        }
        offered += 1
        guard !samplePending else { overloadDrops += 1; boundaryInvalidReason = boundaryInvalidReason ?? "overloadDrop"; lock.unlock(); return }
        // Capture only bounded numeric timing/geometry on the source callback.
        // Pixel scanning, encoding and I/O remain on the passive worker.
        let sequence = offered
        let metadataPTS = CaptureTiming.photoTime(CMSampleBufferGetPresentationTimeStamp(sample), clock: clock)
        let metadataPixel = CMSampleBufferGetImageBuffer(sample)
        if let pts = metadataPTS, pts.isFinite, let pixel = metadataPixel, let clock,
           CVPixelBufferGetPlaneCount(pixel) > 0,
           CVPixelBufferGetWidthOfPlane(pixel, 0) >= 64, CVPixelBufferGetHeightOfPlane(pixel, 0) >= 64 {
            pendingTiming = A2PendingPreviewTiming(observerID: boundaryObserverID, sequence: sequence,
                pts: pts, callbackHost: callbackHost, validatedHost: CaptureTiming.now,
                clockIdentity: String(describing: ObjectIdentifier(clock)),
                pixelFormat: CVPixelBufferGetPixelFormatType(pixel),
                width: CVPixelBufferGetWidthOfPlane(pixel, 0), height: CVPixelBufferGetHeightOfPlane(pixel, 0))
            if let previousClock = boundaryClock, !CFEqual(previousClock, clock) {
                boundaryInvalidReason = boundaryInvalidReason ?? "clockChanged"
            }
            if let previous = boundaryFrames.last,
               pts <= previous.pts || callbackHost <= previous.sourceCallbackHost ||
               CVPixelBufferGetPixelFormatType(pixel) != previous.pixelFormat ||
               CVPixelBufferGetWidthOfPlane(pixel, 0) != previous.width ||
               CVPixelBufferGetHeightOfPlane(pixel, 0) != previous.height {
                boundaryInvalidReason = boundaryInvalidReason ?? "nonmonotonicOrFormatChanged"
            }
        } else {
            pendingTiming = nil
            boundaryInvalidReason = boundaryInvalidReason ?? "timingMetadataUnavailable"
        }
        pendingSequence = sequence
        samplePending = true
        worker.async { [self, sample, clock] in
            lock.lock(); let allowed = !closed && CaptureTiming.now < deadline; lock.unlock()
            let scanStarted = CaptureTiming.now
            if allowed {
                let convertedPTS = CaptureTiming.photoTime(CMSampleBufferGetPresentationTimeStamp(sample), clock: clock)
                let validClock = convertedPTS != nil
                let pixel = CMSampleBufferGetImageBuffer(sample)
                let validPixels = pixel.map { CVPixelBufferGetPlaneCount($0) > 0 &&
                    CVPixelBufferGetWidthOfPlane($0, 0) >= 64 && CVPixelBufferGetHeightOfPlane($0, 0) >= 64 } ?? false
                let processedFrame = validClock && validPixels ? probe.observe(sample, clock: clock, sourceCallbackHost: callbackHost) : nil
                let completedHost = CaptureTiming.now
                lock.lock()
                if !validClock { invalidClock += 1 }
                if !validPixels { invalidPixels += 1 }
                if validClock && validPixels { processed += 1 }
                if !closed, boundaryInvalidReason == nil {
                    if let expectedPTS = convertedPTS, expectedPTS.isFinite, expectedPTS < started {
                        // A callback may contain the frame already in flight when
                        // observation began. It is never admitted to this grid.
                        if boundaryHasFrozen || !boundaryFrames.isEmpty { boundaryInvalidReason = "latePreBoundaryFrame" }
                    } else if let frame = processedFrame, let expectedPTS = convertedPTS, let pixel, let clock,
                       frame.pts == expectedPTS, frame.pts.isFinite, callbackHost.isFinite, completedHost.isFinite,
                       frame.pts >= started, frame.pts <= callbackHost, callbackHost <= completedHost, completedHost < deadline {
                        guard let witness = pendingTiming, pendingSequence == sequence,
                              witness.sequence == sequence, witness.observerID == boundaryObserverID,
                              witness.pts == expectedPTS, witness.callbackHost == callbackHost,
                              witness.clockIdentity == String(describing: ObjectIdentifier(clock)),
                              witness.pixelFormat == CVPixelBufferGetPixelFormatType(pixel),
                              witness.width == CVPixelBufferGetWidthOfPlane(pixel, 0),
                              witness.height == CVPixelBufferGetHeightOfPlane(pixel, 0) else {
                            boundaryInvalidReason = "sourceWorkerTimingMismatch"
                            workerOutcomeLocked(sequence, "sourceWorkerTimingMismatch")
                            retirePendingLocked(sequence); lock.unlock(); return
                        }
                        let item = A2CompletedPreviewFrame(pts: frame.pts, sourceCallbackHost: callbackHost,
                            completedHost: completedHost, pixelFormat: CVPixelBufferGetPixelFormatType(pixel),
                            width: CVPixelBufferGetWidthOfPlane(pixel, 0), height: CVPixelBufferGetHeightOfPlane(pixel, 0))
                        if let previous = boundaryFrames.last,
                           item.pts <= previous.pts || item.sourceCallbackHost <= previous.sourceCallbackHost ||
                           item.completedHost < previous.completedHost || item.pixelFormat != previous.pixelFormat ||
                           item.width != previous.width || item.height != previous.height {
                            boundaryInvalidReason = "nonmonotonicOrFormatChanged"
                        } else if let previousClock = boundaryClock, !CFEqual(previousClock, clock) {
                            boundaryInvalidReason = "clockChanged"
                        } else {
                            boundaryClock = clock; boundaryFrames.append(item)
                            if boundaryFrames.count > 6 { boundaryFrames.removeFirst() }
                            boundaryCadence.add(pts: item.pts, arrival: item.sourceCallbackHost)
                            if boundaryFrames.count == 6,
                               boundaryCadence.stablePeriod(after: started, now: completedHost) == nil {
                                boundaryInvalidReason = "cadenceInvalid"
                            }
                        }
                    } else { boundaryInvalidReason = "processingOrClockInvalid" }
                }
                maximumQueueDelay = max(maximumQueueDelay, scanStarted - callbackHost)
                maximumScanSeconds = max(maximumScanSeconds, completedHost - scanStarted)
                workerOutcomeLocked(sequence, closed ? "processedAfterCloseNoAdmission" :
                    (validClock && validPixels && processedFrame != nil && boundaryInvalidReason == nil
                        ? "numericProcessingSucceeded" : "numericProcessingOrTimingFailed"))
                // Publish completion and retire this pending witness atomically.
                // No observer may see this frame as both completed and pending.
                retirePendingLocked(sequence)
                lock.unlock()
            } else {
                lock.lock()
                workerOutcomeLocked(sequence, closed ? "notProcessedClosed" : "notProcessedDeadline")
                retirePendingLocked(sequence); lock.unlock()
            }
        }
        lock.unlock()
    }
    private func workerOutcomeLocked(_ sequence: Int, _ outcome: String) {
        for i in boundaryDecisions.indices where boundaryDecisions[i]["pendingSequence"] as? Int == sequence {
            boundaryDecisions[i]["workerOutcome"] = outcome
        }
    }
    @discardableResult private func rememberBoundaryDecisionLocked(path: String, snapshot: A2FrameBoundarySnapshot,
                                               query: Double, checked: Double, sequence: Int? = nil) -> Int? {
        guard boundaryDecisions.count < 128 else {
            boundaryDecisionDrops += 1; lastBoundaryDecisionOrdinal = nil; return nil
        }
        var value: [String: Any] = ["ordinal": boundaryDecisions.count + 1, "path": path,
            "queryHost": query, "checkedHost": checked, "observerID": boundaryObserverID.uuidString,
            "referencePTS": snapshot.referencePTS, "workerOutcome": "notApplicableCompletedCohort"]
        if let sequence { value["pendingSequence"] = sequence; value["workerOutcome"] = "pending" }
        boundaryDecisions.append(value)
        lastBoundaryDecisionOrdinal = boundaryDecisions.count
        return lastBoundaryDecisionOrdinal
    }
    private func retirePendingLocked(_ sequence: Int) {
        if pendingSequence == sequence {
            pendingTiming = nil; pendingSequence = nil; samplePending = false
        } else { boundaryInvalidReason = boundaryInvalidReason ?? "pendingSequenceChanged" }
    }

    func dropped(at host: Double) {
        lock.lock(); if !closed { sourceDrops += 1; boundaryInvalidReason = boundaryInvalidReason ?? "sourceDrop" }; lock.unlock()
        record("sourceFrameDropped", host: host, values: [:], flags: [:])
    }
    func record(_ kind: String, host: Double, values: [String: Double], flags: [String: Bool]) {
        guard host.isFinite else { return }
        lock.lock()
        guard !closed else { lock.unlock(); return }
        guard host < deadline, CaptureTiming.now < deadline else { lock.unlock(); close(reason: "deadline"); return }
        guard markerCount < 128 else { markerDrops += 1; lock.unlock(); return }
        markerCount += 1
        eventKinds.insert(kind)
        if ["takeWriteRequested", "emissionGroupCompleted", "apiCommitted"].contains(kind),
           boundaryAssociations.count < 16 {
            let ordinal = kind == "apiCommitted" ? atomicCommitDecisionOrdinal : lastBoundaryDecisionOrdinal
            boundaryAssociations.append(["event": kind, "eventHost": host,
                "decisionOrdinal": ordinal as Any? ?? NSNull(),
                "decisionDroppedOrUnavailable": ordinal == nil,
                "association": kind == "apiCommitted" ? "atomicCommitDecision" : "latestPrecedingCurrentnessObservation",
                "meaning": "run-scoped admission observation; not physical flash/optical proof"])
        }
        if kind == "photoProcessingFinished", flags["success"] == true,
           flags["photoPTSHostAvailable"] == true, values["photoPTSHost"]?.isFinite == true {
            photoPTSObserved = true
        }
        worker.async { [probe] in
            probe.configuration(["event": "a2_" + kind, "eventHost": host,
                "values": values.filter { $0.value.isFinite }, "flags": flags])
        }
        lock.unlock()
    }
    // Detaches admissions immediately; accepted work and final disk flush drain
    // on worker. No lock is held across probe code or a framework callback.
    func close(reason: String) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true; timer?.cancel(); timer = nil
        let stopped = CaptureTiming.now
        let allowedReasons = ["completed", "failure", "cancelled", "cameraStopped", "epochInvalidated", "deadline"]
        let label = allowedReasons.contains(reason) ? reason : "cancelled"
        worker.async { [self] in
            probe.configuration(["event": "a2_observation_closed", "eventHost": stopped])
            let recordingHealthy = probe.end()
            lock.lock()
            var status: [String: Any] = ["startedHost": started, "closedHost": stopped, "deadlineHost": deadline,
                "closeReason": label, "offered": offered, "processed": processed,
                "overloadDrops": overloadDrops, "sourceDrops": sourceDrops, "invalidClock": invalidClock,
                "invalidPixels": invalidPixels, "markerCount": markerCount, "markerDrops": markerDrops,
                "maximumQueueDelaySeconds": maximumQueueDelay, "maximumScanSeconds": maximumScanSeconds,
                "maximumRetainedSamples": 1, "recordingHealthy": recordingHealthy,
                "photoPTSObserved": photoPTSObserved,
                "captureEventsComplete": Self.captureEventsComplete(expectedTake:expectedTake,emissionMask:emissionMask,
                    eventKinds:eventKinds,photoPTSObserved:photoPTSObserved),
                "pixelsSaved": false, "synchronizationQualified": false,
                "frameBoundaryObserverID": boundaryObserverID.uuidString,
                "frameBoundaryInvalidReason": boundaryInvalidReason as Any? ?? NSNull(),
                "frameBoundaryCompletedSamples": boundaryFrames.count,
                "frameBoundaryAdmissionPolicy": "completedSixPlusPendingTiming-v1",
                "pendingTimingAdmissions": pendingTimingAdmissions,
                "pendingTimingRejections": pendingTimingRejections,
                "pendingTimingRejectionDiagnostics": pendingTimingRejectionLedger.entries,
                "pendingTimingRejectionDiagnosticsDropped": pendingTimingRejectionLedger.dropped,
                "pendingTimingRejectionDiagnosticsComplete": pendingTimingRejectionLedger.complete,
                "pendingTimingRejectionDiagnosticsLimit": A2PendingTimingRejectionLedger.maximumEntries,
                "pendingTimingRejectionOverflowMeaning": "Dropped rejection details are unknown; never infer a reason from earlier decisions",
                "pendingTimingProvesPixelProcessing": false,
                "runID": root.deletingLastPathComponent().lastPathComponent,
                "boundaryDecisions": boundaryDecisions,
                "boundaryDecisionDrops": boundaryDecisionDrops,
                "boundaryAssociations": boundaryAssociations,
                "atomicCommitDecisionOrdinal": atomicCommitDecisionOrdinal as Any? ?? NSNull(),
                "atomicCommitDecisionDropped": atomicCommitDecisionDropped]
            lock.unlock()
            do {
                let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])
                let bytes = try files.reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
                status["bytesBeforeStatus"] = bytes
                status["storageVerified"] = recordingHealthy && bytes <= Self.maximumBytes - 131072
                let data = try JSONSerialization.data(withJSONObject: status, options: [.sortedKeys])
                guard data.count <= 131072, bytes + data.count <= Self.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
                try data.write(to: root.appendingPathComponent("status.json"), options: .withoutOverwriting)
            } catch { status["storageVerified"] = false; status["statusWriteFailed"] = true }
            lock.lock(); finalStatus = status; lock.unlock(); completed.leave()
        }
        lock.unlock()
    }
    // Snapshot under the observer lock only after the actual probe has returned
    // successful numeric processing. No brightness or post-Take frame is used.
    func frameBoundarySnapshot(at host: Double) -> A2FrameBoundarySnapshot? {
        lock.lock(); defer { lock.unlock() }
        let snapshot = boundarySnapshotLocked(at: host)
        if snapshot != nil { boundaryHasFrozen = true }
        return snapshot
    }
    func frameBoundaryAttempt(at host: Double) -> A2FrameBoundaryAttempt {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return .terminal("observerClosed") }
        if let reason = boundaryInvalidReason { return .terminal(reason) }
        let checked=CaptureTiming.now
        guard host.isFinite, host >= started, checked.isFinite, checked >= host, checked < deadline else { return .terminal("observerDeadline") }
        // Only an otherwise valid completed cohort may wait for the retained
        // sample. Known invalid/stale/incomplete cohorts never enter that wait.
        guard let snapshot = boundaryCandidateLocked(at: checked) else { return .terminal("cohortUnavailable") }
        guard !samplePending else { return .pending(boundaryObserverID) }
        boundaryHasFrozen = true
        return .ready(snapshot)
    }
    private func boundarySnapshotLocked(at host: Double) -> A2FrameBoundarySnapshot? {
        guard !samplePending else { return nil }
        return boundaryCandidateLocked(at: host)
    }
    private func boundaryCandidateLocked(at host: Double) -> A2FrameBoundarySnapshot? {
        guard !closed, boundaryInvalidReason == nil, host < deadline,
              let period = boundaryCadence.stablePeriod(after: started, now: host), let clock = boundaryClock else { return nil }
        let snapshot = A2FrameBoundarySnapshot(observerID: boundaryObserverID, sampledHost: host,
            startedHost: started, clockIdentity: String(describing: ObjectIdentifier(clock)), period: period, frames: boundaryFrames)
        return snapshot.validForFreeze(at: host) ? snapshot : nil
    }
    private func boundaryCurrentLocked(_ snapshot: A2FrameBoundarySnapshot, at host: Double) -> Bool {
        lastBoundaryDecisionOrdinal = nil
        // Initial freeze still requires six numerically completed frames and
        // no pending sample. After freeze, worker occupancy alone says nothing
        // about timing. Validate the one offered sample against the SAME grid.
        guard boundaryHasFrozen, snapshot.observerID == boundaryObserverID,
              let current = boundaryCandidateLocked(at: host),
              current.referencePTS >= snapshot.referencePTS, current.startedHost == snapshot.startedHost,
              current.clockIdentity == snapshot.clockIdentity,
              current.frames.first?.pixelFormat == snapshot.frames.first?.pixelFormat,
              current.frames.first?.width == snapshot.frames.first?.width,
              current.frames.first?.height == snapshot.frames.first?.height,
              abs(current.period-snapshot.period) <= max(0.001,snapshot.period*0.05) else { return false }
        guard current.frames.allSatisfy({ frame in
            let cycles = (frame.pts-snapshot.referencePTS)/snapshot.period
            return abs(cycles-cycles.rounded())*snapshot.period <= max(0.001,snapshot.period*0.05)
        }) else { return false }
        if samplePending {
            let actualCheckedHost = CaptureTiming.now
            guard current.validForFreeze(at: actualCheckedHost),
                  let pendingTiming, let completed = current.frames.last,
                  pendingTiming.current(for: snapshot, after: completed,
                    observerID: boundaryObserverID, sequence: pendingSequence ?? -1,
                    queryHost: host, checkedHost: actualCheckedHost, deadline: deadline) else {
                pendingTimingRejections += 1
                pendingTimingRejectionLedger.append(ordinal: pendingTimingRejections, observerID: boundaryObserverID,
                    frozen: snapshot, current: current, pending: pendingTiming, expectedSequence: pendingSequence,
                    queryHost: host, checkedHost: actualCheckedHost, deadline: deadline)
                return false
            }
            pendingTimingAdmissions += 1
            rememberBoundaryDecisionLocked(path: "pendingTiming", snapshot: snapshot,
                query: host, checked: actualCheckedHost, sequence: pendingTiming.sequence)
        } else {
            rememberBoundaryDecisionLocked(path: "completedCohort", snapshot: snapshot,
                query: host, checked: CaptureTiming.now)
        }
        return true
    }
    func frameBoundaryCurrent(_ snapshot: A2FrameBoundarySnapshot, at host: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }; return boundaryCurrentLocked(snapshot, at: host)
    }
    func withCurrentFrameBoundary(_ snapshot: A2FrameBoundarySnapshot, at host: Double, commit: () -> Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let currentHost = CaptureTiming.now
        guard !atomicCommitSucceeded, currentHost >= host,
              boundaryCurrentLocked(snapshot, at: currentHost) else { return false }
        // The sole production closure changes state and enqueues a receipt.
        // It must never re-enter the observer, do synchronous I/O or call AVFoundation.
        let ordinal = lastBoundaryDecisionOrdinal
        let committed = commit()
        if committed {
            atomicCommitDecisionOrdinal = ordinal; atomicCommitDecisionDropped = ordinal == nil
            atomicCommitSucceeded = true
        }
        return committed
    }
    // Only called from a detached utility task after close().
    func finishStatus() -> [String: Any] {
        completed.wait()
        lock.lock(); defer { lock.unlock() }; return finalStatus ?? ["storageVerified": false]
    }
}

final class A2PreviewObservationSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var current: A2PreviewObservation?
    func install(_ observer: A2PreviewObservation) -> Bool {
        lock.lock(); defer { lock.unlock() }; guard current == nil else { return false }; current = observer; return true
    }
    func offer(_ sample: CMSampleBuffer, clock: CMClock?, callbackHost: Double) {
        lock.lock(); let observer = current; lock.unlock()
        observer?.offer(sample, clock: clock, callbackHost: callbackHost)
    }
    func dropped(at host: Double) { lock.lock(); let observer = current; lock.unlock(); observer?.dropped(at: host) }
    func close(reason: String) { lock.lock(); let observer = current; current = nil; lock.unlock(); observer?.close(reason: reason) }
}
