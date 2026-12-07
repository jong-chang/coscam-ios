import Foundation
import CoreBluetooth
import UIKit

// One additional, explicitly selected A2. This object never touches the primary
// ExternalFlash, user defaults, GDBH authentication, camera, or photo storage.
// All mutation/write requests are main-queue confined; callback host timestamps
// are sampled on this peer's serial Bluetooth queue before the main-queue hop.
final class A2DualPeer: NSObject {
    enum Phase: String { case idle, connecting, subscribing, clock, preparing, ready, stopped }
    struct Readiness {
        // Semantic outcome, independent of optional diagnostic recording.
        // Only the actual projection branch may construct .projection.
        enum Failure { case none, terminal, projection(A2ClockProjection.Status) }
        let ready: Bool
        let reason: String
        let generation: UUID
        let deadlineHost: Double
        let capacity: Bool
        let projection: [String: Double]
        let failure: Failure
        init(ready: Bool, reason: String, generation: UUID, deadlineHost: Double,
             capacity: Bool, projection: [String: Double], failure: Failure = .terminal) {
            self.ready = ready; self.reason = reason; self.generation = generation
            self.deadlineHost = deadlineHost; self.capacity = capacity
            self.projection = projection; self.failure = failure
        }
    }
    struct TakePreparation {
        fileprivate let runID: UUID
        fileprivate let ordinaryPermit: A2OrdinarySession.RolePermit?
        let generation: UUID
        let targetHost: Double
        let evaluatedHost: Double
    }
    struct TakeReceipt {
        let sent: Bool
        let reason: String
        let payload: Data?
        let requestedHost: Double?
        let returnedHost: Double?
        let targetHost: Double
        let generation: UUID
    }

    let deviceID: UUID
    let name: String
    let runID: UUID
    let ordinarySessionID: UUID?
    private let ordinaryWriteAuthority: A2OrdinaryWriteAuthority?
    private let ordinaryWriteAuthorityRequired: Bool
    private func prepareOrdinaryWrite(_ command:A2OrdinaryWriteAuthority.Command,at host:Double) -> A2OrdinaryWriteAuthority.Preparation {
        guard ordinaryWriteAuthorityRequired else {return .unscoped}
        guard let authority=ordinaryWriteAuthority else {return .rejected}
        return authority.generated(role:.secondary,generation:generation,command:command,
            at:CaptureTiming.now,payloadGeneratedHost:host)
    }
    private func discardOrdinaryWrite(_ prepared:A2OrdinaryWriteAuthority.Preparation?) {
        ordinaryWriteAuthority?.discard(prepared,at:CaptureTiming.now)
    }
    private func requestOrdinaryWrite(_ prepared:A2OrdinaryWriteAuthority.Preparation,at host:Double,willRequest:()->Bool = {true},sink:()->Void) -> Bool {
        if case .unscoped=prepared {guard !ordinaryWriteAuthorityRequired,willRequest() else {return false};sink();return true}
        guard let authority=ordinaryWriteAuthority else {return false}
        return authority.request(prepared,at:CaptureTiming.now,returnedAt:{CaptureTiming.now},willRequest:willRequest,sink:sink)
    }
    private struct OrdinaryShotState {
        let permit: A2OrdinarySession.RolePermit
        var attempted = false
        var tag: UInt32?
        var requestedHost: Double?
        var returnedHost: Double?
        var projection: A2TakeProjectionObservation?
        var matchedFFE1 = 0
    }
    private struct RetiredOrdinaryShot {
        var shot: OrdinaryShotState
        let transport: A2OfficialTransportSession.OrdinaryShotSnapshot
    }
    private var ordinaryShot: OrdinaryShotState?
    private var retiredOrdinaryShots: [RetiredOrdinaryShot] = [] // At most two.
    private var ordinaryUnassignedFFE1 = 0
    var activeOrdinaryPermit: A2OrdinarySession.RolePermit? { isActive && transport.active ? ordinaryShot?.permit : nil }
    var currentRunID: UUID? { ordinarySessionID == nil ? runID : activeOrdinaryPermit?.runID }
    private var observationRunID: UUID { currentRunID ?? runID }
    private var currentTakeAttempted: Bool {
        ordinarySessionID == nil ? takeAttempted : ordinaryShot?.attempted ?? true
    }
    var ordinaryShotSnapshot: A2OfficialTransportSession.OrdinaryShotSnapshot? {
        guard let shot = ordinaryShot, let state = transport.ordinaryShotSnapshot, state.permit == shot.permit else { return nil }
        return .init(permit: state.permit, attempted: state.attempted || shot.attempted,
            generatedPermits: state.generatedPermits, actualRequests: state.actualRequests,
            cumulativePermits: state.cumulativePermits, cumulativeRequests: state.cumulativeRequests,
            generatedHost: state.generatedHost, requestedHost: state.requestedHost)
    }
    // Read-only admission for an UNSENT preparation recovery, never a Take
    // permit. Keep target selection and every final writer guard unchanged.
    func ordinaryUnsentPreparationCurrent(_ permit: A2OrdinarySession.RolePermit, at host: Double) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard isActive, ordinarySessionID == permit.sessionID, emissionPermit == nil,
              permit.role == .secondary, permit.runID == currentRunID,
              permit.peer.deviceID == deviceID, permit.peer.generation == generation,
              activeOrdinaryPermit == permit, transport.activeOrdinaryPermit == permit,
              transport.generation == generation, transport.phase == .responding,
              let state=ordinaryShotSnapshot, state.permit == permit, !state.attempted,
              state.generatedPermits == 0, state.actualRequests == 0,
              state.generatedHost == nil, state.requestedHost == nil,
              state.cumulativePermits == permit.baselinePermits,
              state.cumulativeRequests == permit.baselineRequests,
              actualTakeWrites == permit.baselineRequests,
              transport.ordinaryTakeRequestCount == actualTakeWrites,
              host.isFinite, host >= permit.issuedHost, host < permit.deadlineHost-1, host < deadlineHost-1,
              UIApplication.shared.applicationState == .active, wireReady,
              let radio, radio.identifier == deviceID, radio.state == .connected,
              radio.canSendWriteWithoutResponse, radio.maximumWriteValueLength(for: .withoutResponse) >= 15,
              lowPower.ready(connection: generation),
              transport.statistics.syncWrites + transport.statistics.timeWrites + transport.statistics.takeWrites < transport.maximumWriteBudget else { return false }
        return true
    }
    var cumulativeTakePermitCount: Int { transport.statistics.takeWrites }
    var cumulativeTakeRequestCount: Int { actualTakeWrites }
    @discardableResult func beginOrdinaryShot(_ permit: A2OrdinarySession.RolePermit, at host: Double) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard ordinarySessionID == permit.sessionID, emissionPermit == nil, ordinaryDualExactTagConsensus,
              permit.role == .secondary, permit.peer.deviceID == deviceID, permit.peer.generation == generation,
              ordinaryShot == nil, ordinaryHistoryAdmits(permit),
              actualTakeWrites == transport.ordinaryTakeRequestCount,
              permit.baselineRequests == actualTakeWrites, readinessForPreparation(at: host).ready,
              permit.deadlineHost <= deadlineHost, transport.beginOrdinaryShot(permit, at: host) else { return false }
        ordinaryShot = .init(permit: permit)
        return true
    }
    @discardableResult func finishOrdinaryShot(_ permit: A2OrdinarySession.RolePermit, success: Bool) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard ordinaryShot?.permit == permit else { return false }
        guard success, let shot = ordinaryShot, let state = ordinaryShotSnapshot,
              state.generatedPermits == 1, state.actualRequests == 1,
              actualTakeWrites == transport.ordinaryTakeRequestCount,
              shot.requestedHost != nil, shot.returnedHost != nil, retiredOrdinaryShots.count < maximumRetainedOrdinary,
              transport.finishOrdinaryShot(permit, success: true) else {
            stop(reason: "ordinaryShotFailed"); return false
        }
        retiredOrdinaryShots.append(.init(shot: shot, transport: state))
        ordinaryShot = nil; onFFE1 = nil
        return true
    }
    var takeProjectionObservation: A2TakeProjectionObservation? {
        ordinarySessionID == nil ? diagnosticTakeProjectionObservation : ordinaryShot?.projection
    }
    let generation = UUID()
    private(set) var phase: Phase = .idle
    private(set) var deadlineHost: Double = 0
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    private var continuousScope:A2ContinuousResearchScope?
    private var continuousClosingWitness:A2ClosingPairWitness?
    func prepareContinuousClosingWitness(_ witness:A2ClosingPairWitness) {
        dispatchPrecondition(condition:.onQueue(.main));continuousClosingWitness=witness
        if let central,let radio {_=witness.track(role:.secondary,device:deviceID,generation:generation,central:central,peripheral:radio)}
        else {witness.recordNoConnectionStarted(role:.secondary,device:deviceID,generation:generation,
            connectRequestCount:ordinaryWriteAuthority?.continuousConnectionRequestCount(.secondary) ?? 1,
            knownDidConnect:connectedHost != nil || ordinaryWriteAuthority?.continuousRoleDidConnect(.secondary) == true)}
    }
    func configureContinuousScope(_ scope:A2ContinuousResearchScope)->Bool {
        guard phase == .idle,continuousScope == nil || continuousScope == scope else {return false}
        continuousScope=scope;return true
    }
    var continuousNumericSnapshot:A2OfficialTransportSession.NumericAdoptionSnapshot? {transport.numericAdoptionSnapshot}
    var continuousSettingsAcknowledged:Bool {lowPower.ready(connection:generation) && modeAndPowerAcknowledged}
    func pauseForKnownNoPhotoCleanup() {
        dispatchPrecondition(condition:.onQueue(.main))
        guard ordinaryWriteAuthority?.continuousNoPhotoClosePending == true else {return}
        deadlineWork?.cancel();deadlineWork=nil
        initialWork?.cancel();initialWork=nil
        preparationWork?.cancel();preparationWork=nil
        central?.stopScan()
    }
    func continuousDrainOnce(){dispatchPrecondition(condition:.onQueue(.main));drain()}
    func installContinuousProjection(_ proof:A2ContinuousRoleProjection)->Bool {transport.installContinuousProjection(proof)}
    func continuousEnableOwnerGovernance()->Bool {
        guard let scope=continuousScope else {return false}
        return transport.markContinuousOwnerGoverned(sessionID:scope.sessionID,generation:generation)
    }
#endif
    private func ordinaryHistoryAdmits(_ permit:A2OrdinarySession.RolePermit)->Bool {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if continuousScope != nil {return permit.ordinal<=A2ContinuousResearchScope.maximumIntents}
#endif
        return retiredOrdinaryShots.count==permit.ordinal-1
    }
    private var maximumRetainedOrdinary:Int {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if continuousScope != nil {return A2ContinuousResearchScope.maximumIntents}
#endif
        return A2OrdinarySession.maximumShots
    }
    private(set) var failureReason: String?
    var isActive: Bool { phase != .idle && phase != .stopped }
    var onFFE1: ((Data, Double) -> Void)?
    // Safety invalidation is synchronous. A camera queue may already be ready
    // to API-commit, so diagnostic onEvent delivery cannot carry cancellation.
    var onInvalidated: ((String) -> Void)?
    var onEvent: ((String, Double, [String: Double]) -> Void)?

    private var central: CBCentralManager?
    private var radio: CBPeripheral?
    private var bridge: A2DualPeerBridge?
    private var endpoints: [String: CBCharacteristic] = [:]
    private var pendingServices: Set<String> = []
    private var nextSubscription = 0
    private let notificationOrder = ["FFF4", "FEC8", "FFE1"]
    private var connectedHost: Double?
    private var transport = A2OfficialTransportSession(enabled: true)
    private var lowPower = A2LowPowerPreparation()
    private var lowPowerDiagnostics = A2LowPowerPreparationDiagnostics()
    private var preparationDeadline: Double?
    private var deadlineWork: DispatchWorkItem?
    private var initialWork: DispatchWorkItem?
    private var preparationWork: DispatchWorkItem?
    private var inactiveObserver: NSObjectProtocol?
    private let ordinaryDualExactTagConsensus: Bool
    private let emissionPermit: A2EmissionComparisonPermit?
    private var emissionClosed = false
    private var takeAttempted = false
    private var takeTag: UInt32?
    private var takeRequestedHost: Double?
    private var actualTakeWrites = 0
    private var manualWrites = 0, powerWrites = 0
    private var modeAndPowerAcknowledged = false
    private var events: [[String: Any]] = []
    private var eventDrops = 0
    private var lastProjection: [String: Double] = [:]
    private var clockWriteHistory = A2ClockWriteHistory()
    private(set) var capacityReadyHistory = A2CapacityReadyHistory()
    private var diagnosticTakeProjectionObservation: A2TakeProjectionObservation?
    // Bounded setup diagnostics only; never command or capture authority.
    fileprivate enum SetupObservation: String {
        case centralMainDelivered,centralMainAccepted,centralDroppedInactive,centralDroppedManager
        case peripheralMainDelivered,peripheralMainAccepted,peripheralDroppedInactive,peripheralDroppedIdentity
        case stateObserved,scanRequested,systemQueryIssued,systemQueryAlreadyIssued
        case systemNoExactMatch,systemAmbiguousExactMatch,systemExactCandidate
        case advertisementObserved,advertisementExactCandidate,candidateWrongID
        case candidateInactive,candidateWrongManager,candidateManagerNotPoweredOn,candidateWrongPhase,candidateDuplicate
        case candidateMissingName,candidateNameOrRouteMismatch,candidateSystemStateRejected,connectClaimRejected,ownConnectRequested
    }
    private enum DiscoveryOrigin: String { case advertisement,systemConnected }
    private var setupCounts:[SetupObservation:Int]=[:]
    private var setupCountSaturated=false
    private var setupLastCentralState:Int?
    private var systemConnectedQueryIssued=false
    private var systemConnectedReturnedCount=0,systemConnectedExactMatchCount=0
    fileprivate func observeSetup(_ event:SetupObservation) {
        dispatchPrecondition(condition:.onQueue(.main))
        let previous=setupCounts[event,default:0]
        if previous<Int.max {setupCounts[event]=previous+1} else {setupCountSaturated=true}
    }
    private var setupEvidence:[String:Any] {
        ["schema":"coscam-secondary-setup-observations-v1",
         "counts":Dictionary(uniqueKeysWithValues:setupCounts.map{($0.key.rawValue,$0.value)}),
         "countSaturated":setupCountSaturated,"lastCentralState":setupLastCentralState as Any? ?? NSNull(),
         "systemConnectedQueryIssued":systemConnectedQueryIssued,
         "systemConnectedReturnedCount":systemConnectedReturnedCount,
         "systemConnectedExactMatchCount":systemConnectedExactMatchCount,
         "bridgeReceiptCounts":bridge?.setupCallbackCounts ?? [:],
         "scope":"bounded setup observations only; system membership is candidate evidence, never readiness or write authority"]
    }
    private var ffiCount = 0, ffiValid = 0, ffiMatching = 0
    private var lastClockCallback: Double?

    init(deviceID: UUID, name: String, runID: UUID, emissionPermit: A2EmissionComparisonPermit? = nil, ordinaryDualExactTagConsensus: Bool = false, ordinarySessionID: UUID? = nil,
        ordinaryWriteAuthority:A2OrdinaryWriteAuthority? = nil,ordinaryWriteAuthorityRequired:Bool = false) {
        self.deviceID = deviceID; self.name = name; self.runID = runID
        self.ordinarySessionID = ordinarySessionID
        self.ordinaryWriteAuthority=ordinaryWriteAuthority
        self.ordinaryWriteAuthorityRequired=ordinaryWriteAuthorityRequired
        self.emissionPermit = emissionPermit
        self.ordinaryDualExactTagConsensus = ordinaryDualExactTagConsensus
        super.init()
    }

    @discardableResult func start() -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard phase == .idle, ordinarySessionID == nil || (emissionPermit == nil && ordinaryDualExactTagConsensus) else { return false }
        let now = CaptureTiming.now
        guard now.isFinite, now >= 0, UIApplication.shared.applicationState == .active,
              FlashConnectionRoute.forName(name) == .a2StagedDiagnostic else {
            stop(reason: "startConditions"); return false
        }
        if ordinaryWriteAuthorityRequired {
            guard ordinaryWriteAuthority?.bind(role:.secondary,device:deviceID,generation:generation,at:now) == true else {
                stop(reason:"ordinaryWriteBinding");return false
            }
        }
        phase = .connecting
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        deadlineHost=continuousScope?.physicalDeadlineHost ?? (now+15)
#else
        deadlineHost=now+15
#endif
        let observer = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
                self?.stop(reason: "background")
            }
        inactiveObserver = observer
        let work = DispatchWorkItem { [weak self] in self?.stop(reason: "deadline") }
        deadlineWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0,deadlineHost-now), execute: work)
        let proxy = A2DualPeerBridge(owner: self)
        bridge = proxy
        central = CBCentralManager(delegate: proxy,
            queue: DispatchQueue(label: "coscam.a2.secondary." + generation.uuidString, qos: .userInitiated))
        record("started", at: now, values: ["deadlineHost": deadlineHost])
        return true
    }

    func stop(reason: String = "cancelled") {
        dispatchPrecondition(condition: .onQueue(.main))
        guard phase != .stopped else { return }
        phase = .stopped; failureReason = reason
        ordinaryWriteAuthority?.close(reason:"secondaryStopped_"+reason,at:CaptureTiming.now)
        deadlineWork?.cancel(); deadlineWork = nil
        initialWork?.cancel(); initialWork = nil
        preparationWork?.cancel(); preparationWork = nil
        if let inactiveObserver { NotificationCenter.default.removeObserver(inactiveObserver) }
        inactiveObserver = nil
        transport.invalidate(reason == "background" ? .background : reason == "deadline" ? .deadline : .cancelled)
        lowPower.cancel()
        // Phase and clocks are already invalid. Clear before invoking so a
        // callback may inspect evidence or re-enter stop without a second call.
        let invalidated = onInvalidated; onInvalidated = nil
        invalidated?(reason)
        central?.stopScan()
        if let radio {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if continuousClosingWitness == nil {radio.delegate=nil}
#else
            radio.delegate=nil
#endif
            if radio.state != .disconnected { central?.cancelPeripheralConnection(radio) }
        }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if continuousClosingWitness == nil {central?.delegate=nil}
#else
        central?.delegate=nil
#endif
        let stoppedHost = CaptureTiming.now
        lowPowerDiagnostics.stopped(connection: generation, reason: reason, at: stoppedHost)
        record("stopped_" + reason, at: stoppedHost)
        // No reconnect, no retry, and no claim that disconnect cancels a Take.
    }

    func readiness(at host: Double, targetHost: Double? = nil) -> Readiness {
        dispatchPrecondition(condition: .onQueue(.main))
        return readiness(at: host, snapshot: transport.readinessSnapshot(at: host, targetHost: targetHost), observing: nil)
    }
    private func readiness(at host: Double, snapshot: A2ClockProjection.Snapshot,
        observing trace: A2AttachReadinessRecorder?,
        preparationQuality: A2ClockProjection.PreparationQuality? = nil,
        postCommitHealth: A2ClockProjection.PostCommitHealth? = nil) -> Readiness {
        func check(_ name: String, _ passed: Bool) -> Bool { trace?.check("secondary." + name, passed) ?? passed }
        let capacity = radio?.canSendWriteWithoutResponse == true
        let reason: String
        var failure = Readiness.Failure.terminal
        if !check("active", isActive) { reason = failureReason ?? "inactive" }
        else if !check("deadline", host.isFinite && host < deadlineHost - 1) { reason = "deadline" }
        else if !check("foreground", UIApplication.shared.applicationState == .active) { reason = "background" }
        else if !check("endpoints", wireReady) { reason = "endpoints" }
        else if !check("transport", transport.generation == generation && transport.phase == .responding) { reason = "clockNotStarted" }
        else if !check("clockCounts", transport.statistics.initialTimeWrites == 1 && transport.statistics.numericNotifications >= 10) { reason = "clockWarming" }
        else if !check("lowPower", lowPower.ready(connection: generation)) { reason = "lowPower_" + lowPower.phase.rawValue }
        else if !check("projection", postCommitHealth?.live ?? preparationQuality?.ready ?? snapshot.usable) {
            reason = postCommitHealth?.reason ?? preparationQuality?.reason ?? ("projection_" + snapshot.status.rawValue)
            failure = .projection(postCommitHealth?.rawStatus ?? preparationQuality?.rawStatus ?? snapshot.status)
        }
        else {
            reason = postCommitHealth?.reason ?? preparationQuality?.reason ?? (snapshot.status == .experimentalConsensus ? "experimentalConsensus" : "ready")
            failure = .none
        }
        return Readiness(ready: reason == "ready" || reason == "experimentalConsensus" || reason == "experimentalPreparation" || reason == "postCommitHealthy" || reason == "postCommitQualityUncertain", reason: reason, generation: generation,
            deadlineHost: deadlineHost, capacity: capacity, projection: postCommitHealth?.values ?? preparationQuality?.values ?? snapshot.values, failure: failure)
    }
    // A pure observation, never a command/capture permit. Only the synchronous
    // ExternalFlash admission closure constructs and consumes this value. The
    // optional target is bound to this scope; it is never a stored sender target.
    struct PreAPIClockObservation {
        fileprivate let peer: ObjectIdentifier
        fileprivate let deviceID: UUID, runID: UUID, generation: UUID
        let queryHost: Double, targetHost: Double?
        fileprivate let clock: A2ClockProjection
        fileprivate let snapshot: A2ClockProjection.Snapshot
        fileprivate var preparationOnly = false
    }
    // Explicit opt-in purpose, separate from public/default readiness and every
    // actual-target sender. Each call observes fresh state; no cross-await cache.
    func readinessForPreparation(at host: Double) -> Readiness {
        guard transport.ordinaryDualExactTagConsensus else {
            return .init(ready: false, reason: "preparationScope", generation: generation,
                deadlineHost: deadlineHost, capacity: false, projection: [:])
        }
        return readiness(at: host, snapshot: transport.shadowClock.snapshot(at: host), observing: nil,
            preparationQuality: transport.shadowClock.preparationQuality(at: host))
    }
    func readinessForPreparation(at host: Double, observing observe: (PreAPIClockObservation) -> Void,
        trace: A2AttachReadinessRecorder) -> Readiness {
        dispatchPrecondition(condition: .onQueue(.main))
        guard trace.check("clock.preparationScope", transport.ordinaryDualExactTagConsensus) else {
            return .init(ready: false, reason: "preparationScope", generation: generation,
                deadlineHost: deadlineHost, capacity: false, projection: [:])
        }
        let clock = transport.shadowClock, snapshot = clock.snapshot(at: host)
        let quality = clock.preparationQuality(at: host)
        observe(.init(peer: ObjectIdentifier(self), deviceID: deviceID, runID: observationRunID, generation: generation,
            queryHost: host, targetHost: nil, clock: clock, snapshot: snapshot, preparationOnly: true))
        trace.note("clock.observed", values: quality.values.merging(["queryHost": host]) { _, new in new },
            labels: ["status": quality.rawStatus.rawValue, "targetKind": "preparationQualityNonWire", "generation": generation.uuidString])
        return readiness(at: host, snapshot: snapshot, observing: trace, preparationQuality: quality)
    }
    var postSaveExpiredClockCallback: A2OfficialTransportSession.ExpiredClockCallback? {
        transport.lastExpiredClockCallback
    }
    // Post-save observation only. Evaluate every item even when another fails;
    // this cannot create a Take, Time, or new photo admission.
    func postSaveWorkflowReadiness(at host: Double, trace: A2AttachReadinessRecorder) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        let health = transport.shadowClock.postCommitHealth(at: host)
        let checks = [
            trace.check("secondary.active", isActive),
            trace.check("secondary.deadline", host.isFinite && host < deadlineHost - 1),
            trace.check("secondary.foreground", UIApplication.shared.applicationState == .active),
            trace.check("secondary.endpoints", wireReady),
            trace.check("secondary.transport", transport.generation == generation && transport.phase == .responding),
            trace.check("secondary.clockCounts", transport.statistics.initialTimeWrites == 1 && transport.statistics.numericNotifications >= 10),
            trace.check("secondary.lowPower", lowPower.ready(connection: generation)),
            trace.check("secondary.postSaveClockHealth", health.live, values: health.values,
                labels: ["rawStatus": health.rawStatus.rawValue, "reason": health.reason,
                    "purpose": "currentWorkflowOnly_notPastSendOrNextCaptureAdmission"])
        ]
        return checks.allSatisfy { $0 }
    }
    // Called only after the coordinator validates the completed immutable group
    // and exact write counters. This observation cannot authorize a new write.
    func readinessAfterCompletedTake(at host: Double, clock: A2ClockProjection,
        trace: A2AttachReadinessRecorder) -> Readiness {
        dispatchPrecondition(condition: .onQueue(.main))
        guard trace.check("clock.postCommitScope", transport.ordinaryDualExactTagConsensus && clock.generation == generation) else {
            return .init(ready: false, reason: "postCommitScope", generation: generation,
                deadlineHost: deadlineHost, capacity: false, projection: [:])
        }
        // The caller owns this synchronous clock copy; a changed observation
        // is rejected, never silently replaced or carried across an await.
        let raw = transport.shadowClock.snapshot(at: host), observed = clock.snapshot(at: host)
        guard trace.check("clock.postCommitUnchanged", raw.status == observed.status && raw.values == observed.values) else {
            return .init(ready: false, reason: "postCommitClockChanged", generation: generation,
                deadlineHost: deadlineHost, capacity: false, projection: [:])
        }
        let health = clock.postCommitHealth(at: host)
        trace.note("clock.postCommitQuality", values: health.values,
            labels: ["status": health.rawStatus.rawValue, "purpose": "completedReservationLiveHealth", "qualityReason": health.reason])
        return readiness(at: host, snapshot: raw, observing: trace, postCommitHealth: health)
    }
    func readinessForPreAPI(at host: Double, targetHost: Double? = nil, observing observe: (PreAPIClockObservation) -> Void,
        trace: A2AttachReadinessRecorder) -> Readiness {
        dispatchPrecondition(condition: .onQueue(.main))
        let snapshot = transport.readinessSnapshot(at: host, targetHost: targetHost)
        observe(.init(peer: ObjectIdentifier(self), deviceID: deviceID, runID: observationRunID, generation: generation,
            queryHost: host, targetHost: targetHost, clock: transport.shadowClock, snapshot: snapshot))
        trace.note("clock.observed", values: snapshot.values.merging(["queryHost": host]) { _, new in new },
            labels: ["status": snapshot.status.rawValue, "targetKind": targetHost == nil ? "nilProvisional" : "actualSender", "generation": generation.uuidString])
        return readiness(at: host, snapshot: snapshot, observing: trace)
    }
    func readinessForPreAPI(at host: Double, reusing observation: PreAPIClockObservation,
        trace: A2AttachReadinessRecorder) -> Readiness {
        dispatchPrecondition(condition: .onQueue(.main))
        func rejected(_ reason: String) -> Readiness {
            .init(ready: false, reason: reason, generation: generation, deadlineHost: deadlineHost,
                capacity: false, projection: [:])
        }
        guard trace.check("clock.binding", observation.peer == ObjectIdentifier(self) &&
            observation.deviceID == deviceID && observation.runID == observationRunID && observation.generation == generation &&
            transport.generation == generation) else { return rejected("preAPIObservationBinding") }
        guard trace.check("clock.forwardHost", host.isFinite && observation.queryHost.isFinite && host >= observation.queryHost,
            values: ["observedQueryHost": observation.queryHost, "currentHost": host]) else { return rejected("preAPIObservationHost") }
        // Re-check all original raw time/fault guards at the fresh instant,
        // without evaluating a different hypothetical target. A changed clock
        // invalidates the observation instead of silently querying a replacement.
        let raw = transport.shadowClock.snapshot(at: host), original = observation.clock.snapshot(at: host)
        trace.note("clock.freshRaw", values: raw.values, labels: ["status": raw.status.rawValue])
        guard trace.check("clock.unchanged", raw.status == original.status && raw.values == original.values)
        else { return rejected("preAPIClockChanged") }
        if observation.preparationOnly {
            guard trace.check("clock.preparationScope", observation.targetHost == nil && transport.ordinaryDualExactTagConsensus)
            else { return rejected("preparationScope") }
            return readiness(at: host, snapshot: raw, observing: trace,
                preparationQuality: observation.clock.preparationQuality(at: host))
        }
        let reusable = raw.status == .usable || raw.status == .unstableResidual
        return readiness(at: host, snapshot: reusable ? observation.snapshot : raw, observing: trace)
    }


    func admissionClockSnapshot(at host: Double, targetHost: Double) -> A2ClockProjection.Snapshot {
        dispatchPrecondition(condition: .onQueue(.main))
        return transport.readinessSnapshot(at: host, targetHost: targetHost)
    }

    // Pure clock observation, including rejected consensus. It does not read
    // peripheral capacity or grant owner/transport authority.
    func consensusPreflightObservation(at host: Double, targetHost: Double) -> A2TakeProjectionObservation {
        let snapshot = transport.readinessSnapshot(at: host, targetHost: targetHost)
        return .init(queryHost: host,
            evaluation: .init(mode: .projectedDevicePlus78, reason: "clockOnly_" + snapshot.status.rawValue, values: snapshot.values),
            clock: projectionClockCapture)
    }


    // Same non-projection predicates as readiness/takePreflight plus the live
    // attempt/permit/request guards. No clock projection or mutable peer state.
    func preEntryNonProjectionFailure(commonTargetHost: Double, callbackHost: Double, at host: Double,
                                     permit: A2EmissionComparisonPermit) -> String? {
        dispatchPrecondition(condition: .onQueue(.main))
        guard emissionPermit == permit, permit.runID == runID, permit.secondaryID == deviceID else { return "secondaryPermit" }
        guard isActive, host.isFinite, host < deadlineHost - 1 else { return "secondaryDeadlineOrInactive" }
        guard UIApplication.shared.applicationState == .active else { return "secondaryForeground" }
        guard wireReady, let radio, endpoints["FFF1"] != nil else { return "secondaryWireReady" }
        guard lowPower.ready(connection: generation) else { return "secondaryLowPower" }
        guard !currentTakeAttempted, !emissionClosed, takeRequestCount == 0, takePermitCount == 0 else { return "secondaryAlreadyAttempted" }
        guard radio.canSendWriteWithoutResponse else { return "secondaryCapacity" }
        guard radio.maximumWriteValueLength(for: .withoutResponse) >= 15 else { return "secondaryMTU" }
        guard commonTargetHost.isFinite, commonTargetHost < deadlineHost - 1 else { return "secondaryTarget" }
        return transport.preEntryNonProjectionFailure(generation: generation, callbackHost: callbackHost, now: host,
            foreground: true, canSend: radio.canSendWriteWithoutResponse,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse), targetHost: commonTargetHost, ordinaryPermit: activeOrdinaryPermit)
    }
    // Main-queue value probe; no transport/peer attempt or request is consumed.
    func preEntryTakeProbe(commonTargetHost: Double, callbackHost: Double, at host: Double,
                           permit: A2EmissionComparisonPermit) -> A2OfficialTransportSession.PreEntryTakeProbe {
        dispatchPrecondition(condition: .onQueue(.main))
        if let failure = preEntryNonProjectionFailure(commonTargetHost: commonTargetHost,
            callbackHost: callbackHost, at: host, permit: permit) { return .rejected(failure) }
        guard let radio else { return .rejected("secondaryRadio") }
        return transport.preEntryTakeProbe(generation: generation, callbackHost: callbackHost, now: host,
            foreground: UIApplication.shared.applicationState == .active,
            canSend: radio.canSendWriteWithoutResponse,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse), targetHost: commonTargetHost, ordinaryPermit: activeOrdinaryPermit)
    }
    // Ordinary dual probes require explicit role/run/generation and no emission permit.
    func preEntryNonProjectionFailure(commonTargetHost: Double, callbackHost: Double, at host: Double,
                                     ordinaryRunID: UUID, expectedDeviceID: UUID, expectedGeneration: UUID) -> String? {
        dispatchPrecondition(condition: .onQueue(.main))
        guard emissionPermit == nil, ordinaryRunID == currentRunID, expectedDeviceID == deviceID,
              expectedGeneration == generation else { return "secondaryOrdinaryIdentity" }
        guard radio?.identifier == deviceID, radio?.state == .connected else { return "secondaryOrdinaryRadio" }
        guard isActive, host.isFinite, host < deadlineHost - 1 else { return "secondaryDeadlineOrInactive" }
        guard UIApplication.shared.applicationState == .active else { return "secondaryForeground" }
        guard wireReady, let radio, endpoints["FFF1"] != nil else { return "secondaryWireReady" }
        guard lowPower.ready(connection: generation) else { return "secondaryLowPower" }
        guard !currentTakeAttempted, !emissionClosed, takeRequestCount == 0, takePermitCount == 0 else { return "secondaryAlreadyAttempted" }
        guard radio.canSendWriteWithoutResponse else { return "secondaryCapacity" }
        guard radio.maximumWriteValueLength(for: .withoutResponse) >= 15 else { return "secondaryMTU" }
        guard commonTargetHost.isFinite, commonTargetHost < deadlineHost - 1 else { return "secondaryTarget" }
        return transport.preEntryNonProjectionFailure(generation: generation, callbackHost: callbackHost, now: host,
            foreground: true, canSend: radio.canSendWriteWithoutResponse,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse), targetHost: commonTargetHost, ordinaryPermit: activeOrdinaryPermit)
    }
    // Main-queue value probe; no transport/peer attempt or request is consumed.
    func preEntryTakeProbe(commonTargetHost: Double, callbackHost: Double, at host: Double,
                           ordinaryRunID: UUID, expectedDeviceID: UUID, expectedGeneration: UUID) -> A2OfficialTransportSession.PreEntryTakeProbe {
        dispatchPrecondition(condition: .onQueue(.main))
        if let failure = preEntryNonProjectionFailure(commonTargetHost: commonTargetHost,
            callbackHost: callbackHost, at: host, ordinaryRunID: ordinaryRunID,
            expectedDeviceID: expectedDeviceID, expectedGeneration: expectedGeneration) { return .rejected(failure) }
        guard let radio else { return .rejected("secondaryRadio") }
        return transport.preEntryTakeProbe(generation: generation, callbackHost: callbackHost, now: host,
            foreground: UIApplication.shared.applicationState == .active,
            canSend: radio.canSendWriteWithoutResponse,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse), targetHost: commonTargetHost, ordinaryPermit: activeOrdinaryPermit)
    }
    // These classification-only observers do not consume the live transport.
    // Capture capacity first, then evaluate every non-capacity prerequisite that
    // follows it in the normal probe. A nil failure is not a send permission.
    func preEntryCapacitySafety(commonTargetHost: Double, callbackHost: Double, at host: Double,
        permit: A2EmissionComparisonPermit) -> (capacity: Bool, failure: String?) {
        dispatchPrecondition(condition: .onQueue(.main))
        let capacity = radio?.canSendWriteWithoutResponse == true
        guard emissionPermit == permit, permit.runID == runID, permit.secondaryID == deviceID else { return (capacity, "secondaryPermit") }
        return preEntryCapacitySafetyBody(commonTargetHost: commonTargetHost, callbackHost: callbackHost,
            at: host, capacity: capacity)
    }
    func preEntryCapacitySafety(commonTargetHost: Double, callbackHost: Double, at host: Double,
        ordinaryRunID: UUID, expectedDeviceID: UUID, expectedGeneration: UUID) -> (capacity: Bool, failure: String?) {
        dispatchPrecondition(condition: .onQueue(.main))
        let capacity = radio?.canSendWriteWithoutResponse == true
        guard emissionPermit == nil, ordinaryRunID == currentRunID, expectedDeviceID == deviceID,
              expectedGeneration == generation else { return (capacity, "secondaryOrdinaryIdentity") }
        guard radio?.identifier == deviceID, radio?.state == .connected else { return (capacity, "secondaryOrdinaryRadio") }
        return preEntryCapacitySafetyBody(commonTargetHost: commonTargetHost, callbackHost: callbackHost,
            at: host, capacity: capacity)
    }
    private func preEntryCapacitySafetyBody(commonTargetHost: Double, callbackHost: Double,
        at host: Double, capacity: Bool) -> (capacity: Bool, failure: String?) {
        guard isActive, host.isFinite, host < deadlineHost - 1 else { return (capacity, "secondaryDeadlineOrInactive") }
        guard UIApplication.shared.applicationState == .active else { return (capacity, "secondaryForeground") }
        guard wireReady, let radio, endpoints["FFF1"] != nil else { return (capacity, "secondaryWireReady") }
        guard lowPower.ready(connection: generation) else { return (capacity, "secondaryLowPower") }
        guard !currentTakeAttempted, !emissionClosed, takeRequestCount == 0, takePermitCount == 0 else { return (capacity, "secondaryAlreadyAttempted") }
        guard radio.maximumWriteValueLength(for: .withoutResponse) >= 15 else { return (capacity, "secondaryMTU") }
        guard commonTargetHost.isFinite, commonTargetHost < deadlineHost - 1 else { return (capacity, "secondaryTarget") }
        return (capacity, transport.preEntryNonProjectionFailure(generation: generation,
            callbackHost: callbackHost, now: host, foreground: true, canSend: true,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse), targetHost: commonTargetHost, ordinaryPermit: activeOrdinaryPermit))
    }
    func preEntryCapacityProbe(commonTargetHost: Double, callbackHost: Double, at host: Double,
        permit: A2EmissionComparisonPermit) -> A2OfficialTransportSession.PreEntryCapacityProbe {
        let state = preEntryCapacitySafety(commonTargetHost: commonTargetHost, callbackHost: callbackHost,
            at: host, permit: permit)
        if let failure = state.failure { return .rejected(failure, capacity: state.capacity) }
        guard let radio else { return .rejected("secondaryRadio", capacity: state.capacity) }
        return transport.preEntryCapacityProbe(generation: generation, callbackHost: callbackHost, now: host,
            foreground: UIApplication.shared.applicationState == .active, canSend: state.capacity,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse), targetHost: commonTargetHost, ordinaryPermit: activeOrdinaryPermit)
    }
    func preEntryCapacityProbe(commonTargetHost: Double, callbackHost: Double, at host: Double,
        ordinaryRunID: UUID, expectedDeviceID: UUID, expectedGeneration: UUID) -> A2OfficialTransportSession.PreEntryCapacityProbe {
        let state = preEntryCapacitySafety(commonTargetHost: commonTargetHost, callbackHost: callbackHost,
            at: host, ordinaryRunID: ordinaryRunID, expectedDeviceID: expectedDeviceID, expectedGeneration: expectedGeneration)
        if let failure = state.failure { return .rejected(failure, capacity: state.capacity) }
        guard let radio else { return .rejected("secondaryRadio", capacity: state.capacity) }
        return transport.preEntryCapacityProbe(generation: generation, callbackHost: callbackHost, now: host,
            foreground: UIApplication.shared.applicationState == .active, canSend: state.capacity,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse), targetHost: commonTargetHost, ordinaryPermit: activeOrdinaryPermit)
    }
    // Pure preflight: no Take attempt is consumed and no payload is retained.
    func takePreflight(commonTargetHost: Double, at host: Double) -> TakePreparation? {
        dispatchPrecondition(condition: .onQueue(.main))
        let readiness = readiness(at: host, targetHost: commonTargetHost)
        guard readiness.ready, readiness.capacity, !currentTakeAttempted, !emissionClosed,
              let radio, radio.maximumWriteValueLength(for: .withoutResponse) >= 15,
              A2DualTimingPolicy.targetTag(snapshot: transport.readinessSnapshot(at: host, targetHost: commonTargetHost),
                evaluatedHost: host, targetHost: commonTargetHost, deadlineHost: deadlineHost) != nil else { return nil }
        return TakePreparation(runID: observationRunID, ordinaryPermit: activeOrdinaryPermit, generation: generation,
            targetHost: commonTargetHost, evaluatedHost: host)
    }

    // Ordinary caller supplies its immutable run/role binding and original
    // camera readback; this closure is used synchronously and never retained.
    func writeTakeOnce(_ preparation: TakePreparation, at suppliedHost: Double,
                       ordinaryRunID: UUID, expectedDeviceID: UUID, expectedGeneration: UUID,
                       cameraReadbackHost: Double, expectedTargetTag: UInt32? = nil,
                       ordinaryCurrent: @escaping () -> Bool) -> TakeReceipt {
        dispatchPrecondition(condition: .onQueue(.main))
        guard emissionPermit == nil, ordinaryRunID == currentRunID, expectedDeviceID == deviceID,
              expectedGeneration == generation, cameraReadbackHost.isFinite else {
            return .init(sent: false, reason: "ordinaryAuthorityRejected", payload: nil, requestedHost: nil,
                returnedHost: nil, targetHost: preparation.targetHost, generation: generation)
        }
        return writeTakeOnce(preparation, at: suppliedHost,
            ordinaryReadbackHost: cameraReadbackHost, ordinaryCurrent: ordinaryCurrent,
            expectedTargetTag: expectedTargetTag)
    }
    func writeTakeOnce(_ preparation: TakePreparation, at suppliedHost: Double,
                       emissionPermitID: UUID? = nil, emissionCurrent: (() -> Bool)? = nil,
                       ordinaryReadbackHost: Double? = nil, ordinaryCurrent: (() -> Bool)? = nil,
                       emissionReadbackHost: Double? = nil, expectedTargetTag: UInt32? = nil) -> TakeReceipt {
        dispatchPrecondition(condition: .onQueue(.main))
        func result(_ reason: String, payload: Data? = nil, requested: Double? = nil, returned: Double? = nil) -> TakeReceipt {
            TakeReceipt(sent: payload != nil, reason: reason, payload: payload, requestedHost: requested,
                returnedHost: returned, targetHost: preparation.targetHost, generation: generation)
        }
        func emissionWriteAllowed() -> Bool {
            guard let permit = emissionPermit else { return emissionPermitID == nil }
            return !emissionClosed && permit.runID == runID && permit.secondaryID == deviceID &&
                permit.mask.includesSecondary && emissionPermitID == permit.runID &&
                emissionReadbackHost?.isFinite == true && emissionCurrent?() == true
        }
        func ordinaryWriteAllowed(at host: Double) -> Bool {
            guard let readback = ordinaryReadbackHost else { return ordinaryCurrent == nil }
            return emissionPermit == nil && emissionPermitID == nil &&
                readback.isFinite && host.isFinite && host >= readback && host - readback < 0.040 &&
                ordinaryCurrent?() == true
        }
        guard emissionWriteAllowed() else { return result("emissionAuthorityRejected") }
        guard ordinaryWriteAllowed(at: suppliedHost) else { return result("ordinaryCurrentOrReadbackRejected") }
        guard preparation.runID == currentRunID, preparation.generation == generation,
              preparation.ordinaryPermit == activeOrdinaryPermit,
              ordinarySessionID == nil || (activeOrdinaryPermit != nil && ordinaryReadbackHost != nil && ordinaryCurrent != nil)
        else { return result("staleOwner") }
        guard !currentTakeAttempted else { return result("alreadyAttempted") }
        if ordinarySessionID == nil { takeAttempted = true }
        else { ordinaryShot?.attempted = true }
        let now = CaptureTiming.now
        guard suppliedHost.isFinite, suppliedHost <= now, now - suppliedHost < 0.050,
              preparation.evaluatedHost <= now, now - preparation.evaluatedHost < 0.050 else {
            record("takeRejected_clock", at: now); return result("expiredPreparation")
        }
        let readiness = readiness(at: now, targetHost: preparation.targetHost)
        lastProjection = readiness.projection
        guard readiness.ready, readiness.capacity, let radio, let endpoint = endpoints["FFF1"],
              A2DualTimingPolicy.targetTag(snapshot: transport.readinessSnapshot(at: now, targetHost: preparation.targetHost),
                evaluatedHost: now, targetHost: preparation.targetHost, deadlineHost: deadlineHost) != nil else {
            record("takeRejected_" + readiness.reason, at: now)
            return result(readiness.ready ? "capacityOrTarget" : readiness.reason)
        }
        let clockAtDecision = transport.shadowClock
        let writesAtDecision = clockWriteHistory
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        let takeScoped = continuousScope != nil
        let takeAuthority = ordinaryWriteAuthority
        let takeFacts = takeScoped ? takeAuthority?.continuousTakeFacts(role:.secondary,at:now) : nil
#endif
        let decision = transport.takeOnceDecision(generation: generation, callbackHost: now, now: now,
            foreground: UIApplication.shared.applicationState == .active,
            canSend: radio.canSendWriteWithoutResponse,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse),
            mode: .projectedDevicePlus78, targetHost: preparation.targetHost, ordinaryPermit: preparation.ordinaryPermit,
            beforeGenerate:{host in
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
                guard takeScoped else {return true}
                guard let authority=takeAuthority,host==now else {return false}
                return authority.continuousReserveTake(takeFacts,role:.secondary,at:host)
#else
                return true
#endif
            })
        let preparedWrite=decision.payload.map { _ in prepareOrdinaryWrite(.take,at:now) }
        defer {discardOrdinaryWrite(preparedWrite)}
        guard let payload = decision.payload else {
            discardOrdinaryWrite(preparedWrite)
            record("takeRejected_" + decision.evaluation.reason, at: now, values: decision.evaluation.values)
            return result(decision.evaluation.reason)
        }
        // Compare the real bytes using the existing transport's exact Take formatter.
        if let expectedTargetTag, decision.evaluation.values["targetTagMs"] != Double(expectedTargetTag) ||
            payload != Data("\(expectedTargetTag),Take".utf8) {
            discardOrdinaryWrite(preparedWrite)
            record("takeRejected_selectedTagBinding", at: now, values: decision.evaluation.values)
            return result("selectedTagBinding")
        }
        let requested: Double
        if let readback = ordinaryReadbackHost {
            // This callback may wait on capture state or evaluate current clock
            // readiness. Finish it BEFORE stamping the actual write request.
            guard ordinaryCurrent?() == true else {
                discardOrdinaryWrite(preparedWrite)
            record("takeRejected_ordinaryCurrent", at: CaptureTiming.now)
                return result("ordinaryCurrentRejected")
            }
            requested = CaptureTiming.now
            // No clock estimation / current callback follows this new stamp.
            // Re-read only immediate identity, capacity and numeric deadlines.
            guard requested.isFinite, requested >= now, requested < preparation.targetHost,
                  requested < deadlineHost - 1, readback.isFinite,
                  requested >= readback, requested - readback < 0.040,
                  emissionPermit == nil, emissionPermitID == nil,
                  preparation.runID == currentRunID, preparation.generation == generation, preparation.ordinaryPermit == activeOrdinaryPermit,
                  transport.generation == generation,
                  UIApplication.shared.applicationState == .active, wireReady,
                  radio === self.radio, radio.state == .connected, endpoint === endpoints["FFF1"],
                  radio.canSendWriteWithoutResponse,
                  radio.maximumWriteValueLength(for: .withoutResponse) >= payload.count else {
                discardOrdinaryWrite(preparedWrite)
            record("takeRejected_finalWriteGuard", at: requested)
                return result("finalWriteGuard")
            }
        } else if let permit = emissionPermit {
            // Match the ordinary caller: finish the authority/clock callback
            // before the final request timestamp, including OFF/A suppression.
            guard emissionWriteAllowed(), let readback = emissionReadbackHost else {
                discardOrdinaryWrite(preparedWrite)
            record("takeRejected_emissionCurrent", at: CaptureTiming.now)
                return result("emissionCurrentRejected")
            }
            requested = CaptureTiming.now
            guard requested.isFinite, requested >= now, requested < preparation.targetHost,
                  requested < deadlineHost - 1, requested >= readback, requested - readback < 0.040,
                  !emissionClosed, permit == emissionPermit, permit.runID == runID,
                  permit.secondaryID == deviceID, permit.mask.includesSecondary, emissionPermitID == permit.runID,
                  preparation.runID == currentRunID, preparation.generation == generation, preparation.ordinaryPermit == activeOrdinaryPermit,
                  transport.generation == generation,
                  UIApplication.shared.applicationState == .active, wireReady,
                  radio === self.radio, radio.state == .connected, endpoint === endpoints["FFF1"],
                  radio.canSendWriteWithoutResponse,
                  radio.maximumWriteValueLength(for: .withoutResponse) >= payload.count else {
                discardOrdinaryWrite(preparedWrite)
            record("takeRejected_finalWriteGuard", at: requested)
                return result("finalWriteGuard")
            }
        } else {
            // The existing non-comparison phase path retains its original order.
            requested = CaptureTiming.now
            guard requested.isFinite, requested >= now, requested < preparation.targetHost, requested < deadlineHost - 1,
                  UIApplication.shared.applicationState == .active, wireReady, emissionWriteAllowed(),
                  radio.canSendWriteWithoutResponse,
                  emissionPermit == nil || radio.maximumWriteValueLength(for: .withoutResponse) >= payload.count else {
                discardOrdinaryWrite(preparedWrite)
            record("takeRejected_finalWriteGuard", at: requested)
                return result("finalWriteGuard")
            }
        }
        // No asynchronous hop or retry between fresh projection and CB request.
        var requestLedgerRejected=false
        guard let preparedWrite,requestOrdinaryWrite(preparedWrite,at:CaptureTiming.now,willRequest:{
            if let ordinaryCurrent, !ordinaryCurrent() {
                requestLedgerRejected=true
                return false
            }
            if let permit = preparation.ordinaryPermit {
                guard self.transport.recordOrdinaryTakeRequest(permit, at: requested) else {
                    requestLedgerRejected=true;return false
                }
            }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if self.transport.continuousOwnerGoverned {return true}
#endif
            self.actualTakeWrites += 1
            return true
        },sink:{
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if self.transport.continuousOwnerGoverned,let permit=preparation.ordinaryPermit {
                self.transport.continuousObserveActualTakeRequest(permit,at:CaptureTiming.now)
                self.actualTakeWrites+=1
            }
#endif
            radio.writeValue(payload, for: endpoint, type: .withoutResponse)
        }) else {discardOrdinaryWrite(preparedWrite);return result(requestLedgerRejected ? "ordinaryRequestLedgerRejected" : "ordinaryTakeWriteAuthority")}
        let returned = CaptureTiming.now
        let projection = A2TakeProjectionObservation(queryHost: now, evaluation: decision.evaluation,
            clock: .init(deviceID: deviceID, connection: generation, clock: clockAtDecision, writes: writesAtDecision))
        let tag = decision.evaluation.values["targetTagMs"].map { UInt32($0) }
        if ordinarySessionID != nil {
            ordinaryShot?.projection = projection; ordinaryShot?.requestedHost = requested
            ordinaryShot?.returnedHost = returned; ordinaryShot?.tag = tag
        } else {
            diagnosticTakeProjectionObservation = projection
            takeRequestedHost = requested; takeTag = tag
        }
        record("takeWriteRequested", at: requested, values: decision.evaluation.values.merging([
            "returnedHost": returned, "targetHost": preparation.targetHost,
            "remainingLeadMs": (preparation.targetHost-requested)*1000]) { _, new in new })
        return result("writeRequested", payload: payload, requested: requested, returned: returned)
    }

    // Closing an intentional suppression never consumes a transport permit.
    // Late/direct calls still check the immutable role and this terminal latch.
    func closeEmissionRun(permitID: UUID) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard emissionPermit?.runID == permitID else { return }
        emissionClosed = true
    }
    var takePermitCount: Int {
        ordinarySessionID == nil ? transport.statistics.takeWrites : ordinaryShotSnapshot?.generatedPermits ?? 0
    }
    var takeRequestCount: Int {
        ordinarySessionID == nil ? actualTakeWrites : ordinaryShotSnapshot?.actualRequests ?? 0
    }

    var projectionClockCapture: A2ProjectionClockCapture {
        dispatchPrecondition(condition: .onQueue(.main))
        return .init(deviceID: deviceID, connection: generation, clock: transport.shadowClock, writes: clockWriteHistory)
    }

    private func ordinaryFFE1Binding(_ shot: OrdinaryShotState) -> A2OrdinarySession.FFE1Binding? {
        guard let tag = shot.tag, let requested = shot.requestedHost else { return nil }
        return .init(permit: shot.permit, targetTag: tag, requestedHost: requested)
    }
    private func receiveOrdinaryFFE1(_ data: Data, callbackHost: Double, handledHost: Double) {
        ffiCount += 1
        guard let parsed = A2FFE1Observation.parse(data) else { ordinaryUnassignedFFE1 += 1; return }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let tag=UInt32(exactly:parsed.secondBCDValue/1000),parsed.secondBCDValue==UInt64(tag)*1000,
           let attributed=ordinaryWriteAuthority?.continuousAttribute(role:.secondary,generation:generation,
                tag:tag,callback:callbackHost,handled:handledHost) {
            switch attributed {
            case .active(let run):
                if ordinaryShot?.permit.runID==run {ordinaryShot?.matchedFFE1+=1;ffiMatching+=1}
                else {ordinaryUnassignedFFE1+=1}
            case .retired(let run):
                if let i=retiredOrdinaryShots.firstIndex(where:{$0.shot.permit.runID==run}) {
                    retiredOrdinaryShots[i].shot.matchedFFE1+=1;ffiMatching+=1
                } else {ordinaryUnassignedFFE1+=1}
            case .unassigned:ordinaryUnassignedFFE1+=1
            }
            return
        }
#endif
        ffiValid += 1
        // Every retired successful shot has a request/tag. If any is missing,
        // do not guess an index or attribute the notification to the new shot.
        let old = retiredOrdinaryShots.compactMap { ordinaryFFE1Binding($0.shot) }
        guard old.count == retiredOrdinaryShots.count else { ordinaryUnassignedFFE1 += 1; return }
        let attribution = A2OrdinarySession.attributeFFE1(secondBCDValue: parsed.secondBCDValue,
            callbackHost: callbackHost, handledHost: handledHost,
            active: ordinaryShot.flatMap(ordinaryFFE1Binding), retired: old)
        switch attribution {
        case .active:
            ordinaryShot?.matchedFFE1 += 1; ffiMatching += 1
            onFFE1?(data, callbackHost)
        case .retired(let index):
            retiredOrdinaryShots[index].shot.matchedFFE1 += 1; ffiMatching += 1
        case .unassigned:
            ordinaryUnassignedFFE1 += 1
        }
    }
    private func ordinaryShotEvidence(_ shot: OrdinaryShotState,
        transport state: A2OfficialTransportSession.OrdinaryShotSnapshot?) -> [String: Any] {
        ["runID": shot.permit.runID.uuidString, "ordinal": shot.permit.ordinal,
         "sessionID": shot.permit.sessionID.uuidString, "generation": shot.permit.peer.generation.uuidString,
         "attempted": shot.attempted, "generatedPermits": state?.generatedPermits as Any? ?? NSNull(),
         "actualRequests": state?.actualRequests as Any? ?? NSNull(),
         "requestedHost": shot.requestedHost as Any? ?? NSNull(),
         "returnedHost": shot.returnedHost as Any? ?? NSNull(),
         "targetTag": shot.tag as Any? ?? NSNull(), "matchingFFE1": shot.matchedFFE1,
         "physicalSynchronizationVerified": false, "rechargeVerified": false]
    }

    var evidence: [String: Any] {
        dispatchPrecondition(condition: .onQueue(.main))
        let s = transport.statistics
        var result: [String: Any] = ["schema": "coscam-dual-a2-peer-v1", "runID": observationRunID.uuidString,
            "deviceID": deviceID.uuidString, "generation": generation.uuidString,
            "phase": phase.rawValue, "failure": failureReason as Any? ?? NSNull(),
            "deadlineHost": deadlineHost, "numericNotifications": s.numericNotifications,
            "syncWrites": s.syncWrites, "timeWrites": s.timeWrites, "initialTimeWrites": s.initialTimeWrites,
            "takeWrites": actualTakeWrites, "transportTakePermits": s.takeWrites,
            "manualWrites": manualWrites, "powerWrites": powerWrites,
            "modeAndPowerAcknowledged": modeAndPowerAcknowledged,
            "commandDiagnostics": lowPowerDiagnostics.evidence,
            "expiredResponses": s.expiredResponses, "backpressureObservations": s.backpressureObservations,
            "regressingDeviceValues": s.regressingDeviceValues, "takeAttempted": takeAttempted,
            "ffe1Count": ffiCount, "ffe1CRCValid": ffiValid, "ffe1MatchingTag": ffiMatching,
            "lastProjection": lastProjection, "events": events, "eventDrops": eventDrops,
            "setupObservations": setupEvidence,
            "physicalSynchronizationVerified": false, "settingsACKIsReadback": false]
        if let ordinarySessionID {
            result["sessionID"] = ordinarySessionID.uuidString
            result["writeAuthority"] = ordinaryWriteAuthority?.evidence ?? [:]
            result["diagnosticTakeAttempted"] = takeAttempted
            result["takeAttempted"] = (ordinaryShot?.attempted ?? false) || retiredOrdinaryShots.contains { $0.shot.attempted }
            result["takeAttemptedScope"] = "any active or retained ordinary shot; see each shot for its own latch"
            result["constructionRunID"] = runID.uuidString
            result["activeOrdinaryShot"] = ordinaryShot.map { ordinaryShotEvidence($0, transport: ordinaryShotSnapshot) } as Any? ?? NSNull()
            result["retiredOrdinaryShots"] = retiredOrdinaryShots.map { ordinaryShotEvidence($0.shot, transport: $0.transport) }
            result["unassignedFFE1"] = ordinaryUnassignedFFE1
        }
        return result
    }

    private var wireReady: Bool {
        central?.state == .poweredOn && radio?.state == .connected && endpoints["FFF1"]?.properties.contains(.writeWithoutResponse) == true &&
        endpoints["FEC7"]?.properties.contains(.writeWithoutResponse) == true &&
        notificationOrder.allSatisfy { endpoints[$0]?.isNotifying == true }
    }
    private func active(at host: Double) -> Bool {
        guard isActive else { return false }
        guard host.isFinite, host < deadlineHost else { stop(reason: "deadline"); return false }
        guard UIApplication.shared.applicationState == .active else { stop(reason: "background"); return false }
        return true
    }
    private func record(_ kind: String, at host: Double, values: [String: Double] = [:]) {
        guard host.isFinite else { return }
        let finite = values.filter { $0.value.isFinite }
        if events.count < 96 { events.append(["kind": kind, "host": host, "values": finite]) }
        else { eventDrops += 1 }
        // Bounded, occasional events only; no I/O or caller re-entry in write turn.
        if let callback = onEvent { DispatchQueue.main.async { callback(kind, host, finite) } }
    }
    fileprivate func accepts(_ manager: CBCentralManager) -> Bool {
        guard isActive else {observeSetup(.centralDroppedInactive);return false}
        guard manager === central else {observeSetup(.centralDroppedManager);return false}
        return true
    }
    fileprivate func accepts(_ peripheral: CBPeripheral) -> Bool {
        guard isActive else {observeSetup(.peripheralDroppedInactive);return false}
        guard peripheral === radio,peripheral.identifier == deviceID else {
            observeSetup(.peripheralDroppedIdentity);return false
        }
        return true
    }
    fileprivate func stateChanged(_ manager: CBCentralManager) {
        let now=CaptureTiming.now
        guard accepts(manager), active(at: now) else { return }
        setupLastCentralState=manager.state.rawValue;observeSetup(.stateObserved)
        record("setupCentralState",at:now,values:["state":Double(manager.state.rawValue)])
        guard manager.state == .poweredOn else {
            // Initial state delivery may be unknown. Once a peripheral is
            // owned, resetting/unknown invalidates this generation permanently.
            if radio != nil || (manager.state != .unknown && manager.state != .resetting) {
                stop(reason: "bluetoothUnavailable")
            }
            return
        }
        guard radio == nil else {observeSetup(.candidateDuplicate);return}
        // Keep advertisement discovery. Existing system membership is an
        // additional exact candidate for the explicit continuous ordinary path.
        manager.scanForPeripherals(withServices:nil,options:[CBCentralManagerScanOptionAllowDuplicatesKey:false])
        observeSetup(.scanRequested);record("scanRequested",at:CaptureTiming.now)
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if continuousScope != nil { discoverSystemConnectedCandidate(manager) }
#endif
    }
    private func discoverSystemConnectedCandidate(_ manager:CBCentralManager) {
        guard accepts(manager),active(at:CaptureTiming.now),manager.state == .poweredOn,phase == .connecting,radio == nil else {return}
        guard !systemConnectedQueryIssued else {observeSetup(.systemQueryAlreadyIssued);return}
        systemConnectedQueryIssued=true;observeSetup(.systemQueryIssued)
        let returned=manager.retrieveConnectedPeripherals(withServices:
            [CBUUID(string:"FFF0"),CBUUID(string:"FEC0"),CBUUID(string:"FFE0")])
        systemConnectedReturnedCount=returned.count
        // ANY-service membership cannot grant settings/clock/Take authority.
        let exact=returned.filter{$0.identifier==deviceID}
        systemConnectedExactMatchCount=exact.count
        record("systemConnectedQuery",at:CaptureTiming.now,
            values:["returnedCount":Double(returned.count),"exactSelectedCount":Double(exact.count)])
        guard exact.count==1 else {
            observeSetup(exact.isEmpty ? .systemNoExactMatch:.systemAmbiguousExactMatch);return
        }
        observeSetup(.systemExactCandidate)
        adoptDiscoveryCandidate(exact[0],manager:manager,advertisedName:nil,origin:.systemConnected)
    }
    fileprivate func discovered(_ peripheral:CBPeripheral,advertisedName:String?,manager:CBCentralManager) {
        observeSetup(.advertisementObserved)
        if peripheral.identifier==deviceID {observeSetup(.advertisementExactCandidate)}
        adoptDiscoveryCandidate(peripheral,manager:manager,advertisedName:advertisedName,origin:.advertisement)
    }
    private func adoptDiscoveryCandidate(_ peripheral:CBPeripheral,manager:CBCentralManager,
        advertisedName:String?,origin:DiscoveryOrigin) {
        // One same-main path for advertising/system candidates: duplicate
        // callbacks cannot publish a second radio or issue a second connect.
        guard isActive else {observeSetup(.candidateInactive);return}
        guard manager === central else {observeSetup(.candidateWrongManager);return}
        guard manager.state == .poweredOn else {observeSetup(.candidateManagerNotPoweredOn);return}
        guard radio == nil else {observeSetup(.candidateDuplicate);return}
        guard phase == .connecting else {observeSetup(.candidateWrongPhase);return}
        guard peripheral.identifier==deviceID else {observeSetup(.candidateWrongID);return}
        guard active(at:CaptureTiming.now) else {return}
        if origin == .systemConnected {
            guard peripheral.state == .disconnected || peripheral.state == .connected else {
                observeSetup(.candidateSystemStateRejected);return
            }
        }
        let observed:String?
        switch origin {
        case .systemConnected:observed=peripheral.name // Never substitute remembered/advertised text.
        case .advertisement:observed=advertisedName ?? peripheral.name
        }
        guard let observed else {
            observeSetup(.candidateMissingName)
            if origin == .advertisement {stop(reason:"deviceNameChanged")}
            return // Optional system candidate rejection must leave ad discovery alive.
        }
        guard observed==name,FlashConnectionRoute.forName(observed) == .a2StagedDiagnostic else {
            observeSetup(.candidateNameOrRouteMismatch)
            if origin == .advertisement {stop(reason:"deviceNameChanged")}
            return
        }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if continuousScope != nil {
            guard ordinaryWriteAuthority?.continuousObserveConnectRequest(role:.secondary,generation:generation) == true else {
                // The peripheral can already be system-connected: do not publish
                // radio/delegate before our own one-connect authority is claimed.
                observeSetup(.connectClaimRejected);stop(reason:"continuousConnectRequestOwnership");return
            }
        }
#endif
        radio=peripheral;peripheral.delegate=bridge
        manager.stopScan()
        manager.connect(peripheral) // Own manager still needs its actual didConnect and existing full GATT path.
        observeSetup(.ownConnectRequested)
        record("connectRequested",at:CaptureTiming.now,
            values:["systemConnectedCandidate":origin == .systemConnected ? 1:0])
    }
    fileprivate func connected(_ peripheral: CBPeripheral, receivedHost: Double) {
        guard accepts(peripheral), active(at: CaptureTiming.now), phase == .connecting,
              receivedHost.isFinite, receivedHost <= CaptureTiming.now else { return }
        connectedHost = receivedHost
        if ordinaryWriteAuthorityRequired {
            guard ordinaryWriteAuthority?.bindOrigin(role:.secondary,generation:generation,origin:receivedHost,at:CaptureTiming.now) == true else {
                stop(reason:"ordinaryWriteOrigin");return
            }
        }
        phase = .subscribing
        record("connected", at: receivedHost)
        peripheral.discoverServices(["FFF0", "FEC0", "FFE0"].map { CBUUID(string: $0) })
    }
    fileprivate func services(_ peripheral: CBPeripheral, error: Error?) {
        guard accepts(peripheral), active(at: CaptureTiming.now), phase == .subscribing,
              error == nil, let services = peripheral.services else { stop(reason: "services"); return }
        let expected: Set<String> = ["FFF0", "FEC0", "FFE0"]
        let found = services.filter { expected.contains($0.uuid.uuidString) }
        guard found.count == 3, Set(found.map { $0.uuid.uuidString }) == expected, pendingServices.isEmpty,
              endpoints.isEmpty else { stop(reason: "serviceIdentity"); return }
        pendingServices = expected
        for service in found { peripheral.discoverCharacteristics(nil, for: service) }
    }
    fileprivate func characteristics(_ peripheral: CBPeripheral, service: CBService, error: Error?) {
        guard accepts(peripheral), active(at: CaptureTiming.now), phase == .subscribing,
              error == nil, pendingServices.remove(service.uuid.uuidString) != nil,
              peripheral.services?.contains(where: { $0 === service }) == true else { stop(reason: "characteristics"); return }
        let expected: [String: [String]] = ["FFF0": ["FFF1", "FFF4"], "FEC0": ["FEC7", "FEC8"], "FFE0": ["FFE1"]]
        for key in expected[service.uuid.uuidString] ?? [] {
            let matches = (service.characteristics ?? []).filter { $0.uuid.uuidString == key }
            guard matches.count == 1, endpoints[key] == nil else { stop(reason: "endpointIdentity"); return }
            let endpoint = matches[0]
            let valid = notificationOrder.contains(key) ? endpoint.properties.contains(.notify) : endpoint.properties.contains(.writeWithoutResponse)
            guard valid else { stop(reason: "endpointProperties"); return }
            endpoints[key] = endpoint
        }
        if pendingServices.isEmpty { subscribeNext(peripheral) }
    }
    private func subscribeNext(_ peripheral: CBPeripheral) {
        guard nextSubscription < notificationOrder.count,
              let endpoint = endpoints[notificationOrder[nextSubscription]] else { stop(reason: "subscriptionOrder"); return }
        peripheral.setNotifyValue(true, for: endpoint)
    }
    fileprivate func subscription(_ peripheral: CBPeripheral, characteristic: CBCharacteristic, error: Error?, notifying: Bool) {
        guard accepts(peripheral), active(at: CaptureTiming.now),
              endpoints[characteristic.uuid.uuidString] === characteristic else { return }
        guard error == nil, notifying else { stop(reason: "subscriptionsLost"); return }
        if transport.active { return }
        guard phase == .subscribing, nextSubscription < notificationOrder.count,
              characteristic.uuid.uuidString == notificationOrder[nextSubscription] else { stop(reason: "subscriptionOrder"); return }
        nextSubscription += 1
        if nextSubscription < notificationOrder.count { subscribeNext(peripheral); return }
        let now = CaptureTiming.now
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let scope=continuousScope,!transport.configureContinuousScope(scope) {stop(reason:"continuousClockScope");return}
#endif
        guard wireReady, let connectedHost, transport.start(generation: generation, connectedHost: connectedHost,
            now: now, sendInitialTimeOnce: true, ordinaryDualExactTagConsensus: ordinaryDualExactTagConsensus, ordinarySessionID: ordinarySessionID) else { stop(reason: "clockStart"); return }
        phase = .clock
        drain()
    }
    fileprivate func notification(_ peripheral: CBPeripheral, characteristic: CBCharacteristic, data: Data?,
                                  error: Error?, notifying: Bool, receivedHost: Double) {
        guard accepts(peripheral), active(at: CaptureTiming.now), transport.active,
              endpoints[characteristic.uuid.uuidString] === characteristic else { return }
        guard error == nil, notifying, let data else { stop(reason: "notificationError"); return }
        let now = CaptureTiming.now
        switch characteristic.uuid.uuidString {
        case "FFF4":
            lastClockCallback = receivedHost
            _ = transport.receiveClock(data, generation: generation, receivedHost: receivedHost, now: now, foreground: true)
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if let snapshot=transport.numericAdoptionSnapshot {
                ordinaryWriteAuthority?.continuousNumeric(role:.secondary,snapshot:snapshot,at:CaptureTiming.now)
            }
#endif
            drain()
        case "FEC8":
            if lowPower.receive(data, connection: generation, host: receivedHost, processedHost: now) {
                lowPowerDiagnostics.acknowledged(lowPower.phase == .prepared ? .power : .mode,
                    connection: generation, callbackHost: receivedHost, handledHost: now)
                record(lowPower.phase == .prepared ? "powerACK" : "modeACK", at: receivedHost, values: ["handledHost": now])
                if lowPower.ready(connection: generation) {
                    modeAndPowerAcknowledged = true
                    phase = .ready; preparationWork?.cancel(); preparationWork = nil
                }
                drain()
            }
        case "FFE1":
            if ordinarySessionID != nil {
                receiveOrdinaryFFE1(data, callbackHost: receivedHost, handledHost: now)
                return
            }
            ffiCount += 1
            if let parsed = A2FFE1Observation.parse(data) {
                ffiValid += 1
                let matches = takeRequestedHost.map { receivedHost >= $0 } == true &&
                    (takeTag.map { parsed.secondBCDValue == UInt64($0)*1000 } ?? false)
                if matches { ffiMatching += 1 }
                if ffiCount <= 8 { record("ffe1", at: receivedHost, values: [
                    "firstBCD": Double(parsed.firstBCDValue), "secondBCD": Double(parsed.secondBCDValue),
                    "matchingTag": matches ? 1 : 0, "handledHost": now]) }
            }
            onFFE1?(data, receivedHost)
        default: break
        }
    }
    fileprivate func readyToWrite(_ peripheral: CBPeripheral) {
        guard accepts(peripheral) else { return }
        capacityReadyHistory.record(at: CaptureTiming.now)
        drain()
    }
    private func drain() {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if ordinaryWriteAuthority?.continuousNoPhotoClosePending == true {return}
#endif
        let now = CaptureTiming.now
        guard active(at: now), transport.active else {
            if isActive && transport.phase == .stopped { stop(reason: "transportStopped") }; return
        }
        guard wireReady, let radio, let endpoint = endpoints["FFF1"], let control = endpoints["FEC7"] else {
            stop(reason: "wireInvalidated"); return
        }
        if lowPower.phase == .idle, transport.statistics.initialTimeWrites == 1,
           transport.statistics.numericNotifications >= 10,
           (transport.ordinaryDualExactTagConsensus
                ? transport.shadowClock.preparationQuality(at: now).ready
                : transport.readinessSnapshot(at: now).usable) {
            guard deadlineHost - now > 3, lowPower.request(connection: generation, now: now) else {
                stop(reason: "preparationStart"); return
            }
            lowPowerDiagnostics.start(connection: generation, requestedHost: now, deadlineHost: now + 1)
            preparationDeadline = now + 1; phase = .preparing
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isActive, !self.lowPower.ready(connection: self.generation) else { return }
                self.stop(reason: "preparationDeadline")
            }
            preparationWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
            record("preparationRequested", at: now, values: ["deadlineHost": now+1])
        }
        if lowPower.phase == .needsMode || lowPower.phase == .needsPower {
            let current = CaptureTiming.now
            guard let limit = preparationDeadline, current < limit,
                  radio.maximumWriteValueLength(for: .withoutResponse) >= 4 else {
                stop(reason: "preparationExpiredOrMTU"); return
            }
            let capacity = radio.canSendWriteWithoutResponse
            lowPowerDiagnostics.capacity(lowPower.phase == .needsMode ? .mode : .power,
                connection: generation, available: capacity, at: current)
            if capacity {
                let mode = lowPower.phase == .needsMode
                let payload = mode ? lowPower.requestMode(connection: generation, now: current) :
                    lowPower.requestPower(connection: generation, now: current)
                let preparedWrite=payload.map { _ in prepareOrdinaryWrite(mode ? .mode : .power,at:current) }
                defer {discardOrdinaryWrite(preparedWrite)}
                guard let payload else { discardOrdinaryWrite(preparedWrite);stop(reason: "preparationPermit"); return }
                guard let preparedWrite,requestOrdinaryWrite(preparedWrite,at:CaptureTiming.now,sink:{
                    radio.writeValue(payload, for: control, type: .withoutResponse)
                }) else {discardOrdinaryWrite(preparedWrite);stop(reason:"ordinaryControlWriteAuthority");return}
                if mode { manualWrites += 1 } else { powerWrites += 1 }
                let returnedHost = CaptureTiming.now
                lowPowerDiagnostics.wrote(mode ? .mode : .power, connection: generation,
                    requestedHost: current, returnedHost: returnedHost,
                    requestedHostScope: "existingDrainDecisionHost before permit/payload; not precise CB request, HCI or optical pulse")
                record(mode ? "manualWrite" : "power128Write", at: current, values: ["returnedHost": returnedHost])
            }
        }
        // Re-read capacity after a settings request; no ACK-state retransmission.
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        let generationScoped = continuousScope != nil
        let generationAuthority = ordinaryWriteAuthority
#endif
        if let write = transport.takeWrite(generation: generation, now: CaptureTiming.now, foreground: true,
            canSend: radio.canSendWriteWithoutResponse, maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse),
            generationAdmission:{command,initial,_ in
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
                guard generationScoped else {return .allow}
                guard let authority=generationAuthority else {return .rejected}
                return authority.continuousGenerationAdmission(role:.secondary,
                    command:command == .sync ? .sync:initial ? .initialTime:.time,at:CaptureTiming.now)
#else
                return .allow
#endif
            }) {
            let requested = CaptureTiming.now
            let preparedWrite=prepareOrdinaryWrite(write.command == .sync ? .sync : write.isInitialTime ? .initialTime : .time,
                at:write.generatedHost)
            guard requestOrdinaryWrite(preparedWrite,at:CaptureTiming.now,sink:{
                radio.writeValue(write.payload, for: endpoint, type: .withoutResponse)
            }) else {discardOrdinaryWrite(preparedWrite);stop(reason:"ordinaryClockWriteAuthority");return}
            let returned = CaptureTiming.now
            clockWriteHistory.append(.init(command: write.command == .sync ? .sync : .time, payload: write.payload,
                tagHost: write.generatedHost, requestedHost: requested, returnedHost: returned),
                isInitialTime: write.isInitialTime, numericNotifications: transport.statistics.numericNotifications)
            var values = ["generatedHost": write.generatedHost, "returnedHost": returned,
                "numericNotifications": Double(transport.statistics.numericNotifications),
                "timeWrites": Double(transport.statistics.timeWrites)]
            if let text = String(data: write.payload, encoding: .ascii),
               let tag = UInt32(text.split(separator: ",")[0]) { values["sentTagMs"] = Double(tag) }
            if write.command == .sync {
                record("syncWrite", at: requested, values: values)
                scheduleInitialTime()
            } else if write.isInitialTime || transport.statistics.timeWrites.isMultiple(of: 32) {
                lastProjection = transport.shadowClock.snapshot(at: requested).values
                values.merge(lastProjection) { _, new in new }
                if let lastClockCallback { values["lastClockCallbackHost"] = lastClockCallback }
                record(write.isInitialTime ? "initialTimeWrite" : "timeWindow", at: requested, values: values)
            }
        }
        if transport.phase == .stopped { stop(reason: "transport_" + (transport.stop?.rawValue ?? "stopped")) }
    }
    private func scheduleInitialTime() {
        guard initialWork == nil, let due = transport.initialTimeDueHost else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.active(at: CaptureTiming.now) else { return }
            self.initialWork = nil
            _ = self.transport.queueInitialTime(generation: self.generation, now: CaptureTiming.now, foreground: true)
            self.drain()
            guard self.isActive, self.transport.statistics.initialTimeWrites == 0 else { return }
            let expiry = DispatchWorkItem { [weak self] in
                guard let self, self.isActive, self.transport.statistics.initialTimeWrites == 0 else { return }
                self.stop(reason: "initialTimeExpired")
            }
            self.initialWork = expiry
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due + A2OfficialTransportSession.responseLifetime - CaptureTiming.now), execute: expiry)
        }
        initialWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due-CaptureTiming.now), execute: work)
    }
}

// Immutable peer ownership. Old callbacks cannot be delivered to a replacement
// peer; a stopped peer never re-enters its state machine.
private final class A2DualPeerBridge: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private weak var owner: A2DualPeer?
    private let setupReceiptLock=NSLock()
    private var centralReceived=0,peripheralReceived=0
    private var receiptSaturated=false
    init(owner:A2DualPeer) {self.owner=owner}
    private func received(central:Bool) {
        setupReceiptLock.lock();defer{setupReceiptLock.unlock()}
        if central {if centralReceived<Int.max {centralReceived+=1}else{receiptSaturated=true}}
        else {if peripheralReceived<Int.max {peripheralReceived+=1}else{receiptSaturated=true}}
    }
    var setupCallbackCounts:[String:Int] {
        setupReceiptLock.lock();defer{setupReceiptLock.unlock()}
        return ["centralReceived":centralReceived,"peripheralReceived":peripheralReceived,"saturated":receiptSaturated ? 1:0]
    }
    private func deliver(_ central:CBCentralManager,_ body:@escaping @MainActor (A2DualPeer)->Void) {
        received(central:true)
        DispatchQueue.main.async { [weak self] in
            guard let owner=self?.owner else {return}
            owner.observeSetup(.centralMainDelivered)
            guard owner.accepts(central) else {return}
            owner.observeSetup(.centralMainAccepted);body(owner)
        }
    }
    private func deliver(_ peripheral:CBPeripheral,_ body:@escaping @MainActor (A2DualPeer)->Void) {
        received(central:false)
        DispatchQueue.main.async { [weak self] in
            guard let owner=self?.owner else {return}
            owner.observeSetup(.peripheralMainDelivered)
            guard owner.accepts(peripheral) else {return}
            owner.observeSetup(.peripheralMainAccepted);body(owner)
        }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) { deliver(central) { $0.stateChanged(central) } }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        deliver(central) { $0.discovered(peripheral,advertisedName:name,manager:central) }
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let host = CaptureTiming.now
        deliver(central) { if $0.accepts(peripheral) { $0.connected(peripheral, receivedHost: host) } }
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        deliver(central) { if $0.accepts(peripheral) { $0.stop(reason: "connectionFailed") } }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        deliver(central) { if $0.accepts(peripheral) { $0.stop(reason: "disconnected") } }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        deliver(peripheral) { $0.services(peripheral, error: error) }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        deliver(peripheral) { $0.characteristics(peripheral, service: service, error: error) }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let notifying = characteristic.isNotifying
        deliver(peripheral) { $0.subscription(peripheral, characteristic: characteristic, error: error, notifying: notifying) }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let host = CaptureTiming.now, data = characteristic.value.map { Data($0) }, notifying = characteristic.isNotifying
        deliver(peripheral) { $0.notification(peripheral, characteristic: characteristic, data: data, error: error, notifying: notifying, receivedHost: host) }
    }
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) { deliver(peripheral) { $0.readyToWrite(peripheral) } }
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        deliver(peripheral) { $0.stop(reason: "servicesInvalidated") }
    }
    func peripheralDidUpdateName(_ peripheral: CBPeripheral) {
        let name = peripheral.name
        deliver(peripheral) { if name != $0.name { $0.stop(reason: "deviceNameChanged") } }
    }
}

