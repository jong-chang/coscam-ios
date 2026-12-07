import Foundation
#if !COSCAM_A2_GROUP_LANE_HOST_TEST && !COSCAM_A2_GROUP_LANE_ADAPTER_STUB_TEST
@preconcurrency import CoreBluetooth
import UIKit
#endif

// Clock entry plus a separate typed N capture-capability sink. There is no Test,
// camera, UserDefaults, or photo-store API in this file. Clock-ready
// never means capture-ready, physical synchronization, or settings readback.
// A2OfficialNotification/A2ConnectionClock/A2ClockProjection and the protocol
// lifetimes below are the genuine existing clock implementation. The old
// pair-specific A2OfficialTransportSession and A2DualPeer remain unchanged.
enum A2GroupClockWriteKind: String, Sendable { case sync, initialTime, maintenanceTime }

struct A2GroupClockWriteRequest: Equatable, Sendable {
    let id: UUID, role: Int, deviceID: UUID, generation: UUID, clockEpoch: UUID
    let kind: A2GroupClockWriteKind
    let payload: Data
    let generatedHost: Double, expiryHost: Double
    let sourceNumericSequence: UInt64?, sourceCallbackHost: Double?
}

// A pending Numeric descriptor, not a provider permit or write ticket.
// Only the same synchronous Coordinator frame may ask the Lane to generate it.
struct A2GroupWarmMaintenanceSeed:Equatable,Sendable {
    let role:Int,deviceID:UUID,generation:UUID,clockEpoch:UUID
    let sourceNumericSequence:UInt64,sourceCallbackHost:Double,expiryHost:Double
    func matches(_ r:A2GroupClockWriteRequest)->Bool {
        r.kind == .maintenanceTime && r.role==role && r.deviceID==deviceID && r.generation==generation &&
            r.clockEpoch==clockEpoch && r.sourceNumericSequence==sourceNumericSequence &&
            r.sourceCallbackHost==sourceCallbackHost && r.expiryHost==expiryHost
    }
}
enum A2GroupMaintenanceAuthorizationResult {
    case useGeneratedOrder,notGenerated
    case authorized(Bool,A2GroupClockWriteRequest)
}
// This result is a host enqueue result only. An authorization that has not
// called sink cannot manufacture a returned write or a fresh clock sample.
enum A2GroupClockWriteResult: String, Sendable {
    case returned, denied, expired, duplicateSink, authorizationMismatch, invalidatedDuringWrite, unknown, pausedWithoutRequest, discardedUnrequested
}

struct A2GroupLaneWriteReceipt: Sendable {
    let request: A2GroupClockWriteRequest
    let requestedHost: Double?, returnedHost: Double?
    let result: A2GroupClockWriteResult
}

// Foundation state used by the actual CB adapter and the finite host tests.
// Connection/generation counters never reset when only clockEpoch changes.
struct A2GroupPeripheralLaneState: Sendable {
    enum Phase: String, Sendable { case idle, discovering, connecting, subscribing, linked, clock, paused, stopping, stopped, quarantined }
    enum CandidateOrigin: String, Sendable { case advertisement, systemConnected }
    enum CandidateState: Sendable { case disconnected, connected, connecting, disconnecting }
    enum Adoption: Equatable { case claimed, ignored(String), terminal(String) }
    struct Binding: Equatable, Sendable {
        let role: Int, deviceID: UUID, generation: UUID
        let connectedHost: Double, physicalDeadlineHost: Double
    }
    struct ClockSnapshot: Sendable {
        let role: Int, deviceID: UUID, generation: UUID, clockEpoch: UUID
        let connectedHost: Double, epochStartedHost: Double, deadlineHost: Double
        let clock: A2ClockProjection
        let syncWrites: Int, initialTimeWrites: Int, numericNotifications: Int
        let postInitialNumericNotifications: Int
        let lastNumericSequence: UInt64?, lastNumericCallbackHost: Double?, lastNumericHandledHost: Double?
        let initialTimeReturnedHost: Double?
        let clockProofEligible: Bool, clockProofIneligibilityReason: String?
        let protocolReplyDrainVerified: Bool
        let generationWriteRequests: UInt64, generationWriteReturns: UInt64
    }
    struct Disconnection: Equatable, Sendable {
        enum Source: String, Sendable { case didDisconnectCallback, didFailToConnectCallback, neverConnected, peripheralStateDisconnected }
        let source: Source, role: Int, deviceID: UUID, generation: UUID
        let observedHost: Double, connectRequests: Int
    }
    private struct Pending: Sendable {
        let kind: A2GroupClockWriteKind, expiryHost: Double
        var sourceNumericSequence: UInt64? = nil
        var sourceCallbackHost: Double? = nil
    }
    let role: Int, deviceID: UUID, generation: UUID, name: String
    private(set) var phase: Phase = .idle
    private(set) var reason: String?
    private(set) var startedHost: Double?
    private(set) var physicalDeadlineHost: Double?
    private(set) var connectedHost: Double?
    private(set) var connectRequests = 0
    private(set) var systemQueryIssued = false
    private(set) var clockEpoch: UUID?
    private(set) var epochStartedHost: Double?
    private(set) var clock = A2ClockProjection()
    private(set) var syncWrites = 0, initialTimeWrites = 0, numericNotifications = 0
    private(set) var generationWriteRequests: UInt64 = 0, generationWriteReturns: UInt64 = 0
    private(set) var receipts: [A2GroupLaneWriteReceipt] = []
    // Always export the most recent result, including a fault after historical
    // storage saturates. The first 96 records remain unchanged as context.
    private(set) var lastWriteReceipt: A2GroupLaneWriteReceipt?
    private(set) var unresolvedWriteReceipt: A2GroupLaneWriteReceipt?
    private(set) var receiptDrops = 0
    // Plain first-failure value; clearClock/stop never overwrite or clear it.
    private(set) var firstAuthorizationFailure:A2GroupLaneAuthorizationFailure?
    mutating func preserveFirstAuthorizationFailure(_ value:A2GroupLaneAuthorizationFailure){
        guard firstAuthorizationFailure==nil,value.role==role,value.generation==generation else{return}
        firstAuthorizationFailure=value
    }
    private(set) var disconnection: Disconnection?
    private(set) var initialTimeDueHost: Double?
    private var initialTimeQueued = false
    private var epochHistory: Set<UUID> = []
    private var lastHost: Double?
    private var lastClockCallbackHost: Double?
    private var lastNumericHandledHost: Double?
    private var initialTimeReturnedHost: Double?
    private var postInitialNumericNotifications = 0
    private(set) var clockCausalObservation:A2ClockCausalLaneRecorder?
    mutating func activateClockCausalObservation(){
        guard clockCausalObservation==nil else{return}
        clockCausalObservation = .init(role:role,deviceID:deviceID,generation:generation)
    }
    mutating func setClockCausalPhase(_ value:A2ClockCausalPhase){clockCausalObservation?.setPhase(value)}
    private var pending: Pending?
    private var prepared: A2GroupClockWriteRequest?
    private var inFlight: (request: A2GroupClockWriteRequest, requested: Double)?
    private var captureInFlight:(request:A2GroupCaptureWriteRequest,requested:Double)?
    private var captureRequestIDs=Set<UUID>(),captureTakeRuns=Set<UUID>()
    #if COSCAM_A2_UNLIT_SETTINGS_PROBE && COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    private var unlitWriteInFlight:UUID?,unlitDiagnosticMode=false
    private(set) var unlitUnsentWriteClaims=0
    mutating func claimUnlitDiagnosticMode()->Bool {
        guard phase == .idle,!unlitDiagnosticMode else{return false};unlitDiagnosticMode=true;return true
    }
    mutating func unlitWriteRequested(id:UUID,at host:Double)->Bool {
        guard unlitDiagnosticMode,current(at:host),phase == .linked,clockEpoch==nil,!writePending,unlitWriteInFlight==nil,
              generationWriteRequests<16384 else{return false}
        unlitWriteInFlight=id;generationWriteRequests+=1;return true
    }
    mutating func unlitWriteReturned(id:UUID,at host:Double)->Bool {
        guard current(at:host),phase == .linked,unlitWriteInFlight==id else{return false}
        unlitWriteInFlight=nil;generationWriteReturns+=1;return true
    }
    mutating func unlitWriteUnknown() {unlitWriteInFlight=nil;captureWriteUnknown=true}
    mutating func unlitWriteNotSent(id:UUID) {
        guard unlitWriteInFlight==id else{return};unlitWriteInFlight=nil;unlitUnsentWriteClaims+=1
    }
    #endif
    private(set) var captureWriteUnknown=false
    private(set) var lastCaptureReceipt:A2GroupCaptureWriteReceipt?
    private var lastReturnedRequestID: UUID?
    private var pausedAuthorizationRequestID: UUID?
    private struct ExpiredUnrequestedDiscard:Sendable {
        let request:A2GroupClockWriteRequest,acceptedHost:Double,writeRequests:UInt64
    }
    private var expiredUnrequestedDiscard:ExpiredUnrequestedDiscard?
    private var captureRepliesSuspended=false
    private var connectionClock: A2ConnectionClock?
    private(set) var rejectedCallbacks = 0
    // Bounded local resource controls, not a Bluetooth connection-count claim.
    static let maximumRetainedReceipts = 96
    static let maximumClockEpochs = 32
    var binding: Binding? {
        guard let connectedHost, let deadline = physicalDeadlineHost else { return nil }
        return .init(role: role, deviceID: deviceID, generation: generation,
            connectedHost: connectedHost, physicalDeadlineHost: deadline)
    }
    private var unlitWritePending:Bool {
        #if COSCAM_A2_UNLIT_SETTINGS_PROBE && COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        return unlitWriteInFlight != nil
        #else
        return false
        #endif
    }
    var writePending: Bool { pending != nil || prepared != nil || inFlight != nil || captureInFlight != nil || unlitWritePending }
    var uncertainWrite: Bool { inFlight != nil || captureInFlight != nil || captureWriteUnknown || phase == .quarantined || unlitWritePending }

    init?(role: Int, deviceID: UUID, name: String, generation: UUID = UUID()) {
        guard role >= 0, !name.isEmpty, name.utf8.count <= 256,
              name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        self.role=role; self.deviceID=deviceID; self.name=name; self.generation=generation
    }
    @discardableResult mutating func start(at host: Double, physicalDeadline: Double) -> Bool {
        guard phase == .idle, host.isFinite, host >= 0, physicalDeadline.isFinite,
              physicalDeadline > host, physicalDeadline-host <= 120 else { return false }
        phase = .discovering; startedHost=host; lastHost=host; physicalDeadlineHost=physicalDeadline
        return true
    }
    @discardableResult mutating func claimSystemQuery(at host: Double) -> Bool {
        guard current(at: host), phase == .discovering, !systemQueryIssued else { return false }
        systemQueryIssued=true; return true
    }
    mutating func candidate(device: UUID, observedName: String?, routeValid: Bool,
        state: CandidateState, origin: CandidateOrigin, at host: Double) -> Adoption {
        guard current(at: host), phase == .discovering, connectRequests == 0 else { return .ignored("inactiveOrAlreadyClaimed") }
        guard device == deviceID else { return .ignored("foreignDevice") }
        if origin == .systemConnected, state != .connected && state != .disconnected { return .ignored("systemState") }
        guard observedName == name, routeValid else {
            if origin == .systemConnected { return .ignored("systemNameOrRoute") }
            stop(reason: "selectedNameOrRouteChanged", at: host); return .terminal("selectedNameOrRouteChanged")
        }
        // Claim before publishing a peripheral/delegate or issuing connect.
        connectRequests=1; phase = .connecting; return .claimed
    }
    @discardableResult mutating func didConnect(device: UUID, callbackHost: Double, handledHost: Double) -> Bool {
        guard current(at: handledHost), phase == .connecting, device == deviceID,
              connectedHost == nil, let startedHost, callbackHost.isFinite,
              callbackHost >= startedHost, callbackHost <= handledHost else { rejectedCallbacks += 1; return false }
        connectedHost=callbackHost; phase = .subscribing; return true
    }
    @discardableResult mutating func subscriptionsReady(at host: Double) -> Bool {
        guard current(at: host), phase == .subscribing, connectedHost != nil else { return false }
        phase = .linked; return true
    }
    @discardableResult mutating func beginClock(epoch: UUID, at host: Double, wireReady: Bool) -> Bool {
        #if COSCAM_A2_UNLIT_SETTINGS_PROBE && COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        guard !unlitDiagnosticMode else{return false}
        #endif
        guard current(at: host), phase == .linked || phase == .paused,
              wireReady, inFlight == nil, prepared == nil, pending == nil,
              !epochHistory.contains(epoch), epochHistory.count < Self.maximumClockEpochs,
              let connectedHost, let deadline = physicalDeadlineHost,
              let source = A2ConnectionClock(generation: generation, originHost: connectedHost, expiryHost: deadline) else { return false }
        // Same physical origin/deadline and generation. Only the observation
        // epoch is fresh. The caller's generation write budget remains shared.
        epochHistory.insert(epoch); clockEpoch=epoch; epochStartedHost=host
        connectionClock=source; clock.start(generation: generation, originHost: connectedHost)
        syncWrites=0; initialTimeWrites=0; numericNotifications=0
        lastClockCallbackHost=nil;lastNumericHandledHost=nil;initialTimeReturnedHost=nil;postInitialNumericNotifications=0
        initialTimeDueHost=nil; initialTimeQueued=false
        pausedAuthorizationRequestID=nil
        pending = .init(kind: .sync, expiryHost: min(host+A2OfficialTransportSession.initialWriteLifetime,deadline))
        phase = .clock; reason=nil; return true
    }
    @discardableResult mutating func queueInitialTime(at host: Double) -> Bool {
        guard current(at: host), phase == .clock, syncWrites == 1, !initialTimeQueued,
              let due=initialTimeDueHost, host >= due else { return false }
        guard host < due+A2OfficialTransportSession.responseLifetime else { stop(reason:"initialTimeExpired",at:host);return false }
        initialTimeQueued=true
        pending = .init(kind:.initialTime,expiryHost:min(due+A2OfficialTransportSession.responseLifetime,physicalDeadlineHost!))
        return true
    }
    @discardableResult mutating func receiveClock(_ data: Data, generation callbackGeneration: UUID,
        epoch callbackEpoch: UUID?, callbackHost: Double, handledHost: Double) -> Bool {
        guard current(at: handledHost), phase == .clock, callbackGeneration == generation,
              callbackEpoch == clockEpoch, let epochStart=epochStartedHost,
              callbackHost.isFinite, callbackHost >= epochStart, callbackHost <= handledHost,
              lastClockCallbackHost.map({ callbackHost >= $0 }) ?? true,
              syncWrites == 1, let value=A2OfficialNotification.clockMilliseconds(data) else { rejectedCallbacks += 1; return false }
        lastClockCallbackHost=callbackHost
        lastNumericHandledHost=handledHost
        numericNotifications += 1
        // Callback-epoch scoping is host evidence, not an echoed wire epoch.
        // A2 numeric notifications cannot prove physical one-way latency.
        // No maintenance authority is requested before the real initial-Time
        // sink returns. Earlier numeric samples remain telemetry only; they do
        // not populate the fresh post-bootstrap projection or create a reply.
        guard initialTimeWrites == 1,let initialReturned=initialTimeReturnedHost,
              callbackHost >= initialReturned else { return true }
        // Numeric replies carry no wire epoch or request identity. After a
        // same-generation pause, an old response can first reach this bridge
        // only after the new bootstrap. Do not promote such host-labelled data
        // into a new clock proof. A real protocol drain/barrier is not known.
        if epochHistory.count==1 {
            clock.observe(device:value,generation:generation,callbackHost:callbackHost,handledHost:handledHost)
            if let origin=connectedHost {clockCausalObservation?.observeNumeric(device:value,callbackHost:callbackHost,handledHost:handledHost,originHost:origin,repliesSuspended:captureRepliesSuspended)}
        }
        postInitialNumericNotifications += 1
        if captureRepliesSuspended {return true}
        if pending?.kind == .initialTime { return true }
        guard handledHost-callbackHost < A2OfficialTransportSession.responseLifetime else {
            clockCausalObservation?.observeLateNumericRefusal(callbackHost:callbackHost,handledHost:handledHost)
            return false
        }
        if let prior=pending,prior.kind == .maintenanceTime {
            clockCausalObservation?.time("pendingReplaced",host:handledHost,sourceNumericSequence:prior.sourceNumericSequence,
                sourceCallbackHost:prior.sourceCallbackHost,expiryHost:prior.expiryHost,clockEpoch:clockEpoch)
        }
        pending = .init(kind:.maintenanceTime,expiryHost:min(callbackHost+A2OfficialTransportSession.responseLifetime,physicalDeadlineHost!),
            sourceNumericSequence:UInt64(exactly:numericNotifications),sourceCallbackHost:callbackHost)
        return true
    }
    func warmMaintenanceSeed(at host:Double,canSend:Bool)->A2GroupWarmMaintenanceSeed? {
        guard phase == .clock,prepared==nil,inFlight==nil,let pending,pending.kind == .maintenanceTime,
              let epoch=clockEpoch,host.isFinite,lastHost.map({host >= $0}) == true,host<pending.expiryHost,canSend,
              let sequence=pending.sourceNumericSequence,let callback=pending.sourceCallbackHost else{return nil}
        return .init(role:role,deviceID:deviceID,generation:generation,clockEpoch:epoch,
            sourceNumericSequence:sequence,sourceCallbackHost:callback,expiryHost:pending.expiryHost)
    }
    mutating func prepareWrite(at host: Double, canSend: Bool, maximumLength: Int) -> A2GroupClockWriteRequest? {
        guard current(at: host), phase == .clock, prepared == nil, inFlight == nil,
              let pending, let epoch=clockEpoch else { return nil }
        guard host < pending.expiryHost else {
            if pending.kind == .maintenanceTime {clockCausalObservation?.time("pendingExpired",host:host,
                sourceNumericSequence:pending.sourceNumericSequence,sourceCallbackHost:pending.sourceCallbackHost,expiryHost:pending.expiryHost,clockEpoch:clockEpoch)}
            self.pending=nil
            if pending.kind != .maintenanceTime { stop(reason:"clockWriteExpired",at:host) }
            return nil
        }
        guard canSend else {
            if pending.kind == .maintenanceTime {clockCausalObservation?.time("canSendDeferral",host:host,
                sourceNumericSequence:pending.sourceNumericSequence,sourceCallbackHost:pending.sourceCallbackHost,expiryHost:pending.expiryHost,clockEpoch:clockEpoch)}
            return nil
        }
        guard let ms=connectionClock?.milliseconds(at:host,generation:generation) else {stop(reason:"invalidClock",at:host);return nil}
        let verb = pending.kind == .sync ? "Sync" : "Time"
        let bytes=Data("\(ms),\(verb)".utf8)
        guard bytes.count <= maximumLength else {stop(reason:"payloadTooLarge",at:host);return nil}
        let request=A2GroupClockWriteRequest(id:UUID(),role:role,deviceID:deviceID,generation:generation,
            clockEpoch:epoch,kind:pending.kind,payload:bytes,generatedHost:host,expiryHost:pending.expiryHost,
            sourceNumericSequence:pending.sourceNumericSequence,sourceCallbackHost:pending.sourceCallbackHost)
        self.pending=nil; prepared=request
        if request.kind == .maintenanceTime {clockCausalObservation?.time("generated",host:host,request:request)}
        return request
    }
    mutating func suspendClockRepliesAfterCapture()->Bool {
        guard phase == .clock,inFlight==nil,prepared==nil,captureInFlight==nil,!captureWriteUnknown else{return false}
        if pending?.kind == .initialTime || pending?.kind == .sync {return false}
        pending=nil;captureRepliesSuspended=true
        clockCausalObservation?.setReplySuspension(captureRepliesSuspended)
        return true
    }
    // Must run immediately BEFORE CBPeripheral.writeValue. The host request is
    // already uncertain at this irreversible boundary until returned is joined.
    @discardableResult mutating func claimSink(_ request: A2GroupClockWriteRequest, at host: Double) -> Bool {
        guard current(at:host),canClaimSink(request,at:host) else { return false }
        prepared=nil; inFlight=(request,host); generationWriteRequests += 1
        if request.kind == .maintenanceTime {clockCausalObservation?.time("requested",host:host,request:request)}
        return true
    }
    func claimIdentityCurrent(_ request:A2GroupClockWriteRequest)->Bool {
        phase == .clock && prepared == request && inFlight == nil && captureInFlight == nil && !captureWriteUnknown && generationWriteRequests<16384 &&
              request.generation == generation && request.clockEpoch == clockEpoch &&
              request.role == role && request.deviceID == deviceID
    }
    func canClaimSink(_ request:A2GroupClockWriteRequest,at host:Double)->Bool {
        clockSinkDecision(request,at:host) == .passed
    }
    func clockSinkDecision(_ request:A2GroupClockWriteRequest,at host:Double)->A2GroupLaneAuthorizationFailure.Leaf {
        guard claimIdentityCurrent(request) else{return .claimIdentity}
        guard host.isFinite,host >= request.generatedHost,host < request.expiryHost else{return .hostWindow}
        return .passed
    }
    // One-shot proof for this prepared request, before any local sink claim.
    // Foreign requests cannot advance the lane clock or clear a different write.
    mutating func acceptExpiredUnrequestedDiscard(_ r:A2GroupClockWriteRequest,at host:Double,
                                                  unchangedWriteRequests:UInt64)->Bool {
        expiredUnrequestedDiscardDecision(r,at:host,unchangedWriteRequests:unchangedWriteRequests) == .passed
    }
    mutating func expiredUnrequestedDiscardDecision(_ r:A2GroupClockWriteRequest,at host:Double,
                                                    unchangedWriteRequests:UInt64)->A2GroupLaneAuthorizationFailure.Leaf {
        guard expiredUnrequestedDiscard==nil else{return .acceptTokenPresent}
        guard pausedAuthorizationRequestID==nil else{return .acceptPaused}
        guard r.kind == .maintenanceTime else{return .acceptKind}
        guard claimIdentityCurrent(r) else{return .acceptIdentity}
        guard lastReturnedRequestID != r.id else{return .acceptReturned}
        guard generationWriteRequests==unchangedWriteRequests else{return .acceptCounter}
        guard host.isFinite,host>=r.generatedHost,host>=r.expiryHost else{return .acceptHostWindow}
        guard current(at:host) else{return .acceptCurrent}
        expiredUnrequestedDiscard = .init(request:r,acceptedHost:host,writeRequests:unchangedWriteRequests)
        return .passed
    }
    // Explicit capture sink; capabilities come only from the N capture entry.
    func canClaimCapture(_ r:A2GroupCaptureWriteRequest,at host:Double)->Bool {
        guard phase == .clock,!writePending,!captureWriteUnknown,epochHistory.count==1,
              r.role==role,r.deviceID==deviceID,r.generation==generation,r.clockEpoch==clockEpoch,
              host.isFinite,host>=r.generatedHost,host<r.expiryHost,
              let deadline=physicalDeadlineHost,host<deadline,generationWriteRequests<16384,
              !captureRequestIDs.contains(r.id),r.photoID>0,r.preparationEpoch>0,!r.candidate.isEmpty else{return false}
        if case .take = r.command {
            return r.planID != nil && r.targetHost.map{host<$0} == true && !captureTakeRuns.contains(r.runID)
        }
        return r.planID==nil && r.targetHost==nil
    }
    // R25 diagnostics only: names the first failing term of canClaimCapture, in its order.
    // Read after a refusal for the evidence; it never gates or changes any state.
    func canClaimCaptureDetail(_ r:A2GroupCaptureWriteRequest,at host:Double)->String? {
        guard phase == .clock else{return "phase.\(phase)"}
        if writePending {
            if pending != nil {return "writePending.pending"}
            if prepared != nil {return "writePending.prepared"}
            if inFlight != nil {return "writePending.inFlight"}
            if captureInFlight != nil {return "writePending.captureInFlight"}
            return "writePending.unlit"
        }
        guard !captureWriteUnknown else{return "captureWriteUnknown"}
        guard epochHistory.count==1 else{return "epochHistory.\(epochHistory.count)"}
        guard r.role==role,r.deviceID==deviceID,r.generation==generation,r.clockEpoch==clockEpoch else{return "identityMismatch"}
        guard host.isFinite,host>=r.generatedHost else{return "beforeGeneratedHost"}
        guard host<r.expiryHost else{return "requestExpired"}
        guard let deadline=physicalDeadlineHost,host<deadline else{return "physicalDeadline"}
        guard generationWriteRequests<16384 else{return "generationWriteBudget"}
        guard !captureRequestIDs.contains(r.id) else{return "duplicateRequest"}
        guard r.photoID>0,r.preparationEpoch>0,!r.candidate.isEmpty else{return "contextInvalid"}
        if case .take = r.command {
            guard r.planID != nil else{return "takeWithoutPlan"}
            guard r.targetHost.map({host<$0}) == true else{return "takeNotBeforeTarget"}
            guard !captureTakeRuns.contains(r.runID) else{return "takeAlreadySentForRun"}
            return nil
        }
        guard r.planID==nil,r.targetHost==nil else{return "settingsWithPlan"}
        return nil
    }
    mutating func claimCapture(_ r:A2GroupCaptureWriteRequest,at host:Double)->Bool {
        guard current(at:host),canClaimCapture(r,at:host) else{return false}
        captureRequestIDs.insert(r.id)
        if case .take = r.command {captureTakeRuns.insert(r.runID)}
        captureInFlight=(r,host);generationWriteRequests+=1;return true
    }
    mutating func returnCapture(_ r:A2GroupCaptureWriteRequest,at host:Double)->Bool {
        guard phase == .clock,let active=captureInFlight,active.request==r,host.isFinite,host>=active.requested,
              r.clockEpoch==clockEpoch,let deadline=physicalDeadlineHost,host<deadline else{return false}
        captureInFlight=nil;generationWriteReturns+=1;lastHost=host
        lastCaptureReceipt = .init(request:r,requestedHost:active.requested,returnedHost:host,result:.returned,reason:"frameworkCallReturned",frameworkCallEntered:true)
        return true
    }
    mutating func unknownCapture(_ r:A2GroupCaptureWriteRequest,claimedHost:Double,at host:Double) {
        captureWriteUnknown=true
        lastCaptureReceipt = .init(request:r,requestedHost:captureInFlight?.requested ?? claimedHost,returnedHost:nil,result:.unknown,reason:"captureSinkUncertain",frameworkCallEntered:captureInFlight != nil)
        quarantine(reason:"captureSinkUncertain",at:host)
    }
    @discardableResult mutating func joinReturned(_ request: A2GroupClockWriteRequest, at host: Double) -> Bool {
        guard phase == .clock, let active=inFlight, active.request == request,
              host.isFinite, host >= active.requested, clockEpoch == request.clockEpoch,
              let deadline=physicalDeadlineHost, host < deadline else { return false }
        inFlight=nil; generationWriteReturns += 1
        lastReturnedRequestID=request.id
        switch request.kind {
        case .sync: syncWrites += 1; initialTimeDueHost=request.generatedHost+A2OfficialTransportSession.initialTimeDelay
        case .initialTime: initialTimeWrites += 1; initialTimeDueHost=nil;initialTimeReturnedHost=host
        case .maintenanceTime: break
        }
        lastHost=host
        append(.init(request:request,requestedHost:active.requested,returnedHost:host,result:.returned))
        if request.kind == .maintenanceTime {clockCausalObservation?.time("returnedHostAPI",host:host,request:request)}
        return true
    }
    mutating func authorizationFinished(_ request: A2GroupClockWriteRequest, allowed: Bool, sinkCalls: Int, at host: Double) -> A2GroupClockWriteResult {
        if let discard=expiredUnrequestedDiscard {
            expiredUnrequestedDiscard=nil
            if discard.request==request,!allowed,sinkCalls==1,request.kind == .maintenanceTime,
               claimIdentityCurrent(request),
               lastReturnedRequestID != request.id,generationWriteRequests==discard.writeRequests,
               host.isFinite,host>=discard.acceptedHost,host>=request.expiryHost,current(at:host) {
                prepared=nil
                append(.init(request:request,requestedHost:nil,returnedHost:nil,result:.discardedUnrequested))
                clockCausalObservation?.time("discardedUnrequested",host:host,request:request)
                return .discardedUnrequested
            }
        }
        if phase == .paused,pausedAuthorizationRequestID==request.id,!allowed,sinkCalls==0,inFlight==nil {
            pausedAuthorizationRequestID=nil
            append(.init(request:request,requestedHost:nil,returnedHost:nil,result:.pausedWithoutRequest))
            if request.kind == .maintenanceTime {clockCausalObservation?.time("pausedWithoutRequest",host:host,request:request)}
            return .pausedWithoutRequest
        }
        if phase == .quarantined,let active=inFlight,active.request == request {
            appendInFlightUnknown();return .unknown
        }
        if allowed && sinkCalls == 1 && phase == .clock && clockEpoch == request.clockEpoch && lastReturnedRequestID == request.id { return .returned }
        let requested=inFlight?.request == request ? inFlight?.requested : lastWriteReceipt?.request.id == request.id ? lastWriteReceipt?.requestedHost:nil
        let returned=lastWriteReceipt?.request.id == request.id ? lastWriteReceipt?.returnedHost:nil
        let definitelyNotRequested=inFlight?.request != request && lastReturnedRequestID != request.id
        let result:A2GroupClockWriteResult = sinkCalls>1 ? .duplicateSink :
            definitelyNotRequested && host>=request.expiryHost ? .expired :
            !allowed && sinkCalls==0 ? .denied : .authorizationMismatch
        if prepared == request { prepared=nil }
        if request.kind == .maintenanceTime {clockCausalObservation?.time("authorization_"+result.rawValue,host:host,request:request)}
        append(.init(request:request,requestedHost:requested,returnedHost:returned,result:result))
        if (result == .denied || result == .expired) && definitelyNotRequested {stop(reason:result.rawValue,at:host)}
        else {quarantine(reason:result.rawValue,at:host)}
        return result
    }
    mutating func markUnknown(_ request:A2GroupClockWriteRequest,at host:Double) {
        guard inFlight?.request == request else {return}
        appendInFlightUnknown()
        quarantine(reason:"clockWriteUnknown",at:host)
    }
    @discardableResult mutating func pauseUnrequestedAuthorization(requestID:UUID,at host:Double) -> Bool {
        guard phase == .clock,prepared?.id==requestID,inFlight==nil else {return false}
        guard pause(at:host) else {return false}
        pausedAuthorizationRequestID=requestID;return true
    }
    @discardableResult mutating func pause(at host: Double) -> Bool {
        guard current(at:host), phase == .clock || phase == .linked else {return false}
        guard inFlight == nil,captureInFlight == nil,!captureWriteUnknown else {appendInFlightUnknown();quarantine(reason:"pauseWithUnknownWrite",at:host);return false}
        prepared=nil;pending=nil;clock.invalidate();connectionClock=nil;clockEpoch=nil;epochStartedHost=nil
        initialTimeDueHost=nil;phase = .paused;return true
    }
    mutating func stop(reason:String,at host:Double) {
        guard phase != .stopping && phase != .stopped && phase != .quarantined else {return}
        #if COSCAM_A2_UNLIT_SETTINGS_PROBE && COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if unlitWriteInFlight != nil {unlitWriteUnknown();quarantine(reason:"stopWithUnknownUnlitWrite_"+reason,at:host);return}
        #endif
        if let active=captureInFlight {unknownCapture(active.request,claimedHost:active.requested,at:host);return}
        if inFlight != nil {appendInFlightUnknown();quarantine(reason:"stopWithUnknownWrite_"+reason,at:host);return}
        self.reason=reason;phase = .stopping;clearClock()
        if connectRequests == 0 {
            disconnection = .init(source:.neverConnected,role:role,deviceID:deviceID,generation:generation,
                observedHost:host,connectRequests:0);phase = .stopped
        }
    }
    mutating func observeDisconnection(device:UUID,generation observedGeneration:UUID,callbackHost:Double,failedToConnect:Bool=false) -> Bool {
        guard device==deviceID,observedGeneration==generation,callbackHost.isFinite,
              let startedHost,callbackHost>=startedHost,disconnection==nil,
              connectRequests==1, !failedToConnect || connectedHost==nil else {rejectedCallbacks += 1;return false}
        let wasUnknown=inFlight != nil || captureInFlight != nil || captureWriteUnknown || phase == .quarantined || unlitWritePending
        if inFlight != nil {appendInFlightUnknown()}
        clearClock();disconnection = .init(source:failedToConnect ? .didFailToConnectCallback:.didDisconnectCallback,
            role:role,deviceID:deviceID,generation:generation,observedHost:callbackHost,connectRequests:connectRequests)
        if wasUnknown {phase = .quarantined;if reason==nil {reason="disconnectedWithUnknownWrite"}}
        else {phase = .stopped;if reason==nil {reason="disconnected"}}
        return true
    }
    func snapshot(at host:Double) -> ClockSnapshot? {
        guard phase == .clock,let connectedHost,let epoch=clockEpoch,let start=epochStartedHost,
              let deadline=physicalDeadlineHost,host.isFinite,host>=start,host<deadline else {return nil}
        return .init(role:role,deviceID:deviceID,generation:generation,clockEpoch:epoch,connectedHost:connectedHost,
            epochStartedHost:start,deadlineHost:deadline,clock:clock,syncWrites:syncWrites,initialTimeWrites:initialTimeWrites,
            numericNotifications:numericNotifications,postInitialNumericNotifications:postInitialNumericNotifications,
            lastNumericSequence:numericNotifications>0 ? UInt64(exactly:numericNotifications):nil,lastNumericCallbackHost:lastClockCallbackHost,
            lastNumericHandledHost:lastNumericHandledHost,initialTimeReturnedHost:initialTimeReturnedHost,
            clockProofEligible:epochHistory.count==1,
            clockProofIneligibilityReason:epochHistory.count==1 ? nil:"sameGenerationProtocolRepliesUnresolved",
            protocolReplyDrainVerified:false,
            generationWriteRequests:generationWriteRequests,generationWriteReturns:generationWriteReturns)
    }
    private mutating func current(at host:Double) -> Bool {
        guard phase != .idle && phase != .stopping && phase != .stopped && phase != .quarantined,
              host.isFinite,let lastHost,host>=lastHost,let deadline=physicalDeadlineHost else {return false}
        guard host<deadline else {stop(reason:"physicalDeadline",at:host);return false}
        self.lastHost=host;return true
    }
    private mutating func quarantine(reason:String,at host:Double) {self.reason=reason;phase = .quarantined;clearClock()}
    private mutating func clearClock() {expiredUnrequestedDiscard=nil;pending=nil;prepared=nil;clockEpoch=nil;epochStartedHost=nil;clock.invalidate();connectionClock=nil;initialTimeDueHost=nil}
    private mutating func append(_ receipt:A2GroupLaneWriteReceipt) {
        lastWriteReceipt=receipt
        if receipts.count<Self.maximumRetainedReceipts {receipts.append(receipt)} else {receiptDrops += 1}
    }
    private mutating func appendInFlightUnknown() {
        guard let inFlight else {return}
        let receipt=A2GroupLaneWriteReceipt(request:inFlight.request,requestedHost:inFlight.requested,returnedHost:nil,result:.unknown)
        unresolvedWriteReceipt=receipt;append(receipt)
    }
}

#if !COSCAM_A2_GROUP_LANE_HOST_TEST
fileprivate struct A2GroupCaptureObserverIdentity:Hashable,Sendable {
    let ownerID:UUID
    let observerID:UUID?
}
// Actual CB adapter. A coordinator must own this object until disconnection
// evidence arrives, and must supply the real generation-budget authorizer.
// This optional building block is not yet wired into the normal shutter.
@MainActor final class A2GroupPeripheralLane: NSObject {
    typealias Request=A2GroupClockWriteRequest
    // willRequest runs after local wire/identity checks and immediately before
    // the local claim+CB sink, using one supplied host time in both ledgers.
    // Caller: false before a positive owner claim => discard; false after a
    // positive claim => retain uncertainty. The hook must not mutate this lane.
    typealias Authorizer=(Request,(_ willRequest:(Double) -> Bool) -> Bool) -> Bool
    let role:Int,deviceID:UUID,name:String,generation:UUID
    private var fec8A4:UInt64=0,fec8A1:UInt64=0,fec8Other:UInt64=0,fec8Sequence:UInt64=0
    private var fec8Overflow=false,fec8LastCallback:Double?,fec8LastHandled:Double?
    private(set) var fec8Trace:[A2GroupFEC8Trace]=[]
    private(set) var fec8TraceDrops=0
    var fec8Counts:A2GroupFEC8Counts? {
        .init(role:role,deviceID:deviceID,generation:generation,a4:fec8A4,a1:fec8A1,other:fec8Other,
            overflow:fec8Overflow,lastCallbackHost:fec8LastCallback,lastHandledHost:fec8LastHandled)
    }
    // R22 observation only: FEC8 bytes 0xA4/0xA1/other are recorded for later
    // charge-ready / recycle-signal investigation. They do NOT gate shutter or admission.
    // No battery/ready field has been identified in FFF4 (clock-only) or FEC8/FFE1 yet.
    private func recordFEC8(_ data:Data,callbackHost:Double,observerPresent:Bool) {
        let handled=CaptureTiming.now
        fec8LastCallback=callbackHost;fec8LastHandled=handled
        func increment(_ value:inout UInt64) {if value==UInt64.max {fec8Overflow=true}else{value+=1}}
        if data==Data([0xA4]) {increment(&fec8A4)}
        else if data==Data([0xA1]) {increment(&fec8A1)}
        else {increment(&fec8Other)}
        increment(&fec8Sequence)
        if fec8Trace.count<64 {
            fec8Trace.append(.init(sequence:fec8Sequence,callbackHost:callbackHost,handledHost:handled,
                data:Data(data.prefix(64)),originalBytes:data.count,truncated:data.count>64,
                observerPresent:observerPresent,phase:state.phase.rawValue))
        }else{fec8TraceDrops+=1}
        // R23v2: every notification, per flash, with host and wall-clock timestamps.
        fec8Diagnostic.record(sequence:fec8Sequence,data:data,callbackHost:callbackHost,handledHost:handled,
            wallClockUnix:Date().timeIntervalSince1970,observerPresent:observerPresent,lanePhase:state.phase.rawValue)
    }
    private(set) var fec8Diagnostic=A2GroupFEC8DiagnosticLog()
    var fec8DiagnosticLog:A2GroupFEC8DiagnosticLog? {fec8Diagnostic}
    private(set) var state:A2GroupPeripheralLaneState
    func activateClockCausalObservation(){state.activateClockCausalObservation()}
    func setClockCausalPhase(_ value:A2ClockCausalPhase){state.setClockCausalPhase(value)}
    private let authorize:Authorizer
    private var maintenanceAuthorize:A2GroupCoordinatorMaintenanceAuthorizer?
    private var central:CBCentralManager?,radio:CBPeripheral?,bridge:A2GroupPeripheralLaneBridge?
    private var endpoints:[String:CBCharacteristic]=[:],pendingServices:Set<String>=[]
    private let notifyOrder=["FFF4","FEC8","FFE1"]
    private var nextSubscription=0
    private var physicalDeadlineWork:DispatchWorkItem?,initialTimeWork:DispatchWorkItem?
    private var inactiveObserver:NSObjectProtocol?
    private var stopRequested=false
    private var authorizingRequestID:UUID?
    private var authorizingSinkCalls=0
    private var authorizingRadio:CBPeripheral?
    private var authorizingWriteRequests:UInt64?
    private var authorizingDiagnostic:A2GroupLaneAuthorizationFailure?
    private var captureRequestID:UUID?,captureObserverOwnerID:UUID?
    private var captureObserverID:UUID?,captureRequestObserver:A2GroupCaptureObserverIdentity?
    private var usedScopedObserverIDs=Set<UUID>()
    private static let maximumScopedObserversPerGeneration=8
    private var captureNotification:((A2GroupCaptureNotification)->Void)?,captureCapacity:(()->Void)?
    #if COSCAM_A2_UNLIT_SETTINGS_PROBE && COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    private var unlitProbeLease:A2UnlitSettingsProbeLease?
    private var unlitProbeSink:((A2UnlitProbeRawCallback)->Void)?
    private var unlitProbePermitsNormal:Bool {unlitProbeLease==nil}
    var unlitProbeConnected:Bool {
        unlitProbeLease != nil && state.phase == .linked && !stopRequested &&
        UIApplication.shared.applicationState == .active && central?.state == .poweredOn && radio?.state == .connected
    }
    var unlitProbeAllRadioJobsClosed:Bool {
        unlitProbeLease != nil && unlitProbeClosureFacts().radioJobsClosed
    }
    func unlitProbeClosureFacts()->A2UnlitProbeLaneClosure {
        let disconnection=state.disconnection ?? observeDisconnectedState()
        return .init(checkedHost:CaptureTiming.now,phase:state.phase.rawValue,reason:state.reason,
            generationWriteRequests:state.generationWriteRequests,generationWriteReturns:state.generationWriteReturns,
            rejectedCallbacks:state.rejectedCallbacks,connectRequests:state.connectRequests,
            disconnectionSource:disconnection?.source.rawValue,disconnectionHost:disconnection?.observedHost,
            captureWriteUnknown:state.captureWriteUnknown,pendingUnlitCallbacks:bridge?.pendingUnlitCallbacks ?? 0,
            stopRequested:stopRequested,authorizingRequestID:authorizingRequestID,captureRequestID:captureRequestID,
            clockEpoch:state.clockEpoch,unlitUnsentWriteClaims:state.unlitUnsentWriteClaims)
    }
    func startUnlitProbe(_ lease:A2UnlitSettingsProbeLease,raw:@escaping (A2UnlitProbeRawCallback)->Void)->Bool {
        guard state.phase == .idle,unlitProbeLease==nil,lease.launch.peer.deviceID==deviceID,
              lease.launch.peer.name==name,lease.launch.peer.role==role,lease.generation==generation,
              lease.current(at:CaptureTiming.now),state.claimUnlitDiagnosticMode() else{return false}
        // Permanent mode latch on this exact lane/generation, including after
        // retirement. It can never be promoted into clock or capture mode.
        unlitProbeLease=lease;unlitProbeSink=raw
        guard start(physicalDeadlineHost:lease.deadlineHost) else {lease.fail("laneStartRejected",at:CaptureTiming.now);return false}
        bridge?.setUnlitContext(lease.sourceContext);return true
    }
    func updateUnlitProbeContext(_ lease:A2UnlitSettingsProbeLease)->Bool {
        guard unlitProbeLease === lease else{return false};bridge?.setUnlitContext(lease.sourceContext);return true
    }
    func unlitProbeReadSupport(_ lease:A2UnlitSettingsProbeLease)->Bool? {
        guard unlitProbeLease === lease,unlitProbeConnected,let endpoint=endpoints["FEC8"] else{return nil}
        return endpoint.properties.contains(.read)
    }
    func unlitProbeNotifying(_ lease:A2UnlitSettingsProbeLease)->Bool? {
        guard unlitProbeLease === lease,unlitProbeConnected else{return nil};return endpoints["FEC8"]?.isNotifying
    }
    func setUnlitProbeNotifications(_ lease:A2UnlitSettingsProbeLease,enabled:Bool)->Bool {
        let host=CaptureTiming.now
        guard unlitProbeLease === lease,unlitProbeConnected,let radio,let endpoint=endpoints["FEC8"],
              lease.matches(leaseID:lease.leaseID,generation:generation,deviceID:deviceID,at:host),
              lease.begin(.notify(enabled),at:host) != nil else{return false}
        bridge?.setUnlitContext(lease.sourceContext);radio.setNotifyValue(enabled,for:endpoint);return true
    }
    func readUnlitProbeFEC8(_ lease:A2UnlitSettingsProbeLease)->Bool {
        let host=CaptureTiming.now
        guard unlitProbeLease === lease,unlitProbeConnected,let radio,let endpoint=endpoints["FEC8"],
              endpoint.properties.contains(.read),!endpoint.isNotifying,
              lease.matches(leaseID:lease.leaseID,generation:generation,deviceID:deviceID,at:host),
              lease.begin(.readFEC8,at:host) != nil else{return false}
        bridge?.setUnlitContext(lease.sourceContext)
        radio.readValue(for:endpoint)
        lease.note("readFrameworkReturnedNotValueResponse",at:CaptureTiming.now);return true
    }
    func writeUnlitProbeFEC7(_ lease:A2UnlitSettingsProbeLease,command:A2UnlitProbeCommand)->Bool {
        let host=CaptureTiming.now
        guard unlitProbeLease === lease,unlitProbeConnected,let radio,let endpoint=endpoints["FEC7"],
              endpoints["FEC8"]?.isNotifying==true,endpoint.properties.contains(.writeWithoutResponse),
              radio.canSendWriteWithoutResponse,radio.maximumWriteValueLength(for:.withoutResponse)>=command.payload.count,
              lease.matches(leaseID:lease.leaseID,generation:generation,deviceID:deviceID,at:host),
              let operation=lease.begin(.write(command),at:host) else{return false}
        bridge?.setUnlitContext(lease.sourceContext)
        let actual=CaptureTiming.now
        guard actual<operation.expiryHost,state.unlitWriteRequested(id:operation.id,at:actual) else {
            lease.fail("writeClaimRejected",at:actual);return false
        }
        guard lease.writeEntered(operation,at:actual) else {
            state.unlitWriteNotSent(id:operation.id)
            lease.note("laneClaimedButNotSent",at:actual,labels:["id":operation.id.uuidString])
            lease.fail("writeLeaseEntryRejectedNoRadioCall",at:actual);return false
        }
        radio.writeValue(command.payload,for:endpoint,type:.withoutResponse)
        let returned=CaptureTiming.now
        guard state.unlitWriteReturned(id:operation.id,at:returned),lease.writeReturned(operation,at:returned) else {
            state.unlitWriteUnknown();lease.fail("writeReturnUnknown",at:returned);stop(reason:"unlitWriteUnknown");return false
        }
        return true
    }
    fileprivate func unlitValue(_ peripheral:CBPeripheral,characteristic:CBCharacteristic,data:Data?,originalCount:Int,
                               errorCode:Int?,notifying:Bool,host:Double,source:A2UnlitProbeCapturedSource) {
        guard let lease=unlitProbeLease else{return}
        let handled=CaptureTiming.now
        let value=A2UnlitProbeRawCallback(sequence:source.sequence,context:source.context,callbackHost:host,handledHost:handled,
            characteristicUUID:characteristic.uuid.uuidString,bytes:data,originalByteCount:originalCount,
            isNotifying:notifying,errorCode:errorCode)
        // This raw collector precedes phase/notifying/current-observer filters.
        unlitProbeSink?(value)
        guard accept(peripheral),characteristic.uuid.uuidString != "FEC8" || endpoints["FEC8"]===characteristic else {
            lease.fail("rawEndpointIdentity",at:handled);stop(reason:"unlitEndpointIdentity");return
        }
        if lease.firstFailure != nil,!stopRequested {stop(reason:"unlitRawFailure")}
    }
    fileprivate func unlitSubscription(_ peripheral:CBPeripheral,characteristic:CBCharacteristic,error:Error?,notifying:Bool,host:Double,source:A2UnlitProbeCapturedSource) {
        guard let lease=unlitProbeLease else{return}
        let handled=CaptureTiming.now
        lease.recordNotificationState(source,uuid:characteristic.uuid.uuidString,notifying:notifying,
            errorCode:(error as NSError?)?.code,callbackHost:host,handledHost:handled)
        if state.phase == .subscribing {subscribed(peripheral,characteristic:characteristic,error:error,notifying:notifying);return}
        if lease.phase == "closing" || lease.closed {return}
        guard accept(peripheral),endpoints["FEC8"]===characteristic,error==nil,
              source.context?.leaseID==lease.leaseID,source.context?.generation==generation,
              source.context?.observerID==lease.observerID,
              lease.notifyReturned(notifying,at:handled) else {
            lease.fail("notificationStateRejected",at:handled);stop(reason:"unlitNotificationState");return
        }
        changed()
    }
    fileprivate func unlitCallbackCompleted() {changed()}
    #else
    private var unlitProbePermitsNormal:Bool {true}
    #endif
    var onChanged:((A2GroupPeripheralLane)->Void)?
    var onInvalidated:((String)->Void)?
    var binding:A2GroupPeripheralLaneState.Binding? {state.binding}
    var disconnection:A2GroupPeripheralLaneState.Disconnection? {state.disconnection}
    var physicalLinkCurrent:Bool {
        guard !stopRequested,[.linked,.clock,.paused].contains(state.phase),
              let deadline=state.physicalDeadlineHost,CaptureTiming.now<deadline else {return false}
        return foregroundAndWire
    }
    // Fresh read-only state evidence for a coordinator's later quiescence
    // boundary. This is not a new didDisconnect callback and does not rewrite
    // its timestamp or resolve any unknown write. No device request is made.
    func observeDisconnectedState() -> A2GroupPeripheralLaneState.Disconnection? {
        guard stopRequested,[.stopping,.stopped,.quarantined].contains(state.phase),
              let radio,accept(radio),radio.state == .disconnected,state.connectRequests==1,
              let start=state.startedHost else {return nil}
        let host=CaptureTiming.now;guard host.isFinite,host>=start else {return nil}
        return .init(source:.peripheralStateDisconnected,role:role,deviceID:deviceID,
            generation:generation,observedHost:host,connectRequests:state.connectRequests)
    }

    init?(role:Int,deviceID:UUID,name:String,generation:UUID=UUID(),authorize:@escaping Authorizer) {
        guard FlashConnectionRoute.forName(name) == .a2StagedDiagnostic,
              let state=A2GroupPeripheralLaneState(role:role,deviceID:deviceID,name:name,generation:generation) else {return nil}
        self.role=role;self.deviceID=deviceID;self.name=name;self.generation=generation;self.state=state;self.authorize=authorize
        super.init()
    }
    @discardableResult func start(physicalDeadlineHost:Double) -> Bool {
        guard UIApplication.shared.applicationState == .active,
              state.start(at:CaptureTiming.now,physicalDeadline:physicalDeadlineHost) else {return false}
        let proxy=A2GroupPeripheralLaneBridge(owner:self);bridge=proxy
        central=CBCentralManager(delegate:proxy,queue:DispatchQueue(label:"coscam.a2.group.role\(role).\(generation)",qos:.userInitiated))
        inactiveObserver=NotificationCenter.default.addObserver(forName:UIApplication.willResignActiveNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {self?.stop(reason:"background")}
        }
        let work=DispatchWorkItem { [weak self] in MainActor.assumeIsolated {self?.stop(reason:"physicalDeadline")} }
        physicalDeadlineWork=work;DispatchQueue.main.asyncAfter(deadline:.now()+max(0,physicalDeadlineHost-CaptureTiming.now),execute:work)
        changed();return true
    }
    @discardableResult func beginClock(epoch:UUID) -> Bool {
        guard unlitProbePermitsNormal,authorizingRequestID==nil,foregroundAndWire,state.beginClock(epoch:epoch,at:CaptureTiming.now,wireReady:true) else {return false}
        bridge?.setClockEpoch(epoch);drain();changed();return state.phase == .clock && state.clockEpoch==epoch && !stopRequested
    }
    @discardableResult func pauseForSuccessor() -> Bool {
        guard authorizingRequestID==nil else {return false}
        initialTimeWork?.cancel();initialTimeWork=nil
        let result=state.pause(at:CaptureTiming.now);bridge?.setClockEpoch(nil)
        if !result {stop(reason:"pauseRejected")};changed();return result
    }
    // The group owner may park at its idle boundary before claiming any sink.
    // Only this exact unrequested authorization can take the special path.
    // Caller must abandon its unrequested ticket; budgets are not reset.
    @discardableResult func pauseUnrequestedAuthorization(requestID:UUID) -> Bool {
        guard authorizingRequestID==requestID,authorizingSinkCalls==0,
              state.pauseUnrequestedAuthorization(requestID:requestID,at:CaptureTiming.now) else {return false}
        initialTimeWork?.cancel();initialTimeWork=nil;bridge?.setClockEpoch(nil);return true
    }
    func clockSnapshot() -> A2GroupPeripheralLaneState.ClockSnapshot? {state.snapshot(at:CaptureTiming.now)}
    func suspendClockRepliesAfterCapture()->Bool {state.suspendClockRepliesAfterCapture()}
    func installCaptureObserver(ownerID:UUID,notification:@escaping (A2GroupCaptureNotification)->Void,capacity:@escaping ()->Void)->Bool {
        guard unlitProbePermitsNormal else{return false}
        guard captureObserverOwnerID==nil,physicalLinkCurrent,state.phase == .clock else{return false}
        captureObserverOwnerID=ownerID;captureObserverID=nil;captureNotification=notification;captureCapacity=capacity
        bridge?.setCaptureObserver(.init(ownerID:ownerID,observerID:nil));return true
    }
    func installCaptureObserver(ownerID:UUID,observerID:UUID,notification:@escaping (A2GroupCaptureNotification)->Void,capacity:@escaping ()->Void)->Bool {
        guard unlitProbePermitsNormal,captureObserverOwnerID==nil,physicalLinkCurrent,state.phase == .clock,
              !usedScopedObserverIDs.contains(observerID),
              usedScopedObserverIDs.count<Self.maximumScopedObserversPerGeneration else{return false}
        usedScopedObserverIDs.insert(observerID)
        captureObserverOwnerID=ownerID;captureObserverID=observerID;captureNotification=notification;captureCapacity=capacity
        bridge?.setCaptureObserver(.init(ownerID:ownerID,observerID:observerID));return true
    }
    func removeCaptureObserver(ownerID:UUID) {
        guard captureObserverOwnerID==ownerID,captureObserverID==nil else{return}
        clearCaptureObserver()
    }
    func removeCaptureObserver(ownerID:UUID,observerID:UUID) {
        guard captureObserverOwnerID==ownerID,captureObserverID==observerID else{return}
        clearCaptureObserver()
    }
    func captureObserverDetached(ownerID:UUID,observerID:UUID)->Bool {
        let expected=A2GroupCaptureObserverIdentity(ownerID:ownerID,observerID:observerID)
        return !captureObserverMatches(expected) && captureRequestObserver != expected &&
            (bridge?.pendingCaptureCallbacks(expected) ?? 0)==0
    }
    private func clearCaptureObserver() {
        captureObserverOwnerID=nil;captureObserverID=nil;captureNotification=nil;captureCapacity=nil
        bridge?.setCaptureObserver(nil)
    }
    private func captureObserverMatches(_ value:A2GroupCaptureObserverIdentity?)->Bool {
        guard let value else{return false}
        return captureObserverOwnerID==value.ownerID && captureObserverID==value.observerID
    }
    private func captureObserverMatches(_ request:A2GroupCaptureWriteRequest)->Bool {
        guard captureObserverOwnerID==request.ownerID else{return false}
        if let observerID=request.observerID {return captureObserverID==observerID}
        return true // Existing nil-scope requests retain the cold owner check.
    }
    func executeCaptureWrite(_ cap:A2GroupCaptureWriteCapability)->A2GroupCaptureWriteReceipt {
        let r=cap.request
        var frameworkCallEntered=false
        func finish(_ result:A2GroupCaptureWriteReceipt.Result,_ reason:String,_ requested:Double?=nil,_ returned:Double?=nil,detail:String?=nil)->A2GroupCaptureWriteReceipt {
            let receipt=A2GroupCaptureWriteReceipt(request:r,requestedHost:requested,returnedHost:returned,result:result,reason:reason,frameworkCallEntered:frameworkCallEntered,guardDetail:detail)
            cap.finish(receipt);return receipt
        }
        guard unlitProbePermitsNormal,captureRequestID==nil,authorizingRequestID==nil,captureObserverMatches(r),
              foregroundAndWire,let radio,let endpoint=endpoints[r.command.endpoint],
              radio.canSendWriteWithoutResponse,radio.maximumWriteValueLength(for:.withoutResponse)>=r.payload.count,
              state.canClaimCapture(r,at:CaptureTiming.now) else{
            return finish(.denied,"captureImmediateWireGuard",detail:captureImmediateWireGuardDetail(r))
        }
        captureRequestID=r.id
        if let owner=captureObserverOwnerID {captureRequestObserver = .init(ownerID:owner,observerID:captureObserverID)}
        defer{captureRequestID=nil;captureRequestObserver=nil}
        let host=CaptureTiming.now
        guard cap.willRequest(at:host) else{return finish(.denied,"captureCapabilityRejected")}
        // V3 camera observation precedes the admission decision. The owner,
        // lane claim and receipt must all retain that same checked host.
        // Nil on existing capabilities preserves their original caller host.
        let admittedHost=cap.admissionDecisionHost?.host ?? host
        guard captureObserverMatches(r),foregroundAndWire,radio===self.radio,radio.canSendWriteWithoutResponse,
              radio.maximumWriteValueLength(for:.withoutResponse)>=r.payload.count,
              CaptureTiming.now<r.expiryHost,state.claimCapture(r,at:admittedHost) else {
            state.unknownCapture(r,claimedHost:admittedHost,at:CaptureTiming.now)
            let receipt=finish(.unknown,"positiveCaptureClaimBeforeSinkFailure",admittedHost);stop(reason:receipt.reason);return receipt
        }
        frameworkCallEntered=true
        radio.writeValue(r.payload,for:endpoint,type:.withoutResponse)
        let returned=CaptureTiming.now
        guard state.returnCapture(r,at:returned) else {
            state.unknownCapture(r,claimedHost:admittedHost,at:returned)
            let receipt=finish(.unknown,"captureFrameworkReturnUnjoined",admittedHost);stop(reason:receipt.reason);return receipt
        }
        let receipt=finish(.returned,"frameworkCallReturned",admittedHost,returned);changed();return receipt
    }
    var clockReady:Bool {
        guard foregroundAndWire,let snapshot=clockSnapshot(),snapshot.clockProofEligible,
              snapshot.syncWrites==1,snapshot.initialTimeWrites==1,snapshot.postInitialNumericNotifications>=10 else {return false}
        return snapshot.clock.preparationQuality(at:CaptureTiming.now).ready
    }
    func stop(reason:String="cancelled") {
        guard !stopRequested else {return};stopRequested=true
        state.stop(reason:reason,at:CaptureTiming.now);bridge?.setClockEpoch(nil)
        initialTimeWork?.cancel();initialTimeWork=nil;physicalDeadlineWork?.cancel();physicalDeadlineWork=nil
        if let inactiveObserver {NotificationCenter.default.removeObserver(inactiveObserver)};inactiveObserver=nil
        central?.stopScan()
        // A pending owned connect may still expose .disconnected. Cancel its
        // request once as well; the property alone must not leave it running.
        if let radio {central?.cancelPeripheralConnection(radio)}
        // Keep exact delegates to receive the real didDisconnect. No reconnect,
        // no fake disconnect witness, and no releasing the object early.
        let callback=onInvalidated;onInvalidated=nil;callback?(reason);changed()
    }
    // R25 diagnostics only: the first failing term of executeCaptureWrite's immediate
    // guard, re-read in the same order just after it refused (so a term that changed in
    // between reads as "passedOnRecheck"). It never gates anything.
    private func captureImmediateWireGuardDetail(_ r:A2GroupCaptureWriteRequest)->String {
        guard unlitProbePermitsNormal else{return "unlitProbeActive"}
        guard captureRequestID==nil else{return "captureRequestInFlight"}
        guard authorizingRequestID==nil else{return "authorizingRequestInFlight"}
        guard captureObserverMatches(r) else{return "captureObserverMismatch"}
        guard UIApplication.shared.applicationState == .active else{return "appNotActive"}
        guard central?.state == .poweredOn else{return "centralNotPoweredOn"}
        guard radio?.state == .connected else{return "radioNotConnected"}
        guard endpoints["FFF1"]?.properties.contains(.writeWithoutResponse)==true,
              endpoints["FEC7"]?.properties.contains(.writeWithoutResponse)==true else{return "writeEndpointUnavailable"}
        guard notifyOrder.allSatisfy({endpoints[$0]?.isNotifying==true}) else{return "notifyInactive"}
        guard let radio else{return "radioMissing"}
        guard endpoints[r.command.endpoint] != nil else{return "commandEndpointMissing"}
        guard radio.canSendWriteWithoutResponse else{return "canSendWriteWithoutResponseFalse"}
        guard radio.maximumWriteValueLength(for:.withoutResponse)>=r.payload.count else{return "payloadTooLong"}
        return "state."+(state.canClaimCaptureDetail(r,at:CaptureTiming.now) ?? "passedOnRecheck")
    }
    private var foregroundAndWire:Bool {
        UIApplication.shared.applicationState == .active && central?.state == .poweredOn && radio?.state == .connected &&
            endpoints["FFF1"]?.properties.contains(.writeWithoutResponse)==true &&
            endpoints["FEC7"]?.properties.contains(.writeWithoutResponse)==true &&
            notifyOrder.allSatisfy{endpoints[$0]?.isNotifying==true}
    }
    private func changed() {onChanged?(self)}
    // Called synchronously through the coordinator-lane protocol while the
    // actual authorizer's sink closure is still active. Entry is not a write.
    func acceptExpiredUnrequestedDiscard(_ r:A2GroupClockWriteRequest,at host:Double)->Bool {
        guard authorizingRequestID==r.id,authorizingSinkCalls==1,captureRequestID==nil,
              let expected=authorizingRadio,let radio,radio===expected,foregroundAndWire,
              let writes=authorizingWriteRequests,state.generationWriteRequests==writes else{
            authorizingDiagnostic?.acceptLeaf = .acceptClassCompound;return false
        }
        let decision=state.expiredUnrequestedDiscardDecision(r,at:host,unchangedWriteRequests:writes)
        authorizingDiagnostic?.acceptLeaf=decision
        return decision == .passed
    }
    func installWarmMaintenanceAuthorizer(_ value:@escaping A2GroupCoordinatorMaintenanceAuthorizer)->Bool {
        guard state.phase == .idle,maintenanceAuthorize==nil,!stopRequested else{return false}
        maintenanceAuthorize=value;return true
    }
    private func beginClockAuthorization(_ request:A2GroupClockWriteRequest,radio:CBPeripheral){
        authorizingSinkCalls=0;authorizingRequestID=request.id
        authorizingRadio=radio;authorizingWriteRequests=state.generationWriteRequests
        authorizingDiagnostic=state.clockCausalObservation == nil ? nil:.init(request:request,writeRequests:state.generationWriteRequests)
    }
    private func performClockSink(_ request:A2GroupClockWriteRequest,radio:CBPeripheral,endpoint:CBCharacteristic,
                                  willRequest:(Double)->Bool)->Bool {
        authorizingSinkCalls += 1;authorizingDiagnostic?.sinkEntries=authorizingSinkCalls
        if authorizingDiagnostic != nil,authorizingSinkCalls==1 {authorizingDiagnostic?.sinkEntryHost=CaptureTiming.now}
        guard authorizingSinkCalls==1,foregroundAndWire,radio===self.radio,
              authorizingRequestID==request.id,radio.canSendWriteWithoutResponse,
              radio.maximumWriteValueLength(for:.withoutResponse)>=request.payload.count else {
            authorizingDiagnostic?.sinkLeaf = .preWillRequestCompound;return false
        }
        let host=CaptureTiming.now
        authorizingDiagnostic?.sinkHost=host
        let claimDecision=state.clockSinkDecision(request,at:host)
        guard claimDecision == .passed else{authorizingDiagnostic?.sinkLeaf=claimDecision;return false}
        guard willRequest(host) else{authorizingDiagnostic?.sinkLeaf = .willRequestRejected;return false}
        guard foregroundAndWire,CaptureTiming.now<request.expiryHost,
              radio.canSendWriteWithoutResponse,radio.maximumWriteValueLength(for:.withoutResponse)>=request.payload.count,
              state.claimSink(request,at:host) else {authorizingDiagnostic?.sinkLeaf = .postWillRequestCompound;return false}
        radio.writeValue(request.payload,for:endpoint,type:.withoutResponse)
        guard state.joinReturned(request,at:CaptureTiming.now) else {
            authorizingDiagnostic?.sinkLeaf = .joinReturned;state.markUnknown(request,at:CaptureTiming.now);return false
        }
        authorizingDiagnostic?.sinkLeaf = .passed;return true
    }
    private func finishClockAuthorization(_ request:A2GroupClockWriteRequest,permitted:Bool,radio:CBPeripheral){
        let calls=authorizingSinkCalls;var diagnostic=authorizingDiagnostic;authorizingDiagnostic=nil
        authorizingRequestID=nil;authorizingSinkCalls=0;authorizingRadio=nil;authorizingWriteRequests=nil
        let classificationHost=CaptureTiming.now
        let result=state.authorizationFinished(request,allowed:permitted,sinkCalls:calls,at:classificationHost)
        diagnostic?.sinkEntries=calls;diagnostic?.writeRequestsAfter=state.generationWriteRequests
        diagnostic?.result=result.rawValue;diagnostic?.classificationHost=classificationHost
        func remember(_ leaf:A2GroupLaneAuthorizationFailure.Leaf?=nil){
            guard var value=diagnostic else{return}
            if let leaf {value.sinkLeaf=leaf}
            state.preserveFirstAuthorizationFailure(value)
        }
        if result == .discardedUnrequested {
            guard foregroundAndWire,radio===self.radio else{remember(.discardLinkChanged);stop(reason:"discardLinkChanged");return}
            changed();return
        }
        if result == .pausedWithoutRequest {changed();return}
        guard result == .returned else {remember();stop(reason:result.rawValue);return}
        scheduleInitial();changed()
    }
    private func clockNotGenerated(){
        if state.phase == .stopping || state.phase == .quarantined {stop(reason:state.reason ?? "clockInvalidated")}
        changed()
    }
    private func drain() {
        guard authorizingRequestID==nil,captureRequestID==nil else {return}
        if state.phase == .stopping || state.phase == .quarantined {stop(reason:state.reason ?? "clockInvalidated");return}
        guard foregroundAndWire,let radio,let endpoint=endpoints["FFF1"],state.phase == .clock else {return}
        if let due=state.initialTimeDueHost,CaptureTiming.now>=due {_=state.queueInitialTime(at:CaptureTiming.now)}
        // These are the original prepareWrite arguments in their original
        // evaluation order. Unsupported routes reuse them without new queries.
        let prepareHost=CaptureTiming.now,canSend=radio.canSendWriteWithoutResponse
        let maximumLength=radio.maximumWriteValueLength(for:.withoutResponse)
        if let maintenanceAuthorize,let seed=state.warmMaintenanceSeed(at:prepareHost,canSend:canSend) {
            // Lexical request value only, shared by the two nonescaping
            // callbacks in this drain frame; never a cached provider permit.
            var generatedRequest:A2GroupClockWriteRequest?
            let result=maintenanceAuthorize(seed,{
                guard generatedRequest==nil else {self.stop(reason:"maintenanceGeneratedTwice");return nil}
                guard self.foregroundAndWire,radio===self.radio,self.state.phase == .clock else {
                    self.stop(reason:"maintenancePreflightWireLost");return nil
                }
                guard let request=self.state.prepareWrite(at:CaptureTiming.now,canSend:radio.canSendWriteWithoutResponse,
                    maximumLength:radio.maximumWriteValueLength(for:.withoutResponse)) else{return nil}
                generatedRequest=request
                self.beginClockAuthorization(request,radio:radio);return request
            },{willRequest in
                guard let request=generatedRequest else{return false}
                return self.performClockSink(request,radio:radio,endpoint:endpoint,willRequest:willRequest)
            })
            switch result {
            case .useGeneratedOrder:break
            case .notGenerated:clockNotGenerated();return
            case .authorized(let permitted,let request):finishClockAuthorization(request,permitted:permitted,radio:radio);return
            }
        }
        guard let request=state.prepareWrite(at:prepareHost,canSend:canSend,maximumLength:maximumLength) else{clockNotGenerated();return}
        beginClockAuthorization(request,radio:radio)
        let permitted=authorize(request){willRequest in self.performClockSink(request,radio:radio,endpoint:endpoint,willRequest:willRequest)}
        finishClockAuthorization(request,permitted:permitted,radio:radio)
    }
    private func scheduleInitial() {
        guard initialTimeWork==nil,let due=state.initialTimeDueHost else {return}
        let work=DispatchWorkItem { [weak self] in MainActor.assumeIsolated {
            guard let self else {return};self.initialTimeWork=nil
            _=self.state.queueInitialTime(at:CaptureTiming.now);self.drain()
        }}
        initialTimeWork=work;DispatchQueue.main.asyncAfter(deadline:.now()+max(0,due-CaptureTiming.now),execute:work)
    }
    fileprivate func accept(_ manager:CBCentralManager) -> Bool {manager===central}
    fileprivate func accept(_ peripheral:CBPeripheral) -> Bool {peripheral===radio && peripheral.identifier==deviceID}
    fileprivate func stateChanged(_ manager:CBCentralManager) {
        guard accept(manager),!stopRequested else {return}
        guard manager.state == .poweredOn else {
            if radio != nil || (manager.state != .unknown && manager.state != .resetting) {stop(reason:"bluetoothUnavailable")};return
        }
        guard state.phase == .discovering else {return}
        manager.scanForPeripherals(withServices:nil,options:[CBCentralManagerScanOptionAllowDuplicatesKey:false])
        if state.claimSystemQuery(at:CaptureTiming.now) {
            let matches=manager.retrieveConnectedPeripherals(withServices:["FFF0","FEC0","FFE0"].map{CBUUID(string:$0)}).filter{$0.identifier==deviceID}
            if matches.count==1 {adopt(matches[0],manager:manager,name:matches[0].name,origin:.systemConnected)}
        }
    }
    fileprivate func adopt(_ peripheral:CBPeripheral,manager:CBCentralManager,name observed:String?,origin:A2GroupPeripheralLaneState.CandidateOrigin) {
        guard accept(manager),manager.state == .poweredOn,radio==nil,UIApplication.shared.applicationState == .active else {return}
        let candidateState:A2GroupPeripheralLaneState.CandidateState
        switch peripheral.state {case .connected:candidateState = .connected;case .disconnected:candidateState = .disconnected;case .connecting:candidateState = .connecting;case .disconnecting:candidateState = .disconnecting;@unknown default:return}
        let decision=state.candidate(device:peripheral.identifier,observedName:observed,
            routeValid:observed.map{FlashConnectionRoute.forName($0) == .a2StagedDiagnostic} ?? false,
            state:candidateState,origin:origin,at:CaptureTiming.now)
        switch decision {
        case .claimed:radio=peripheral;peripheral.delegate=bridge;manager.stopScan();manager.connect(peripheral);changed()
        case .ignored:break
        case .terminal(let reason):stop(reason:reason)
        }
    }
    fileprivate func connected(_ peripheral:CBPeripheral,host:Double) {
        guard accept(peripheral),UIApplication.shared.applicationState == .active,
              state.didConnect(device:peripheral.identifier,callbackHost:host,handledHost:CaptureTiming.now) else {return}
        peripheral.discoverServices(["FFF0","FEC0","FFE0"].map{CBUUID(string:$0)});changed()
    }
    fileprivate func services(_ peripheral:CBPeripheral,error:Error?) {
        guard accept(peripheral),state.phase == .subscribing,error==nil,let list=peripheral.services else {stop(reason:"services");return}
        let expected:Set<String>=["FFF0","FEC0","FFE0"],found=list.filter{expected.contains($0.uuid.uuidString)}
        guard found.count==3,Set(found.map{$0.uuid.uuidString})==expected,pendingServices.isEmpty,endpoints.isEmpty else {stop(reason:"serviceIdentity");return}
        pendingServices=expected;for service in found {peripheral.discoverCharacteristics(nil,for:service)}
    }
    fileprivate func characteristics(_ peripheral:CBPeripheral,service:CBService,error:Error?) {
        guard accept(peripheral),state.phase == .subscribing,error==nil,
              peripheral.services?.contains(where:{$0===service})==true,pendingServices.remove(service.uuid.uuidString) != nil else {stop(reason:"characteristics");return}
        let map=["FFF0":["FFF1","FFF4"],"FEC0":["FEC7","FEC8"],"FFE0":["FFE1"]]
        for key in map[service.uuid.uuidString] ?? [] {
            let matches=(service.characteristics ?? []).filter{$0.uuid.uuidString==key}
            guard matches.count==1,endpoints[key]==nil else {stop(reason:"endpointIdentity");return}
            let endpoint=matches[0],valid=notifyOrder.contains(key) ? endpoint.properties.contains(.notify):endpoint.properties.contains(.writeWithoutResponse)
            guard valid else {stop(reason:"endpointProperties");return};endpoints[key]=endpoint
        }
        if pendingServices.isEmpty {subscribeNext(peripheral)}
    }
    private func subscribeNext(_ peripheral:CBPeripheral) {
        guard nextSubscription<notifyOrder.count,let endpoint=endpoints[notifyOrder[nextSubscription]] else {stop(reason:"subscriptionOrder");return}
        peripheral.setNotifyValue(true,for:endpoint)
    }
    fileprivate func subscribed(_ peripheral:CBPeripheral,characteristic:CBCharacteristic,error:Error?,notifying:Bool) {
        guard accept(peripheral),endpoints[characteristic.uuid.uuidString]===characteristic else {return}
        guard error==nil,notifying else {stop(reason:"subscriptionLost");return}
        // Duplicate notification-state callbacks cannot advance or rebootstrap.
        guard state.phase == .subscribing,nextSubscription<notifyOrder.count else {return}
        guard characteristic.uuid.uuidString==notifyOrder[nextSubscription] else {stop(reason:"subscriptionOrder");return}
        nextSubscription += 1
        if nextSubscription<notifyOrder.count {subscribeNext(peripheral)} else {
            guard foregroundAndWire,state.subscriptionsReady(at:CaptureTiming.now) else {stop(reason:"wireNotReady");return};changed()
        }
    }
    fileprivate func notification(_ peripheral:CBPeripheral,characteristic:CBCharacteristic,data:Data?,error:Error?,notifying:Bool,host:Double,epoch:UUID?,
                                  captureObserver:A2GroupCaptureObserverIdentity?) {
        guard accept(peripheral),endpoints[characteristic.uuid.uuidString]===characteristic else{return}
        // Count actual values before any observer routing, including the gap.
        // Generation is this immutable lane instance; no epoch relabel/reset.
        if characteristic.uuid.uuidString=="FEC8",let data {recordFEC8(data,callbackHost:host,observerPresent:captureObserver != nil)}
        guard state.phase == .clock else{return}
        guard error==nil,notifying,let data else {stop(reason:"notificationError");return}
        if characteristic.uuid.uuidString=="FEC8" || characteristic.uuid.uuidString=="FFE1" {
            if captureObserverMatches(captureObserver) {
                captureNotification?(.init(role:role,deviceID:deviceID,generation:generation,clockEpoch:epoch,
                    characteristicUUID:characteristic.uuid.uuidString,data:data,callbackHost:host,handledHost:CaptureTiming.now))
            }
            changed();return
        }
        // Only FFF4 feeds the clock model.
        guard characteristic.uuid.uuidString=="FFF4" else {return}
        _=state.receiveClock(data,generation:generation,epoch:epoch,callbackHost:host,handledHost:CaptureTiming.now)
        drain();changed()
    }
    fileprivate func disconnected(_ peripheral:CBPeripheral,host:Double,failed:Bool) {
        guard accept(peripheral) else {return}
        let wasExpected=state.phase == .stopping || state.phase == .quarantined
        guard state.observeDisconnection(device:peripheral.identifier,generation:generation,callbackHost:host,failedToConnect:failed) else {return}
        initialTimeWork?.cancel();initialTimeWork=nil;physicalDeadlineWork?.cancel();physicalDeadlineWork=nil;bridge?.setClockEpoch(nil)
        if let inactiveObserver {NotificationCenter.default.removeObserver(inactiveObserver)};inactiveObserver=nil
        if !wasExpected {let callback=onInvalidated;onInvalidated=nil;callback?(failed ? "connectionFailed":"disconnected")};changed()
    }
    fileprivate func capacityReady(_ peripheral:CBPeripheral,captureObserver:A2GroupCaptureObserverIdentity?) {
        guard accept(peripheral) else{return};drain()
        if captureObserverMatches(captureObserver) {captureCapacity?()}
    }
}

// Immutable generation owner; host epoch is captured before the main-queue
// hop. It is not a protocol echo or a source of camera/write authority.
private final class A2GroupPeripheralLaneBridge:NSObject,CBCentralManagerDelegate,CBPeripheralDelegate,@unchecked Sendable {
    private weak var owner:A2GroupPeripheralLane?
    private let epochLock=NSLock()
    private var epoch:UUID?
    private let captureObserverLock=NSLock()
    private var captureObserver:A2GroupCaptureObserverIdentity?
    private var pendingCapture:[A2GroupCaptureObserverIdentity:Int]=[:]
    #if COSCAM_A2_UNLIT_SETTINGS_PROBE && COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    private let unlitLock=NSLock()
    private var unlitEnabled=false,unlitContext:A2UnlitProbeSourceContext?
    private var unlitSequence:UInt64=0,unlitPending=0
    func setUnlitContext(_ value:A2UnlitProbeSourceContext) {
        unlitLock.lock();unlitEnabled=true;unlitContext=value;unlitLock.unlock()
    }
    private var isUnlit:Bool {unlitLock.lock();defer{unlitLock.unlock()};return unlitEnabled}
    var pendingUnlitCallbacks:Int {unlitLock.lock();defer{unlitLock.unlock()};return unlitPending}
    private func beginUnlitCallback()->A2UnlitProbeCapturedSource? {
        unlitLock.lock();defer{unlitLock.unlock()}
        guard unlitEnabled else{return nil}
        unlitSequence+=1;unlitPending+=1
        return .init(sequence:unlitSequence,context:unlitContext)
    }
    private func endUnlitCallback() {
        unlitLock.lock();unlitPending-=1;unlitLock.unlock()
    }
    #endif
    @MainActor init(owner:A2GroupPeripheralLane) {self.owner=owner}
    func setClockEpoch(_ value:UUID?) {epochLock.lock();epoch=value;epochLock.unlock()}
    private func capturedEpoch()->UUID? {epochLock.lock();defer{epochLock.unlock()};return epoch}
    func setCaptureObserver(_ value:A2GroupCaptureObserverIdentity?) {
        captureObserverLock.lock();captureObserver=value;captureObserverLock.unlock()
    }
    private func beginCaptureCallback()->A2GroupCaptureObserverIdentity? {
        captureObserverLock.lock();defer{captureObserverLock.unlock()}
        guard let value=captureObserver else{return nil}
        pendingCapture[value,default:0]+=1;return value
    }
    private func endCaptureCallback(_ value:A2GroupCaptureObserverIdentity?) {
        guard let value else{return}
        captureObserverLock.lock();defer{captureObserverLock.unlock()}
        if let count=pendingCapture[value],count>1 {pendingCapture[value]=count-1}
        else {pendingCapture.removeValue(forKey:value)}
    }
    func pendingCaptureCallbacks(_ value:A2GroupCaptureObserverIdentity)->Int {
        captureObserverLock.lock();defer{captureObserverLock.unlock()};return pendingCapture[value] ?? 0
    }
    private func deliver(_ manager:CBCentralManager,_ body:@escaping @MainActor (A2GroupPeripheralLane)->Void) {
        DispatchQueue.main.async { [weak self] in guard let owner=self?.owner,owner.accept(manager) else{return};body(owner) }
    }
    private func deliver(_ peripheral:CBPeripheral,captureObserver:A2GroupCaptureObserverIdentity?=nil,
                         _ body:@escaping @MainActor (A2GroupPeripheralLane)->Void) {
        DispatchQueue.main.async { [weak self] in
            defer{self?.endCaptureCallback(captureObserver)}
            guard let owner=self?.owner,owner.accept(peripheral) else{return};body(owner)
        }
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager) {deliver(central){$0.stateChanged(central)}}
    func centralManager(_ central:CBCentralManager,didDiscover peripheral:CBPeripheral,advertisementData:[String:Any],rssi:NSNumber) {
        let observed=advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        deliver(central){$0.adopt(peripheral,manager:central,name:observed,origin:.advertisement)}
    }
    func centralManager(_ central:CBCentralManager,didConnect peripheral:CBPeripheral) {let host=CaptureTiming.now;deliver(central){guard $0.accept(peripheral) else{return};$0.connected(peripheral,host:host)}}
    func centralManager(_ central:CBCentralManager,didFailToConnect peripheral:CBPeripheral,error:Error?) {let host=CaptureTiming.now;deliver(central){guard $0.accept(peripheral) else{return};$0.disconnected(peripheral,host:host,failed:true)}}
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral peripheral:CBPeripheral,error:Error?) {let host=CaptureTiming.now;deliver(central){guard $0.accept(peripheral) else{return};$0.disconnected(peripheral,host:host,failed:false)}}
    func peripheral(_ peripheral:CBPeripheral,didDiscoverServices error:Error?) {deliver(peripheral){$0.services(peripheral,error:error)}}
    func peripheral(_ peripheral:CBPeripheral,didDiscoverCharacteristicsFor service:CBService,error:Error?) {deliver(peripheral){$0.characteristics(peripheral,service:service,error:error)}}
    func peripheral(_ peripheral:CBPeripheral,didUpdateNotificationStateFor characteristic:CBCharacteristic,error:Error?) {
        let notifying=characteristic.isNotifying
        #if COSCAM_A2_UNLIT_SETTINGS_PROBE && COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let source=beginUnlitCallback() {
            let host=CaptureTiming.now
            DispatchQueue.main.async { [weak self] in
                defer{self?.endUnlitCallback();self?.owner?.unlitCallbackCompleted()}
                guard let owner=self?.owner else{return}
                owner.unlitSubscription(peripheral,characteristic:characteristic,error:error,notifying:notifying,host:host,source:source)
            }
            return
        }
        #endif
        deliver(peripheral){$0.subscribed(peripheral,characteristic:characteristic,error:error,notifying:notifying)}
    }
    func peripheral(_ peripheral:CBPeripheral,didUpdateValueFor characteristic:CBCharacteristic,error:Error?) {
        #if COSCAM_A2_UNLIT_SETTINGS_PROBE && COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let source=beginUnlitCallback() {
            let host=CaptureTiming.now,originalCount=characteristic.value?.count ?? 0
            let data=characteristic.value.map{Data($0.prefix(A2UnlitSettingsProbeLease.maximumBytes))}
            let notifying=characteristic.isNotifying,errorCode=(error as NSError?)?.code
            DispatchQueue.main.async { [weak self] in
                defer{self?.endUnlitCallback();self?.owner?.unlitCallbackCompleted()}
                guard let owner=self?.owner else{return}
                owner.unlitValue(peripheral,characteristic:characteristic,data:data,originalCount:originalCount,
                    errorCode:errorCode,notifying:notifying,host:host,source:source)
            }
            return
        }
        #endif
        let host=CaptureTiming.now,data=characteristic.value.map{Data($0)},notifying=characteristic.isNotifying,epoch=capturedEpoch()
        let isCapture=characteristic.uuid.uuidString=="FEC8" || characteristic.uuid.uuidString=="FFE1"
        let observer=isCapture ? beginCaptureCallback():nil
        deliver(peripheral,captureObserver:observer){
            $0.notification(peripheral,characteristic:characteristic,data:data,error:error,notifying:notifying,host:host,epoch:epoch,captureObserver:observer)
        }
    }
    func peripheralIsReady(toSendWriteWithoutResponse peripheral:CBPeripheral) {
        let observer=beginCaptureCallback()
        deliver(peripheral,captureObserver:observer){$0.capacityReady(peripheral,captureObserver:observer)}
    }
    func peripheral(_ peripheral:CBPeripheral,didModifyServices invalidatedServices:[CBService]) {deliver(peripheral){$0.stop(reason:"servicesInvalidated")}}
}
#endif
