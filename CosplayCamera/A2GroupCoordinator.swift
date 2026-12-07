import Foundation

// Root-owned integration contract. The production provider must join the real
// legacy owner/camera/write retirement ledger and positive link observations.
// A scope UUID or a provider Bool is NOT physical evidence verified here. No
// default/"legacy closed" Bool implementation exists in the coordinator.
struct A2GroupLegacyRetirementScope: Sendable {
    let claimID:UUID,selectionID:UUID,selectedDeviceIDs:Set<UUID>
    let checkedHost:Double,expiresHost:Double,evidenceReference:String
}
@MainActor protocol A2GroupLegacyRetirementContract:AnyObject {
    func performAfterRetirement(selection:A2GroupSelection,at host:Double,
        claim:(A2GroupLegacyRetirementScope)->Bool)->Bool
    func isCurrent(_ scope:A2GroupLegacyRetirementScope,selection:A2GroupSelection,at host:Double)->Bool
    var lastCurrentObservation:A2GroupRootCurrentObservation? {get}
    func groupRetired(_ scope:A2GroupLegacyRetirementScope,observations:[A2GroupPeripheralLaneState.Disconnection])
}

extension A2GroupLegacyRetirementContract {
    var lastCurrentObservation:A2GroupRootCurrentObservation? {nil}
}

typealias A2GroupCoordinatorWriteAuthorizer=(A2GroupClockWriteRequest,(_ willRequest:(Double)->Bool)->Bool)->Bool
// The closures are consumed in one synchronous MainActor frame. No provider
// permit, Boolean cache or resampling capability escapes this call.
typealias A2GroupCoordinatorMaintenanceAuthorizer=(A2GroupWarmMaintenanceSeed,()->A2GroupClockWriteRequest?,
    (_ willRequest:(Double)->Bool)->Bool)->A2GroupMaintenanceAuthorizationResult
@MainActor protocol A2GroupCoordinatorLane:AnyObject {
    var role:Int {get};var deviceID:UUID {get};var name:String {get};var generation:UUID {get}
    var groupState:A2GroupPeripheralLaneState {get}
    var binding:A2GroupPeripheralLaneState.Binding? {get}
    var physicalLinkCurrent:Bool {get}
    var disconnection:A2GroupPeripheralLaneState.Disconnection? {get}
    func start(physicalDeadlineHost:Double)->Bool
    func beginClock(epoch:UUID)->Bool
    func pauseForSuccessor()->Bool
    func pauseUnrequestedAuthorization(requestID:UUID)->Bool
    func acceptExpiredUnrequestedDiscard(_ request:A2GroupClockWriteRequest,at host:Double)->Bool
    func installWarmMaintenanceAuthorizer(_ value:@escaping A2GroupCoordinatorMaintenanceAuthorizer)->Bool
    func clockSnapshot()->A2GroupPeripheralLaneState.ClockSnapshot?
    func observeDisconnectedState()->A2GroupPeripheralLaneState.Disconnection?
    func stop(reason:String)
    func setGroupCallbacks(changed:@escaping ()->Void,invalidated:@escaping (String)->Void)
    func activateClockCausalObservation()
    func setClockCausalPhase(_ value:A2ClockCausalPhase)
}
extension A2GroupCoordinatorLane {
    func acceptExpiredUnrequestedDiscard(_ request:A2GroupClockWriteRequest,at host:Double)->Bool {false}
    func installWarmMaintenanceAuthorizer(_ value:@escaping A2GroupCoordinatorMaintenanceAuthorizer)->Bool {false}
    func activateClockCausalObservation(){}
    func setClockCausalPhase(_ value:A2ClockCausalPhase){}
}
@MainActor protocol A2GroupCoordinatorLaneFactory {
    func make(peer:A2GroupPeer,generation:UUID,authorize:@escaping A2GroupCoordinatorWriteAuthorizer)->(any A2GroupCoordinatorLane)?
}

struct A2GroupPlanningSnapshot:Sendable {
    let selection:A2GroupSelection,ownerID:UUID,physicalLeaseID:UUID
    let observedHost:Double,physicalDeadlineHost:Double
    let peers:[A2GroupPeripheralLaneState.ClockSnapshot]
    let captureReady=false,opticalSynchronizationVerified=false,ordinaryShutterConnected=false
}
// Closed-cycle metadata only: no clock fit, planning permit or write authority.
struct A2GroupClosedLogicalPhysicalIdentity:Encodable,Sendable {
    let selection:A2GroupSelection,coordinatorID:UUID,physicalSessionID:UUID,ownerID:UUID,physicalLeaseID:UUID
    let observedHost:Double,physicalDeadlineHost:Double,ownerIdleDeadlineHost:Double
    let bindings:[A2GroupLaneBinding],clockEpochs:[UUID],coordinatorPhase:String
    let ownerPendingCount:Int,laneWritePending:[Bool]
}
struct A2GroupClosedLogicalIdentityFailure:Error,Encodable,Sendable {
    let clause:String,role:Int?,coordinatorPhase:String,ownerPhase:String?
    let observedHost:Double?,observedHostBits:UInt64?,observedHostClass:String
    let ownerID:UUID?,physicalLeaseID:UUID?
}
struct A2GroupWarmNumericBoundary:Equatable,Sendable {
    let role:Int,generation:UUID,clockEpoch:UUID,sequence:UInt64,callbackHost:Double,handledHost:Double
}
struct A2GroupWarmNeverStartedRetirementObservation:Sendable {
    let coordinatorID:UUID,physicalSessionID:UUID,selectionID:UUID?,observedHost:Double
    fileprivate init(coordinatorID:UUID,physicalSessionID:UUID,selectionID:UUID?,observedHost:Double) {
        self.coordinatorID=coordinatorID;self.physicalSessionID=physicalSessionID;self.selectionID=selectionID;self.observedHost=observedHost
    }
}
@MainActor final class A2GroupNextLogicalCaptureAdmission {
    let id=UUID(),coordinatorID:UUID,physicalSessionID:UUID,ownerID:UUID,physicalLeaseID:UUID,context:A2GroupCaptureContext
    let priorClosureID:UUID,observedHost:Double,expiryHost:Double
    let sources:[A2GroupWarmNumericBoundary]
    private weak var issuer:A2GroupCoordinator?
    private var consumed=false
    fileprivate init(issuer:A2GroupCoordinator,physicalSessionID:UUID,owner:A2GroupOwner,context:A2GroupCaptureContext,
                     priorClosureID:UUID,observedHost:Double,expiryHost:Double,sources:[A2GroupWarmNumericBoundary]) {
        self.issuer=issuer;coordinatorID=issuer.retirementIdentity;self.physicalSessionID=physicalSessionID;ownerID=owner.ownerID;physicalLeaseID=owner.physicalLeaseID
        self.context=context;self.priorClosureID=priorClosureID;self.observedHost=observedHost;self.expiryHost=expiryHost;self.sources=sources
    }
    fileprivate func consume(issuer:A2GroupCoordinator,owner:A2GroupOwner,context:A2GroupCaptureContext,at host:Double)->Bool {
        guard !consumed,self.issuer === issuer,coordinatorID==issuer.retirementIdentity,
              physicalSessionID==issuer.warmPhysicalSessionID,ownerID==owner.ownerID,physicalLeaseID==owner.physicalLeaseID,self.context==context,
              host.isFinite,host>=observedHost,host<expiryHost else{return false}
        consumed=true;return true
    }
}

// Clock preparation only. This type has NO Take, capture-API or save method.
// "readyForPlanning" is an instantaneous genuine clock-quality observation,
// not a mode/power/readback/recharge/camera or optical synchronization permit.
// BEGIN N_RADIO_RETIREMENT_GATE
struct A2GroupRadioRetirementBinding: Equatable, Sendable {
    enum Kind:String,Sendable {case savedPhoto,knownNoTake}
    let runID:UUID,selectionID:UUID,candidate:String
    let coordinatorID:UUID?,ownerID:UUID?
    let kind:Kind
}
enum A2GroupRadioRetirementResult:Equatable {
    case retired(A2GroupRadioRetirementBinding,String)
    case pending(A2GroupRadioRetirementBinding)
    case blocked(String)
}
// Per-operation terminal latch. It grants no write/API/save authority.
@MainActor final class A2GroupRadioRetirementTicket {
    let binding:A2GroupRadioRetirementBinding
    private(set) var receiptSHA256:String?,obstruction:String?
    init(binding:A2GroupRadioRetirementBinding) {self.binding=binding}
    static func photoKind(requested:Set<Int>,returned:Set<Int>,claimed:Set<Int>,expected:Set<Int>,
                          hasUnknown:Bool,savedComplete:Bool,knownUnsent:Bool)->A2GroupRadioRetirementBinding.Kind? {
        guard !hasUnknown else{return nil}
        if savedComplete,requested==expected,returned==expected,claimed==expected,!expected.isEmpty {return .savedPhoto}
        if knownUnsent,requested.isEmpty,returned.isEmpty,claimed.isEmpty {return .knownNoTake}
        return nil
    }
    func reconcile(observed:A2GroupRadioRetirementBinding,hasUnknown:Bool,cameraClosed:Bool,
                   pendingWork:Bool,actualRadiosRetired:Bool,persist:()->String?)->A2GroupRadioRetirementResult {
        // Foreign observations never consume or poison this ticket.
        guard observed==binding else{return .blocked("foreignRadioRetirementObservation")}
        if let receiptSHA256 {return .retired(binding,receiptSHA256)}
        if let obstruction {return .blocked(obstruction)}
        if hasUnknown {obstruction="unknownRadioRetirement";return .blocked(obstruction!)}
        guard cameraClosed,!pendingWork,actualRadiosRetired else{return .pending(binding)}
        guard let hash=persist(),hash.utf8.count==64,
              hash.utf8.allSatisfy({(48...57).contains($0) || (97...102).contains($0)}) else {
            obstruction="radioRetirementReceiptPersistenceFailed";return .blocked(obstruction!)
        }
        receiptSHA256=hash;return .retired(binding,hash)
    }
}
// END N_RADIO_RETIREMENT_GATE

@MainActor final class A2GroupCoordinator {
    let retirementIdentity=UUID()
    enum Phase:String {case idle,checkingLegacy,connecting,warming,readyForPlanning,pausing,paused,stopping,stopped,quarantined,failed}
    enum Failure:String,Error {case invalidState,noExplicitGroupSelection,selectionChanged,missingLegacyContract,legacyRetirementRejected,invalidLane,missingPeer,clockRejected,ownerRejected,unknownWrite,pauseRejected,physicalDeadline,warmIdleExpired,wireEpochUnqualified}
    struct Event:Sendable {let kind:String,role:Int?,host:Double}
    let store:A2GroupSelectionStore,registry:A2GroupOwnershipRegistry
    let captureMode:A2GroupCaptureMode
    let warmPhysicalSessionID:UUID?
    private let factory:any A2GroupCoordinatorLaneFactory
    private let legacy:(any A2GroupLegacyRetirementContract)?
    private let now:()->Double
    private let automaticIdlePause:Bool
    private var scope:A2GroupLegacyRetirementScope?
    private var lanes:[Int:any A2GroupCoordinatorLane]=[:]
    private(set) var clockCausalPreRetirementSnapshot:A2ClockCausalLaneSnapshot?
    private var generations:[Int:UUID]=[:],startIssued=Set<Int>()
    private var retirementDelivered=false
    private(set) var uncertainWriteObserved=false
    // Plain layer-local metadata. First failure and most recent accepted
    // discard per selected role are bounded; neither is an authority input.
    private(set) var firstAuthorizationFailures:[Int:A2GroupExpiredMaintenanceRefusal]=[:]
    private(set) var lastUnrequestedDiscardDecisions:[Int:A2GroupExpiredMaintenanceRefusal]=[:]
    private(set) var firstMaintenancePreflightExpiries:[Int:A2GroupMaintenancePreflightObservation]=[:]
    private var bootstrapClockRejectionRole:Int?
    private var owner:A2GroupOwner?
    private var explicitCaptureCandidate:String?
    private enum CaptureLifecycle {
        case unissued,active(UUID),retired(A2GroupWarmPhotoClosure,Double,[A2GroupWarmNumericBoundary])
        case admission(A2GroupNextLogicalCaptureAdmission)
    }
    private var captureLifecycle:CaptureLifecycle = .unissued
    private var activeCapture:A2GroupCaptureTransport?
    private var photoClockContinuation:A2GroupPhotoClockContinuation?
    private var captureRuns=Set<UUID>(),capturePhotoIDs=Set<Int64>()
    // R28v2: logical captures this physical session can still admit (every capture, saved or refused, uses one).
    var remainingLogicalCaptureSlots:Int {max(0,registry.policy.maximumIntents-captureRuns.count)}
    private var supplemental:A2GroupSupplementalWriteLedger?
    private var settingsStream:A2GroupSettingsStreamLedger?
    private var startedHost:Double?,deadlineHost:Double?,idleDeadlineHost:Double?
    private var idleWork:DispatchWorkItem?
    private var processing=false,dirty=false,inAuthorization=false
    private var processInvocation:UInt64=0,processInvocationOverflow=false
    private var lastRootReadObservation:A2GroupRootReadObservation?
    private(set) var phase:Phase = .idle
    private(set) var failure:Failure?
    private(set) var selection:A2GroupSelection?
    private(set) var lastPlanningSnapshot:A2GroupPlanningSnapshot?
    private(set) var events:[Event]=[],eventDrops=0
    var onChanged:(()->Void)?
    var currentOwnerID:UUID? {owner?.ownerID}
    func warmNeverStartedRetirementObservation()->A2GroupWarmNeverStartedRetirementObservation? {
        guard captureMode.retainsPhysicalSession,[.failed,.stopped].contains(phase),scope==nil,
              lanes.isEmpty,startIssued.isEmpty,owner==nil,!uncertainWriteObserved,
              supplemental==nil,let physicalID=warmPhysicalSessionID else{return nil}
        let host=now();guard host.isFinite else{return nil}
        return .init(coordinatorID:retirementIdentity,physicalSessionID:physicalID,selectionID:selection?.selectionID,observedHost:host)
    }
    // Original idle-pause fence for this exact owner, observation only.
    // A returned deadline does not assert the owner is live/ready; callers
    // must still check current role bindings, phase and unknown work.
    func currentOwnerIdleDeadlineHost(ownerID:UUID)->Double? {
        if captureMode.retainsPhysicalSession,let owner,owner.ownerID==ownerID {return owner.idleDeadlineHost}
        guard owner?.ownerID==ownerID,let idleDeadlineHost,idleDeadlineHost.isFinite else{return nil}
        return idleDeadlineHost
    }
    var retirementHasUnknown:Bool {
        uncertainWriteObserved || supplemental?.hasUnknown == true || owner?.hasUnknown == true ||
            lanes.values.contains{$0.groupState.uncertainWrite} || phase == .quarantined
    }
    var retirementPendingWork:Bool {
        owner?.intent != nil || (owner?.pendingCount ?? 0)>0 || lanes.values.contains{$0.groupState.writePending}
    }
    // Explicitly re-drive after an owner/photo terminal arrives after disconnect.
    // This observes old closure only and never starts a lane or grants authority.
    func reconcileRadioRetirement() {finalizeDisconnections()}
    var expectedCount:Int {selection?.expectedCount ?? 0}
    var ordinaryShutterConnected:Bool {false}
    var lastOwnerCounters:[A2GroupCounters] {guard let owner else{return []};return owner.activeRoles.compactMap{try? owner.counters(role:$0)}}
    init(store:A2GroupSelectionStore,registry:A2GroupOwnershipRegistry,factory:any A2GroupCoordinatorLaneFactory,
         legacyRetirement:(any A2GroupLegacyRetirementContract)?,now:@escaping ()->Double,automaticIdlePause:Bool=true,
         captureMode:A2GroupCaptureMode = .cold,warmPhysicalSessionID:UUID?=nil) {
        self.store=store;self.registry=registry;self.factory=factory;legacy=legacyRetirement
        self.now=now;self.automaticIdlePause=automaticIdlePause
        self.captureMode=captureMode
        self.warmPhysicalSessionID=warmPhysicalSessionID
    }
    private func event(_ kind:String,role:Int?=nil,host:Double?=nil) {
        let e=Event(kind:kind,role:role,host:host ?? now())
        if events.count<96 {events.append(e)} else {eventDrops+=1}
    }
    private func selectedNow(_ expected:A2GroupSelection)->Bool {
        guard case .group(let envelope)=store.load() else{return false}
        return envelope.enabled && envelope.selection==expected
    }
    private func rootContractCurrent(at host:Double)->Bool {
        guard let legacy,let scope,let selection,host.isFinite,host>=scope.checkedHost,host<scope.expiresHost,
              selectedNow(selection) else {
            lastRootReadObservation = .init(requestedHost:.init(raw:host),leaf:"prefixCompound",providerCallCount:0,detail:nil,detailBinding:"isCurrentUnreached")
            return false
        }
        let current=legacy.isCurrent(scope,selection:selection,at:host)
        let detail=legacy.lastCurrentObservation
        let bound=detail?.requestedHost.bitPattern==host.bitPattern
        lastRootReadObservation = .init(requestedHost:.init(raw:host),leaf:current ? "passed":"legacyIsCurrent",
            providerCallCount:bound ? detail?.providerCallCount:nil,detail:bound ? detail:nil,
            detailBinding:detail==nil ? "unavailable":(bound ? "sameRequestedHost":"mismatchedRequestedHost"))
        return current
    }
    func start() throws {
        guard phase == .idle else {throw Failure.invalidState}
        guard case .group(let envelope)=store.load(),envelope.enabled else {throw Failure.noExplicitGroupSelection}
        let selected=envelope.selection;try selected.validate()
        guard let legacy else {throw Failure.missingLegacyContract}
        let host=now();guard host.isFinite,host>=0,(host+registry.policy.lifetime).isFinite else {throw Failure.invalidState}
        phase = .checkingLegacy;selection=selected
        var calls=0
        let allowed=legacy.performAfterRetirement(selection:selected,at:host) { [self] value in
            calls+=1
            guard calls==1,value.selectionID==selected.selectionID,value.selectedDeviceIDs==selected.deviceIDs,
                  value.checkedHost==host,value.expiresHost.isFinite,value.expiresHost>host,
                  !value.evidenceReference.isEmpty,value.evidenceReference.utf8.count<=2048,
                  selectedNow(selected),legacy.isCurrent(value,selection:selected,at:host) else{return false}
            scope=value;startedHost=host;deadlineHost=host+registry.policy.lifetime
            generations=Dictionary(uniqueKeysWithValues:selected.peers.map{($0.role,UUID())})
            // Build/validate the complete roster before starting any real lane.
            for peer in selected.peers {
                let generation=generations[peer.role]!
                guard let lane=factory.make(peer:peer,generation:generation,authorize:{[weak self] request,sink in
                    self?.authorize(request,sink:sink) ?? false
                }),lane.role==peer.role,lane.deviceID==peer.deviceID,lane.name==peer.name,lane.generation==generation else {
                    failure = .invalidLane;return false
                }
                if captureMode == .warmSavedCaptureV1 {
                    guard lane.installWarmMaintenanceAuthorizer({[weak self,weak lane] seed,generate,sink in
                        guard let self else {lane?.stop(reason:"maintenanceOwnerUnavailable");return .notGenerated}
                        return self.authorizeMaintenance(seed:seed,generate:generate,sink:sink)
                    }) else {failure = .invalidLane;return false}
                }
                lanes[peer.role]=lane
                if A2ClockCausalConfiguration.enabled,captureMode == .warmSavedCaptureV1 {lane.activateClockCausalObservation()}
                lane.setGroupCallbacks(changed:{[weak self] in self?.laneChanged(role:peer.role,generation:generation)},
                    invalidated:{[weak self] _ in self?.laneInvalidated(role:peer.role,generation:generation)})
            }
            guard lanes.count==selected.expectedCount,Set(lanes.values.map(\.generation)).count==selected.expectedCount else{return false}
            phase = .connecting;event("legacyRootContractAccepted")
            for peer in selected.peers {
                startIssued.insert(peer.role)
                guard lanes[peer.role]?.start(physicalDeadlineHost:deadlineHost!) == true else {failure = .invalidLane;return false}
            }
            return true
        }
        guard allowed,calls==1,failure==nil else {
            if scope==nil && lanes.isEmpty {failure = .legacyRetirementRejected;phase = .failed;throw Failure.legacyRetirementRejected}
            stopInternal(failure ?? .legacyRetirementRejected);throw failure ?? Failure.legacyRetirementRejected
        }
        processChanges()
    }
    // Explicit N capture preparation entry. Calling ordinary start() never
    // opts a clock-only coordinator into settings/Take capability creation.
    func startCapturePreparation(candidate:String) throws {
        guard phase == .idle,!candidate.isEmpty,candidate.utf8.count<=128 else {throw Failure.invalidState}
        guard captureMode == .cold || warmPhysicalSessionID != nil else {throw Failure.invalidState}
        explicitCaptureCandidate=candidate;try start()
    }
    func makeCaptureTransport(context:A2GroupCaptureContext,safety:any A2GroupCaptureSafetyPort)->A2GroupCaptureTransport? {
        guard case .unissued=captureLifecycle else{return nil}
        guard context.candidate==explicitCaptureCandidate,
              phase == .readyForPlanning,planningSnapshot() != nil,let owner,let selection,let supplemental,
              owner.intent==nil,!supplemental.hasUnknown else{return nil}
        return constructCaptureTransport(context:context,safety:safety,owner:owner,selection:selection,supplemental:supplemental)
    }
    private func constructCaptureTransport(context:A2GroupCaptureContext,safety:any A2GroupCaptureSafetyPort,
                                            owner:A2GroupOwner,selection:A2GroupSelection,supplemental:A2GroupSupplementalWriteLedger)->A2GroupCaptureTransport? {
        guard !captureRuns.contains(context.runID),!capturePhotoIDs.contains(context.photoID),
              captureRuns.count<registry.policy.maximumIntents else{return nil}
        let actual=selection.peers.compactMap{lanes[$0.role] as? any A2GroupCaptureLane}
        guard actual.count==selection.expectedCount else{return nil}
        if captureMode == .warmSavedCaptureV1,settingsStream==nil {settingsStream=A2GroupSettingsStreamLedger(expectedCount:selection.expectedCount)}
        let bridge=A2GroupCaptureBridge(selection:selection,owner:owner,lanes:actual,supplemental:supplemental,
            generationWriteLimit:registry.policy.lifetimeWritesPerGeneration,now:now,
            current:{[weak self] in guard let self else{return false};return self.rootContractCurrent(at:self.now()) &&
                ![.stopping,.stopped,.failed,.quarantined,.paused].contains(self.phase) && self.owner?.ownerID==owner.ownerID},
            refreshClockProofs:{[weak self] in self?.planningSnapshot() != nil},
            uncertain:{[weak self] in self?.stopInternal(.unknownWrite)},settingsStream:settingsStream)
        guard let transport=A2GroupCaptureTransport(bridge:bridge,context:context,safety:safety,captureMode:captureMode,
            photoClockContinuationSink:{[weak self] transport,continuation in
                guard let self,self.captureMode.retainsPhysicalSession,self.activeCapture === transport,
                      self.owner?.ownerID==owner.ownerID,self.photoClockContinuation==nil else{return false}
                self.photoClockContinuation=continuation;return true
            }) else{return nil}
        if A2ClockCausalConfiguration.enabled,captureMode == .warmSavedCaptureV1 {
            transport.clockCausalPhaseObserver={ [weak self] value in self?.setClockCausalPhase(value) }
        }
        activeCapture=transport;captureLifecycle = .active(transport.transportID)
        captureRuns.insert(context.runID);capturePhotoIDs.insert(context.photoID);return transport
    }
    private struct NumericBoundaryFailure:Error {let role:Int?,facts:A2GroupAdmissionFacts}
    private func warmNumericBoundaryResult(_ snapshots:[A2GroupPeripheralLaneState.ClockSnapshot],at host:Double)->Result<[A2GroupWarmNumericBoundary],NumericBoundaryFailure> {
        var facts=A2GroupAdmissionFacts()
        guard let owner,snapshots.count==owner.selection.expectedCount else{return .failure(.init(role:nil,facts:facts))}
        var result:[A2GroupWarmNumericBoundary]=[]
        for (role,s) in snapshots.enumerated() {
            guard s.role==role,s.deviceID==owner.bindings[role].deviceID,s.generation==owner.bindings[role].generation,
                  s.clockEpoch==owner.clockEpochs[role],s.clockProofEligible,
                  s.syncWrites==1,s.initialTimeWrites==1,s.generationWriteRequests==s.generationWriteReturns,
                  let sequence=s.lastNumericSequence,let callback=s.lastNumericCallbackHost,let handled=s.lastNumericHandledHost,
                  callback.isFinite,handled.isFinite,callback<=handled,handled<=host else{return .failure(.init(role:role,facts:facts))}
            facts.count("role\(role).sequence",sequence);facts.number("role\(role).callbackHost",callback);facts.number("role\(role).handledHost",handled)
            result.append(.init(role:role,generation:s.generation,clockEpoch:s.clockEpoch,sequence:sequence,callbackHost:callback,handledHost:handled))
        }
        return .success(result)
    }
    private func warmNumericBoundary(_ snapshots:[A2GroupPeripheralLaneState.ClockSnapshot],at host:Double)->[A2GroupWarmNumericBoundary]? {
        try? warmNumericBoundaryResult(snapshots,at:host).get()
    }
    func retireLogicalCaptureForWarmReuse(_ transport:A2GroupCaptureTransport,closure:A2GroupWarmPhotoClosure)->Bool {
        guard captureMode.retainsPhysicalSession,activeCapture === transport,
              case .active(let id)=captureLifecycle,id==transport.transportID,let owner,
              transport.warmPhotoSealed,transport.warmObserversDetached,!transport.hasUnknownWrites,!transport.cancellationRequested,
              owner.phase == .idle,owner.intent==nil,owner.pendingCount==0,!owner.hasUnknown,
              lanes.values.allSatisfy({!$0.groupState.writePending && !$0.groupState.uncertainWrite && $0.physicalLinkCurrent}) else{return false}
        let host=now()
        guard rootContractCurrent(at:host),host<owner.physicalDeadlineHost,
              let idle=owner.idleDeadlineHost,host<idle,
              let snapshots=currentCaptureClockSnapshots(),let sources=warmNumericBoundary(snapshots,at:host),
              closure.consume(transport:transport,owner:owner) else{return false}
        owner.revokePhotoClockContinuation();photoClockContinuation=nil;activeCapture=nil
        captureLifecycle = .retired(closure,host,sources)
        // Only an actual core saved finish establishes a new idle interval.
        // Unlit preparation neither changes nor re-arms the existing timer.
        if closure.kind == .savedPhoto {idleDeadlineHost=owner.idleDeadlineHost;armIdlePause()}
        event("logicalCaptureRetiredForWarmKeeper",host:host)
        setClockCausalPhase(.idle)
        return true
    }
    private struct EligibilityFailure:Error {let leaf:String,facts:A2GroupAdmissionFacts,rootRead:A2GroupRootReadObservation?}
    private func warmContextEligibilityResult(_ context:A2GroupCaptureContext,closure:A2GroupWarmPhotoClosure,at host:Double)->Result<(A2GroupAdmissionFacts,A2GroupRootReadObservation?),EligibilityFailure> {
        var facts=A2GroupAdmissionFacts()
        func no(_ leaf:String,root:A2GroupRootReadObservation?=nil)->Result<(A2GroupAdmissionFacts,A2GroupRootReadObservation?),EligibilityFailure> {
            .failure(.init(leaf:leaf,facts:facts,rootRead:root))
        }
        guard settingsStreamCurrent() else{return no("settingsStream")}
        guard let owner,let selection,let supplemental,captureMode.retainsPhysicalSession else{return no("ownerSelectionSupplementalModeCompound")}
        guard context.valid,context.selectionID==selection.selectionID,context.candidate==explicitCaptureCandidate else{return no("contextIdentityCompound")}
        guard owner.phase == .idle,owner.intent==nil else{return no("ownerPhaseOrIntent")}
        let pending=owner.pendingCount;facts.number("ownerPending",Double(pending))
        guard pending==0 else{return no("ownerPending")}
        guard !retirementHasUnknown else{return no("retirementUnknown")}
        guard !captureRuns.contains(context.runID),!capturePhotoIDs.contains(context.photoID),captureRuns.count<registry.policy.maximumIntents else{return no("logicalUniquenessOrCount")}
        facts.number("requestHost",context.originalRequestHost);facts.number("finishedHost",closure.finishedHost)
        facts.number("minimumSpacing",registry.policy.minimumSpacing)
        facts.number("spacingDelta",context.originalRequestHost-closure.finishedHost)
        guard context.originalRequestHost>=closure.finishedHost+registry.policy.minimumSpacing else{return no("spacing")}
        guard context.originalRequestHost<=host,host<context.originalRequestHost+registry.policy.intentLifetime else{return no("requestWindow")}
        let physical=owner.physicalDeadlineHost;facts.number("physicalDeadline",physical);facts.number("physicalMargin",physical-host)
        guard host<physical else{return no("physicalDeadline")}
        guard let idle=owner.idleDeadlineHost else{return no("idleDeadlineMissing")}
        facts.number("idleDeadline",idle);facts.number("idleMargin",idle-host)
        guard host<idle else{return no("idleDeadline")}
        let accepted=owner.physicalAcceptedIntents;facts.number("acceptedIntents",Double(accepted))
        guard accepted<registry.policy.maximumIntents else{return no("acceptedCount")}
        if closure.kind == .savedPhoto {
            do {try owner.validateNextContextAdmission(runID:context.runID,photoID:context.photoID,cameraEpoch:context.cameraEpoch,
                originalRequestHost:context.originalRequestHost,at:host)}
            catch {facts.label("ownerError",(error as? A2GroupOwnershipError)?.rawValue ?? "other");return no("ownerValidateNext")}
        }
        for role in selection.peers.indices {
            guard let counters=try? owner.counters(role:role) else{return no("budgetCountersUnavailable")}
            let generated=counters.generated;facts.count("role\(role).generated",generated)
            guard generated<=registry.policy.lifetimeWritesPerGeneration else{return no("budgetGeneratedLimit")}
            let left=registry.policy.lifetimeWritesPerGeneration-generated;facts.count("role\(role).remaining",left)
            let firstSettings=supplemental.settingsGenerated[role];facts.count("role\(role).settingsAtLimit",firstSettings)
            guard firstSettings<=left else{return no("budgetSettingsLimit")}
            let secondSettings=supplemental.settingsGenerated[role];facts.count("role\(role).settingsAtReservation",secondSettings)
            let required=registry.policy.maintenancePerIntent+3;facts.count("role\(role).requiredReservation",required)
            guard left-secondSettings>=required else{return no("budgetReservation")}
        }
        let current=rootContractCurrent(at:host),root=lastRootReadObservation
        guard current else{return no("rootContract",root:root)}
        return .success((facts,root))
    }
    private var captureLifecycleObservation:String {
        switch captureLifecycle {case .unissued:return "unissued";case .active:return "active";case .retired:return "retired";case .admission:return "admission"}
    }
    func issueNextLogicalCaptureAdmissionResult(context:A2GroupCaptureContext)->Result<A2GroupNextAdmissionIssue,A2GroupAdmissionRefusal> {
        let lifecycle=captureLifecycleObservation
        var facts=A2GroupAdmissionFacts(),process:A2GroupProcessObservation?,roots:[A2GroupRootReadObservation]=[],roles:[Int:String]=[:]
        func observation(_ outcome:String,_ leaf:String)->A2GroupNextAdmissionObservation {
            .init(runID:context.runID,photoID:context.photoID,selectionID:context.selectionID,candidate:context.candidate,
                outcome:outcome,leaf:leaf,keeperPhaseBefore:nil,keeperPhaseAfter:nil,lifecycle:lifecycle,
                coordinatorPhaseAfter:phase.rawValue,coordinatorFailureAfter:failure?.rawValue,
                process:process,facts:facts,roles:roles,rootReads:roots,originalRequestHost:.init(raw:context.originalRequestHost))
        }
        func no(_ leaf:String)->Result<A2GroupNextAdmissionIssue,A2GroupAdmissionRefusal> {.failure(.init(observation:observation("refused",leaf)))}
        guard case .retired(let closure,let retiredHost,let previous)=captureLifecycle else{return no("captureLifecycle")}
        let evaluated=planningSnapshotWithObservation();process=evaluated.1
        if let root=evaluated.1.rootRead {roots.append(root)}
        guard let snapshot=evaluated.0,let owner,let physicalSessionID=warmPhysicalSessionID else{return no("planningSnapshotOwnerOrScope")}
        let host=now();facts.number("host",host)
        roles=Dictionary(uniqueKeysWithValues:snapshot.selection.peers.map{($0.role,"unreached")})
        switch warmContextEligibilityResult(context,closure:closure,at:host) {
        case .failure(let error):
            facts=error.facts;facts.number("host",host)
            if let root=error.rootRead {roots.append(root)}
            return no("eligibility."+error.leaf)
        case .success(let value):facts=value.0;facts.number("host",host);if let root=value.1 {roots.append(root)}
        }
        let sources:[A2GroupWarmNumericBoundary]
        switch warmNumericBoundaryResult(snapshot.peers,at:host) {
        case .failure(let error):
            facts.merge(error.facts)
            if let failedRole=error.role {
                for role in 0..<failedRole {roles[role]="boundaryEvaluated"}
                roles[failedRole]="firstFailedBoundary"
            }
            return no("numericBoundaryCompound")
        case .success(let value):
            sources=value
            for role in value.indices {roles[role]="boundaryPassedFreshnessUnreached"}
        }
        guard sources.count==previous.count else{return no("numericBoundaryCount")}
        facts.number("retiredHost",retiredHost)
        for (role,source) in sources.enumerated() {
            roles[role]="evaluated"
            facts.count("role\(role).sequence",source.sequence);facts.count("role\(role).previousSequence",previous[role].sequence)
            guard source.sequence>previous[role].sequence else{return no("freshness.sequence")}
            facts.count("role\(role).sequenceDelta",source.sequence-previous[role].sequence)
            facts.number("role\(role).callbackHost",source.callbackHost)
            guard source.callbackHost>=retiredHost else{return no("freshness.callback")}
            facts.number("role\(role).handledHost",source.handledHost)
            guard source.handledHost>=retiredHost else{return no("freshness.handled")}
        }
        let expiry=min(owner.physicalDeadlineHost,owner.idleDeadlineHost ?? host,context.originalRequestHost+registry.policy.intentLifetime)
        facts.number("expiry",expiry);facts.number("expiryMargin",expiry-host)
        guard host<expiry else{return no("expiry")}
        let token=A2GroupNextLogicalCaptureAdmission(issuer:self,physicalSessionID:physicalSessionID,owner:owner,context:context,priorClosureID:closure.id,
            observedHost:host,expiryHost:expiry,sources:sources)
        captureLifecycle = .admission(token)
        return .success(.init(admission:token,observation:observation("issued","issued")))
    }
    func issueNextLogicalCaptureAdmission(context:A2GroupCaptureContext)->A2GroupNextLogicalCaptureAdmission? {
        try? issueNextLogicalCaptureAdmissionResult(context:context).get().admission
    }
    func prepareNextLogicalCapture(context:A2GroupCaptureContext,admission:A2GroupNextLogicalCaptureAdmission,
                                   safety:any A2GroupCaptureSafetyPort)->A2GroupCaptureTransport? {
        guard captureMode.retainsPhysicalSession,case .admission(let issued)=captureLifecycle,issued === admission,
              let owner,let selection,let supplemental,owner.intent==nil,
              let snapshot=planningSnapshot() else{return nil}
        let host=now()
        guard !retirementHasUnknown,rootContractCurrent(at:host),owner.phase == .idle,owner.pendingCount==0,
              let idle=owner.idleDeadlineHost,host<idle,host<owner.physicalDeadlineHost,
              let current=warmNumericBoundary(snapshot.peers,at:host),current.count==admission.sources.count,
              current.enumerated().allSatisfy({role,s in s.generation==admission.sources[role].generation && s.clockEpoch==admission.sources[role].clockEpoch &&
                  s.sequence>=admission.sources[role].sequence && s.callbackHost>=admission.sources[role].callbackHost}),
              admission.consume(issuer:self,owner:owner,context:context,at:host) else{return nil}
        // Token consumption creates a fresh logical transport only. begin is
        // still owned by the unchanged final V3 dispatch after R1 selection.
        return constructCaptureTransport(context:context,safety:safety,owner:owner,selection:selection,supplemental:supplemental)
    }
    func ownsLogicalCapture(_ transport:A2GroupCaptureTransport)->Bool {
        guard activeCapture === transport,case .active(let id)=captureLifecycle else{return false}
        return id==transport.transportID && transport.context.selectionID==selection?.selectionID &&
            transport.context.candidate==explicitCaptureCandidate && !transport.warmPhotoSealed
    }
    private func laneChanged(role:Int,generation:UUID) {
        guard lanes[role]?.generation==generation else{return}
        if processing {dirty=true;return};processChanges()
    }
    private func laneInvalidated(role:Int,generation:UUID) {
        guard lanes[role]?.generation==generation else{return}
        if [.stopping,.stopped,.quarantined,.failed].contains(phase) {finalizeDisconnections();return}
        stopInternal(lanes[role]?.groupState.uncertainWrite == true ? .unknownWrite:.missingPeer)
    }
    @discardableResult private func processChanges(refreshProofs:Bool=false)->A2GroupProcessObservation {
        let invocation:UInt64?
        if processInvocation == .max {processInvocationOverflow=true;invocation=nil}
        else {processInvocation+=1;invocation=processInvocation}
        let before=phase.rawValue
        var facts=A2GroupAdmissionFacts(),roles:[Int:String]=[:],rootRead:A2GroupRootReadObservation?
        func observed(_ leaf:A2GroupProcessObservation.Leaf,role:Int?=nil)->A2GroupProcessObservation {
            .init(invocation:invocation.map(A2GroupAdmissionUnsigned.init),invocationOverflow:processInvocationOverflow,
                leaf:leaf,role:role,phaseBefore:before,phaseAfter:phase.rawValue,stopReasonAfter:failure?.rawValue,
                facts:facts,roles:roles,rootRead:rootRead)
        }
        guard !processing else {dirty=true;return observed(.reentrantDeferred)}
        processing=true
        defer {
            processing=false
            if dirty {dirty=false;Task { @MainActor [weak self] in self?.processChanges() }}
        }
        if [.stopping,.quarantined].contains(phase) {finalizeDisconnections();return observed(.terminalReconcile)}
        guard [.connecting,.warming,.readyForPlanning].contains(phase),let selection else{return observed(.phaseOrSelectionCompound)}
        roles=Dictionary(uniqueKeysWithValues:selection.peers.map{($0.role,"unreached")})
        let host=now();facts.number("host",host)
        let rootCurrent=rootContractCurrent(at:host);rootRead=lastRootReadObservation
        guard rootCurrent else {stopInternal(selectedNow(selection) ? .legacyRetirementRejected:.selectionChanged);return observed(.rootContract)}
        guard let startedHost else {stopInternal(.physicalDeadline);return observed(.physicalDeadline)}
        guard let deadlineHost else {stopInternal(.physicalDeadline);return observed(.physicalDeadline)}
        facts.number("physicalDeadline",deadlineHost)
        guard host<deadlineHost else {stopInternal(.physicalDeadline);return observed(.physicalDeadline)}
        if captureMode.retainsPhysicalSession,let owner,owner.phase == .idle {
            let derived=owner.idleDeadlineHost
            if derived != idleDeadlineHost {idleDeadlineHost=derived;armIdlePause()}
        }
        if owner?.phase == .idle,let idleDeadlineHost,host>=idleDeadlineHost {
            facts.number("idleDeadline",idleDeadlineHost)
            if captureMode.retainsPhysicalSession {stopInternal(.warmIdleExpired);return observed(.idleExpired)}
            _=performPause(unrequested:nil);return observed(.idleExpired)
        }
        if owner==nil {
            guard selection.peers.allSatisfy({lanes[$0.role]?.groupState.phase == .linked}) else{return observed(.bootstrapPending)}
            let bindings=selection.peers.compactMap {peer -> A2GroupLaneBinding? in
                guard let l=lanes[peer.role],l.physicalLinkCurrent,let b=l.binding,b.role==peer.role,b.deviceID==peer.deviceID,
                      b.generation==l.generation,b.connectedHost>=startedHost,b.connectedHost<=host,b.physicalDeadlineHost==deadlineHost else{return nil}
                return .init(role:b.role,deviceID:b.deviceID,generation:b.generation,physicalOriginHost:b.connectedHost)
            }
            guard bindings.count==selection.expectedCount else {stopInternal(.invalidLane);return observed(.bootstrapBinding)}
            do {
                owner=try registry.create(selection:selection,bindings:bindings,clockEpochs:bindings.map{_ in UUID()},
                    candidate:explicitCaptureCandidate ?? "coscam-group-clock-only-unqualified-v1",physicalStartedHost:startedHost,at:host,
                    photoClockPolicy:captureMode.retainsPhysicalSession ? .continuousKeeper:.coldSuspend)
                supplemental=A2GroupSupplementalWriteLedger(expectedCount:selection.expectedCount)
            } catch {facts.label("error",(error as? A2GroupOwnershipError)?.rawValue ?? "other");stopInternal(.ownerRejected);return observed(.bootstrapCreate)}
            phase = .warming
            for peer in selection.peers {
                guard lanes[peer.role]?.beginClock(epoch:owner!.clockEpochs[peer.role]) == true else {
                    if A2ClockCausalConfiguration.enabled,captureMode == .warmSavedCaptureV1,bootstrapClockRejectionRole==nil {bootstrapClockRejectionRole=peer.role}
                    stopInternal(.clockRejected);return observed(.bootstrapClock,role:peer.role)
                }
            }
        }
        guard let owner else{return observed(.ownerMissing)}
        var snapshots:[A2GroupPeripheralLaneState.ClockSnapshot]=[]
        var proofDeadlines:[Double]=[]
        for peer in selection.peers {
            roles[peer.role]="evaluated"
            guard let l=lanes[peer.role],l.physicalLinkCurrent,!l.groupState.uncertainWrite else {stopInternal(.missingPeer);return observed(.laneLinkOrUnknown,role:peer.role)}
            let pending=l.groupState.writePending;facts.flag("role\(peer.role).writePending",pending)
            guard !pending else {phase = .warming;lastPlanningSnapshot=nil;return observed(.laneWritePending,role:peer.role)}
            guard let s=l.clockSnapshot() else {phase = .warming;lastPlanningSnapshot=nil;return observed(.laneSnapshotNil,role:peer.role)}
            guard s.role==peer.role,s.deviceID==peer.deviceID,s.generation==owner.bindings[peer.role].generation,
                  s.clockEpoch==owner.clockEpochs[peer.role] else {phase = .warming;lastPlanningSnapshot=nil;return observed(.laneIdentity,role:peer.role)}
            let sync=s.syncWrites;facts.number("role\(peer.role).sync",Double(sync))
            guard sync==1 else {phase = .warming;lastPlanningSnapshot=nil;return observed(.laneSetupCounts,role:peer.role)}
            let initial=s.initialTimeWrites;facts.number("role\(peer.role).initial",Double(initial))
            guard initial==1 else {phase = .warming;lastPlanningSnapshot=nil;return observed(.laneSetupCounts,role:peer.role)}
            let numeric=s.postInitialNumericNotifications;facts.number("role\(peer.role).postInitialNumeric",Double(numeric))
            guard numeric>=10 else {phase = .warming;lastPlanningSnapshot=nil;return observed(.laneSetupCounts,role:peer.role)}
            let requests=s.generationWriteRequests,returns=s.generationWriteReturns
            facts.count("role\(peer.role).writeRequests",requests);facts.count("role\(peer.role).writeReturns",returns)
            guard requests==returns else {phase = .warming;lastPlanningSnapshot=nil;return observed(.laneGenerationAccounting,role:peer.role)}
            guard s.clockProofEligible else {
                phase = .warming;lastPlanningSnapshot=nil;event("wireEpochPlanningUnqualified",role:peer.role);return observed(.laneProofIneligible,role:peer.role)
            }
            let quality=s.clock.preparationQuality(at:host)
            facts.label("role\(peer.role).qualityStatus",quality.rawStatus.rawValue)
            guard quality.ready else {
                // R20 observation only: record the already-computed window facts
                // of the refused role. Absent keys stay absent (never zero);
                // no threshold, admission, or retry behavior changes.
                for key in ["a2ClockWindowCount","a2ClockWindowSpanMs","a2ClockResidualSpanMs","a2ClockResidualP95Ms",
                            "a2ClockDistinctAgeMs","a2ClockAnyArrivalAgeMs","a2ClockHandlerLagMaxMs","a2ClockDistinctTotal",
                            "a2ClockRecentCount","recent_a2ClockResidualSpanMs","recent_a2ClockWindowSpanMs",
                            "recent_a2ClockDistinctAgeMs","recent_a2ClockHandlerLagMaxMs","a2PreparationExperimental",
                            // R22: surface delayed-delivery classification already computed by
                            // A2ClockProjection.snapshot / preparationQuality (no threshold change).
                            "a2ClockDelayedDeliveryCandidates","a2ClockDelayedDeliveryExcluded",
                            "a2ClockDelayedDeliveryCallbackHost","a2ClockDelayedDeliveryFirstCandidateHost",
                            "a2ClockDelayedDeliveryDownMs","a2ClockRawResidualSpanMs",
                            "recent_a2ClockDelayedDeliveryCandidates","recent_a2ClockDelayedDeliveryExcluded",
                            "recent_a2ClockDelayedDeliveryCallbackHost","recent_a2ClockRawResidualSpanMs"] {
                    if let v=quality.values[key] {facts.number("role\(peer.role).q.\(key)",v)}
                }
                phase = .warming;lastPlanningSnapshot=nil;return observed(.qualityNotReady,role:peer.role)
            }
            let query=quality.values["a2ClockQueryHost"];if let query {facts.number("role\(peer.role).queryHost",query)}
            guard query==host else {phase = .warming;lastPlanningSnapshot=nil;return observed(.qualityQueryHost,role:peer.role)}
            guard let last=quality.values["a2ClockLastDistinctHost"],last.isFinite else {phase = .warming;lastPlanningSnapshot=nil;return observed(.lastDistinctMissing,role:peer.role)}
            facts.number("role\(peer.role).lastDistinctHost",last)
            let limit=min(deadlineHost,last+A2ClockProjection.maximumAge);facts.number("role\(peer.role).proofLimit",limit)
            guard host<limit else {phase = .warming;lastPlanningSnapshot=nil;return observed(.aged,role:peer.role)}
            snapshots.append(s);proofDeadlines.append(limit)
        }
        guard snapshots.count==selection.expectedCount else {stopInternal(.missingPeer);return observed(.snapshotCount)}
        if owner.phase == .warming || refreshProofs {
            var proofRole:Int?
            do {
                for s in snapshots {
                    proofRole=s.role
                    try owner.installClockProof(.init(proofID:UUID(),role:s.role,deviceID:s.deviceID,generation:s.generation,
                        clockEpoch:s.clockEpoch,sampledHost:host,validUntilHost:proofDeadlines[s.role]),at:host)
                }
            } catch {facts.label("error",(error as? A2GroupOwnershipError)?.rawValue ?? "other");stopInternal(.ownerRejected);return observed(.proofInstall,role:proofRole)}
        }
        if idleDeadlineHost==nil {
            idleDeadlineHost=min(deadlineHost,host+registry.policy.idleLifetime);armIdlePause()
        }
        lastPlanningSnapshot = .init(selection:selection,ownerID:owner.ownerID,physicalLeaseID:owner.physicalLeaseID,
            observedHost:host,physicalDeadlineHost:deadlineHost,peers:snapshots)
        phase = .readyForPlanning;onChanged?()
        return observed(.ready)
    }
    // Observe the still-owned physical scope of a completed logical cycle.
    // This deliberately does not call processChanges/clockSnapshot, install a
    // clock proof, evaluate fit/age, mutate phase, or publish onChanged. The
    // existing root-contract safety observation remains explicit; that provider
    // may retain its own bounded observation metadata, never grants new work.
    func setClockCausalPhase(_ value:A2ClockCausalPhase){
        guard A2ClockCausalConfiguration.enabled,captureMode == .warmSavedCaptureV1 else{return}
        for lane in lanes.values {lane.setClockCausalPhase(value)}
    }
    func clockCausalLaneEvidence()->[A2ClockCausalLaneRecorder.Evidence]{
        guard A2ClockCausalConfiguration.enabled,captureMode == .warmSavedCaptureV1 else{return []}
        return lanes.keys.sorted().compactMap{lanes[$0]?.groupState.clockCausalObservation?.evidence}
    }
    private func clockCausalLaneSnapshot(source:A2ClockCausalLaneSnapshot.Source,at host:Double)->A2ClockCausalLaneSnapshot {
        let expected=selection?.peers.map(\.role) ?? [],rows=clockCausalLaneEvidence()
        let bindings = !expected.isEmpty && rows.count==expected.count && rows.allSatisfy {row in
            guard let peer=selection?.peers.first(where:{$0.role==row.role}) else{return false}
            return peer.deviceID==row.deviceID && generations[row.role]==row.generation
        }
        let authorizations=firstAuthorizationFailures.keys.sorted().compactMap{firstAuthorizationFailures[$0]} +
            lastUnrequestedDiscardDecisions.keys.sorted().compactMap{lastUnrequestedDiscardDecisions[$0]}
        let laneFailures=lanes.keys.sorted().compactMap{lanes[$0]?.groupState.firstAuthorizationFailure}
        return .init(source:source,observedHost:host,expectedRoles:expected,lanes:rows,expectedBindingsMatched:bindings,
            coordinatorAuthorizations:authorizations,laneAuthorizations:laneFailures,bootstrapClockRejectionRole:bootstrapClockRejectionRole,
            maintenancePreflightExpiries:firstMaintenancePreflightExpiries.keys.sorted().compactMap{firstMaintenancePreflightExpiries[$0]})
    }
    // R20 observation only: pre-session refusal lane state. Not terminal evidence.
    func clockCausalLaneEvidenceForAdmissionRefusal(at host:Double)->A2ClockCausalLaneSnapshot {
        clockCausalLaneSnapshot(source:.admissionRefusal,at:host)
    }
    func clockCausalLaneEvidenceForTerminal(at host:Double)->A2ClockCausalLaneSnapshot {
        let live=clockCausalLaneSnapshot(source:.liveTerminal,at:host)
        if live.coverageComplete {return live}
        guard let prior=clockCausalPreRetirementSnapshot,!prior.lanes.isEmpty else{return live}
        return .init(source:.preRetirementFallback,observedHost:prior.observedHost,expectedRoles:prior.expectedRoles,
            lanes:prior.lanes,expectedBindingsMatched:prior.expectedBindingsMatched,liveRolesWithRecorder:live.rolesWithRecorder,
            coordinatorAuthorizations:live.coordinatorAuthorizations,laneAuthorizations:live.laneAuthorizations,
            bootstrapClockRejectionRole:live.bootstrapClockRejectionRole,maintenancePreflightExpiries:live.maintenancePreflightExpiries)
    }
    @discardableResult func settingsStreamCurrent()->Bool {
        switch captureMode {
        case .cold,.warmKeeperNonfiring:return true
        case .warmSavedCaptureV1:
            guard let ledger=settingsStream else{return false}
            var valid=true
            for (role,lane) in lanes {
                guard let actual=lane as? any A2GroupCaptureLane,let counts=actual.fec8Counts else{_ = ledger.missing(role:role);valid=false;continue}
                if !ledger.reconcile(role:role,counts:counts) {valid=false}
            }
            return valid
        }
    }
    func settingsStreamEvidence()->A2GroupSettingsStreamLedger.Evidence? {
        _=settingsStreamCurrent();return settingsStream?.evidence()
    }
    func settingsStreamRecord()->[String:Any] {
        struct LaneEvidence:Encodable {
            let role:Int,counts:A2GroupFEC8Counts?,trace:[A2GroupFEC8Trace],drops:Int
        }
        struct Record:Encodable {
            let schema="coscam-N-settings-stream-integrity-v1"
            let ledger:A2GroupSettingsStreamLedger.Evidence?,lanes:[LaneEvidence]
            let causalHardwareAcknowledgmentVerified=false
        }
        let ledger=settingsStreamEvidence()
        let values=settingsLaneTraces().map{LaneEvidence(role:$0.role,counts:$0.counts,trace:$0.trace,drops:$0.drops)}
        let encoder=JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity:"nonfinite:+infinity",negativeInfinity:"nonfinite:-infinity",nan:"nonfinite:nan")
        guard let bytes=try? encoder.encode(Record(ledger:ledger,lanes:values)),
              let object=(try? JSONSerialization.jsonObject(with:bytes)) as? [String:Any] else {
            return ["schema":"coscam-N-settings-stream-integrity-v1","encoding":"failed",
                "observedIntegrityOnly":true,"causalHardwareAcknowledgmentVerified":false]
        }
        return object
    }
    // R23v2 observation only: the per-lane FEC8 diagnostic logs.
    func fec8DiagnosticLanes()->[(role:Int,deviceID:UUID,generation:UUID,name:String,log:A2GroupFEC8DiagnosticLog?)] {
        lanes.sorted{$0.key<$1.key}.compactMap {role,lane in
            guard let actual=lane as? any A2GroupCaptureLane else{return nil}
            return (role,actual.deviceID,actual.generation,actual.name,actual.fec8DiagnosticLog)
        }
    }
    func settingsLaneTraces()->[(role:Int,counts:A2GroupFEC8Counts?,trace:[A2GroupFEC8Trace],drops:Int)] {
        lanes.sorted{$0.key<$1.key}.compactMap {role,lane in
            guard let actual=lane as? any A2GroupCaptureLane else{return nil}
            return (role,actual.fec8Counts,actual.fec8Trace,actual.fec8TraceDrops)
        }
    }
    func observeClosedLogicalPhysicalIdentity()->Result<A2GroupClosedLogicalPhysicalIdentity,A2GroupClosedLogicalIdentityFailure> {
        let host=now(),observedPhase=phase.rawValue
        let currentOwner=owner
        func fail(_ clause:String,role:Int?=nil)->Result<A2GroupClosedLogicalPhysicalIdentity,A2GroupClosedLogicalIdentityFailure> {
            .failure(.init(clause:clause,role:role,coordinatorPhase:observedPhase,ownerPhase:currentOwner?.phase.rawValue,
                observedHost:host.isFinite ? host:nil,observedHostBits:host.bitPattern,
                observedHostClass:host.isFinite ? "finite":(host.isNaN ? "nan":"infinite"),
                ownerID:currentOwner?.ownerID,physicalLeaseID:currentOwner?.physicalLeaseID))
        }
        guard host.isFinite,host>=0 else{return fail("observationHost")}
        guard captureMode.retainsPhysicalSession else{return fail("captureMode")}
        guard let physicalID=warmPhysicalSessionID else{return fail("physicalSessionMissing")}
        guard [.warming,.readyForPlanning].contains(phase),failure==nil else{return fail("coordinatorPhaseOrFailure")}
        guard let selection else{return fail("selectionMissing")}
        guard let currentOwner else{return fail("ownerMissing")}
        guard registry.owners[currentOwner.ownerID] === currentOwner else{return fail("registryOwner")}
        guard currentOwner.selection==selection else{return fail("ownerSelection")}
        guard explicitCaptureCandidate==currentOwner.candidate else{return fail("ownerCandidate")}
        guard currentOwner.phase == .idle,currentOwner.intent==nil else{return fail("logicalOwnerNotClosed")}
        guard !retirementHasUnknown else{return fail("unknownWork")}
        guard let started=startedHost,let deadline=deadlineHost,started.isFinite,deadline.isFinite,
              currentOwner.deadlineHost.isFinite,currentOwner.physicalDeadlineHost.isFinite,
              host>=started,host<deadline,host<currentOwner.deadlineHost,host<currentOwner.physicalDeadlineHost else{return fail("physicalDeadline")}
        guard let idle=currentOwner.idleDeadlineHost,idle.isFinite,host<idle else{return fail("idleDeadline")}
        guard rootContractCurrent(at:host) else{return fail("rootContractCurrent")}
        guard currentOwner.bindings.count==selection.expectedCount,currentOwner.clockEpochs.count==selection.expectedCount,
              lanes.count==selection.expectedCount else{return fail("rosterCount")}
        var pending:[Bool]=[]
        for peer in selection.peers {
            guard currentOwner.bindings.indices.contains(peer.role),currentOwner.clockEpochs.indices.contains(peer.role),
                  currentOwner.bindings[peer.role].role==peer.role,currentOwner.bindings[peer.role].deviceID==peer.deviceID else{return fail("ownerBinding",role:peer.role)}
            guard let lane=lanes[peer.role],lane.role==peer.role,lane.deviceID==peer.deviceID,
                  lane.name==peer.name,lane.generation==currentOwner.bindings[peer.role].generation else{return fail("laneIdentity",role:peer.role)}
            guard lane.physicalLinkCurrent else{return fail("physicalLink",role:peer.role)}
            let state=lane.groupState
            guard state.role==peer.role,state.deviceID==peer.deviceID,state.name==peer.name,
                  state.generation==currentOwner.bindings[peer.role].generation else{return fail("laneStateIdentity",role:peer.role)}
            guard state.phase == .clock,state.disconnection==nil else{return fail("lanePhaseOrDisconnection",role:peer.role)}
            guard state.clockEpoch==currentOwner.clockEpochs[peer.role] else{return fail("laneClockEpoch",role:peer.role)}
            guard let binding=lane.binding,binding.role==peer.role,binding.deviceID==peer.deviceID,
                  binding.generation==currentOwner.bindings[peer.role].generation,
                  binding.connectedHost==currentOwner.bindings[peer.role].physicalOriginHost,
                  binding.connectedHost>=started,binding.connectedHost<=host,binding.physicalDeadlineHost==deadline else{return fail("laneBinding",role:peer.role)}
            // Known bounded Time/reply-pending work is not an identity change.
            // Actual unknown ledgers remain checked above and by qualification;
            // no pending-count, balance or clock-quality assertion is invented.
            pending.append(state.writePending)
        }
        return .success(.init(selection:selection,coordinatorID:retirementIdentity,physicalSessionID:physicalID,
            ownerID:currentOwner.ownerID,physicalLeaseID:currentOwner.physicalLeaseID,observedHost:host,
            physicalDeadlineHost:deadline,ownerIdleDeadlineHost:idle,bindings:currentOwner.bindings,
            clockEpochs:currentOwner.clockEpochs,coordinatorPhase:observedPhase,
            ownerPendingCount:currentOwner.pendingCount,laneWritePending:pending))
    }
    private func planningSnapshotWithObservation()->(A2GroupPlanningSnapshot?,A2GroupProcessObservation) {
        let observation=processChanges(refreshProofs:true)
        return (phase == .readyForPlanning ? lastPlanningSnapshot:nil,observation)
    }
    func planningSnapshot()->A2GroupPlanningSnapshot? {planningSnapshotWithObservation().0}
    func currentCaptureClockSnapshots()->[A2GroupPeripheralLaneState.ClockSnapshot]? {
        guard let owner,let selection,rootContractCurrent(at:now()),!owner.hasUnknown,
              ![.stopping,.stopped,.failed,.quarantined,.paused].contains(phase) else{return nil}
        let result=selection.peers.compactMap{lanes[$0.role]?.clockSnapshot()}
        guard result.count==selection.expectedCount,result.enumerated().allSatisfy({r,s in
            s.role==r && s.deviceID==owner.bindings[r].deviceID && s.generation==owner.bindings[r].generation &&
            s.clockEpoch==owner.clockEpochs[r] && s.clockProofEligible
        }) else{return nil}
        return result
    }
    // The original physical provider has already run synchronously for this
    // authorization. Recheck cheap live ownership/scope/link facts after it;
    // do not resample hardware, refresh clocks or promote an observation row.
    private func expiredMaintenanceDiscardRouteCurrent(owner:A2GroupOwner,selection:A2GroupSelection,at host:Double)->Bool {
        expiredMaintenanceDiscardRouteDecision(owner:owner,selection:selection,at:host).leaf == .passed
    }
    private func expiredMaintenanceDiscardRouteDecision(owner:A2GroupOwner,selection:A2GroupSelection,at host:Double)->A2GroupExpiredMaintenanceRouteDecision {
        guard captureMode == .warmSavedCaptureV1 else{return .init(.mode)}
        guard automaticIdlePause else{return .init(.automaticIdlePause)}
        guard self.owner === owner else{return .init(.ownerIdentity)}
        guard self.selection==selection else{return .init(.selection)}
        guard [.warming,.readyForPlanning].contains(phase) else{return .init(.coordinatorPhase)}
        guard warmPhysicalSessionID != nil else{return .init(.physicalScopeMissing)}
        guard let scope else{return .init(.scopeMissing)}
        guard scope.selectionID==selection.selectionID else{return .init(.scopeSelection)}
        guard scope.selectedDeviceIDs==selection.deviceIDs else{return .init(.scopeRoster)}
        guard host.isFinite,host>=scope.checkedHost,host<scope.expiresHost else{return .init(.hostWindow)}
        guard let deadlineHost else{return .init(.deadlineMissing)}
        guard host<deadlineHost else{return .init(.deadline)}
        guard selectedNow(selection) else{return .init(.selectedNow)}
        guard !retirementHasUnknown else{return .init(.retirementUnknown)}
        var rejectedPeer:Int?
        let peersCurrent=selection.peers.allSatisfy {peer in
            guard let lane=lanes[peer.role],owner.bindings.indices.contains(peer.role),owner.clockEpochs.indices.contains(peer.role) else{rejectedPeer=peer.role;return false}
            let binding=owner.bindings[peer.role]
            let current=lane.role==peer.role && lane.name==peer.name && lane.deviceID==peer.deviceID &&
                binding.role==peer.role && binding.deviceID==peer.deviceID && lane.generation==binding.generation &&
                lane.groupState.clockEpoch==owner.clockEpochs[peer.role] && lane.physicalLinkCurrent && !lane.groupState.uncertainWrite
            if !current {rejectedPeer=peer.role};return current
        }
        guard peersCurrent else{return .init(.peer,peerRole:rejectedPeer)}
        switch owner.phase {
        case .idle:
            guard owner.intent==nil else{return .init(.idleIntent)}
            guard owner.idleDeadlineHost.map({host<$0}) == true else{return .init(.idleDeadline)}
            return .init(.passed)
        case .photoPending:
            guard let activeCapture,case .active(let id)=captureLifecycle,id==activeCapture.transportID else{return .init(.captureLifecycle)}
            let decision=activeCapture.expiredMaintenanceSaveDecision(owner:owner)
            return .init(decision.leaf == .passed ? .passed:.transport,transport:decision)
        default:return .init(.ownerPhase)
        }
    }
    private func retainAuthorizationDiagnostic(_ value:A2GroupExpiredMaintenanceRefusal) {
        guard A2ClockCausalConfiguration.enabled,captureMode == .warmSavedCaptureV1,
              selection?.peers.indices.contains(value.role)==true else{return}
        if value.producer == .discardedUnrequested {lastUnrequestedDiscardDecisions[value.role]=value}
        else if firstAuthorizationFailures[value.role]==nil {firstAuthorizationFailures[value.role]=value}
    }
    private func authorize(_ r:A2GroupClockWriteRequest,sink:(_ willRequest:(Double)->Bool)->Bool)->Bool {
        guard !inAuthorization,[.warming,.readyForPlanning].contains(phase),let owner,let selection,
              selection.peers.indices.contains(r.role),let lane=lanes[r.role],lane.role==r.role,lane.deviceID==r.deviceID,
              lane.name==selection.peers[r.role].name,lane.generation==r.generation,owner.clockEpochs[r.role]==r.clockEpoch,
              r.generatedHost.isFinite,r.expiryHost.isFinite,r.generatedHost<r.expiryHost else{return false}
        let rootHost=now() // the same single injected read, before the provider
        guard rootContractCurrent(at:rootHost) else {stopInternal(selectedNow(selection) ? .legacyRetirementRejected:.selectionChanged);return false}
        return authorizeGenerated(r,owner:owner,selection:selection,lane:lane,rootHost:rootHost,providerReturnedHost:nil,sink:sink)
    }
    // Only the two same-stack frames immediately after their provider call
    // reach this body. Cold, unlit, Sync and initialTime keep the old ordering.
    private func authorizeGenerated(_ r:A2GroupClockWriteRequest,owner:A2GroupOwner,selection:A2GroupSelection,
        lane:any A2GroupCoordinatorLane,rootHost:Double,providerReturnedHost:Double?,
        sink:(_ willRequest:(Double)->Bool)->Bool)->Bool {
        guard let clock=A2ConnectionClock(generation:r.generation,originHost:owner.bindings[r.role].physicalOriginHost,
                  expiryHost:owner.physicalDeadlineHost),
              let milliseconds=clock.milliseconds(at:r.generatedHost,generation:r.generation),
              r.payload==Data("\(milliseconds),\(r.kind == .sync ? "Sync":"Time")".utf8) else{return false}
        inAuthorization=true;defer {inAuthorization=false}
        if captureMode.retainsPhysicalSession,owner.phase == .idle {idleDeadlineHost=owner.idleDeadlineHost}
        if let idleDeadlineHost,now()>=idleDeadlineHost,now()<(deadlineHost ?? 0),owner.phase == .idle {
            if captureMode.retainsPhysicalSession {stopInternal(.warmIdleExpired);return false}
            _=performPause(unrequested:r);return false
        }
        let command:A2GroupWriteCommand
        switch r.kind {case .sync:command = .sync;case .initialTime:command = .initialTime;case .maintenanceTime:command = .maintenanceTime}
        let ticket:A2GroupWriteTicket
        guard supplemental?.canGenerate(role:r.role,owner:owner,limit:registry.policy.lifetimeWritesPerGeneration)==true else {
            stopInternal(.ownerRejected);return false
        }
        let continuation:A2GroupPhotoClockContinuation?
        if command == .maintenanceTime,owner.phase == .photoPending {
            guard captureMode.retainsPhysicalSession,let value=photoClockContinuation,
                  owner.isPhotoClockContinuationCurrent(value,at:r.generatedHost),
                  let sequence=r.sourceNumericSequence,let callback=r.sourceCallbackHost else {
                stopInternal(.ownerRejected);return false
            }
            continuation=value
            do {ticket=try owner.authorizePhotoClockMaintenance(value,role:r.role,at:r.generatedHost,
                numericSequence:sequence,numericCallbackHost:callback,eventGeneration:r.generation,eventClockEpoch:r.clockEpoch)}
            catch {stopInternal(.ownerRejected);return false}
        } else {
            continuation=nil
            do {ticket=try owner.authorize(command,role:r.role,at:r.generatedHost,numericSequence:r.sourceNumericSequence,
                numericCallbackHost:r.sourceCallbackHost,eventGeneration:r.generation,eventClockEpoch:r.clockEpoch)}
            catch {stopInternal(.ownerRejected);return false}
        }
        var claimed:Double?,calls=0
        var willDiagnostic:A2GroupExpiredMaintenanceRefusal.WillRequest? =
            A2ClockCausalConfiguration.enabled && captureMode == .warmSavedCaptureV1 ? .init():nil
        let returned=sink { host in
            calls+=1;willDiagnostic?.calls=calls;willDiagnostic?.host=host
            guard calls==1,host.isFinite,host>=r.generatedHost,host<r.expiryHost else {
                willDiagnostic?.stage = calls==1 ? .hostOutsideWindow:.extraCall;return false
            }
            if let continuation,!owner.isPhotoClockContinuationCurrent(continuation,at:host) {
                willDiagnostic?.stage = .continuationNotCurrent;return false
            }
            do {try owner.recordRequested(ticket,at:host,photoClock:continuation);claimed=host;willDiagnostic?.stage = .claimed;return true}
            catch {willDiagnostic?.stage = .recordRequestedThrew;willDiagnostic?.error=(error as? A2GroupOwnershipError)?.rawValue ?? "other";return false}
        }
        func remember(_ producer:A2GroupExpiredMaintenanceRefusal.Producer,decisionHost:Double?=nil,
                      precondition:A2GroupExpiredMaintenanceRefusal.Precondition?=nil,
                      route:A2GroupExpiredMaintenanceRouteDecision?=nil,
                      ownerDiscard:A2GroupExpiredMaintenanceRefusal.OwnerDiscard?=nil,laneAccept:Bool?=nil){
            guard let willDiagnostic else{return}
            retainAuthorizationDiagnostic(.init(producer:producer,requestID:r.id,role:r.role,kind:r.kind.rawValue,
                generation:r.generation,clockEpoch:r.clockEpoch,generatedHost:r.generatedHost,expiryHost:r.expiryHost,
                sourceCallbackHost:r.sourceCallbackHost,sourceNumericSequence:r.sourceNumericSequence,rootCheckHost:rootHost,
                ticketIssuedHost:ticket.issuedHost,ticketExpiryHost:ticket.expiryHost,photoContinuation:continuation != nil,
                sinkReturned:returned,willRequest:willDiagnostic,claimedHost:claimed,decisionHost:decisionHost,
                ownerPhaseAtRecord:owner.phase.rawValue,precondition:precondition,route:route,ownerDiscard:ownerDiscard,laneAccept:laneAccept,
                providerReturnedHost:providerReturnedHost))
        }
        if returned,let claimed,let receipt=lane.groupState.lastWriteReceipt,receipt.request==r,
           receipt.result == .returned,receipt.requestedHost==claimed,let ended=receipt.returnedHost,ended>=claimed {
            do {try owner.recordReturned(ticket,at:ended);event("clockWriteReturned",role:r.role,host:ended);return true}
            catch {remember(.returnedRecordRejected);try? owner.markUncertain(ticket);stopInternal(.unknownWrite);return false}
        }
        if claimed != nil {remember(.positiveClaimUnknown);try? owner.markUncertain(ticket);stopInternal(.unknownWrite)}
        else {
            // Only exact known-zero maintenance may be discarded. A positive
            // willRequest call, foreign/expired root, or unsupported phase keeps
            // the original fail-closed path. Neither ledger refunds generation.
            let host=now()
            let precondition:A2GroupExpiredMaintenanceRefusal.Precondition
            if returned {precondition = .sinkReturned}
            else if calls != 0 {precondition = .willRequestEntered}
            else if r.kind != .maintenanceTime {precondition = .requestKind}
            else if command != .maintenanceTime {precondition = .commandKind}
            else if lanes[r.role] !== lane {precondition = .laneIdentity}
            else if !host.isFinite {precondition = .nonFiniteHost}
            else if host<r.expiryHost {precondition = .hostBeforeExpiry}
            else {precondition = .passed}
            var route:A2GroupExpiredMaintenanceRouteDecision?,ownerDiscard:A2GroupExpiredMaintenanceRefusal.OwnerDiscard?,laneAccept:Bool?
            if precondition == .passed {
                let decision=expiredMaintenanceDiscardRouteDecision(owner:owner,selection:selection,at:host);route=decision
                if decision.leaf == .passed {
                    do {
                        try owner.discardExpiredUnrequested(ticket,at:host,photoClock:continuation)
                        ownerDiscard = .init(succeeded:true,error:nil)
                        let accepted=lane.acceptExpiredUnrequestedDiscard(r,at:host);laneAccept=accepted
                        if accepted {
                            remember(.discardedUnrequested,decisionHost:host,precondition:precondition,route:route,ownerDiscard:ownerDiscard,laneAccept:laneAccept)
                            event("clockWriteExpiredUnrequestedDiscarded",role:r.role,host:host)
                            return false
                        }
                    }catch {ownerDiscard = .init(succeeded:false,error:(error as? A2GroupOwnershipError)?.rawValue ?? "other")}
                }
            }
            remember(.finalNoClaim,decisionHost:host,precondition:precondition,route:route,ownerDiscard:ownerDiscard,laneAccept:laneAccept)
            try? owner.abandonUnrequested(ticket);stopInternal(.clockRejected)
        }
        return false
    }
    private func authorizeMaintenance(seed:A2GroupWarmMaintenanceSeed,generate:()->A2GroupClockWriteRequest?,
        sink:(_ willRequest:(Double)->Bool)->Bool)->A2GroupMaintenanceAuthorizationResult {
        // B-prime is normal retained shooting only. Other Owner phases and all
        // cold/unlit routes retain the generated-request authorizer unchanged.
        guard captureMode == .warmSavedCaptureV1,let owner,[.idle,.photoPending].contains(owner.phase) else{return .useGeneratedOrder}
        guard !inAuthorization,[.warming,.readyForPlanning].contains(phase),let selection,let originalScope=scope,
              selection.peers.indices.contains(seed.role),let lane=lanes[seed.role],lane.role==seed.role,
              lane.deviceID==seed.deviceID,lane.name==selection.peers[seed.role].name,lane.generation==seed.generation,
              owner.clockEpochs[seed.role]==seed.clockEpoch,seed.sourceCallbackHost.isFinite,seed.expiryHost.isFinite,
              seed.sourceCallbackHost<seed.expiryHost else {stopInternal(.clockRejected);return .notGenerated}
        let originalPhase=owner.phase
        inAuthorization=true;defer {inAuthorization=false}
        let rootHost=now()
        guard rootContractCurrent(at:rootHost) else {
            stopInternal(selectedNow(selection) ? .legacyRetirementRejected:.selectionChanged);return .notGenerated
        }
        let post=now() // first observed after the one genuine provider returns
        // Value copy only. The original provider result was already bound by
        // rootContractCurrent; diagnostics never reobserve hardware or clocks.
        let preflightRootObservation=lastRootReadObservation
        guard post.isFinite,post>=rootHost,let currentScope=scope,currentScope.claimID==originalScope.claimID,
              post<currentScope.expiresHost,selectedNow(selection) else {
            stopInternal(selectedNow(selection) ? .legacyRetirementRejected:.selectionChanged);return .notGenerated
        }
        guard self.owner === owner,registry.owners[owner.ownerID] === owner,owner.phase==originalPhase,
              !owner.hasUnknown,post<owner.deadlineHost,post<owner.physicalDeadlineHost else {
            stopInternal(.ownerRejected);return .notGenerated
        }
        if originalPhase == .idle {
            guard owner.intent==nil,let idle=owner.idleDeadlineHost else {stopInternal(.ownerRejected);return .notGenerated}
            idleDeadlineHost=idle
            guard post<idle else {stopInternal(.warmIdleExpired);return .notGenerated}
        } else {
            guard let continuation=photoClockContinuation,owner.isPhotoClockContinuationCurrent(continuation,at:post) else {
                stopInternal(.ownerRejected);return .notGenerated
            }
        }
        guard let request=generate() else {
            // No request ID exists here. This is bounded descriptive metadata,
            // never proof of a write/discard, and never an authority input.
            if A2ClockCausalConfiguration.enabled,post>=seed.expiryHost,firstMaintenancePreflightExpiries[seed.role]==nil {
                let bound=preflightRootObservation?.requestedHost.raw.bitPattern==rootHost.bitPattern &&
                    preflightRootObservation?.detailBinding=="sameRequestedHost"
                let camera=bound ? preflightRootObservation?.detail?.cameraObservation:nil
                firstMaintenancePreflightExpiries[seed.role] = .init(role:seed.role,generation:seed.generation,clockEpoch:seed.clockEpoch,
                    sourceNumericSequence:seed.sourceNumericSequence,sourceCallbackHost:seed.sourceCallbackHost,expiryHost:seed.expiryHost,
                    rootCheckHost:rootHost,providerReturnedHost:post,result:"notGenerated",
                    cameraSampledHost:camera.map{.init(raw:$0.sampledHost)},cameraCompletedHost:camera.map{.init(raw:$0.completedHost)},
                    cameraObservationBinding:!bound ? "rootReadUnbound":(camera==nil ? "cameraObservationUnavailable":"sameRequestedHost"))
            }
            return .notGenerated
        }
        guard seed.matches(request),request.generatedHost>=post else {
            stopInternal(.clockRejected);return .authorized(false,request)
        }
        return .authorized(authorizeGenerated(request,owner:owner,selection:selection,lane:lane,rootHost:rootHost,
            providerReturnedHost:post,sink:sink),request)
    }
    private func armIdlePause() {
        idleWork?.cancel();guard automaticIdlePause,let idleDeadlineHost else{return}
        let work=DispatchWorkItem {MainActor.assumeIsolated {[weak self] in _=self?.pauseClock()}}
        idleWork=work;DispatchQueue.main.asyncAfter(deadline:.now()+max(0.001,idleDeadlineHost-now()),execute:work)
    }
    @discardableResult func pauseClock()->Bool {
        guard !inAuthorization else{return false}
        if captureMode.retainsPhysicalSession {
            guard let owner,owner.phase == .idle,let deadline=owner.idleDeadlineHost else{return false}
            guard now()>=deadline else {idleDeadlineHost=deadline;armIdlePause();return false}
            stopInternal(.warmIdleExpired);return true
        }
        return performPause(unrequested:nil)
    }
    private func performPause(unrequested:A2GroupClockWriteRequest?)->Bool {
        guard [.warming,.readyForPlanning].contains(phase),let owner,let selection,
              [.idle,.expired,.limitReached].contains(owner.phase),owner.pendingCount==0,!owner.hasUnknown else{return false}
        phase = .pausing;idleWork?.cancel();idleWork=nil;lastPlanningSnapshot=nil
        for peer in selection.peers {
            guard let l=lanes[peer.role] else {stopInternal(.pauseRejected);return false}
            let paused=unrequested?.role==peer.role ? l.pauseUnrequestedAuthorization(requestID:unrequested!.id):l.pauseForSuccessor()
            guard paused,l.groupState.phase == .paused,!l.groupState.writePending,!l.groupState.uncertainWrite,l.physicalLinkCurrent else {stopInternal(.pauseRejected);return false}
        }
        let host=now()
        do {try owner.parkLinks(.init(ownerID:owner.ownerID,observedHost:host,physicalBindings:owner.bindings,
            physicalLinksConnected:true,cameraRestored:true,writersQuiet:true,captureRegistryEmpty:true),at:host)}
        catch {stopInternal(.ownerRejected);return false}
        phase = .paused;event("clockPausedAllWritesZero");onChanged?();return true
    }
    // No physical reply epoch is echoed by the observed A2 numeric protocol.
    // A new host label after a pause is not a qualified reply-drain barrier.
    @discardableResult func resumeClock()->Bool {
        event("qualifiedSameGenerationResumeUnavailable");return false
    }
    func stop() {stopInternal(nil)}
    private func stopInternal(_ reason:Failure?) {
        if A2ClockCausalConfiguration.enabled,captureMode == .warmSavedCaptureV1,clockCausalPreRetirementSnapshot==nil {
            // Value capture before any cancellation/stop effects. Observation
            // host only; never substituted into any existing authority check.
            clockCausalPreRetirementSnapshot=clockCausalLaneSnapshot(source:.preRetirement,at:now())
        }
        _=settingsStreamEvidence()
        if captureMode.retainsPhysicalSession {activeCapture?.cancel()}
        guard ![.stopped,.failed].contains(phase) else{return}
        // A warm physical request can fail before even reading a selection.
        // This terminal observes exact zero work; it does not invent a roster
        // or disconnect evidence and never runs for a claimed physical scope.
        if captureMode.retainsPhysicalSession,warmPhysicalSessionID != nil,
           scope==nil,lanes.isEmpty,startIssued.isEmpty,owner==nil,supplemental==nil,
           activeCapture==nil,!uncertainWriteObserved,phase != .quarantined,reason != .unknownWrite {
            if failure==nil,let reason {failure=reason}
            idleWork?.cancel();idleWork=nil;lastPlanningSnapshot=nil
            photoClockContinuation=nil
            phase = failure==nil ? .stopped:.failed
            event("warmNeverStartedStopped");onChanged?();return
        }
        if reason == .unknownWrite {failure = .unknownWrite}
        else if failure==nil,let reason {failure=reason}
        if reason == .unknownWrite {uncertainWriteObserved=true;phase = .quarantined}else if phase != .quarantined {phase = .stopping}
        owner?.revokePhotoClockContinuation();photoClockContinuation=nil
        idleWork?.cancel();idleWork=nil;lastPlanningSnapshot=nil
        for lane in lanes.values {lane.stop(reason:reason?.rawValue ?? "coordinatorStopped")}
        finalizeDisconnections()
        if captureMode.retainsPhysicalSession {onChanged?()}
    }
    private func finalizeDisconnections() {
        guard !retirementDelivered,[.stopping,.quarantined].contains(phase),let selection else{return}
        let observations=selection.peers.compactMap {peer -> A2GroupPeripheralLaneState.Disconnection? in
            if let actual=lanes[peer.role]?.disconnection {return actual}
            guard !startIssued.contains(peer.role),let generation=generations[peer.role] else{return nil}
            return .init(source:.neverConnected,role:peer.role,deviceID:peer.deviceID,generation:generation,
                observedHost:now(),connectRequests:0)
        }
        guard observations.count==selection.expectedCount else{return}
        guard !uncertainWriteObserved,supplemental?.hasUnknown != true else {phase = .quarantined;return}
        if let owner {
            guard !owner.hasUnknown else {phase = .quarantined;return}
            // Known work can finish after the actual disconnect callbacks.
            // Await its real terminal facts; do not classify mere incompleteness
            // as unknown, or retire/reopen its capture/save authority.
            guard owner.pendingCount==0,owner.intent==nil else {return}
            let host=now()
            if owner.phase != .disconnectRetirementPending && owner.phase != .linkedWarmUnowned {
                do {try owner.prepareDisconnectRetirement(.init(ownerID:owner.ownerID,observedHost:host,physicalBindings:owner.bindings,
                    physicalLinksConnected:false,cameraRestored:true,writersQuiet:true,captureRegistryEmpty:true),at:host)}
                catch {phase = .quarantined;return}
            }
            let fresh=selection.peers.compactMap{lanes[$0.role]?.observeDisconnectedState()}
            guard fresh.count==selection.expectedCount else{return}
            let model=fresh.map{A2GroupDisconnectionObservation(role:$0.role,deviceID:$0.deviceID,generation:$0.generation,
                observedHost:$0.observedHost,source:.peripheralStateDisconnected)}
            do {try registry.retireDisconnected(owner,observations:model,at:now())}catch {phase = .quarantined;return}
        }
        retirementDelivered=true;phase = failure==nil ? .stopped:.failed
        if let scope {legacy?.groupRetired(scope,observations:observations)}
        event("allExactDisconnectionsObserved");onChanged?()
    }
}

#if !COSCAM_A2_GROUP_LANE_HOST_TEST
extension A2GroupPeripheralLane:A2GroupCoordinatorLane,A2GroupCaptureLane {
    var groupState:A2GroupPeripheralLaneState {state}
    func setGroupCallbacks(changed:@escaping ()->Void,invalidated:@escaping (String)->Void) {
        onChanged={_ in changed()};onInvalidated=invalidated
    }
}
@MainActor struct A2GroupLiveLaneFactory:A2GroupCoordinatorLaneFactory {
    func make(peer:A2GroupPeer,generation:UUID,authorize:@escaping A2GroupCoordinatorWriteAuthorizer)->(any A2GroupCoordinatorLane)? {
        A2GroupPeripheralLane(role:peer.role,deviceID:peer.deviceID,name:peer.name,generation:generation,authorize:authorize)
    }
}
#endif
