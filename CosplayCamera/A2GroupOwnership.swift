import Foundation

// Isolated Foundation model: all connected/clock/camera facts are explicit
// input ports, not CoreBluetooth/AVFoundation observations or optical proof.
enum A2GroupOwnershipError: String, Error { case invalidPolicy, invalidBinding, overlap, generationReuse, foreign, invalidState, invalidTime, staleClock, budget, duplicate, incomplete, unsafe, expired, uncertain }

struct A2GroupLaneBinding: Equatable, Codable, Sendable {
    let role: Int, deviceID: UUID, generation: UUID
    let physicalOriginHost: Double
}
struct A2GroupClockProof: Equatable, Sendable {
    let proofID: UUID, role: Int, deviceID: UUID, generation: UUID, clockEpoch: UUID
    let sampledHost: Double, validUntilHost: Double
}
struct A2GroupPlanPeer: Equatable, Sendable {
    let role: Int, deviceID: UUID, generation: UUID, clockEpoch: UUID
    let targetTag: UInt32
}
struct A2GroupExecutionPlan: Equatable, Sendable {
    let planID: UUID, selectionID: UUID, ownerID: UUID, runID: UUID, cameraEpoch: UUID
    let photoID: Int64, preparationEpoch: Int, candidate: String
    let originHost: Double, readbackHost: Double, boundaryHost: Double, targetHost: Double, framePeriod: Double
    let peers: [A2GroupPlanPeer]
    let geometryVersion: A2GroupGeometryVersion?
    let readbackSnapshotID: UUID?, opportunityID: UUID?, cycleIndex: Int?
    let boundaryOpportunity: A2GroupBoundaryOpportunity?
    let finalReadbackSnapshotID:UUID?,finalReadbackHost:Double?,finalObservationProof:A2GroupFinalObservationProof?
    init(planID:UUID,selectionID:UUID,ownerID:UUID,runID:UUID,cameraEpoch:UUID,
         photoID:Int64,preparationEpoch:Int,candidate:String,originHost:Double,readbackHost:Double,
         boundaryHost:Double,targetHost:Double,framePeriod:Double,peers:[A2GroupPlanPeer],
         geometryVersion:A2GroupGeometryVersion?=nil,readbackSnapshotID:UUID?=nil,
         opportunityID:UUID?=nil,cycleIndex:Int?=nil,boundaryOpportunity:A2GroupBoundaryOpportunity?=nil,
         finalReadbackSnapshotID:UUID?=nil,finalReadbackHost:Double?=nil,finalObservationProof:A2GroupFinalObservationProof?=nil) {
        self.planID=planID;self.selectionID=selectionID;self.ownerID=ownerID;self.runID=runID;self.cameraEpoch=cameraEpoch
        self.photoID=photoID;self.preparationEpoch=preparationEpoch;self.candidate=candidate
        self.originHost=originHost;self.readbackHost=readbackHost;self.boundaryHost=boundaryHost
        self.targetHost=targetHost;self.framePeriod=framePeriod;self.peers=peers
        self.geometryVersion=geometryVersion;self.readbackSnapshotID=readbackSnapshotID
        self.opportunityID=opportunityID;self.cycleIndex=cycleIndex;self.boundaryOpportunity=boundaryOpportunity
        self.finalReadbackSnapshotID=finalReadbackSnapshotID;self.finalReadbackHost=finalReadbackHost;self.finalObservationProof=finalObservationProof
    }
    var geometryValid: Bool {
        switch geometryVersion {
        case nil:
            guard finalReadbackSnapshotID==nil,finalReadbackHost==nil,finalObservationProof==nil else{return false}
            // Absence of a version retains the original geometry, and cannot
            // smuggle an opportunity into an unversioned plan.
            return readbackSnapshotID == nil && opportunityID == nil && cycleIndex == nil && boundaryOpportunity == nil &&
            [originHost, readbackHost, boundaryHost, targetHost, framePeriod].allSatisfy(\.isFinite) &&
            preparationEpoch > 0 && framePeriod > 0 && readbackHost >= 0 && originHost >= readbackHost &&
            originHost-readbackHost < 0.040 && (0.074...0.077).contains(boundaryHost-originHost) &&
            (0.001...0.004).contains(targetHost-boundaryHost) && targetHost <= originHost+0.078 &&
            !candidate.isEmpty && candidate.utf8.count <= 128
        case .boundaryAnchoredV2:
            guard finalReadbackSnapshotID==nil,finalReadbackHost==nil,finalObservationProof==nil else{return false}
            guard let opportunity=boundaryOpportunity,opportunity.valid,
                  readbackSnapshotID==opportunity.readbackSnapshotID,opportunityID==opportunity.opportunityID,
                  cycleIndex==opportunity.cycleIndex,readbackHost==opportunity.readbackHost,
                  boundaryHost==opportunity.boundaryHost,framePeriod==opportunity.period else{return false}
            return [originHost,readbackHost,boundaryHost,targetHost,framePeriod].allSatisfy(\.isFinite) &&
                preparationEpoch>0 && framePeriod>0 && readbackHost>=0 && originHost>=readbackHost &&
                originHost<readbackHost+0.040 && boundaryHost-readbackHost>=0.074 &&
                opportunity.admitsPlanning(at:originHost) &&
                targetHost>=boundaryHost+0.001 && targetHost<=boundaryHost+0.004 && targetHost>originHost &&
                targetHost<=originHost+0.078 &&
                !candidate.isEmpty && candidate.utf8.count<=128
        case .boundaryAnchoredFreshReadbackV3:
            guard let opportunity=boundaryOpportunity,opportunity.valid,let proof=finalObservationProof,
                  proof.admitsPlanning(at:originHost,opportunity:opportunity),
                  readbackSnapshotID==opportunity.readbackSnapshotID,readbackHost==opportunity.readbackHost,
                  opportunityID==opportunity.opportunityID,cycleIndex==opportunity.cycleIndex,
                  boundaryHost==opportunity.boundaryHost,framePeriod==opportunity.period,
                  finalReadbackSnapshotID==proof.snapshotID,finalReadbackHost==proof.sampledHost,
                  proof.selectionID==selectionID,proof.ownerID==ownerID,proof.runID==runID,
                  proof.cameraEpoch==cameraEpoch,proof.photoID==photoID,proof.preparationEpoch==preparationEpoch,
                  proof.candidate==candidate else{return false}
            return [originHost,readbackHost,boundaryHost,targetHost,framePeriod].allSatisfy(\.isFinite) &&
                preparationEpoch>0 && framePeriod>0 && readbackHost>=0 && boundaryHost-readbackHost>=0.074 &&
                targetHost>=boundaryHost+0.001 && targetHost<=boundaryHost+0.004 && targetHost>originHost &&
                targetHost<=originHost+0.078 && !candidate.isEmpty && candidate.utf8.count<=128
        }
    }
    var v3FinishLimitHost:Double? {
        guard geometryVersion == .boundaryAnchoredFreshReadbackV3,let finalReadbackHost else{return nil}
        return A2GroupFreshReadbackTiming.finishLimit(boundaryHost:boundaryHost,targetHost:targetHost,finalReadbackHost:finalReadbackHost)
    }
}
struct A2GroupFreshFacts: Sendable {
    let ownerID: UUID, selectionID: UUID, runID: UUID, cameraEpoch: UUID
    let photoID:Int64,preparationEpoch:Int
    let checkedHost: Double
    let readyRoles: Set<Int>
    let peerBindings:[A2GroupLaneBinding],clockEpochs:[UUID]
    let cameraReady: Bool, previewReady: Bool, settingsReadbackVerified: Bool, restorationClear: Bool, registryClear: Bool
    let observationStartHost:Double?
    init(ownerID:UUID,selectionID:UUID,runID:UUID,cameraEpoch:UUID,photoID:Int64,preparationEpoch:Int,checkedHost:Double,
         readyRoles:Set<Int>,peerBindings:[A2GroupLaneBinding],clockEpochs:[UUID],cameraReady:Bool,previewReady:Bool,
         settingsReadbackVerified:Bool,restorationClear:Bool,registryClear:Bool,observationStartHost:Double?=nil) {
        self.ownerID=ownerID;self.selectionID=selectionID;self.runID=runID;self.cameraEpoch=cameraEpoch
        self.photoID=photoID;self.preparationEpoch=preparationEpoch;self.checkedHost=checkedHost;self.readyRoles=readyRoles
        self.peerBindings=peerBindings;self.clockEpochs=clockEpochs;self.cameraReady=cameraReady;self.previewReady=previewReady
        self.settingsReadbackVerified=settingsReadbackVerified;self.restorationClear=restorationClear;self.registryClear=registryClear
        self.observationStartHost=observationStartHost
    }
}
struct A2GroupQuiescenceProof: Sendable {
    let ownerID: UUID, observedHost: Double, physicalBindings: [A2GroupLaneBinding]
    let physicalLinksConnected: Bool, cameraRestored: Bool, writersQuiet: Bool, captureRegistryEmpty: Bool
}
struct A2GroupDisconnectionObservation: Sendable {
    enum Source: String, Sendable { case didDisconnectCallback, peripheralStateDisconnected }
    let role: Int, deviceID: UUID, generation: UUID, observedHost: Double, source: Source
}
struct A2GroupSaveProof: Sendable {
    let runID: UUID, planID: UUID, photoID: Int64, candidate: String, originalSHA256: String
    let photosSaved: Bool, originalVerified: Bool, settingsRestored: Bool, resultSaved: Bool, captureRegistryRetired: Bool
    var complete: Bool {
        originalSHA256.utf8.count == 64 && originalSHA256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
            photosSaved && originalVerified && settingsRestored && resultSaved && captureRegistryRetired
    }
}
struct A2GroupPartialClosureProof: Sendable {
    let ownerID:UUID,intentID:UUID,runID:UUID,planID:UUID,observedHost:Double
    let sentRoles:Set<Int>,failureReceiptSHA256:String
    let cameraRestored:Bool,captureRegistryRetired:Bool,writersQuiet:Bool,apiNeverInvoked:Bool
}
struct A2GroupRetiredIntent: Sendable {
    let intent:A2GroupIntent,plan:A2GroupExecutionPlan?,requestedRoles:Set<Int>,returnedRoles:Set<Int>
    let apiInvoked:Bool,saved:Bool,reason:String
}
// Real photo-terminal facts only. This is not a save/reuse capability and has
// no decoding path; the Transport binds its canonical PhotoState before API.
struct A2GroupKnownUnsavedAfterAPIProof:Sendable {
    let ownerID:UUID,intentID:UUID,planID:UUID,context:A2GroupCaptureContext,captureGeneration:UUID
    let observedHost:Double,captureFinished:Bool,captureSuccess:Bool,pipelineFinished:Bool,pipelineSuccess:Bool
    let apiEntered:Bool,apiReturned:Bool,saveClaimed:Bool,photosSaved:Bool,originalPreserved:Bool
    let cameraRestored:Bool,captureRegistryRetired:Bool,focusReleased:Bool
}
struct A2GroupFinishResult: Equatable, Sendable {
    let photoSucceeded: Bool, leaseEligible: Bool, knownClosed: Bool
}
struct A2GroupCounters: Equatable, Codable, Sendable {
    var generated: UInt64 = 0, requested: UInt64 = 0, returned: UInt64 = 0
    var discarded: UInt64 = 0, uncertainWithoutRequest: UInt64 = 0, unknownObservations: UInt64 = 0
    // Descriptive only. Old Codable evidence without this field stays unknown.
    var expiredUnrequested:UInt64? = 0
    var sync: UInt64 = 0, initialTime: UInt64 = 0, maintenanceTime: UInt64 = 0, take: UInt64 = 0
    // A generated capability consumes capacity even when later discarded.
    // Outstanding/uncertain I/O is never a way to obtain a budget refund.
    var lifetimeSpent: UInt64 { generated }
}
enum A2GroupWriteCommand: String, Sendable { case sync, initialTime, maintenanceTime, take }
struct A2GroupWriteTicket: Equatable, Sendable {
    let id: UUID, ownerID: UUID, role: Int, deviceID: UUID, generation: UUID, clockEpoch: UUID
    let command: A2GroupWriteCommand, intentID: UUID?, targetTag: UInt32?
    let issuedHost: Double, expiryHost: Double
    @MainActor fileprivate init(owner: A2GroupOwner, role: Int, command: A2GroupWriteCommand, at host: Double, expiry: Double) {
        id=UUID();ownerID=owner.ownerID;self.role=role;deviceID=owner.bindings[role].deviceID
        generation=owner.bindings[role].generation;clockEpoch=owner.clockEpochs[role]
        self.command=command;intentID=owner.intent?.intentID;targetTag=command == .take ? owner.plan?.peers[role].targetTag : nil
        issuedHost=host;expiryHost=expiry
    }
}
struct A2GroupIntent: Equatable, Sendable {
    let intentID: UUID, runID: UUID, cameraEpoch: UUID, ownerID: UUID, selectionID: UUID
    let ordinal: Int, physicalOrdinal:Int, photoID: Int64, startedHost: Double, deadlineHost: Double
}
final class A2GroupAPICapability {
    let id=UUID(), ownerID: UUID, intent: A2GroupIntent, plan: A2GroupExecutionPlan
    fileprivate init(ownerID: UUID, intent: A2GroupIntent, plan: A2GroupExecutionPlan) { self.ownerID=ownerID;self.intent=intent;self.plan=plan }
}
final class A2GroupSaveCapability {
    let id=UUID(), api: A2GroupAPICapability
    fileprivate init(api: A2GroupAPICapability) { self.api=api }
}

enum A2GroupPhotoClockPolicy:Equatable,Sendable {case coldSuspend,continuousKeeper}
// Time-only authority for the exact fully returned photo/API. It cannot be
// decoded, copied into a new owner, or used to issue another Take/API/save.
@MainActor final class A2GroupPhotoClockContinuation {
    fileprivate let api:A2GroupAPICapability
    fileprivate var revoked=false
    let ownerID:UUID,runID:UUID,planID:UUID
    let physicalLeaseID:UUID,bindings:[A2GroupLaneBinding],clockEpochs:[UUID]
    fileprivate init(api:A2GroupAPICapability,lease:UUID,bindings:[A2GroupLaneBinding],epochs:[UUID]) {
        self.api=api;ownerID=api.ownerID;runID=api.intent.runID;planID=api.plan.planID
        physicalLeaseID=lease;self.bindings=bindings;clockEpochs=epochs
    }
}

// Registry instance is the ownership domain. A production adapter must keep one
// canonical instance; constructing a new synthetic registry is not a physical
// reconciliation or a generation-budget reset procedure.
@MainActor final class A2GroupOwnershipRegistry {
    struct Policy: Equatable {
        var maximumIntents=8, lifetime=120.0, intentLifetime=15.0, idleLifetime=8.0
        var lifetimeWritesPerGeneration: UInt64=16384
        var maintenancePerIntent: UInt64=512, idleMaintenance: UInt64=512
        var minimumSpacing=1.0, replyLifetime=0.050
        var valid: Bool {
            maximumIntents > 0 && maximumIntents <= 8 &&
            [lifetime,intentLifetime,idleLifetime,minimumSpacing,replyLifetime].allSatisfy { $0.isFinite && $0 > 0 } &&
            lifetime <= 120 && intentLifetime <= 15 && idleLifetime <= 8 && minimumSpacing >= 1 && replyLifetime <= 0.050 &&
            lifetimeWritesPerGeneration > 0 && lifetimeWritesPerGeneration <= 16384 &&
            maintenancePerIntent <= 512 && idleMaintenance <= 512 &&
            lifetimeWritesPerGeneration >= maintenancePerIntent+3
        }
    }
    fileprivate struct Key: Hashable { let deviceID: UUID, generation: UUID }
    fileprivate final class Ledger {
        let physicalOriginHost: Double
        var counters=A2GroupCounters()
        init(origin: Double) { physicalOriginHost=origin }
    }
    fileprivate final class PhysicalLease {
        let id=UUID(),startedHost:Double,deadlineHost:Double
        var acceptedIntents=0,apiInvocations=0,saveRequests=0,saves=0
        init(startedHost:Double,lifetime:Double) {self.startedHost=startedHost;deadlineHost=startedHost+lifetime}
    }
    fileprivate var devices: [UUID:UUID]=[:]
    fileprivate var ledgers: [Key:Ledger]=[:]
    private var lastDisconnectHost: [UUID:Double]=[:]
    fileprivate var usedEpochs=Set<UUID>(), usedProofs=Set<UUID>(), usedRuns=Set<UUID>()
    private(set) var owners: [UUID:A2GroupOwner]=[:]
    let policy: Policy
    init(policy: Policy = .init()) throws {
        guard policy.valid else { throw A2GroupOwnershipError.invalidPolicy };self.policy=policy
    }
    func create(selection: A2GroupSelection, bindings: [A2GroupLaneBinding], clockEpochs: [UUID],
                candidate: String, physicalStartedHost: Double, at host: Double,
                photoClockPolicy:A2GroupPhotoClockPolicy = .coldSuspend) throws -> A2GroupOwner {
        try validate(selection:selection,bindings:bindings,epochs:clockEpochs,at:host)
        guard physicalStartedHost.isFinite,physicalStartedHost>=0,physicalStartedHost<=host,
              bindings.allSatisfy({$0.physicalOriginHost>=physicalStartedHost}),
              host<physicalStartedHost+policy.lifetime else {throw A2GroupOwnershipError.expired}
        guard selection.deviceIDs.allSatisfy({ devices[$0] == nil }) else { throw A2GroupOwnershipError.overlap }
        // Same physical generation may only pass through the explicit successor
        // transition. Normal create never overwrites an existing lifetime ledger.
        guard bindings.allSatisfy({ ledgers[.init(deviceID:$0.deviceID,generation:$0.generation)] == nil }) else {
            throw A2GroupOwnershipError.generationReuse
        }
        guard bindings.allSatisfy({b in lastDisconnectHost[b.deviceID].map {physicalStartedHost >= $0 && b.physicalOriginHost >= $0} ?? true}) else {
            throw A2GroupOwnershipError.invalidBinding
        }
        let lease=PhysicalLease(startedHost:physicalStartedHost,lifetime:policy.lifetime)
        let owner=try A2GroupOwner(registry:self,selection:selection,bindings:bindings,epochs:clockEpochs,candidate:candidate,physicalLease:lease,at:host,photoClockPolicy:photoClockPolicy)
        for b in bindings { ledgers[.init(deviceID:b.deviceID,generation:b.generation)]=Ledger(origin:b.physicalOriginHost) }
        claim(owner);return owner
    }
    fileprivate func validate(selection:A2GroupSelection,bindings:[A2GroupLaneBinding],epochs:[UUID],at host:Double) throws {
        try selection.validate()
        guard host.isFinite,host>=0,bindings.count==selection.expectedCount,epochs.count==selection.expectedCount,
              Set(epochs).count==epochs.count,epochs.allSatisfy({!usedEpochs.contains($0)}),
              Set(bindings.map(\.generation)).count==bindings.count,
              bindings.enumerated().allSatisfy({i,b in b.role==i && b.deviceID==selection.peers[i].deviceID && b.physicalOriginHost.isFinite && b.physicalOriginHost>=0 && b.physicalOriginHost<=host}) else { throw A2GroupOwnershipError.invalidBinding }
    }
    private func claim(_ owner:A2GroupOwner) {
        owners[owner.ownerID]=owner
        for p in owner.selection.peers { devices[p.deviceID]=owner.ownerID }
        usedEpochs.formUnion(owner.clockEpochs)
    }
    func successor(of prior:A2GroupOwner,newClockEpochs:[UUID],proof:A2GroupQuiescenceProof,at host:Double) throws -> A2GroupOwner {
        guard owners[prior.ownerID] === prior,prior.phase == .linkedWarmUnowned,!prior.successorConsumed,
              prior.intent==nil,prior.pendingCount==0,!prior.hasUnknown,let parked=prior.parkedHost,
              !prior.requiresPhysicalReconnect,prior.physicalAcceptedIntents<policy.maximumIntents,
              host.isFinite,host>=parked,host>=prior.lastHost,
              proof.ownerID==prior.ownerID,proof.observedHost==host,proof.physicalBindings==prior.bindings,
              proof.physicalLinksConnected,proof.cameraRestored,proof.writersQuiet,proof.captureRegistryEmpty,
              host<prior.physicalDeadlineHost,
              prior.selection.deviceIDs.allSatisfy({devices[$0]==prior.ownerID}) else { throw A2GroupOwnershipError.unsafe }
        try validate(selection:prior.selection,bindings:prior.bindings,epochs:newClockEpochs,at:host)
        guard prior.bindings.allSatisfy({ b in
            ledgers[.init(deviceID:b.deviceID,generation:b.generation)]?.physicalOriginHost==b.physicalOriginHost
        }) else { throw A2GroupOwnershipError.invalidBinding }
        // A successor must not consume the old handoff only to discover that
        // even Sync+initialTime+the existing intent reserve cannot fit.
        guard prior.bindings.allSatisfy({b in
            guard let l=ledgers[.init(deviceID:b.deviceID,generation:b.generation)] else {return false}
            return l.counters.lifetimeSpent<=policy.lifetimeWritesPerGeneration &&
                policy.lifetimeWritesPerGeneration-l.counters.lifetimeSpent>=policy.maintenancePerIntent+3
        }) else {throw A2GroupOwnershipError.budget}
        let next=try A2GroupOwner(registry:self,selection:prior.selection,bindings:prior.bindings,epochs:newClockEpochs,candidate:prior.candidate,physicalLease:prior.physicalLease,at:host,photoClockPolicy:prior.photoClockPolicy)
        prior.successorConsumed=true;prior.phase = .replaced
        claim(next) // Existing generation Ledger objects are intentionally retained.
        return next
    }
    // Explicit fully observed disconnection only; no reset/release escape for
    // unknown I/O, partial groups, active captures, or quarantined owners.
    func retireDisconnected(_ owner:A2GroupOwner,observations:[A2GroupDisconnectionObservation],at host:Double) throws {
        guard owners[owner.ownerID] === owner,[.linkedWarmUnowned,.disconnectRetirementPending].contains(owner.phase),let parked=owner.parkedHost,
              owner.intent==nil,owner.pendingCount==0,!owner.hasUnknown,host.isFinite,host>=owner.lastHost,
              observations.count==owner.selection.expectedCount,
              observations.enumerated().allSatisfy({r,o in o.role==r && o.deviceID==owner.bindings[r].deviceID &&
                o.generation==owner.bindings[r].generation && o.observedHost.isFinite && o.observedHost>=parked && o.observedHost<=host}),
              owner.selection.deviceIDs.allSatisfy({devices[$0]==owner.ownerID}) else { throw A2GroupOwnershipError.unsafe }
        for observation in observations {
            devices.removeValue(forKey:observation.deviceID)
            lastDisconnectHost[observation.deviceID]=observation.observedHost
        }
        owner.phase = .retired
    }
    func generationCounters(deviceID:UUID,generation:UUID)->A2GroupCounters? {ledgers[.init(deviceID:deviceID,generation:generation)]?.counters}
}

@MainActor final class A2GroupOwner {
    enum Phase: String { case warming, idle, preparing, armed, photoPending, expired, limitReached, knownPartialClosed, knownUnsavedClosed, linkedWarmUnowned, disconnectRetirementPending, quarantined, replaced, retired }
    private struct Outstanding { let ticket:A2GroupWriteTicket;var requestedHost:Double?;let photoClock:A2GroupPhotoClockContinuation? }
    private struct Setup {var syncReturned=false,initialReturned=false;var initialReturnedHost:Double?;var syncRequested=false,initialRequested=false}
    let ownerID=UUID(),selection:A2GroupSelection,bindings:[A2GroupLaneBinding],clockEpochs:[UUID],candidate:String
    let startedHost:Double,deadlineHost:Double,physicalStartedHost:Double,physicalDeadlineHost:Double
    let photoClockPolicy:A2GroupPhotoClockPolicy
    fileprivate unowned let registry:A2GroupOwnershipRegistry
    fileprivate let physicalLease:A2GroupOwnershipRegistry.PhysicalLease
    fileprivate(set) var phase:Phase = .warming
    fileprivate(set) var intent:A2GroupIntent?,plan:A2GroupExecutionPlan?
    fileprivate(set) var lastHost:Double,parkedHost:Double?,successorConsumed=false
    private var idleSince:Double,lastCompleted:Double?
    private var setup:[Setup],proofs:[A2GroupClockProof?],outstanding:[Outstanding?]
    private var generatedTakeRoles=Set<Int>(),requestedTakeRoles=Set<Int>(),returnedTakeRoles=Set<Int>()
    private var maintenance:[UInt64],idleMaintenance:[UInt64],lastNumeric:[UInt64?]
    private var issuedAPI:A2GroupAPICapability?,issuedSave:A2GroupSaveCapability?
    private var apiClaimed=false,saveRequested=false,saveCompleted=false
    private var boundFinalObservation:A2GroupFinalObservation?
    private var photoClockContinuation:A2GroupPhotoClockContinuation?
    private(set) var acceptedIntents=0,apiInvocationCount=0,saveRequestCount=0,saveCount=0
    private(set) var hasUnknown=false
    private(set) var requiresPhysicalReconnect=false
    private(set) var retiredIntents:[A2GroupRetiredIntent]=[]
    var physicalAcceptedIntents:Int {physicalLease.acceptedIntents}
    var physicalAPIInvocationCount:Int {physicalLease.apiInvocations}
    var physicalSaveCount:Int {physicalLease.saves}
    var physicalLeaseID:UUID {physicalLease.id}
    var pendingCount:Int {outstanding.compactMap{$0}.count}
    var sentCount:Int {requestedTakeRoles.count}
    var partial:Bool {sentCount>0 && sentCount<selection.expectedCount}
    var allRequestsReturned:Bool {returnedTakeRoles==selection.roleSet && requestedTakeRoles==selection.roleSet}
    var activeRoles:[Int] {selection.peers.map(\.role)}
    var idleDeadlineHost:Double? {phase == .idle ? min(deadlineHost,idleSince+registry.policy.idleLifetime):nil}
    var lastQualifiedFinishHost:Double? {
        guard !hasUnknown,!requiresPhysicalReconnect,let retired=retiredIntents.last,
              retired.saved,retired.apiInvoked,retired.reason=="saved" else{return nil}
        return lastCompleted
    }
    fileprivate init(registry:A2GroupOwnershipRegistry,selection:A2GroupSelection,bindings:[A2GroupLaneBinding],epochs:[UUID],candidate:String,physicalLease:A2GroupOwnershipRegistry.PhysicalLease,at host:Double,photoClockPolicy:A2GroupPhotoClockPolicy) throws {
        let physicalStartedHost=physicalLease.startedHost
        guard !candidate.isEmpty,candidate.utf8.count<=128,(host+registry.policy.lifetime).isFinite,
              physicalStartedHost.isFinite,physicalStartedHost>=0,physicalStartedHost<=host,
              (physicalStartedHost+registry.policy.lifetime).isFinite,host<physicalStartedHost+registry.policy.lifetime else {throw A2GroupOwnershipError.invalidBinding}
        self.registry=registry;self.selection=selection;self.bindings=bindings;clockEpochs=epochs;self.candidate=candidate
        self.photoClockPolicy=photoClockPolicy
        self.physicalLease=physicalLease
        self.physicalStartedHost=physicalStartedHost;physicalDeadlineHost=physicalStartedHost+registry.policy.lifetime
        startedHost=host;deadlineHost=min(host+registry.policy.lifetime,physicalDeadlineHost);lastHost=host;idleSince=host
        setup=Array(repeating:Setup(),count:selection.expectedCount);proofs=Array(repeating:nil,count:selection.expectedCount)
        outstanding=Array(repeating:nil,count:selection.expectedCount);maintenance=Array(repeating:0,count:selection.expectedCount)
        idleMaintenance=Array(repeating:0,count:selection.expectedCount);lastNumeric=Array(repeating:nil,count:selection.expectedCount)
    }
    private func lane(_ role:Int)throws->A2GroupOwnershipRegistry.Ledger {
        guard bindings.indices.contains(role),let l=registry.ledgers[.init(deviceID:bindings[role].deviceID,generation:bindings[role].generation)] else {throw A2GroupOwnershipError.invalidBinding};return l
    }
    private func owned()throws {
        guard selection.deviceIDs.allSatisfy({registry.devices[$0]==ownerID}) else {throw A2GroupOwnershipError.foreign}
    }
    private func time(_ host:Double)throws {
        guard host.isFinite,host>=lastHost else {throw A2GroupOwnershipError.invalidTime};lastHost=host
    }
    private func authorityTime(_ host:Double)throws {
        try time(host);try owned()
        guard ![.quarantined,.replaced,.retired,.knownPartialClosed,.knownUnsavedClosed,.linkedWarmUnowned,.disconnectRetirementPending].contains(phase) else {throw A2GroupOwnershipError.invalidState}
        guard host<deadlineHost else {phase = .expired;throw A2GroupOwnershipError.expired}
        if phase == .idle && host>=idleSince+registry.policy.idleLifetime {phase = .expired;throw A2GroupOwnershipError.expired}
        if let i=intent,host>=i.deadlineHost {phase = .expired;throw A2GroupOwnershipError.expired}
    }
    func installClockProof(_ proof:A2GroupClockProof,at host:Double)throws {
        try authorityTime(host)
        guard intent==nil,(phase == .warming || phase == .idle),bindings.indices.contains(proof.role),
              proof.deviceID==bindings[proof.role].deviceID,proof.generation==bindings[proof.role].generation,
              proof.clockEpoch==clockEpochs[proof.role],setup[proof.role].initialReturned,
              proof.sampledHost.isFinite,proof.validUntilHost.isFinite,proof.sampledHost>=setup[proof.role].initialReturnedHost!,
              proof.sampledHost<=host,host<proof.validUntilHost,proof.validUntilHost<=deadlineHost,
              !registry.usedProofs.contains(proof.proofID) else {throw A2GroupOwnershipError.staleClock}
        proofs[proof.role]=proof;registry.usedProofs.insert(proof.proofID)
        if proofs.allSatisfy({$0 != nil}) && phase == .warming {phase = .idle;idleSince=host}
    }
    func begin(runID:UUID,photoID:Int64,cameraEpoch:UUID,originalRequestHost:Double?=nil,at host:Double)throws->A2GroupIntent {
        try authorityTime(host)
        guard phase == .idle,intent==nil,pendingCount==0,!hasUnknown else {throw A2GroupOwnershipError.invalidState}
        guard physicalAcceptedIntents<registry.policy.maximumIntents else {phase = .limitReached;throw A2GroupOwnershipError.expired}
        let requested=originalRequestHost ?? host
        // A UI request can precede cold bootstrap/physical-owner creation. Its
        // original time is historical evidence, never a fresh query time; using
        // it here prevents the bootstrap duration from extending intent15.
        guard requested.isFinite,requested>=0,requested<=host,host<requested+registry.policy.intentLifetime else {throw A2GroupOwnershipError.expired}
        guard !registry.usedRuns.contains(runID),lastCompleted.map({requested-$0>=registry.policy.minimumSpacing}) ?? true else {throw A2GroupOwnershipError.duplicate}
        guard proofs.allSatisfy({$0.map{host<$0.validUntilHost} ?? false}) else {throw A2GroupOwnershipError.staleClock}
        guard try activeRoles.allSatisfy({
            let used=try lane($0).counters.lifetimeSpent
            return used<=registry.policy.lifetimeWritesPerGeneration &&
                registry.policy.lifetimeWritesPerGeneration-used>=registry.policy.maintenancePerIntent+1
        }) else {throw A2GroupOwnershipError.budget}
        acceptedIntents+=1;physicalLease.acceptedIntents+=1;registry.usedRuns.insert(runID)
        let i=A2GroupIntent(intentID:UUID(),runID:runID,cameraEpoch:cameraEpoch,ownerID:ownerID,selectionID:selection.selectionID,ordinal:acceptedIntents,physicalOrdinal:physicalAcceptedIntents,photoID:photoID,startedHost:requested,deadlineHost:min(deadlineHost,requested+registry.policy.intentLifetime))
        revokePhotoClockContinuation();photoClockContinuation=nil
        intent=i;plan=nil;generatedTakeRoles=[];requestedTakeRoles=[];returnedTakeRoles=[]
        maintenance=Array(repeating:0,count:selection.expectedCount);issuedAPI=nil;issuedSave=nil;apiClaimed=false;saveRequested=false;saveCompleted=false;phase = .preparing
        return i
    }
    // Preflight only: does not begin an intent, advance time, consume a run,
    // refresh an idle deadline, or replenish a physical/generation counter.
    // The coordinator must additionally prove post-retirement source numeric
    // sequences and consume its exact next-context token before allocation.
    func validateNextContextAdmission(runID:UUID,photoID:Int64,cameraEpoch:UUID,originalRequestHost requested:Double,at host:Double)throws {
        try owned()
        guard photoClockPolicy == .continuousKeeper,phase == .idle,intent==nil,pendingCount==0,
              !hasUnknown,!requiresPhysicalReconnect,let completed=lastCompleted,
              let retired=retiredIntents.last,retired.saved,retired.apiInvoked,retired.reason=="saved",
              retired.plan != nil,retired.requestedRoles==selection.roleSet,retired.returnedRoles==selection.roleSet else {throw A2GroupOwnershipError.invalidState}
        guard host.isFinite,host>=lastHost,requested.isFinite,requested>=0,requested<=host,
              host<deadlineHost,host<idleSince+registry.policy.idleLifetime,
              host<requested+registry.policy.intentLifetime,
              physicalAcceptedIntents<registry.policy.maximumIntents else {throw A2GroupOwnershipError.expired}
        guard photoID>0,!registry.usedRuns.contains(runID),
              !retiredIntents.contains(where:{$0.intent.photoID==photoID}),
              requested-completed>=registry.policy.minimumSpacing else {throw A2GroupOwnershipError.duplicate}
        guard proofs.allSatisfy({p in p.map{host >= $0.sampledHost && $0.sampledHost>=completed && host<$0.validUntilHost} ?? false}) else {throw A2GroupOwnershipError.staleClock}
        guard try activeRoles.allSatisfy({
            let used=try lane($0).counters.lifetimeSpent
            return used<=registry.policy.lifetimeWritesPerGeneration &&
                registry.policy.lifetimeWritesPerGeneration-used>=registry.policy.maintenancePerIntent+1
        }) else {throw A2GroupOwnershipError.budget}
    }
    private func fresh(_ f:A2GroupFreshFacts,at host:Double)throws {
        guard let i=intent,f.ownerID==ownerID,f.selectionID==selection.selectionID,f.runID==i.runID,
              f.cameraEpoch==i.cameraEpoch,f.photoID==i.photoID,f.preparationEpoch>0,
              plan.map({f.preparationEpoch == $0.preparationEpoch}) ?? true,
              f.checkedHost==host,f.readyRoles==selection.roleSet,
              f.peerBindings==bindings,f.clockEpochs==clockEpochs,
              f.cameraReady,f.previewReady,f.settingsReadbackVerified,f.restorationClear,f.registryClear else {throw A2GroupOwnershipError.unsafe}
    }
    private func currentClockProofs(at host:Double)throws {
        guard proofs.allSatisfy({p in p.map{host >= $0.sampledHost && host < $0.validUntilHost} ?? false}) else {throw A2GroupOwnershipError.staleClock}
    }
    func bind(_ p:A2GroupExecutionPlan,at host:Double,facts:A2GroupFreshFacts,finalObservation:A2GroupFinalObservation?=nil,
              finalObservationAdmission:A2GroupFinalObservationBindAdmission?=nil)throws {
        try authorityTime(host);try fresh(facts,at:host);try currentClockProofs(at:host)
        guard phase == .preparing,plan==nil,let i=intent,p.geometryValid,p.ownerID==ownerID,
              p.selectionID==selection.selectionID,p.runID==i.runID,p.photoID==i.photoID,p.cameraEpoch==i.cameraEpoch,
              p.preparationEpoch==facts.preparationEpoch,
              p.candidate==candidate,p.originHost>=i.startedHost,p.originHost<=host,host<p.targetHost,
              p.targetHost<i.deadlineHost-1,p.peers.count==selection.expectedCount,
              p.peers.enumerated().allSatisfy({r,v in v.role==r && v.deviceID==bindings[r].deviceID && v.generation==bindings[r].generation && v.clockEpoch==clockEpochs[r]}) else {throw A2GroupOwnershipError.invalidBinding}
        switch p.geometryVersion {
        case nil,.boundaryAnchoredV2:
            guard finalObservation==nil,finalObservationAdmission==nil else {throw A2GroupOwnershipError.invalidBinding}
        case .boundaryAnchoredFreshReadbackV3:
            guard let observation=finalObservation,observation.proof==p.finalObservationProof,
                  observation.proof.originalRequestHost==i.startedHost,
                  let started=facts.observationStartHost,started<=host,
                  let admission=finalObservationAdmission,
                  admission.consumeIfMatches(observation:observation,plan:p,ownerID:ownerID),
                  observation.bindOnce(to:p,ownerID:ownerID) else {throw A2GroupOwnershipError.invalidBinding}
            boundFinalObservation=observation
        }
        plan=p;phase = .armed
    }
    func authorize(_ command:A2GroupWriteCommand,role:Int,at host:Double,numericSequence:UInt64?=nil,numericCallbackHost:Double?=nil,eventGeneration:UUID?=nil,eventClockEpoch:UUID?=nil,facts:A2GroupFreshFacts?=nil,photoClock:A2GroupPhotoClockContinuation?=nil)throws->A2GroupWriteTicket {
        if let photoClock {
            guard command == .maintenanceTime,isPhotoClockContinuationCurrent(photoClock,at:host) else {throw A2GroupOwnershipError.foreign}
        }
        try authorityTime(host);let l=try lane(role)
        guard outstanding[role]==nil else {throw A2GroupOwnershipError.duplicate}
        guard l.counters.lifetimeSpent<registry.policy.lifetimeWritesPerGeneration else {throw A2GroupOwnershipError.budget}
        var expiry=min(deadlineHost,host+registry.policy.replyLifetime)
        switch command {
        case .sync:guard phase == .warming,!setup[role].syncRequested else {throw A2GroupOwnershipError.invalidState}
        case .initialTime:guard phase == .warming,setup[role].syncReturned,!setup[role].initialRequested else {throw A2GroupOwnershipError.invalidState}
        case .maintenanceTime:
            guard ([.warming,.idle,.preparing,.armed].contains(phase) ||
                   (phase == .photoPending && photoClock.map{isPhotoClockContinuationCurrent($0,at:host)} == true)),setup[role].initialReturned,
                  let seq=numericSequence,let callback=numericCallbackHost,callback.isFinite,callback<=host,
                  callback >= setup[role].initialReturnedHost!,eventGeneration==bindings[role].generation,eventClockEpoch==clockEpochs[role],
                  host-callback<registry.policy.replyLifetime,lastNumeric[role].map({seq>$0}) ?? true else {throw A2GroupOwnershipError.staleClock}
            if intent != nil {guard maintenance[role]<registry.policy.maintenancePerIntent else {throw A2GroupOwnershipError.budget};maintenance[role]+=1}
            else {guard idleMaintenance[role]<registry.policy.idleMaintenance else {throw A2GroupOwnershipError.budget};idleMaintenance[role]+=1}
            lastNumeric[role]=seq;expiry=min(expiry,callback+registry.policy.replyLifetime)
            if photoClock != nil,let intent {expiry=min(expiry,intent.deadlineHost)}
        case .take:
            if let p=plan,p.geometryVersion == .boundaryAnchoredFreshReadbackV3 {
                guard phase == .armed,let i=intent,!generatedTakeRoles.contains(role),let f=facts,
                      let r1=p.finalReadbackHost,let limit=p.v3FinishLimitHost,
                      boundFinalObservation?.isBound(to:p,ownerID:ownerID)==true,
                      host>=p.originHost,host>=r1,host<r1+0.040,host<limit,host<i.deadlineHost-1,
                      let started=f.observationStartHost,started<=host else {throw A2GroupOwnershipError.unsafe}
                try fresh(f,at:host);try currentClockProofs(at:host);generatedTakeRoles.insert(role)
                expiry=min(expiry,p.targetHost,i.deadlineHost-1,r1+0.040,limit,proofs.compactMap{$0?.validUntilHost}.min()!)
                break
            }
            guard phase == .armed,let p=plan,let i=intent,!generatedTakeRoles.contains(role),
                  host>=p.originHost,host<p.targetHost,host-p.readbackHost<0.040,host<i.deadlineHost-1,
                  let f=facts else {throw A2GroupOwnershipError.unsafe}
            try fresh(f,at:host);try currentClockProofs(at:host);generatedTakeRoles.insert(role)
            expiry=min(expiry,p.targetHost,i.deadlineHost-1,p.readbackHost+0.040,proofs.compactMap{$0?.validUntilHost}.min()!)
        }
        let ticket=A2GroupWriteTicket(owner:self,role:role,command:command,at:host,expiry:expiry)
        l.counters.generated+=1;outstanding[role]=Outstanding(ticket:ticket,photoClock:phase == .photoPending ? photoClock:nil);return ticket
    }
    // Pre-call claim only. The adapter must perform exactly the one synchronous
    // I/O afterward; framework return does not prove delivery or optical emission.
    func recordRequested(_ t:A2GroupWriteTicket,at host:Double,facts:A2GroupFreshFacts?=nil,photoClock:A2GroupPhotoClockContinuation?=nil)throws {
        // Reject foreign capabilities before they can advance or expire this
        // owner's clock/state. A wrong ticket is not a lifecycle observation.
        guard t.ownerID==ownerID,bindings.indices.contains(t.role),outstanding[t.role]?.ticket==t else {throw A2GroupOwnershipError.foreign}
        if let retained=outstanding[t.role]?.photoClock {
            guard photoClock === retained,isPhotoClockContinuationCurrent(retained,at:host),
                  t.command == .maintenanceTime else {throw A2GroupOwnershipError.foreign}
        } else {
            guard photoClock==nil,!(t.command == .maintenanceTime && phase == .photoPending) else {throw A2GroupOwnershipError.foreign}
        }
        try authorityTime(host)
        guard t.ownerID==ownerID,bindings.indices.contains(t.role),var o=outstanding[t.role],o.ticket==t,o.requestedHost==nil,
              host>=t.issuedHost,host<t.expiryHost,t.intentID==intent?.intentID else {throw A2GroupOwnershipError.foreign}
        if t.command == .take {
            if let p=plan,p.geometryVersion == .boundaryAnchoredFreshReadbackV3 {
                guard let f=facts,phase == .armed,let r1=p.finalReadbackHost,let limit=p.v3FinishLimitHost,
                      boundFinalObservation?.isBound(to:p,ownerID:ownerID)==true,
                      host>=r1,host<r1+0.040,host<limit,let started=f.observationStartHost,started<=host else {throw A2GroupOwnershipError.unsafe}
                try fresh(f,at:host);try currentClockProofs(at:host);requestedTakeRoles.insert(t.role)
            } else {
            guard let p=plan,let f=facts,phase == .armed,host<p.targetHost,host-p.readbackHost<0.040 else {throw A2GroupOwnershipError.unsafe}
            try fresh(f,at:host);try currentClockProofs(at:host);requestedTakeRoles.insert(t.role)
            }
        }
        let l=try lane(t.role);l.counters.requested+=1
        switch t.command {case .sync:setup[t.role].syncRequested=true;l.counters.sync+=1
        case .initialTime:setup[t.role].initialRequested=true;l.counters.initialTime+=1
        case .maintenanceTime:l.counters.maintenanceTime+=1
        case .take:l.counters.take+=1}
        o.requestedHost=host;outstanding[t.role]=o
    }
    func recordReturned(_ t:A2GroupWriteTicket,at host:Double)throws {
        guard t.ownerID==ownerID,bindings.indices.contains(t.role),let o=outstanding[t.role],o.ticket==t,let requested=o.requestedHost else {throw A2GroupOwnershipError.foreign}
        guard host.isFinite,host>=requested,host>=lastHost else {try markUncertain(t);throw A2GroupOwnershipError.invalidTime}
        lastHost=host;outstanding[t.role]=nil;let l=try lane(t.role);l.counters.returned+=1
        switch t.command {case .sync:setup[t.role].syncReturned=true
        case .initialTime:setup[t.role].initialReturned=true;setup[t.role].initialReturnedHost=host
        case .take:returnedTakeRoles.insert(t.role)
        case .maintenanceTime:break}
    }
    func abandonUnrequested(_ t:A2GroupWriteTicket)throws {
        guard t.ownerID==ownerID,bindings.indices.contains(t.role),let o=outstanding[t.role],o.ticket==t,o.requestedHost==nil else {throw A2GroupOwnershipError.foreign}
        try lane(t.role).counters.discarded+=1;outstanding[t.role]=nil
    }
    // Abandons only an exact, expired, never-requested continuous-owner ticket.
    // This releases no physical ownership or save capability and refunds nothing.
    func discardExpiredUnrequested(_ t:A2GroupWriteTicket,at host:Double,
                                   photoClock:A2GroupPhotoClockContinuation?)throws {
        guard photoClockPolicy == .continuousKeeper,[.idle,.photoPending].contains(phase),
              t.ownerID==ownerID,t.command == .maintenanceTime,bindings.indices.contains(t.role),
              let o=outstanding[t.role],o.ticket==t,o.requestedHost==nil,!hasUnknown,
              t.deviceID==bindings[t.role].deviceID,t.generation==bindings[t.role].generation,
              t.clockEpoch==clockEpochs[t.role],t.intentID==intent?.intentID,
              host.isFinite,t.expiryHost.isFinite,host>=t.expiryHost,host<physicalDeadlineHost else {
            throw A2GroupOwnershipError.foreign
        }
        if let retained=o.photoClock {guard photoClock === retained else{throw A2GroupOwnershipError.foreign}}
        else {guard photoClock==nil else{throw A2GroupOwnershipError.foreign}}
        try authorityTime(host)
        if let retained=o.photoClock {
            guard isPhotoClockContinuationCurrent(retained,at:host) else{throw A2GroupOwnershipError.foreign}
        }else{guard phase != .photoPending else{throw A2GroupOwnershipError.foreign}}
        let ledger=try lane(t.role)
        ledger.counters.discarded+=1
        if let known=ledger.counters.expiredUnrequested {
            ledger.counters.expiredUnrequested = known==UInt64.max ? nil:known+1
        }
        outstanding[t.role]=nil
    }
    func markUncertain(_ t:A2GroupWriteTicket)throws {
        guard t.ownerID==ownerID,bindings.indices.contains(t.role),let o=outstanding[t.role],o.ticket==t else {throw A2GroupOwnershipError.foreign}
        let l=try lane(t.role);l.counters.unknownObservations+=1
        if o.requestedHost==nil {l.counters.uncertainWithoutRequest+=1}
        outstanding[t.role]=nil;revokePhotoClockContinuation();hasUnknown=true;phase = .quarantined
    }
    func issueAPI(at host:Double,facts:A2GroupFreshFacts)throws->A2GroupAPICapability {
        // Completed requests retain their exact bound plan/tag history. Current
        // camera/identity/cancel/deadline facts remain mandatory, but a later
        // clock-quality fit/expiry does not revoke an already-sent full group.
        try authorityTime(host);try fresh(facts,at:host)
        if let p=plan,p.geometryVersion == .boundaryAnchoredFreshReadbackV3 {
            guard boundFinalObservation?.isBound(to:p,ownerID:ownerID)==true else {throw A2GroupOwnershipError.invalidBinding}
        }
        guard phase == .armed,let i=intent,let p=plan,allRequestsReturned,pendingCount==0,!hasUnknown,issuedAPI==nil,
              host<p.boundaryHost+min(0.050,p.framePeriod),host<i.deadlineHost-1 else {throw A2GroupOwnershipError.incomplete}
        let cap=A2GroupAPICapability(ownerID:ownerID,intent:i,plan:p);issuedAPI=cap;return cap
    }
    func issuePhotoClockContinuation(for api:A2GroupAPICapability,at host:Double)throws->A2GroupPhotoClockContinuation {
        guard photoClockPolicy == .continuousKeeper,issuedAPI === api,api.ownerID==ownerID else {throw A2GroupOwnershipError.foreign}
        try authorityTime(host)
        guard photoClockContinuation==nil,phase == .armed,allRequestsReturned,pendingCount==0,!hasUnknown,
              api.intent==intent,api.plan==plan else {throw A2GroupOwnershipError.incomplete}
        let cap=A2GroupPhotoClockContinuation(api:api,lease:physicalLeaseID,bindings:bindings,epochs:clockEpochs)
        photoClockContinuation=cap;return cap
    }
    func isPhotoClockContinuationCurrent(_ cap:A2GroupPhotoClockContinuation,at host:Double)->Bool {
        photoClockPolicy == .continuousKeeper && photoClockContinuation === cap && !cap.revoked &&
            cap.api === issuedAPI && cap.ownerID==ownerID && cap.api.intent==intent && cap.api.plan==plan &&
            cap.runID==intent?.runID && cap.planID==plan?.planID && cap.physicalLeaseID==physicalLeaseID &&
            cap.bindings==bindings && cap.clockEpochs==clockEpochs && phase == .photoPending && apiClaimed && !hasUnknown &&
            selection.deviceIDs.allSatisfy({registry.devices[$0]==ownerID}) &&
            host.isFinite && host>=lastHost && host<deadlineHost && host<physicalDeadlineHost &&
            intent.map({host<$0.deadlineHost}) == true
    }
    func authorizePhotoClockMaintenance(_ cap:A2GroupPhotoClockContinuation,role:Int,at host:Double,
        numericSequence:UInt64,numericCallbackHost:Double,eventGeneration:UUID,eventClockEpoch:UUID)throws->A2GroupWriteTicket {
        guard isPhotoClockContinuationCurrent(cap,at:host) else {throw A2GroupOwnershipError.foreign}
        return try authorize(.maintenanceTime,role:role,at:host,numericSequence:numericSequence,
            numericCallbackHost:numericCallbackHost,eventGeneration:eventGeneration,eventClockEpoch:eventClockEpoch,photoClock:cap)
    }
    func revokePhotoClockContinuation() {photoClockContinuation?.revoked=true}
    func claimAPI(_ cap:A2GroupAPICapability,at host:Double,facts:A2GroupFreshFacts)throws {
        guard issuedAPI === cap,cap.ownerID==ownerID else {throw A2GroupOwnershipError.foreign}
        try authorityTime(host);try fresh(facts,at:host)
        if cap.plan.geometryVersion == .boundaryAnchoredFreshReadbackV3 {
            guard boundFinalObservation?.isBound(to:cap.plan,ownerID:ownerID)==true else {throw A2GroupOwnershipError.invalidBinding}
        }
        guard issuedAPI === cap,cap.ownerID==ownerID,cap.intent==intent,cap.plan==plan,!apiClaimed,
              host>=cap.plan.boundaryHost,host<cap.plan.boundaryHost+min(0.050,cap.plan.framePeriod) else {throw A2GroupOwnershipError.duplicate}
        apiClaimed=true;apiInvocationCount+=1;physicalLease.apiInvocations+=1;phase = .photoPending
    }
    func markAPIUncertain(_ cap:A2GroupAPICapability)throws {
        guard issuedAPI === cap,apiClaimed else {throw A2GroupOwnershipError.foreign};revokePhotoClockContinuation();hasUnknown=true;phase = .quarantined
    }
    func issueSave(_ api:A2GroupAPICapability)throws->A2GroupSaveCapability {
        guard issuedAPI === api,apiClaimed,issuedSave==nil else {throw A2GroupOwnershipError.duplicate}
        let cap=A2GroupSaveCapability(api:api);issuedSave=cap;return cap
    }
    // Consume immediately before the real save request, not on its later
    // success callback. Unknown or duplicate callbacks never authorize a retry.
    func claimSave(_ cap:A2GroupSaveCapability,at host:Double)throws {
        guard issuedSave === cap,issuedAPI === cap.api,apiClaimed,!saveRequested else {throw A2GroupOwnershipError.duplicate}
        try time(host);saveRequested=true;saveRequestCount+=1;physicalLease.saveRequests+=1
    }
    func markSaveUncertain(_ cap:A2GroupSaveCapability)throws {
        guard issuedSave === cap,saveRequested else {throw A2GroupOwnershipError.foreign}
        revokePhotoClockContinuation();hasUnknown=true;phase = .quarantined
    }
    // A late positive saved-photo fact is retained even after the eligibility
    // deadline. It never reopens write authority or clears quarantine.
    func recordSaved(_ cap:A2GroupSaveCapability,proof:A2GroupSaveProof,at host:Double)throws {
        guard issuedSave === cap,issuedAPI === cap.api else {throw A2GroupOwnershipError.foreign}
        try time(host)
        guard issuedSave === cap,issuedAPI === cap.api,apiClaimed,saveRequested,!saveCompleted,proof.complete,
              proof.runID==cap.api.intent.runID,proof.planID==cap.api.plan.planID,proof.photoID==cap.api.intent.photoID,
              proof.candidate==candidate else {throw A2GroupOwnershipError.incomplete}
        saveCompleted=true;saveCount+=1;physicalLease.saves+=1
    }
    func finish(at host:Double)throws->A2GroupFinishResult {
        try time(host)
        guard intent != nil,apiClaimed,saveCompleted,allRequestsReturned,pendingCount==0 else {throw A2GroupOwnershipError.incomplete}
        revokePhotoClockContinuation()
        let success=true
        retiredIntents.append(.init(intent:intent!,plan:plan,requestedRoles:requestedTakeRoles,returnedRoles:returnedTakeRoles,apiInvoked:true,saved:true,reason:"saved"))
        intent=nil;plan=nil;lastCompleted=host;idleSince=host
        if hasUnknown || phase == .quarantined {phase = .quarantined;return .init(photoSucceeded:success,leaseEligible:false,knownClosed:false)}
        if host>=deadlineHost {phase = .expired;return .init(photoSucceeded:success,leaseEligible:false,knownClosed:true)}
        if physicalAcceptedIntents>=registry.policy.maximumIntents {phase = .limitReached;return .init(photoSucceeded:success,leaseEligible:false,knownClosed:true)}
        phase = .idle;idleMaintenance=Array(repeating:0,count:selection.expectedCount)
        return .init(photoSucceeded:success,leaseEligible:true,knownClosed:false)
    }
    // A genuine negative photo terminal closes only never-requested Photos
    // work. Late cleanup is not new authority: no deadline/idle/counter renewal.
    func closeKnownUnsavedAfterAPI(_ cap:A2GroupSaveCapability,proof:A2GroupKnownUnsavedAfterAPIProof,at host:Double)throws {
        guard photoClockPolicy == .continuousKeeper,issuedSave === cap,issuedAPI === cap.api,let i=intent,let p=plan,
              cap.api.ownerID==ownerID,cap.api.intent==i,cap.api.plan==p,
              [.photoPending,.expired].contains(phase),apiClaimed,!saveRequested,!saveCompleted,
              pendingCount==0,allRequestsReturned,requestedTakeRoles==returnedTakeRoles,!hasUnknown,
              proof.ownerID==ownerID,proof.intentID==i.intentID,proof.planID==p.planID,
              proof.context.selectionID==i.selectionID,proof.context.runID==i.runID,
              proof.context.cameraEpoch==i.cameraEpoch,proof.context.photoID==i.photoID,
              proof.context.preparationEpoch==p.preparationEpoch,proof.context.candidate==candidate,
              proof.observedHost==host,proof.captureFinished,proof.pipelineFinished,
              (!proof.captureSuccess || !proof.pipelineSuccess),proof.apiEntered,proof.apiReturned,
              !proof.saveClaimed,!proof.photosSaved,proof.cameraRestored,proof.captureRegistryRetired,proof.focusReleased else {
            throw A2GroupOwnershipError.unsafe
        }
        try time(host);try owned()
        revokePhotoClockContinuation();issuedSave=nil
        retiredIntents.append(.init(intent:i,plan:p,requestedRoles:requestedTakeRoles,returnedRoles:returnedTakeRoles,
            apiInvoked:true,saved:false,reason:"knownUnsavedAfterAPI"))
        intent=nil;plan=nil;requiresPhysicalReconnect=true;phase = .knownUnsavedClosed
    }
    func abortUnsent(cameraRestored:Bool,captureRegistryRetired:Bool,at host:Double)throws {
        try time(host)
        guard intent != nil,pendingCount==0,requestedTakeRoles.isEmpty,!apiClaimed,!hasUnknown,
              cameraRestored,captureRegistryRetired else {throw A2GroupOwnershipError.unsafe}
        revokePhotoClockContinuation()
        retiredIntents.append(.init(intent:intent!,plan:plan,requestedRoles:requestedTakeRoles,returnedRoles:returnedTakeRoles,apiInvoked:false,saved:false,reason:"cleanUnsentAbort"))
        intent=nil;plan=nil;idleSince=host
        phase = host>=deadlineHost ? .expired : (physicalAcceptedIntents>=registry.policy.maximumIntents ? .limitReached:.idle)
    }
    // Fully known partial I/O has a terminal path, but never a warm retry. Only
    // after target passage, all returns/unused-ticket retirement and a persisted
    // failure receipt may the owner be closed for actual-disconnect recovery.
    func closeKnownPartial(_ proof:A2GroupPartialClosureProof,at host:Double)throws {
        try time(host)
        guard let i=intent,let p=plan,partial,pendingCount==0,!hasUnknown,!apiClaimed,!saveRequested,
              requestedTakeRoles==returnedTakeRoles,host>=p.targetHost,
              proof.ownerID==ownerID,proof.intentID==i.intentID,proof.runID==i.runID,proof.planID==p.planID,
              proof.observedHost==host,proof.sentRoles==requestedTakeRoles,
              proof.cameraRestored,proof.captureRegistryRetired,proof.writersQuiet,proof.apiNeverInvoked,
              proof.failureReceiptSHA256.utf8.count==64,
              proof.failureReceiptSHA256.utf8.allSatisfy({(48...57).contains($0) || (97...102).contains($0)}) else {throw A2GroupOwnershipError.unsafe}
        revokePhotoClockContinuation()
        retiredIntents.append(.init(intent:i,plan:p,requestedRoles:requestedTakeRoles,returnedRoles:returnedTakeRoles,apiInvoked:false,saved:false,reason:"knownPartialNoRetry"))
        intent=nil;plan=nil;requiresPhysicalReconnect=true;phase = .knownPartialClosed
    }
    func parkLinks(_ proof:A2GroupQuiescenceProof,at host:Double)throws {
        try time(host);try owned()
        guard [.idle,.expired,.limitReached,.knownPartialClosed].contains(phase),intent==nil,pendingCount==0,!hasUnknown,
              proof.ownerID==ownerID,proof.observedHost==host,proof.physicalBindings==bindings,
              proof.physicalLinksConnected,proof.cameraRestored,proof.writersQuiet,proof.captureRegistryEmpty else {throw A2GroupOwnershipError.unsafe}
        revokePhotoClockContinuation()
        parkedHost=host;phase = .linkedWarmUnowned
    }
    // A peer can already be lost. Requiring a false "all connected" assertion
    // before observing disconnection would deadlock truthful cold recovery.
    // This path grants no successor/write permission and still requires fresh
    // positive disconnection observations for every exact old generation.
    func prepareDisconnectRetirement(_ proof:A2GroupQuiescenceProof,at host:Double)throws {
        try time(host);try owned()
        guard [.warming,.idle,.expired,.limitReached,.knownPartialClosed,.knownUnsavedClosed].contains(phase),intent==nil,pendingCount==0,!hasUnknown,
              proof.ownerID==ownerID,proof.observedHost==host,proof.physicalBindings==bindings,
              proof.cameraRestored,proof.writersQuiet,proof.captureRegistryEmpty else {throw A2GroupOwnershipError.unsafe}
        revokePhotoClockContinuation()
        requiresPhysicalReconnect=true;parkedHost=host;phase = .disconnectRetirementPending
    }
    func counters(role:Int)throws->A2GroupCounters {try lane(role).counters}
}
