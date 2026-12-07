import Foundation
import CryptoKit

// Passive adapter used by the real capture path. All hashing/statistics/logging
// run on a utility queue, after capturePhoto. No result is returned to capture,
// flash, settings, admission, the qualified registry or a scheduling decision.
final class TimingTrustDiagnostics: @unchecked Sendable {
    static let shared = TimingTrustDiagnostics(journal: .shared)
    enum Status: String { case available, insufficient, invalidated }
    struct Ticket: Equatable, Sendable {
        let revision: UInt64
        let epoch: QualifiedEpoch
        let recovery: UUID
    }
    struct CaptureInput: Sendable {
        let ticket: Ticket
        let operationEpoch: QualifiedEpoch
        let flash: QualifiedFlashState?
        let flashEnabled: Bool
    }
    private struct Shot {
        var planned = false
        var input: CaptureInput?
        var readback: QualifiedReadback?
        var context: TimingStudyContext?
        var fingerprint: String?
        var readbackState: [Bool]?
        var api: Double?
        var pts: Double?
        var save: Double?
        var apiCount = 0
        var aborted = false
    }
    private let lock = NSLock()
    private let work = DispatchQueue(label: "camera.timing-trust-diagnostics", qos: .utility)
    private let journal: CaptureAttemptJournal
    private let registry: QualifiedTimingRegistry
    private let clock: () -> Double
    private let launch: UUID
    // A launch-scoped host-clock namespace, not a claim to know the OS boot ID.
    private let hostNamespace = UUID()
    private let appBuild: String
    private let maxShots: Int
    private var revision: UInt64 = 0
    private var epoch = QualifiedEpoch()
    private var recovery = UUID()
    private var enqueued = 0
    private var diagnosticDrops = 0
    // Utility queue only below this line.
    private var shots: [UUID: Shot] = [:]
    private var order: [UUID] = []
    private var lastContext: TimingStudyContext?
    private var lastReadbackState: [Bool]?
    private var evictions = 0

    init(journal: CaptureAttemptJournal, registry: QualifiedTimingRegistry = .product,
         maxShots: Int = 256, clock: @escaping () -> Double = { CaptureTiming.now },
         appBuild: String = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown") + "+" +
             (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown")) {
        self.journal = journal; self.registry = registry; self.maxShots = max(1, maxShots)
        self.clock = clock; self.appBuild = appBuild
        launch = journal.healthSnapshot().sessionID
        journal.observePersistedEvents { [weak self] event in self?.consume(event) }
    }
    func ticket() -> Ticket {
        lock.lock(); defer { lock.unlock() }
        return .init(revision: revision, epoch: epoch, recovery: recovery)
    }
    private func enqueue(_ body: @escaping () -> Void) {
        lock.lock()
        enqueueLocked(body)
        lock.unlock()
    }
    private func enqueueLocked(_ body: @escaping () -> Void) {
        guard enqueued < 512 else { diagnosticDrops += 1; return }
        enqueued += 1
        work.async {
            body()
            self.lock.lock(); self.enqueued -= 1; self.lock.unlock()
        }
    }
    // Called after the existing runtime invalidation. A new token is published
    // immediately so late camera-queue snapshots cannot revive an old context.
    func invalidate(reason: String) {
        lock.lock()
        revision &+= 1; epoch = epoch.next(sessionChanged: true, deviceChanged: true); recovery = UUID()
        let invalidatedScope = Ticket(revision: revision, epoch: epoch, recovery: recovery)
        enqueueLocked { [self] in
            lastContext = nil
            lastReadbackState = nil
            emit(.invalidated, attempt: nil, reason: reason, fingerprint: nil, scope: invalidatedScope)
        }
        lock.unlock()
    }
    func observe(attempt: UUID, input: CaptureInput, readback: QualifiedReadback?) {
        enqueue { [self] in
            var shot = get(attempt)
            shot.input = input; shot.readback = readback
            guard input.ticket == ticket(), let readback,
                  readback.epoch == input.operationEpoch else {
                shots[attempt] = shot
                emit(input.ticket == ticket() ? .insufficient : .invalidated, attempt: attempt,
                     reason: readback == nil ? "readbackUnavailable" : "staleCaptureTicket", fingerprint: nil)
                return
            }
            var acceptedInput = input
            let readbackState = [readback.running, readback.interrupted, readback.zoomRamping,
                readback.customExposure, readback.lockedWhiteBalance, readback.adjustingExposure,
                readback.adjustingWhiteBalance, readback.nominalThermal, readback.nominalPressure,
                readback.readyForCapture, readback.admitted]
            var context = TimingStudyContext(camera: readback.key, epoch: input.ticket.epoch,
                hostClockEpoch: hostNamespace, launch: launch,
                connection: input.flash?.connection ?? launch, recoveryGeneration: input.ticket.recovery,
                appBuild: appBuild)
            if let previous = lastContext, previous != context || lastReadbackState != readbackState {
                // Also catches a physical lens/format change not signalled by
                // UI ownership. Do not mix its samples into a preceding key.
                emit(.invalidated, attempt: attempt,
                     reason: previous != context ? "actualCaptureConditionChanged" : "actualReadbackStateChanged", fingerprint: shot.fingerprint)
                lock.lock()
                guard input.ticket == Ticket(revision: revision, epoch: epoch, recovery: recovery) else {
                    lock.unlock()
                    shots[attempt] = shot
                    emit(.invalidated, attempt: attempt, reason: "conditionChangedDuringInvalidation",
                         fingerprint: nil, scope: input.ticket)
                    return
                }
                revision &+= 1; epoch = epoch.next(); recovery = UUID()
                let next = Ticket(revision: revision, epoch: epoch, recovery: recovery)
                lock.unlock()
                acceptedInput = .init(ticket: next, operationEpoch: input.operationEpoch,
                                      flash: input.flash, flashEnabled: input.flashEnabled)
                context = .init(camera: readback.key, epoch: next.epoch, hostClockEpoch: hostNamespace,
                    launch: launch, connection: input.flash?.connection ?? launch,
                    recoveryGeneration: next.recovery, appBuild: appBuild)
            }
            lastContext = context; lastReadbackState = readbackState
            shot.context = context; shot.input = acceptedInput; shot.readbackState = readbackState
            if let data = try? Self.encoder.encode(readback.key) {
                shot.fingerprint = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            }
            shots[attempt] = shot
            evaluate(attempt)
        }
    }
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return encoder
    }
    private func get(_ attempt: UUID) -> Shot {
        if let value = shots[attempt] { return value }
        order.append(attempt)
        if order.count > maxShots {
            shots.removeValue(forKey: order.removeFirst()); evictions += 1
        }
        return Shot()
    }
    private func consume(_ event: CaptureAttemptJournal.Event) {
        let relevant: Set<CaptureAttemptJournal.Stage> = [.planned, .apiInvocation, .photoTimestamp,
            .photosSaved, .photosSaveFailed, .abortedBeforeCapture, .admissionRejected, .saveWithheld,
            .finishRequested, .finishApplied, .generationRetired, .cancellationRequested]
        guard relevant.contains(event.stage) else { return } // no diagnostic feedback loop
        enqueue { [self] in
            guard let attempt = event.attemptID else {
                if [.planned, .apiInvocation, .photoTimestamp, .photosSaved, .photosSaveFailed].contains(event.stage) {
                    emit(.insufficient, attempt: nil, reason: "unboundAttemptEvidence", fingerprint: nil)
                }
                return
            }
            var shot = get(attempt)
            switch event.stage {
            case .planned: shot.planned = true
            case .apiInvocation:
                shot.apiCount += 1
                if shot.api == nil { shot.api = event.host }
            case .photoTimestamp: if shot.pts == nil { shot.pts = event.host }
            case .photosSaved: if shot.save == nil { shot.save = event.host }
            case .abortedBeforeCapture, .admissionRejected: shot.aborted = true
            default: break
            }
            shots[attempt] = shot
            // An attempt with no capture readback remains visibly insufficient;
            // later Photos completion never invents its missing condition.
            if event.stage == .planned && shot.context == nil {
                emit(.insufficient, attempt: attempt, reason: "plannedAwaitingActualReadback", fingerprint: nil)
                return
            }
            evaluate(attempt)
        }
    }
    private func evaluate(_ attempt: UUID) {
        guard let shot = shots[attempt] else { return }
        guard let input = shot.input, input.ticket == ticket(),
              let readback = shot.readback, let context = shot.context, context == lastContext else {
            emit(shot.input != nil ? .invalidated : .insufficient, attempt: attempt,
                 reason: shot.aborted ? "preCaptureAbortNoReadback" : "captureContextUnavailableOrStale",
                 fingerprint: shot.fingerprint, scope: shot.input?.ticket)
            return
        }
        // Receiver scheduling remains UNKNOWN. The existing BLE command names
        // are never used to fabricate protocol/clock attestations.
        let transport = FlashTransportAttestation(peripheral: readback.key.exact.flashPeripheralID,
            model: "", firmware: input.flash?.firmwareRevision ?? "", connection: context.connection,
            scheduling: .unknown, protocolEvidenceSHA256: nil, rejectsLateCommands: false, deduplicatesShotIDs: false)
        let receiver = ReceiverSchedulingGate.assess(transport: transport, mapping: nil,
            expectedPeripheral: readback.key.exact.flashPeripheralID, expectedModel: "",
            expectedFirmware: input.flash?.firmwareRevision ?? "", currentConnection: context.connection,
            currentHostClock: hostNamespace, currentRecoveryGeneration: context.recoveryGeneration,
            nowHost: clock(), maximumAttestedUncertainty: .nan) // no measured clock budget supplied
        let health = journal.healthSnapshot()
        lock.lock(); let drops = diagnosticDrops; lock.unlock()
        let traceHealthy = health.dropped == 0 && !health.disabled && health.generationBindingsEvicted == 0 && drops == 0 && evictions == 0
        let matched = registry.matching(readback.key)
        let now = clock()
        let stable = readback.admitted && readback.key.isComplete && readback.host.isFinite &&
            now.isFinite && readback.host <= now && shot.api.map { readback.host >= $0 } == true
        let available = matched != nil && stable && traceHealthy && shot.apiCount == 1 && shot.planned
        let sameContext = shots.values.filter { $0.context == context && $0.input?.ticket == input.ticket && $0.readbackState == shot.readbackState }
        let photo = TimingStudyDistribution.describe(sameContext.compactMap { s in
            guard s.apiCount == 1, let a = s.api, let p = s.pts else { return nil }; return p-a
        })
        let save = TimingStudyDistribution.describe(sameContext.compactMap { s in
            guard s.apiCount == 1, let a = s.api, let p = s.save, p >= a else { return nil }; return p-a
        })
        var values = ["retainedAttempts": Double(sameContext.count), "photoPTSSamples": Double(photo?.count ?? 0),
                      "readbackHost": readback.host,
                      "photosSaveSamples": Double(save?.count ?? 0)]
        if let api = shot.api { values["postAPIReadbackDelayMs"] = (readback.host-api)*1000 }
        if let photo { values["requestToPhotoMedianMs"] = photo.median*1000; values["requestToPhotoP95Ms"] = photo.p95*1000 }
        if let save { values["requestToSaveMedianMs"] = save.median*1000 }
        let reason = !traceHealthy ? "diagnosticTraceIncomplete" : shot.apiCount > 1 ? "duplicateCaptureInvocation" :
            !stable ? "postAPIReadbackUnstable" : matched == nil ? "noQualifiedProfileForActualCondition" : "existingQualifiedEvidenceMatched"
        emit(available ? .available : .insufficient, attempt: attempt, reason: reason,
             fingerprint: shot.fingerprint, values: values,
             flags: ["qualifiedEvidenceMatches": matched != nil, "receiverSchedulingEligible": receiver.structurallyEligibleForSeparateQualification,
                     "cameraStudyQualified": false, "traceHealthy": traceHealthy,
                     "flashEnabled": input.flashEnabled,
                     "nominalPressure": readback.nominalPressure, "nominalThermal": readback.nominalThermal,
                     "readbackReady": readback.readyForCapture,
                     "plannedAttemptObserved": shot.planned, "readbackValidated": stable], scope: input.ticket)
    }
    private func emit(_ status: Status, attempt: UUID?, reason: String, fingerprint: String?,
                      values: [String: Double] = [:], flags: [String: Bool] = [:], scope: Ticket? = nil) {
        lock.lock(); defer { lock.unlock() }
        let current = Ticket(revision: revision, epoch: epoch, recovery: recovery)
        let recordedScope = scope ?? current
        let recordedStatus: Status = recordedScope == current ? status : .invalidated
        var labels = ["source": "passiveTimingTrust", "evidenceStatus": status.rawValue,
                      "reason": reason, "readbackPhase": "deferredPostAPI",
                      "evidenceScope": "existingQualifiedOpticalProfileMatchOnly",
                      "studyLimit": "noPreregisteredPlanOrApprovedStudyPolicy"]
        labels["evidenceStatus"] = recordedStatus.rawValue
        labels["diagnosticRevision"] = String(recordedScope.revision)
        labels["diagnosticScope"] = recordedScope.epoch.configuration.uuidString
        if let fingerprint { labels["conditionFingerprint"] = fingerprint }
        journal.record(.timingEvidence, attempt: attempt, values: values, flags: flags, labels: labels)
    }
    func flushForTesting() {
        journal.flushForTesting(); work.sync {}; journal.flushForTesting()
    }
}
