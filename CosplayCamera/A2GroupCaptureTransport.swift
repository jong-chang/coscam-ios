import Foundation

// Explicit N-only capture boundary. Clock-only lane/coordinator entry points
// cannot mint these capabilities. No ordinary shutter, camera API, photo store,
// or default-true camera/cancel/capacity authority is provided here.
enum A2GroupCaptureCommand: Equatable, Sendable, CustomStringConvertible {
    // R23v2: the power stage carries its level. `.powerOne128` is the v7 value.
    case manualMode, power(A2GroupPowerLevel), take(UInt32)
    static let powerOne128 = A2GroupCaptureCommand.power(.oneOver128)
    var endpoint: String { switch self { case .manualMode,.power:return "FEC7";case .take:return "FFF1" } }
    var payload: Data {
        switch self {
        case .manualMode:return A2LowPowerPreparation.manualCommand
        case .power(let level):return level.command
        case .take(let tag):return Data("\(tag),Take".utf8)
        }
    }
    var isSettings: Bool { switch self {case .take:return false;default:return true} }
    var isPower: Bool { if case .power = self {return true};return false }
    // Evidence text: identical to v7 for manualMode, 1/128 and take(tag).
    var description: String {
        switch self {
        case .manualMode:return "manualMode"
        case .power(let level):return level == .oneOver128 ? "powerOne128" : "power(\(level.evidenceName))"
        case .take(let tag):return "take(\(tag))"
        }
    }
}
struct A2GroupCaptureContext: Equatable, Sendable {
    let selectionID:UUID,runID:UUID,cameraEpoch:UUID,photoID:Int64,preparationEpoch:Int,candidate:String
    let originalRequestHost:Double
    var valid:Bool {photoID>0 && preparationEpoch>0 && !candidate.isEmpty && candidate.utf8.count<=128 && originalRequestHost.isFinite && originalRequestHost>=0}
}
struct A2GroupCaptureWriteRequest: Equatable, Sendable {
    let id:UUID,ownerID:UUID,selectionID:UUID,runID:UUID,cameraEpoch:UUID,photoID:Int64,preparationEpoch:Int,candidate:String
    let role:Int,deviceID:UUID,generation:UUID,clockEpoch:UUID,command:A2GroupCaptureCommand
    let generatedHost:Double,expiryHost:Double,planID:UUID?,targetHost:Double?
    let observerID:UUID?
    init(id:UUID,ownerID:UUID,selectionID:UUID,runID:UUID,cameraEpoch:UUID,photoID:Int64,preparationEpoch:Int,candidate:String,
         role:Int,deviceID:UUID,generation:UUID,clockEpoch:UUID,command:A2GroupCaptureCommand,
         generatedHost:Double,expiryHost:Double,planID:UUID?,targetHost:Double?,observerID:UUID?=nil) {
        self.id=id;self.ownerID=ownerID;self.selectionID=selectionID;self.runID=runID;self.cameraEpoch=cameraEpoch
        self.photoID=photoID;self.preparationEpoch=preparationEpoch;self.candidate=candidate;self.role=role
        self.deviceID=deviceID;self.generation=generation;self.clockEpoch=clockEpoch;self.command=command
        self.generatedHost=generatedHost;self.expiryHost=expiryHost;self.planID=planID;self.targetHost=targetHost;self.observerID=observerID
    }
    var payload:Data {command.payload}
}
struct A2GroupCaptureWriteReceipt: Sendable {
    enum Result:String,Sendable {case denied,returned,unknown}
    let request:A2GroupCaptureWriteRequest,requestedHost:Double?,returnedHost:Double?,result:Result,reason:String
    let frameworkCallEntered:Bool
    // R25 diagnostics only: the first failing term when `reason` is captureImmediateWireGuard.
    var guardDetail:String?=nil
}
struct A2GroupCaptureNotification:Sendable {
    let role:Int,deviceID:UUID,generation:UUID,clockEpoch:UUID?
    let characteristicUUID:String,data:Data,callbackHost:Double,handledHost:Double
}
@MainActor protocol A2GroupCaptureLane:AnyObject {
    var role:Int {get};var deviceID:UUID {get};var name:String {get};var generation:UUID {get}
    var physicalLinkCurrent:Bool {get}
    var fec8Counts:A2GroupFEC8Counts? {get}
    var fec8Trace:[A2GroupFEC8Trace] {get}
    var fec8TraceDrops:Int {get}
    var fec8DiagnosticLog:A2GroupFEC8DiagnosticLog? {get}
    func clockSnapshot()->A2GroupPeripheralLaneState.ClockSnapshot?
    func executeCaptureWrite(_ capability:A2GroupCaptureWriteCapability)->A2GroupCaptureWriteReceipt
    func installCaptureObserver(ownerID:UUID,notification:@escaping (A2GroupCaptureNotification)->Void,capacity:@escaping ()->Void)->Bool
    func removeCaptureObserver(ownerID:UUID)
    func installCaptureObserver(ownerID:UUID,observerID:UUID,notification:@escaping (A2GroupCaptureNotification)->Void,capacity:@escaping ()->Void)->Bool
    func removeCaptureObserver(ownerID:UUID,observerID:UUID)
    func captureObserverDetached(ownerID:UUID,observerID:UUID)->Bool
    func suspendClockRepliesAfterCapture()->Bool
}
extension A2GroupCaptureLane {
    var fec8Counts:A2GroupFEC8Counts? {nil}
    var fec8Trace:[A2GroupFEC8Trace] {[]}
    var fec8TraceDrops:Int {0}
    var fec8DiagnosticLog:A2GroupFEC8DiagnosticLog? {nil}
    func installCaptureObserver(ownerID:UUID,observerID:UUID,notification:@escaping (A2GroupCaptureNotification)->Void,capacity:@escaping ()->Void)->Bool {false}
    func removeCaptureObserver(ownerID:UUID,observerID:UUID) {}
    func captureObserverDetached(ownerID:UUID,observerID:UUID)->Bool {false}
}
enum A2GroupCaptureMode:Equatable,Sendable {
    case cold,warmKeeperNonfiring,warmSavedCaptureV1
    var retainsPhysicalSession:Bool {
        switch self {case .cold:return false;case .warmKeeperNonfiring,.warmSavedCaptureV1:return true}
    }
    var permitsCapture:Bool {
        switch self {case .cold,.warmSavedCaptureV1:return true;case .warmKeeperNonfiring:return false}
    }
}
// Observed notification integrity only. These values prove neither hardware
// application nor causal ACK attribution; no write/API authority consumes them.
struct A2GroupFEC8Counts:Equatable,Encodable,Sendable {
    let role:Int,deviceID:UUID,generation:UUID
    let a4:UInt64,a1:UInt64,other:UInt64,overflow:Bool
    let lastCallbackHost:Double?,lastHandledHost:Double?
}
struct A2GroupFEC8Trace:Encodable,Sendable {
    let sequence:UInt64,callbackHost:Double,handledHost:Double
    let data:Data,originalBytes:Int,truncated:Bool,observerPresent:Bool,phase:String
}
@MainActor final class A2GroupSettingsStreamLedger {
    struct Entry:Encodable,Sendable {
        let baseline:A2GroupFEC8Counts
        var latest:A2GroupFEC8Counts,acceptedA4:UInt64=0,acceptedA1:UInt64=0
    }
    struct Evidence:Encodable,Sendable {
        let entries:[Entry?],tainted:Bool,firstMismatch:String?
        let observedIntegrityOnly=true,causalHardwareAcknowledgmentVerified=false
    }
    private var entries:[Entry?]
    private(set) var tainted=false,firstMismatch:String?
    init(expectedCount:Int) {entries=Array(repeating:nil,count:expectedCount)}
    @discardableResult private func mismatch(_ reason:String)->Bool {
        if firstMismatch==nil {firstMismatch=reason};tainted=true;return false
    }
    func establish(role:Int,counts:A2GroupFEC8Counts)->Bool {
        guard entries.indices.contains(role),counts.role==role,!counts.overflow else{return mismatch("baseline")}
        if let entry=entries[role] {
            guard entry.baseline.deviceID==counts.deviceID,entry.baseline.generation==counts.generation else{return mismatch("generation")}
            return reconcile(role:role,counts:counts)
        }
        entries[role]=Entry(baseline:counts,latest:counts);return !tainted
    }
    func accepted(role:Int,command:A2GroupSettingsPreparation.Command)->Bool {
        guard entries.indices.contains(role),var entry=entries[role] else{return mismatch("acceptedWithoutBaseline")}
        switch command {
        case .manualMode:
            guard entry.acceptedA4<UInt64.max else{return mismatch("acceptedOverflow")};entry.acceptedA4+=1
        case .powerOne128:
            guard entry.acceptedA1<UInt64.max else{return mismatch("acceptedOverflow")};entry.acceptedA1+=1
        }
        entries[role]=entry;return !tainted
    }
    func reconcile(role:Int,counts:A2GroupFEC8Counts)->Bool {
        guard entries.indices.contains(role),var entry=entries[role],counts.role==role else{return mismatch("counterMissing")}
        entry.latest=counts;entries[role]=entry
        guard !counts.overflow,counts.deviceID==entry.baseline.deviceID,counts.generation==entry.baseline.generation,
              counts.a4>=entry.baseline.a4,counts.a1>=entry.baseline.a1 else{return mismatch("counterIdentityOrOverflow")}
        guard counts.a4-entry.baseline.a4==entry.acceptedA4,
              counts.a1-entry.baseline.a1==entry.acceptedA1 else{return mismatch("unaccountedA4A1")}
        return !tainted
    }
    func missing(role:Int)->Bool {mismatch("counterMissingRole"+String(role))}
    func evidence()->Evidence {.init(entries:entries,tainted:tainted,firstMismatch:firstMismatch)}
}

struct A2GroupSettingsNotificationTrace:Encodable,Sendable {
    let notification:A2GroupCaptureNotification,originalByteCount:Int,payloadTruncated:Bool
    let phaseBefore:String?,phaseAfter:String?,matched:Bool,reason:String
    let sequence:Int,observerID:UUID?,runID:UUID,preparationEvidenceID:UUID?,candidateWriteRequestID:UUID?
    private enum CodingKeys:String,CodingKey {case role,deviceID,generation,clockEpoch,characteristicUUID,data,callbackHost,handledHost,originalByteCount,payloadTruncated,phaseBefore,phaseAfter,matched,reason,sequence,observerID,runID,preparationEvidenceID,candidateWriteRequestID,source}
    func encode(to encoder:Encoder)throws {
        var c=encoder.container(keyedBy:CodingKeys.self)
        try c.encode(notification.role,forKey:.role);try c.encode(notification.deviceID,forKey:.deviceID)
        try c.encode(notification.generation,forKey:.generation);try c.encodeIfPresent(notification.clockEpoch,forKey:.clockEpoch)
        try c.encode(notification.characteristicUUID,forKey:.characteristicUUID);try c.encode(notification.data,forKey:.data)
        try c.encode(notification.callbackHost,forKey:.callbackHost);try c.encode(notification.handledHost,forKey:.handledHost)
        try c.encode(originalByteCount,forKey:.originalByteCount);try c.encode(payloadTruncated,forKey:.payloadTruncated)
        try c.encodeIfPresent(phaseBefore,forKey:.phaseBefore);try c.encodeIfPresent(phaseAfter,forKey:.phaseAfter)
        try c.encode(matched,forKey:.matched);try c.encode(reason,forKey:.reason)
        try c.encode(sequence,forKey:.sequence);try c.encodeIfPresent(observerID,forKey:.observerID);try c.encode(runID,forKey:.runID)
        try c.encodeIfPresent(preparationEvidenceID,forKey:.preparationEvidenceID);try c.encodeIfPresent(candidateWriteRequestID,forKey:.candidateWriteRequestID)
        try c.encode("didUpdateValueFor",forKey:.source)
    }
}
// Issued only after the genuine transport's saved-photo terminal. No decoding
// path or caller-supplied ready Boolean can turn this into a saved photo.
@MainActor final class A2GroupWarmPhotoClosure {
    // R28: unsentRefusal = a warm saved logical capture refused at planning before any Take/API.
    enum Kind:String,Sendable {case savedPhoto,unlitPreparation,unsentRefusal}
    let id=UUID(),transportID:UUID,observerID:UUID,context:A2GroupCaptureContext
    let ownerID:UUID,physicalLeaseID:UUID,kind:Kind,retired:A2GroupRetiredIntent?,finishedHost:Double,receiptSHA256:String
    private var consumed=false
    fileprivate init(transport:A2GroupCaptureTransport,owner:A2GroupOwner,kind:Kind,retired:A2GroupRetiredIntent?,finishedHost:Double,receiptSHA256:String) {
        transportID=transport.transportID;observerID=transport.captureObserverID;context=transport.context
        ownerID=owner.ownerID;physicalLeaseID=owner.physicalLeaseID;self.kind=kind;self.retired=retired
        self.finishedHost=finishedHost;self.receiptSHA256=receiptSHA256
    }
    func consume(transport:A2GroupCaptureTransport,owner:A2GroupOwner)->Bool {
        guard !consumed,transport.transportID==transportID,transport.captureObserverID==observerID,
              transport.context==context,transport.warmPhotoSealed,owner.ownerID==ownerID,
              owner.physicalLeaseID==physicalLeaseID else{return false}
        switch kind {
        case .savedPhoto:guard let retired,owner.retiredIntents.last?.intent==retired.intent else{return false}
        case .unlitPreparation,.unsentRefusal:guard retired==nil,owner.intent==nil,owner.phase == .idle else{return false}
        }
        consumed=true;return true
    }
}

// This supplemental generation ledger is canonical inside the coordinator and
// survives capture objects/runs. Generated mode/power tickets consume capacity
// even when not sent. Every clock/Take admission combines these counts with
// the existing owner's generation ledger; no source limit is increased.
@MainActor final class A2GroupSupplementalWriteLedger {
    private(set) var settingsGenerated:[UInt64]
    private(set) var settingsRequested:[UInt64]
    private(set) var settingsReturned:[UInt64]
    private(set) var hasUnknown=false
    init(expectedCount:Int) {settingsGenerated=Array(repeating:0,count:expectedCount);settingsRequested=settingsGenerated;settingsReturned=settingsGenerated}
    func canGenerate(role:Int,owner:A2GroupOwner,limit:UInt64)->Bool {
        guard !hasUnknown,settingsGenerated.indices.contains(role),let c=try? owner.counters(role:role),c.generated<=limit else{return false}
        return settingsGenerated[role]<limit-c.generated
    }
    func generate(role:Int,owner:A2GroupOwner,limit:UInt64)->Bool {
        guard canGenerate(role:role,owner:owner,limit:limit) else{return false};settingsGenerated[role]+=1;return true
    }
    func requested(role:Int) {settingsRequested[role]+=1}
    func returned(role:Int) {settingsReturned[role]+=1}
    func uncertain() {hasUnknown=true}
}

@MainActor final class A2GroupCaptureWriteCapability {
    struct AdmissionDecision:Equatable,Sendable {let host:Double}
    let request:A2GroupCaptureWriteRequest
    private let claim:(Double)->Bool,completion:(A2GroupCaptureWriteReceipt)->Void
    private let v3Claim:((Double)->AdmissionDecision?)?
    private(set) var admissionDecisionHost:AdmissionDecision?
    private(set) var attempted=false,claimed=false,completed=false
    fileprivate init(request:A2GroupCaptureWriteRequest,claim:@escaping (Double)->Bool,completion:@escaping (A2GroupCaptureWriteReceipt)->Void) {
        self.request=request;self.claim=claim;self.completion=completion;v3Claim=nil
    }
    fileprivate init(request:A2GroupCaptureWriteRequest,v3Claim:@escaping (Double)->AdmissionDecision?,completion:@escaping (A2GroupCaptureWriteReceipt)->Void) {
        self.request=request;claim={_ in false};self.v3Claim=v3Claim;self.completion=completion
    }
    // Called by the exact lane immediately before its own irreversible sink.
    func willRequest(at host:Double)->Bool {
        guard !attempted,!completed else{return false};attempted=true
        if let v3Claim {
            guard host.isFinite,host>=request.generatedHost,host<request.expiryHost,
                  let decision=v3Claim(host),decision.host.isFinite,decision.host>=host,
                  decision.host>=request.generatedHost,decision.host<request.expiryHost else{return false}
            admissionDecisionHost=decision;claimed=true;return true
        }
        guard host.isFinite,host>=request.generatedHost,host<request.expiryHost,claim(host) else{return false}
        claimed=true;return true
    }
    func finish(_ receipt:A2GroupCaptureWriteReceipt) {
        guard !completed,receipt.request==request else{return}
        completed=true;completion(receipt)
    }
}
struct A2GroupFinalCameraReadback:Equatable,Sendable {
    let snapshotID:UUID,context:A2GroupCaptureContext,host:Double
    let settingsEvidenceIDs:[UUID]
}
// Only this transport file can issue an admission after canonical-port
// identity confirmation. A genuine observation from a copied port is not an
// owner-bind capability, and serializable proof metadata cannot mint one.
@MainActor final class A2GroupFinalObservationBindAdmission {
    private let observation:A2GroupFinalObservation,ownerID:UUID,planID:UUID,context:A2GroupCaptureContext
    private var consumed=false
    fileprivate init(observation:A2GroupFinalObservation,ownerID:UUID,planID:UUID,context:A2GroupCaptureContext) {
        self.observation=observation;self.ownerID=ownerID;self.planID=planID;self.context=context
    }
    func consumeIfMatches(observation:A2GroupFinalObservation,plan:A2GroupExecutionPlan,ownerID:UUID)->Bool {
        let proof=observation.proof
        guard !consumed,self.observation === observation,self.ownerID==ownerID,self.planID==plan.planID,
              plan.ownerID==ownerID,plan.geometryVersion == .boundaryAnchoredFreshReadbackV3,
              plan.finalObservationProof==proof,proof.ownerID==ownerID,
              proof.selectionID==context.selectionID,proof.runID==context.runID,proof.cameraEpoch==context.cameraEpoch,
              proof.photoID==context.photoID,proof.preparationEpoch==context.preparationEpoch,proof.candidate==context.candidate,
              proof.originalRequestHost==context.originalRequestHost else{return false}
        consumed=true;return true
    }
}
// These observations must come from the root's real camera/cancel/registry
// adapter. This protocol deliberately has no concrete positive implementation.
@MainActor protocol A2GroupCaptureSafetyPort:AnyObject {
    var firstFailure:A2GroupFreshRejection? {get}
    func requestIsCurrent(_ context:A2GroupCaptureContext,at host:Double)->Bool
    func freshFacts(_ context:A2GroupCaptureContext,ownerID:UUID,at host:Double)->A2GroupFreshFacts?
    func confirms(_ readback:A2GroupFinalCameraReadback,at host:Double)->Bool
    func confirmsBoundaryOpportunity(_ value:A2GroupBoundaryOpportunity,readback:A2GroupFinalCameraReadback,at host:Double)->Bool
    func beginFinalObservation(readback:A2GroupFinalCameraReadback,opportunity:A2GroupBoundaryOpportunity,ownerID:UUID,at host:Double)->UUID?
    func performFinalObservation(attemptID:UUID)->A2GroupFinalObservation?
    func confirmsFinalObservation(_ value:A2GroupFinalObservation,readback:A2GroupFinalCameraReadback,opportunity:A2GroupBoundaryOpportunity,ownerID:UUID,at host:Double)->Bool
    func previewIssuerIdentity()->UUID?
    func boundaryOpportunityIdentityMatches(_ value:A2GroupBoundaryOpportunity,readback:A2GroupFinalCameraReadback,at host:Double)->Bool
    func finalObservationIdentityMatches(_ value:A2GroupFinalObservation,readback:A2GroupFinalCameraReadback,opportunity:A2GroupBoundaryOpportunity,ownerID:UUID,at host:Double)->Bool
    func freshFactsV3(_ context:A2GroupCaptureContext,ownerID:UUID,requestedHost:Double,stage:A2GroupPreviewStage)->Result<A2GroupFreshObservationV3,A2GroupFreshRejection>
}
extension A2GroupCaptureSafetyPort {
    var firstFailure:A2GroupFreshRejection? {nil}
    // Existing adapters retain V1 behavior. A V2 run requires explicit real
    // preview/readback binding support from its camera adapter.
    func confirmsBoundaryOpportunity(_ value:A2GroupBoundaryOpportunity,readback:A2GroupFinalCameraReadback,at host:Double)->Bool {false}
    func beginFinalObservation(readback:A2GroupFinalCameraReadback,opportunity:A2GroupBoundaryOpportunity,ownerID:UUID,at host:Double)->UUID? {nil}
    func performFinalObservation(attemptID:UUID)->A2GroupFinalObservation? {nil}
    func confirmsFinalObservation(_ value:A2GroupFinalObservation,readback:A2GroupFinalCameraReadback,opportunity:A2GroupBoundaryOpportunity,ownerID:UUID,at host:Double)->Bool {false}
    func previewIssuerIdentity()->UUID? {nil}
    func boundaryOpportunityIdentityMatches(_ value:A2GroupBoundaryOpportunity,readback:A2GroupFinalCameraReadback,at host:Double)->Bool {false}
    func finalObservationIdentityMatches(_ value:A2GroupFinalObservation,readback:A2GroupFinalCameraReadback,opportunity:A2GroupBoundaryOpportunity,ownerID:UUID,at host:Double)->Bool {false}
    func freshFactsV3(_ context:A2GroupCaptureContext,ownerID:UUID,requestedHost:Double,stage:A2GroupPreviewStage)->Result<A2GroupFreshObservationV3,A2GroupFreshRejection> {
        .failure(.init(layer:"safetyPort",guardID:"freshFactsV3Unsupported"))
    }
}
struct A2GroupCaptureCapacityInput:Sendable {
    let measurements:[A2GroupTargetPlanner.SendMeasurement]
    let bounds:[A2GroupTargetPlanner.SuppliedSendBound]
    let policy:A2GroupTargetPlanner.SendBudgetPolicy
}
@MainActor struct A2GroupCaptureBridge {
    let selection:A2GroupSelection,owner:A2GroupOwner,lanes:[any A2GroupCaptureLane]
    let supplemental:A2GroupSupplementalWriteLedger,generationWriteLimit:UInt64
    let now:()->Double,current:()->Bool,refreshClockProofs:()->Bool
    let uncertain:()->Void
    var settingsStream:A2GroupSettingsStreamLedger?=nil
}
struct A2GroupTakeReceiptObservation:Sendable {
    let notification:A2GroupCaptureNotification,planID:UUID,runID:UUID
    let firstBCDValue:UInt64,secondBCDValue:UInt64
    let physicalLightVerified=false,rechargeVerified=false
}
// The raw core API capability never leaves this source. A root camera adapter
// must later join claim+the real capture call synchronously inside an explicit
// boundary. Merely obtaining this revocable wrapper cannot invoke an API.
@MainActor final class A2GroupCameraAPIPermit {
    fileprivate let core:A2GroupAPICapability
    fileprivate var revoked=false
    let context:A2GroupCaptureContext
    var id:UUID {core.id}
    var intent:A2GroupIntent {core.intent}
    var plan:A2GroupExecutionPlan {core.plan}
    var isRevoked:Bool {revoked}
    fileprivate init(core:A2GroupAPICapability,context:A2GroupCaptureContext) {self.core=core;self.context=context}
}

// A one-run object: all selected mode/power acknowledgements precede the final
// camera readback; then one immutable common-host plan dispatches each role at
// most once. Partial and uncertain groups cannot issue an API capability.
@MainActor final class A2GroupCaptureTransport {
    enum FreshStage:String {case admission,generation,claim,postcommit,apiEligibility,apiClaim}
    enum Phase:String {case idle,settings,settingsAcknowledged,dispatching,allRequestsReturned,apiCapabilityIssued,cameraInvoked,saveRequested,finished,warmRetiredUnlit,warmRetiredUnsent,unsentClosed,knownUnsavedHeld,knownUnsavedClosed,cancelled,failed,quarantined}
    let context:A2GroupCaptureContext
    let transportID=UUID(),captureObserverID=UUID(),captureMode:A2GroupCaptureMode
    private let bridge:A2GroupCaptureBridge,safety:any A2GroupCaptureSafetyPort
    private var settings:[A2GroupSettingsPreparation]=[]
    private var observerRoles=Set<Int>(),processing=false
    private(set) var phase:Phase = .idle
    private(set) var failure:String?
    private(set) var firstFailure:A2GroupFreshRejection?
    private(set) var receipts:[A2GroupCaptureWriteReceipt]=[]
    private(set) var settingsNotificationTrace:[A2GroupSettingsNotificationTrace]=[]
    private(set) var settingsNotificationDrops=0
    private(set) var receiptDrops=0
    private(set) var takeObservations:[A2GroupTakeReceiptObservation]=[]
    private(set) var unassignedTakeNotifications=0
    private(set) var plan:A2GroupExecutionPlan?
    private(set) var requestedRoles=Set<Int>(),returnedRoles=Set<Int>()
    private(set) var ownerClaimedRoles=Set<Int>()
    private(set) var lastCapacity:A2GroupTargetPlanner.CapacityDecision?
    private(set) var dispatchCapacityEnvelope:A2GroupTargetPlanner.SerialDispatchEnvelope?
    private(set) var returnedDispatchTimings:[A2GroupTargetPlanner.ReturnedSend]=[]
    var hasUnknownWrites:Bool {bridge.owner.hasUnknown || bridge.supplemental.hasUnknown}
    private var settingsCompletedHost:Double?
    private var lastReadback:A2GroupFinalCameraReadback?
    private var issuedCameraPermit:A2GroupCameraAPIPermit?
    private var saveCapability:A2GroupSaveCapability?
    private var canonicalPhotoState:A2GroupNormalPhotoState?,canonicalPhotoGeneration:UUID?
    private(set) var knownUnsavedClosureFailure:String?
    private(set) var actualCameraAPIEntered=false,actualCameraAPIReturned=false
    // Terminal diagnostics only; never a fresh safety fact or capability.
    private(set) var postSendSafetyStartedHost:Double?,postSendSafetyCompletedHost:Double?,postSendLastReturnHost:Double?
    private(set) var cancellationRequested=false
    private(set) var warmPhotoSealed=false
    private var verifiedSavedProof:A2GroupSaveProof?
    private var qualifiedFinishedHost:Double?
    private let photoClockContinuationSink:((A2GroupCaptureTransport,A2GroupPhotoClockContinuation)->Bool)?
    private(set) var finalObservation:A2GroupFinalObservation?
    private var finalObservationAttempted=false
    private(set) var lastFreshRequestedHost:Double?,lastFreshDecisionHost:Double?,lastFreshStage:FreshStage?,lastFreshRole:Int?
    private(set) var lastFreshFailure:String?,lastGeneratedDecisionHost:Double?,lastClaimDecisionHost:Double?
    private var consumedPreviewObservationIDs=Set<UUID>()
    var partial:Bool {requestedRoles.count>0 && requestedRoles.count<bridge.selection.expectedCount}
    var settingsEvidenceIDs:[UUID] {settings.map(\.evidenceID)}
    // R23v2 observation only (adaptive-wait input, diagnostics). Grants nothing and, unlike
    // snapshot(at:), evaluates no ready()/expiry, so it cannot latch preparation state.
    struct R23SettingsStage:Encodable,Sendable {
        let role:Int,deviceID:UUID,generation:UUID,evidenceID:UUID,requestedHost:Double,deadlineHost:Double
        let power:String,powerStops:Int,manualMode:A2GroupSettingsPreparation.CommandEvidence,powerStage:A2GroupSettingsPreparation.CommandEvidence
    }
    var r23SettingsStages:[R23SettingsStage] {settings.map{s in let e=s.stageEvidence
        return .init(role:s.role,deviceID:s.deviceID,generation:s.generation,evidenceID:s.evidenceID,requestedHost:s.requestedHost,deadlineHost:s.deadlineHost,
            power:s.power.evidenceName,powerStops:s.power.stops,manualMode:e.manualMode,powerStage:e.power)}}
    var finalObservationKnownZero:Bool {
        !warmPhotoSealed && phase == .settingsAcknowledged && plan==nil && dispatchCapacityEnvelope==nil &&
            requestedRoles.isEmpty && returnedRoles.isEmpty && ownerClaimedRoles.isEmpty &&
            !actualCameraAPIEntered && issuedCameraPermit==nil && bridge.owner.intent==nil &&
            bridge.owner.plan==nil && bridge.owner.pendingCount==0 && bridge.owner.phase == .idle &&
            !bridge.owner.hasUnknown && !bridge.supplemental.hasUnknown && !cancellationRequested
    }
    var settingsReady:Bool {
        let host=bridge.now()
        return phase == .settingsAcknowledged && settings.count==bridge.selection.expectedCount && settings.allSatisfy{$0.ready(at:host)}
    }
    init?(bridge:A2GroupCaptureBridge,context:A2GroupCaptureContext,safety:any A2GroupCaptureSafetyPort,
          captureMode:A2GroupCaptureMode = .cold,
          photoClockContinuationSink:((A2GroupCaptureTransport,A2GroupPhotoClockContinuation)->Bool)?=nil) {
        switch captureMode {
        case .cold:guard bridge.owner.photoClockPolicy == .coldSuspend else{return nil}
        case .warmKeeperNonfiring:guard bridge.owner.photoClockPolicy == .continuousKeeper else{return nil}
        case .warmSavedCaptureV1:guard bridge.owner.photoClockPolicy == .continuousKeeper,bridge.settingsStream != nil else{return nil}
        }
        guard context.valid,context.selectionID==bridge.selection.selectionID,context.candidate==bridge.owner.candidate,
              bridge.owner.selection==bridge.selection,bridge.lanes.count==bridge.selection.expectedCount,
              bridge.lanes.enumerated().allSatisfy({r,l in l.role==r && l.deviceID==bridge.selection.peers[r].deviceID &&
                l.name==bridge.selection.peers[r].name && l.generation==bridge.owner.bindings[r].generation}),
              !bridge.supplemental.hasUnknown else{return nil}
        self.bridge=bridge;self.context=context;self.safety=safety;self.captureMode=captureMode
        self.photoClockContinuationSink=photoClockContinuationSink
    }
    private func modeOwnerCurrent(at host:Double)->Bool {
        switch captureMode {
        case .cold:return true
        case .warmKeeperNonfiring:
            return bridge.owner.phase == .idle && bridge.owner.intent==nil &&
                bridge.owner.idleDeadlineHost.map{host<$0} == true
        case .warmSavedCaptureV1:
            switch phase {
            case .idle,.settings,.settingsAcknowledged:
                return bridge.owner.phase == .idle && bridge.owner.intent==nil &&
                    bridge.owner.idleDeadlineHost.map{host<$0} == true
            case .dispatching,.allRequestsReturned,.apiCapabilityIssued:
                guard let intent=bridge.owner.intent else{return false}
                return [.preparing,.armed].contains(bridge.owner.phase) && intent.runID==context.runID &&
                    intent.photoID==context.photoID && intent.cameraEpoch==context.cameraEpoch && host<intent.deadlineHost
            case .cameraInvoked,.saveRequested:
                guard let intent=bridge.owner.intent else{return false}
                return bridge.owner.phase == .photoPending && intent.runID==context.runID &&
                    intent.photoID==context.photoID && host<intent.deadlineHost
            case .finished,.failed,.quarantined,.cancelled,.unsentClosed,.knownUnsavedHeld,.knownUnsavedClosed,.warmRetiredUnlit,.warmRetiredUnsent:return false
            }
        }
    }
    @discardableResult func settingsStreamCurrent()->Bool {
        switch captureMode {
        case .cold,.warmKeeperNonfiring:return true
        case .warmSavedCaptureV1:
            guard let ledger=bridge.settingsStream else{return false}
            var current=true
            for lane in bridge.lanes {
                guard let counts=lane.fec8Counts else{_ = ledger.missing(role:lane.role);current=false;continue}
                if !ledger.reconcile(role:lane.role,counts:counts) {current=false}
            }
            return current
        }
    }
    private func current(at host:Double)->Bool {
        if !modeOwnerCurrent(at:host) {return false}
        return context.valid && host.isFinite && host>=context.originalRequestHost && host<context.originalRequestHost+15 &&
        host<bridge.owner.physicalDeadlineHost && !bridge.owner.hasUnknown && !bridge.supplemental.hasUnknown &&
        bridge.current() && safety.requestIsCurrent(context,at:host) &&
        bridge.lanes.enumerated().allSatisfy{r,l in
            guard l.role==r,l.deviceID==bridge.owner.bindings[r].deviceID,l.generation==bridge.owner.bindings[r].generation,
                  l.physicalLinkCurrent,let s=l.clockSnapshot() else{return false}
            return s.clockEpoch==bridge.owner.clockEpochs[r] && s.clockProofEligible &&
                s.generationWriteRequests==s.generationWriteReturns
        }
    }
    @discardableResult private func remember(_ value:A2GroupFreshRejection)->A2GroupFreshRejection {
        if firstFailure==nil {firstFailure=value};return value
    }
    @discardableResult private func rejected(_ guardID:String,layer:String,numbers:[String:Double]=[:],labels:[String:String]=[:])->A2GroupFreshRejection {
        var ids=labels;ids["runID"]=context.runID.uuidString;ids["ownerID"]=bridge.owner.ownerID.uuidString
        return remember(.init(layer:layer,guardID:guardID,numbers:numbers,labels:ids))
    }
    private func currentV3Rejection(at host:Double,layer:String)->A2GroupFreshRejection? {
        guard modeOwnerCurrent(at:host) else{return rejected("modeOwnerStageNotCurrent",layer:layer,labels:["phase":phase.rawValue])}
        let numbers=["checkedHost":host,"originalRequestHost":context.originalRequestHost,"physicalDeadlineHost":bridge.owner.physicalDeadlineHost]
        guard context.valid else{return rejected("contextInvalid",layer:layer,numbers:numbers)}
        guard host.isFinite else{return rejected("hostNotFinite",layer:layer)}
        guard host>=context.originalRequestHost else{return rejected("beforeOriginalRequest",layer:layer,numbers:numbers)}
        guard host<context.originalRequestHost+15 else{return rejected("originalRequestDeadline",layer:layer,numbers:numbers)}
        guard host<bridge.owner.physicalDeadlineHost else{return rejected("physicalDeadline",layer:layer,numbers:numbers)}
        guard !bridge.owner.hasUnknown else{return rejected("ownerUnknown",layer:layer,numbers:numbers)}
        guard !bridge.supplemental.hasUnknown else{return rejected("supplementalUnknown",layer:layer,numbers:numbers)}
        guard bridge.current() else{return rejected("bridgeNotCurrent",layer:layer,numbers:numbers)}
        guard safety.requestIsCurrent(context,at:host) else{return rejected("requestNotCurrent",layer:layer,numbers:numbers)}
        for (role,lane) in bridge.lanes.enumerated() {
            let n=["checkedHost":host,"role":Double(role)]
            guard lane.role==role else{return rejected("laneRoleMismatch",layer:layer,numbers:n)}
            guard lane.deviceID==bridge.owner.bindings[role].deviceID else{return rejected("laneDeviceMismatch",layer:layer,numbers:n)}
            guard lane.generation==bridge.owner.bindings[role].generation else{return rejected("laneGenerationMismatch",layer:layer,numbers:n)}
            guard lane.physicalLinkCurrent else{return rejected("physicalLinkNotCurrent",layer:layer,numbers:n)}
            guard let snapshot=lane.clockSnapshot() else{return rejected("clockSnapshotUnavailable",layer:layer,numbers:n)}
            guard snapshot.clockEpoch==bridge.owner.clockEpochs[role] else{return rejected("clockEpochMismatch",layer:layer,numbers:n)}
            guard snapshot.clockProofEligible else{return rejected("clockProofIneligible",layer:layer,numbers:n)}
            guard snapshot.generationWriteRequests==snapshot.generationWriteReturns else{return rejected("clockWriteOutstanding",layer:layer,numbers:n)}
        }
        return nil
    }
    private func knownZeroV3Rejection(layer:String)->A2GroupFreshRejection? {
        guard phase == .settingsAcknowledged else{return rejected("phaseNotSettingsAcknowledged",layer:layer,labels:["phase":phase.rawValue])}
        guard plan==nil else{return rejected("planAlreadyPresent",layer:layer)}
        guard dispatchCapacityEnvelope==nil else{return rejected("dispatchEnvelopeAlreadyPresent",layer:layer)}
        guard requestedRoles.isEmpty else{return rejected("takeAlreadyRequested",layer:layer)}
        guard returnedRoles.isEmpty else{return rejected("takeAlreadyReturned",layer:layer)}
        guard ownerClaimedRoles.isEmpty else{return rejected("takeAlreadyClaimed",layer:layer)}
        guard !actualCameraAPIEntered else{return rejected("cameraAlreadyEntered",layer:layer)}
        guard issuedCameraPermit==nil else{return rejected("cameraPermitAlreadyPresent",layer:layer)}
        guard bridge.owner.intent==nil else{return rejected("ownerIntentAlreadyPresent",layer:layer)}
        guard bridge.owner.plan==nil else{return rejected("ownerPlanAlreadyPresent",layer:layer)}
        guard bridge.owner.pendingCount==0 else{return rejected("ownerPendingWork",layer:layer)}
        guard bridge.owner.phase == .idle else{return rejected("ownerNotIdle",layer:layer)}
        guard !bridge.owner.hasUnknown else{return rejected("ownerUnknown",layer:layer)}
        guard !bridge.supplemental.hasUnknown else{return rejected("supplementalUnknown",layer:layer)}
        guard !cancellationRequested else{return rejected("cancellationRequested",layer:layer)}
        return nil
    }
    private func settingsV3Rejection(layer:String)->A2GroupFreshRejection? {
        let host=bridge.now()
        guard phase == .settingsAcknowledged else{return rejected("settingsPhase",layer:layer,labels:["phase":phase.rawValue])}
        guard settings.count==bridge.selection.expectedCount else{return rejected("settingsCount",layer:layer,numbers:["count":Double(settings.count)])}
        for item in settings where !item.ready(at:host) {
            let evidence=item.snapshot(at:host)
            return rejected("settingsRoleNotReady",layer:layer,numbers:["checkedHost":host,"role":Double(item.role),"deadlineHost":item.deadlineHost],
                labels:["settingsPhase":evidence.phase,"settingsFailure":evidence.failure?.rawValue ?? "none"])
        }
        return nil
    }
    private func fail(_ reason:String,uncertain:Bool=false) {
        if failure==nil {failure=reason}
        phase=uncertain ? .quarantined:.failed
        if uncertain {bridge.supplemental.uncertain();bridge.uncertain()}
    }
    private func append(_ receipt:A2GroupCaptureWriteReceipt) {
        if receipts.count<64 {receipts.append(receipt)}else{receiptDrops+=1}
    }
    var clockCausalPhaseObserver:((A2ClockCausalPhase)->Void)?
    private(set) var clockCausalStages:[A2ClockCausalPhotoRecorder.Stage]=[]
    private func observeClockCausalStage(_ name:String,host:Double,phase:A2ClockCausalPhase){
        guard A2ClockCausalConfiguration.enabled,captureMode == .warmSavedCaptureV1 else{return}
        if clockCausalStages.count<16,!clockCausalStages.contains(where:{$0.name==name}) {
            clockCausalStages.append(.init(name:name,host:host,meaning:"existing transport decision host"))
        }
        clockCausalPhaseObserver?(phase)
    }
    // R23v2: the one power level of this logical Take, frozen at prepareSettings.
    private(set) var settingsPower:A2GroupPowerLevel = .default
    // R25: research fire delay of this logical Take, frozen with the power (0 = R24 bytes).
    private(set) var fireDelayMs:UInt32=0
    // R30: per-role wire delay of this Take (fireDelayMs − that unit's lateness), frozen with the power.
    // nil from the caller ⇒ every role gets fireDelayMs (R29 bytes).
    private(set) var roleFireDelayMs:[UInt32]=[]
    func roleFireDelay(_ role:Int)->UInt32 {roleFireDelayMs.indices.contains(role) ? roleFireDelayMs[role]:fireDelayMs}
    func prepareSettings(power:A2GroupPowerLevel,fireDelayMs delay:UInt32=0,roleFireDelayMs roles:[UInt32]?=nil)->Bool {
        guard !warmPhotoSealed,phase == .idle else{return false}
        let host=bridge.now()
        guard current(at:host),bridge.owner.phase == .idle,bridge.owner.intent==nil else {fail("settingsEntryNotCurrent");return false}
        guard A2GroupR25FireDelay.valid(delay) else {fail("fireDelayInvalid");return false}
        let perRole=roles ?? Array(repeating:delay,count:bridge.selection.peers.count)
        guard perRole.count==bridge.selection.peers.count,
              perRole.allSatisfy({A2GroupR25FireDelay.valid($0) && $0<=delay}) else {fail("roleFireDelayInvalid");return false}
        settingsPower=power;fireDelayMs=delay;roleFireDelayMs=perRole
        for peer in bridge.selection.peers {
            guard let item=A2GroupSettingsPreparation(role:peer.role,deviceID:peer.deviceID,generation:bridge.owner.bindings[peer.role].generation,
                  clockEpoch:bridge.owner.clockEpochs[peer.role],runID:context.runID,candidate:context.candidate,at:host,power:power) else {
                fail("settingsContext");return false
            }
            settings.append(item)
        }
        observeClockCausalStage("settingsInitialized",host:host,phase:.settingsOutstanding)
        if captureMode == .warmSavedCaptureV1 {
            guard let ledger=bridge.settingsStream else{fail("settingsAccountingMissing");return false}
            for lane in bridge.lanes {
                guard let counts=lane.fec8Counts,ledger.establish(role:lane.role,counts:counts) else{fail("settingsStreamIntegrity");return false}
            }
        }
        for lane in bridge.lanes {
            let installed:Bool
            if captureMode.retainsPhysicalSession {
                installed=lane.installCaptureObserver(ownerID:bridge.owner.ownerID,observerID:captureObserverID,
                    notification:{[weak self] in self?.notification($0)},capacity:{[weak self] in self?.processSettings()})
            } else {
                installed=lane.installCaptureObserver(ownerID:bridge.owner.ownerID,
                    notification:{[weak self] in self?.notification($0)},capacity:{[weak self] in self?.processSettings()})
            }
            guard installed else {fail("captureObserverOverlap");detachObservers();return false}
            observerRoles.insert(lane.role)
        }
        phase = .settings;processSettings();return phase == .settings || phase == .settingsAcknowledged
    }
    // A finite poll/capacity callback, never an ACK timeout extension/retry.
    func processSettings() {
        guard !processing,phase == .settings else{return}
        processing=true;defer{processing=false}
        let host=bridge.now()
        guard current(at:host) else {fail("settingsLostCurrent");return}
        for role in bridge.selection.peers.indices {
            guard bridge.now()<settings[role].deadlineHost else {fail("settingsDeadline");return}
            guard let command=settings[role].nextCommand(at:bridge.now()) else {continue}
            let typed:A2GroupCaptureCommand=command == .manualMode ? .manualMode:.power(settings[role].power)
            guard bridge.supplemental.generate(role:role,owner:bridge.owner,limit:bridge.generationWriteLimit) else {fail("combinedGenerationBudget");return}
            let request=makeRequest(role:role,command:typed,expiry:settings[role].deadlineHost,plan:nil)
            let capability=A2GroupCaptureWriteCapability(request:request,claim:{[weak self] host in
                guard let self,self.phase == .settings,self.current(at:host),
                      self.settings[role].claim(command,at:host)==typed.payload else{return false}
                return true
            },completion:{[weak self] receipt in
                guard let self else{return};self.append(receipt)
                if receipt.frameworkCallEntered {self.bridge.supplemental.requested(role:role)}
                if receipt.result == .returned,let host=receipt.returnedHost,self.settings[role].returned(command,at:host) {
                    self.bridge.supplemental.returned(role:role)
                } else {self.settings[role].markUncertain();self.fail(receipt.reason,uncertain:receipt.requestedHost != nil || receipt.result == .unknown)}
            })
            let result=bridge.lanes[role].executeCaptureWrite(capability)
            guard result.result == .returned,phase == .settings else {if phase == .settings {fail(result.reason)};return}
        }
        let readyHost=bridge.now()
        if settings.allSatisfy({$0.ready(at:readyHost)}) {
            guard settingsStreamCurrent() else{fail("settingsStreamIntegrity");return}
            settingsCompletedHost=readyHost;phase = .settingsAcknowledged
            observeClockCausalStage("settingsReadyFirstObserved",host:readyHost,phase:.preview)
        }
    }
    private func notification(_ n:A2GroupCaptureNotification) {
        func trace(_ before:String?,_ after:String?,_ matched:Bool,_ reason:String) {
            guard n.characteristicUUID=="FEC8" else{return}
            guard settingsNotificationTrace.count<64 else {settingsNotificationDrops+=1;return}
            let bounded=A2GroupCaptureNotification(role:n.role,deviceID:n.deviceID,generation:n.generation,clockEpoch:n.clockEpoch,
                characteristicUUID:n.characteristicUUID,data:Data(n.data.prefix(64)),callbackHost:n.callbackHost,handledHost:n.handledHost)
            settingsNotificationTrace.append(.init(notification:bounded,originalByteCount:n.data.count,payloadTruncated:n.data.count>64,
                phaseBefore:before,phaseAfter:after,matched:matched,reason:reason,
                sequence:settingsNotificationTrace.count+settingsNotificationDrops+1,
                observerID:captureMode.retainsPhysicalSession ? captureObserverID:nil,runID:context.runID,
                preparationEvidenceID:settings.indices.contains(n.role) ? settings[n.role].evidenceID:nil,
                candidateWriteRequestID:receipts.last(where:{$0.request.role==n.role && $0.request.command.isSettings && $0.result == .returned})?.request.id))
        }
        guard !warmPhotoSealed else {trace(nil,nil,false,"retiredLogicalPhoto");return}
        guard bridge.selection.peers.indices.contains(n.role) else {trace(nil,nil,false,"foreignRole");return}
        let preparationPhase=settings.indices.contains(n.role) ? settings[n.role].diagnosticPhase:nil
        guard let s=bridge.lanes[n.role].clockSnapshot() else {trace(preparationPhase,preparationPhase,false,"clockSnapshotUnavailable");return}
        guard n.deviceID==s.deviceID,n.generation==s.generation,n.clockEpoch==s.clockEpoch else {
            trace(preparationPhase,preparationPhase,false,"foreignDeviceGenerationOrEpoch");return
        }
        if n.characteristicUUID=="FEC8",phase == .settings {
            let accepted=settings[n.role].receive(n.data,characteristicUUID:n.characteristicUUID,deviceID:n.deviceID,generation:n.generation,
                clockEpoch:n.clockEpoch!,callbackHost:n.callbackHost,handledHost:n.handledHost)
            if accepted,captureMode == .warmSavedCaptureV1 {
                let command:A2GroupSettingsPreparation.Command = preparationPhase=="awaitingMode" ? .manualMode:.powerOne128
                guard bridge.settingsStream?.accepted(role:n.role,command:command)==true else{fail("settingsStreamIntegrity");return}
            }
            trace(preparationPhase,settings[n.role].diagnosticPhase,accepted,accepted ? "acceptedOrderedStageACK":"preparationRejected")
            processSettings();return
        }
        if n.characteristicUUID=="FEC8" {trace(preparationPhase,preparationPhase,false,"outsideSettingsPhase")}
        // FFE1 attribution is metadata only, never a success/readiness ACK.
        if n.characteristicUUID=="FFE1",let p=plan,
           let sent=receipts.first(where:{$0.request.role==n.role && !$0.request.command.isSettings && $0.result == .returned}),
           let requested=sent.requestedHost,n.callbackHost>=requested,n.handledHost>=n.callbackHost,
           let parsed=A2FFE1Observation.parse(n.data),parsed.secondBCDValue==(UInt64(p.peers[n.role].targetTag)+UInt64(roleFireDelay(n.role)))*1000 {
            if takeObservations.count<bridge.selection.expectedCount &&
               !takeObservations.contains(where:{$0.notification.role==n.role}) {
                takeObservations.append(.init(notification:n,planID:p.planID,runID:p.runID,
                    firstBCDValue:parsed.firstBCDValue,secondBCDValue:parsed.secondBCDValue))
            }else{unassignedTakeNotifications+=1}
        }else if n.characteristicUUID=="FFE1" {unassignedTakeNotifications+=1}
    }
    private func peers(at host:Double)->[A2GroupTargetPlanner.Peer]? {
        var result:[A2GroupTargetPlanner.Peer]=[]
        for lane in bridge.lanes {
            guard let s=lane.clockSnapshot(),s.clockProofEligible,s.clockEpoch==bridge.owner.clockEpochs[lane.role],
                  s.generation==lane.generation,lane.physicalLinkCurrent else{return nil}
            result.append(.init(role:lane.role,deviceID:lane.deviceID,expectedGeneration:lane.generation,clock:s.clock,deadlineHost:s.deadlineHost))
        }
        return result
    }
    private func fresh(at host:Double,readback:A2GroupFinalCameraReadback)->A2GroupFreshFacts? {
        guard current(at:host),readback.context==context,safety.confirms(readback,at:host),
              host>=readback.host,host-readback.host<0.040,
              plan.map({boundOpportunityCurrent($0,readback:readback,at:host)}) ?? true,
              let f=safety.freshFacts(context,ownerID:bridge.owner.ownerID,at:host),
              f.ownerID==bridge.owner.ownerID,f.selectionID==context.selectionID,f.runID==context.runID,
              f.cameraEpoch==context.cameraEpoch,f.photoID==context.photoID,f.preparationEpoch==context.preparationEpoch,
              f.checkedHost==host,f.peerBindings==bridge.owner.bindings,f.clockEpochs==bridge.owner.clockEpochs,
              f.readyRoles==bridge.selection.roleSet else{return nil}
        return f
    }
    func performFinalObservation(readback:A2GroupFinalCameraReadback,opportunity:A2GroupBoundaryOpportunity)->A2GroupFinalObservation? {
        let layer="transport.finalObservation"
        guard !warmPhotoSealed else {rejected("logicalPhotoAlreadyRetired",layer:layer);return nil}
        guard !finalObservationAttempted else {rejected("attemptAlreadyConsumed",layer:layer);return nil}
        finalObservationAttempted=true
        let host=bridge.now()
        func stop(_ id:String)->A2GroupFinalObservation? {rejected(id,layer:layer,numbers:["requestedHost":host]);fail("finalObservationUnavailable");return nil}
        if knownZeroV3Rejection(layer:layer) != nil {fail("finalObservationUnavailable");return nil}
        if settingsV3Rejection(layer:layer) != nil {fail("finalObservationUnavailable");return nil}
        if currentV3Rejection(at:host,layer:layer) != nil {fail("finalObservationUnavailable");return nil}
        guard readback.context==context else{return stop("readbackContextMismatch")}
        guard readback.settingsEvidenceIDs==settingsEvidenceIDs else{return stop("settingsEvidenceOrderMismatch")}
        guard let completed=settingsCompletedHost else{return stop("settingsCompletionMissing")}
        guard readback.host>=completed else{return stop("readbackBeforeSettingsCompletion")}
        guard opportunity.readbackHost==readback.host else{return stop("anchorHostMismatch")}
        guard opportunity.readbackSnapshotID==readback.snapshotID else{return stop("anchorSnapshotMismatch")}
        // OBS-A is issued and consumed by begin below. This preflight checks
        // identity only, so it cannot reread newer frames at this older host.
        guard safety.boundaryOpportunityIdentityMatches(opportunity,readback:readback,at:host) else{return stop("boundaryIdentityMismatch")}
        guard let attempt=safety.beginFinalObservation(readback:readback,opportunity:opportunity,ownerID:bridge.owner.ownerID,at:host) else {
            if let error=safety.firstFailure {remember(error)};return stop("portBeginRejected")
        }
        guard let value=safety.performFinalObservation(attemptID:attempt) else {
            if let error=safety.firstFailure {remember(error)};return stop("portPerformRejected")
        }
        let completedHost=bridge.now()
        if knownZeroV3Rejection(layer:layer) != nil {fail("finalObservationProvenance");return nil}
        if currentV3Rejection(at:completedHost,layer:layer) != nil {fail("finalObservationProvenance");return nil}
        guard value.proof.attemptID==attempt else{return stop("returnedAttemptMismatch")}
        guard finalProofMatchesContext(value.proof,readback:readback) else{return stop("returnedContextOrSettingsMismatch")}
        guard value.proof.matches(opportunity:opportunity) else{return stop("returnedOpportunityMismatch")}
        // Paired with the completed OBS-B checkpoint inside the port.
        guard safety.finalObservationIdentityMatches(value,readback:readback,opportunity:opportunity,ownerID:bridge.owner.ownerID,at:completedHost) else{return stop("returnedCanonicalIdentityMismatch")}
        finalObservation=value;boundaryOpportunityForFinalObservation=opportunity;return value
    }
    private func finalProofMatchesContext(_ proof:A2GroupFinalObservationProof,readback:A2GroupFinalCameraReadback)->Bool {
        proof.valid && proof.selectionID==context.selectionID && proof.ownerID==bridge.owner.ownerID &&
            proof.runID==context.runID && proof.cameraEpoch==context.cameraEpoch && proof.photoID==context.photoID &&
            proof.preparationEpoch==context.preparationEpoch && proof.candidate==context.candidate &&
            proof.originalRequestHost==context.originalRequestHost && proof.r0SnapshotID==readback.snapshotID &&
            proof.settingsEvidenceIDs==readback.settingsEvidenceIDs && proof.settingsEvidenceIDs==settingsEvidenceIDs
    }
    private func freshV3(requestedHost:Double,readback:A2GroupFinalCameraReadback,
                         observation:A2GroupFinalObservation,stage:FreshStage,role:Int?=nil,precommit:Bool)->A2GroupFreshFacts? {
        lastFreshRequestedHost=requestedHost;lastFreshDecisionHost=nil;lastFreshStage=stage;lastFreshRole=role;lastFreshFailure=nil
        let layer="transport.freshV3."+stage.rawValue
        func stop(_ id:String)->A2GroupFreshFacts? {
            lastFreshFailure=id;rejected(id,layer:layer,numbers:["requestedHost":requestedHost,"decisionHost":lastFreshDecisionHost ?? requestedHost]);return nil
        }
        guard !warmPhotoSealed else{return stop("logicalPhotoAlreadyRetired")}
        guard finalObservation === observation else{return stop("observationObjectMismatch")}
        guard readback.context==context else{return stop("readbackContextMismatch")}
        guard finalProofMatchesContext(observation.proof,readback:readback) else{return stop("proofContextMismatch")}
        guard let opportunity=plan?.boundaryOpportunity ?? boundaryOpportunityForFinalObservation else{return stop("opportunityMissing")}
        guard observation.proof.matches(opportunity:opportunity) else{return stop("proofOpportunityMismatch")}
        guard let previewStage=A2GroupPreviewStage(rawValue:stage.rawValue) else{return stop("previewStageUnsupported")}
        let live:A2GroupFreshObservationV3
        switch safety.freshFactsV3(context,ownerID:bridge.owner.ownerID,requestedHost:requestedHost,stage:previewStage) {
        case .failure(let error):remember(error);lastFreshFailure=error.guardID;return nil
        case .success(let value):live=value
        }
        let f=live.facts
        let host=f.checkedHost;lastFreshDecisionHost=host
        guard host.isFinite,live.cameraReturnedHost.isFinite,live.previewRequestedHost.isFinite,
              requestedHost<=live.cameraReturnedHost,live.cameraReturnedHost<=live.previewRequestedHost,
              live.preview.requestedHost==live.previewRequestedHost,live.previewRequestedHost<=live.preview.sampledHost,
              live.preview.sampledHost<=host,f.observationStartHost==requestedHost,
              host>=observation.proof.completedHost else{return stop("observationHostOrdering")}
        guard let issuer=safety.previewIssuerIdentity() else{return stop("previewIssuerUnsupported")}
        let binding=A2GroupPreviewBinding(issuerPortID:issuer,context:context,ownerID:bridge.owner.ownerID,
            r0SnapshotID:readback.snapshotID,attemptID:observation.proof.attemptID,stage:previewStage)
        guard opportunity.matches(snapshot:live.frozen) else{return stop("previewFrozenLineageMismatch")}
        guard !consumedPreviewObservationIDs.contains(live.preview.observationID) else{return stop("previewObservationReplayed")}
        switch live.preview.consume(expected:binding,at:host,frozen:live.frozen) {
        case .failure(let error):remember(.preview(error,layer:layer));lastFreshFailure=error.guardID.rawValue;return nil
        case .success:consumedPreviewObservationIDs.insert(live.preview.observationID)
        }
        guard !cancellationRequested else{return stop("cancellationRequested")}
        if let error=currentV3Rejection(at:host,layer:layer) {lastFreshFailure=error.guardID;return nil}
        guard peers(at:host) != nil else{return stop("peerPredictionUnavailable")}
        guard f.ownerID==bridge.owner.ownerID else{return stop("factsOwnerMismatch")}
        guard f.selectionID==context.selectionID else{return stop("factsSelectionMismatch")}
        guard f.runID==context.runID else{return stop("factsRunMismatch")}
        guard f.cameraEpoch==context.cameraEpoch else{return stop("factsCameraEpochMismatch")}
        guard f.photoID==context.photoID else{return stop("factsPhotoMismatch")}
        guard f.preparationEpoch==context.preparationEpoch else{return stop("factsPreparationEpochMismatch")}
        guard f.peerBindings==bridge.owner.bindings else{return stop("factsPeerBindingsMismatch")}
        guard f.clockEpochs==bridge.owner.clockEpochs else{return stop("factsClockEpochsMismatch")}
        guard f.readyRoles==bridge.selection.roleSet else{return stop("factsReadyRolesMismatch")}
        guard f.cameraReady else{return stop("cameraNotReady")}
        guard f.previewReady else{return stop("previewNotReady")}
        guard f.settingsReadbackVerified else{return stop("settingsNotVerified")}
        guard f.restorationClear else{return stop("restorationNotClear")}
        guard f.registryClear else{return stop("registryNotClear")}
        guard safety.finalObservationIdentityMatches(observation,readback:readback,opportunity:opportunity,ownerID:bridge.owner.ownerID,at:host) else{return stop("canonicalObservationIdentityMismatch")}
        if precommit {
            guard host>=observation.proof.sampledHost,host<observation.proof.sampledHost+0.040 else {
                return stop("finalReadbackAge")
            }
        }
        return f
    }
    private var boundaryOpportunityForFinalObservation:A2GroupBoundaryOpportunity?
    private func selectedOpportunityCurrent(_ selected:A2GroupTargetPlanner.Plan,readback:A2GroupFinalCameraReadback,
                                             framePeriod:Double,at host:Double,observation:A2GroupFinalObservation?=nil)->Bool {
        switch selected.geometryVersion {
        case nil:
            return selected.readbackHost==nil && selected.readbackSnapshotID==nil && selected.opportunityID==nil &&
                selected.cycleIndex==nil && selected.boundaryOpportunity==nil
        case .boundaryAnchoredV2:
            guard let opportunity=selected.boundaryOpportunity,opportunity.valid,
                  selected.readbackHost==readback.host,selected.readbackSnapshotID==readback.snapshotID,
                  selected.opportunityID==opportunity.opportunityID,selected.cycleIndex==opportunity.cycleIndex,
                  selected.boundaryHost==opportunity.boundaryHost,framePeriod==opportunity.period,
                  opportunity.readbackHost==readback.host,opportunity.readbackSnapshotID==readback.snapshotID,
                  opportunity.admitsPlanning(at:selected.queryHost) else{return false}
            return safety.confirmsBoundaryOpportunity(opportunity,readback:readback,at:host)
        case .boundaryAnchoredFreshReadbackV3:
            guard let observation,finalObservation === observation,let opportunity=selected.boundaryOpportunity,
                  selected.finalObservationProof==observation.proof,
                  selected.finalReadbackHost==observation.proof.sampledHost,selected.finalReadbackSnapshotID==observation.proof.snapshotID,
                  finalProofMatchesContext(observation.proof,readback:readback),
                  observation.proof.admitsPlanning(at:selected.queryHost,opportunity:opportunity),
                  selected.readbackHost==readback.host,selected.readbackSnapshotID==readback.snapshotID,
                  selected.opportunityID==opportunity.opportunityID,selected.cycleIndex==opportunity.cycleIndex,
                  selected.boundaryHost==opportunity.boundaryHost,framePeriod==opportunity.period else{return false}
            return safety.finalObservationIdentityMatches(observation,readback:readback,opportunity:opportunity,ownerID:bridge.owner.ownerID,at:host)
        }
    }
    private func boundOpportunityCurrent(_ bound:A2GroupExecutionPlan,readback:A2GroupFinalCameraReadback,at host:Double)->Bool {
        switch bound.geometryVersion {
        case nil:
            return bound.readbackSnapshotID==nil && bound.opportunityID==nil && bound.cycleIndex==nil && bound.boundaryOpportunity==nil
        case .boundaryAnchoredV2:
            guard bound.geometryValid,let opportunity=bound.boundaryOpportunity,
                  bound.readbackHost==readback.host,bound.readbackSnapshotID==readback.snapshotID else{return false}
            return safety.confirmsBoundaryOpportunity(opportunity,readback:readback,at:host)
        case .boundaryAnchoredFreshReadbackV3:
            guard bound.geometryValid,let observation=finalObservation,let opportunity=bound.boundaryOpportunity,
                  bound.finalObservationProof==observation.proof,observation.isBound(to:bound,ownerID:bridge.owner.ownerID),
                  bound.readbackHost==readback.host,bound.readbackSnapshotID==readback.snapshotID else{return false}
            return safety.finalObservationIdentityMatches(observation,readback:readback,opportunity:opportunity,ownerID:bridge.owner.ownerID,at:host)
        }
    }
    private func capacity(_ selected:A2GroupTargetPlanner.Plan,at host:Double,readback:A2GroupFinalCameraReadback,input:A2GroupCaptureCapacityInput)->Bool {
        guard let peers=peers(at:host) else{return false}
        let value=A2GroupTargetPlanner.capacityAdmission(selected,selectionID:context.selectionID,expectedCount:bridge.selection.expectedCount,
            peers:peers,now:host,readback:.init(snapshotID:readback.snapshotID,selectionID:context.selectionID,host:readback.host),
            measurements:input.measurements,bounds:input.bounds,policy:input.policy)
        lastCapacity=value
        guard value.status == .acceptedHostEnvelope,dispatchCapacityEnvelope == nil,returnedDispatchTimings.isEmpty,
              let frozen=A2GroupTargetPlanner.freezeSerialDispatchEnvelope(selected,at:host,
                readback:.init(snapshotID:readback.snapshotID,selectionID:context.selectionID,host:readback.host),
                measurements:input.measurements,bounds:input.bounds,policy:input.policy,admitted:value) else{return false}
        dispatchCapacityEnvelope=frozen;return true
    }
    private func remainingCapacity(_ selected:A2GroupTargetPlanner.Plan,role:Int,at host:Double,
        readback:A2GroupFinalCameraReadback,input:A2GroupCaptureCapacityInput)->Bool {
        let previous=Set(0..<role)
        guard requestedRoles==previous,returnedRoles==previous,ownerClaimedRoles==previous,
              let frozen=dispatchCapacityEnvelope,let peers=peers(at:host) else{return false}
        let value=A2GroupTargetPlanner.remainingCapacityAdmission(selected,selectionID:context.selectionID,
            expectedCount:bridge.selection.expectedCount,peers:peers,now:host,
            readback:.init(snapshotID:readback.snapshotID,selectionID:context.selectionID,host:readback.host),
            measurements:input.measurements,bounds:input.bounds,policy:input.policy,
            envelope:frozen,nextRole:role,completed:returnedDispatchTimings)
        lastCapacity=value;return value.status == .acceptedHostEnvelope
    }
    func dispatch(_ selected:A2GroupTargetPlanner.Plan,readback:A2GroupFinalCameraReadback,finalObservation observation:A2GroupFinalObservation?=nil,framePeriod:Double,
                  capacity input:A2GroupCaptureCapacityInput)->A2GroupCameraAPIPermit? {
        guard captureMode.permitsCapture,!warmPhotoSealed else {
            rejected("warmFiringDisabledPendingSettingsEvidence",layer:"warmKeeper");fail("warmFiringDisabledPendingSettingsEvidence");return nil
        }
        if selected.geometryVersion == .boundaryAnchoredFreshReadbackV3 {
            guard let observation else{rejected("finalObservationAuthorityMissing",layer:"dispatchV3");fail("finalObservationAuthorityMissing");return nil}
            return dispatchV3(selected,readback:readback,observation:observation,framePeriod:framePeriod,input:input)
        }
        guard observation==nil else{fail("foreignFinalObservationVersion");return nil}
        guard phase == .settingsAcknowledged,settingsReady,settingsStreamCurrent() else{return nil}
        let host=bridge.now()
        guard readback.context==context,readback.settingsEvidenceIDs==settingsEvidenceIDs,
              let completed=settingsCompletedHost,readback.host>=completed,readback.host<=host,
              selected.selectionID==context.selectionID,selected.expectedCount==bridge.selection.expectedCount,
              selectedOpportunityCurrent(selected,readback:readback,framePeriod:framePeriod,at:host),
              framePeriod.isFinite,framePeriod>0,current(at:host),bridge.refreshClockProofs() else {
            fail("finalCameraPlanCapacityAdmission");return nil
        }
        let admittedHost=bridge.now()
        guard selectedOpportunityCurrent(selected,readback:readback,framePeriod:framePeriod,at:admittedHost),
              let facts=fresh(at:admittedHost,readback:readback),capacity(selected,at:admittedHost,readback:readback,input:input) else {
            fail("finalCameraPlanCapacityAdmission");return nil
        }
        guard let wireTags=fireWireTags(selected) else {fail("fireDelayWireTag");return nil}
        do {
            _=try bridge.owner.begin(runID:context.runID,photoID:context.photoID,cameraEpoch:context.cameraEpoch,
                originalRequestHost:context.originalRequestHost,at:admittedHost)
            let p=A2GroupExecutionPlan(planID:UUID(),selectionID:context.selectionID,ownerID:bridge.owner.ownerID,
                runID:context.runID,cameraEpoch:context.cameraEpoch,photoID:context.photoID,preparationEpoch:context.preparationEpoch,
                candidate:context.candidate,originHost:selected.queryHost,readbackHost:readback.host,boundaryHost:selected.boundaryHost,
                targetHost:selected.targetHost,framePeriod:framePeriod,peers:selected.peers.map {
                    .init(role:$0.role,deviceID:$0.deviceID,generation:$0.generation,clockEpoch:bridge.owner.clockEpochs[$0.role],targetTag:$0.tag)
                },geometryVersion:selected.geometryVersion,readbackSnapshotID:selected.readbackSnapshotID,
                opportunityID:selected.opportunityID,cycleIndex:selected.cycleIndex,boundaryOpportunity:selected.boundaryOpportunity)
            try bridge.owner.bind(p,at:admittedHost,facts:facts);plan=p;lastReadback=readback;phase = .dispatching
        }catch {fail("immutablePlanOwnerBinding");return nil}
        for role in bridge.selection.peers.indices {
            let generated=bridge.now()
            guard phase == .dispatching,settings[role].ready(at:generated),
                  let facts=fresh(at:generated,readback:readback),remainingCapacity(selected,role:role,at:generated,readback:readback,input:input),
                  bridge.supplemental.canGenerate(role:role,owner:bridge.owner,limit:bridge.generationWriteLimit) else {
                fail("perRoleFreshAdmission");return nil
            }
            let ticket:A2GroupWriteTicket
            do {ticket=try bridge.owner.authorize(.take,role:role,at:generated,facts:facts)}
            catch {fail("takeTicketRejected");return nil}
            let request=makeRequest(role:role,command:.take(wireTags[role]),expiry:ticket.expiryHost,plan:plan)
            let cap=A2GroupCaptureWriteCapability(request:request,claim:{[weak self] at in
                guard let self,self.phase == .dispatching,self.plan?.planID==request.planID,
                      let f=self.fresh(at:at,readback:readback),self.remainingCapacity(selected,role:role,at:at,readback:readback,input:input) else{return false}
                do {try self.bridge.owner.recordRequested(ticket,at:at,facts:f);self.ownerClaimedRoles.insert(role);return true}
                catch{return false}
            },completion:{[weak self] receipt in
                guard let self else{return};self.append(receipt)
                if receipt.frameworkCallEntered {self.requestedRoles.insert(role)}
                if receipt.result == .returned,let at=receipt.returnedHost {
                    do {
                        try self.bridge.owner.recordReturned(ticket,at:at);self.returnedRoles.insert(role)
                        guard let requested=receipt.requestedHost,let frozen=self.dispatchCapacityEnvelope else {
                            self.fail("takeReturnTimingMissing");return
                        }
                        let timing=A2GroupTargetPlanner.ReturnedSend(role:role,deviceID:request.deviceID,
                            generation:request.generation,requestedHost:requested,returnedHost:at)
                        self.returnedDispatchTimings.append(timing)
                        guard A2GroupTargetPlanner.returnedSendFits(timing,in:frozen) else {
                            self.fail("takeReturnExceedsFrozenEnvelope");return
                        }
                    }
                    catch {try? self.bridge.owner.markUncertain(ticket);self.fail("takeReturnJoin",uncertain:true)}
                }else if receipt.requestedHost != nil || receipt.result == .unknown {
                    try? self.bridge.owner.markUncertain(ticket);self.fail(receipt.reason,uncertain:true)
                }else {try? self.bridge.owner.abandonUnrequested(ticket);self.fail(receipt.reason)}
            })
            let receipt=bridge.lanes[role].executeCaptureWrite(cap)
            guard receipt.result == .returned,phase == .dispatching else{return nil}
        }
        guard requestedRoles==bridge.selection.roleSet,returnedRoles==bridge.selection.roleSet,bridge.owner.allRequestsReturned else {
            fail("incompleteGroup");return nil
        }
        phase = .allRequestsReturned
        if captureMode == .cold {
            guard bridge.lanes.allSatisfy({$0.suspendClockRepliesAfterCapture()}) else {fail("postSendClockDrainRejected");return nil}
        }
        let end=bridge.now()
        postSendSafetyStartedHost=end;postSendLastReturnHost=returnedDispatchTimings.last?.returnedHost
        let postSendFacts=fresh(at:end,readback:readback)
        postSendSafetyCompletedHost=bridge.now()
        guard let f=postSendFacts else {fail("postSendLiveSafety");return nil}
        do {
            let api=try bridge.owner.issueAPI(at:end,facts:f)
            if captureMode.retainsPhysicalSession {
                let continuation=try bridge.owner.issuePhotoClockContinuation(for:api,at:end)
                guard photoClockContinuationSink?(self,continuation)==true else {fail("photoClockContinuationRegistration");return nil}
            }
            let wrapper=A2GroupCameraAPIPermit(core:api,context:context)
            issuedCameraPermit=wrapper;phase = .apiCapabilityIssued;return wrapper
        }
        catch {fail("apiCapabilityRejected");return nil}
    }
    private func capacityV3(_ selected:A2GroupTargetPlanner.Plan,at host:Double,observation:A2GroupFinalObservation,
                            input:A2GroupCaptureCapacityInput)->Bool {
        guard let peers=peers(at:host),dispatchCapacityEnvelope==nil,returnedDispatchTimings.isEmpty else{return false}
        let readback=A2GroupTargetPlanner.CameraReadback(snapshotID:observation.proof.snapshotID,selectionID:context.selectionID,host:observation.proof.sampledHost)
        let value=A2GroupTargetPlanner.capacityAdmission(selected,selectionID:context.selectionID,expectedCount:bridge.selection.expectedCount,
            peers:peers,now:host,readback:readback,measurements:input.measurements,bounds:input.bounds,policy:input.policy)
        lastCapacity=value
        guard value.status == .acceptedHostEnvelope,let frozen=A2GroupTargetPlanner.freezeSerialDispatchEnvelope(selected,at:host,
            readback:readback,measurements:input.measurements,bounds:input.bounds,policy:input.policy,admitted:value) else{return false}
        dispatchCapacityEnvelope=frozen;return true
    }
    private func remainingCapacityV3(_ selected:A2GroupTargetPlanner.Plan,role:Int,at host:Double,
                                     observation:A2GroupFinalObservation,input:A2GroupCaptureCapacityInput)->Bool {
        let previous=Set(0..<role)
        guard requestedRoles==previous,returnedRoles==previous,ownerClaimedRoles==previous,
              let frozen=dispatchCapacityEnvelope,let peers=peers(at:host) else{return false}
        let value=A2GroupTargetPlanner.remainingCapacityAdmission(selected,selectionID:context.selectionID,
            expectedCount:bridge.selection.expectedCount,peers:peers,now:host,
            readback:.init(snapshotID:observation.proof.snapshotID,selectionID:context.selectionID,host:observation.proof.sampledHost),
            measurements:input.measurements,bounds:input.bounds,policy:input.policy,
            envelope:frozen,nextRole:role,completed:returnedDispatchTimings)
        lastCapacity=value;return value.status == .acceptedHostEnvelope
    }
    private func dispatchV3(_ selected:A2GroupTargetPlanner.Plan,readback:A2GroupFinalCameraReadback,
                             observation:A2GroupFinalObservation,framePeriod:Double,input:A2GroupCaptureCapacityInput)->A2GroupCameraAPIPermit? {
        let layer="dispatchV3"
        func stop(_ id:String,_ coarse:String="finalCameraPlanCapacityAdmission",host:Double?=nil,role:Int?=nil)->A2GroupCameraAPIPermit? {
            var numbers:[String:Double]=[:];numbers["checkedHost"]=host;numbers["role"]=role.map(Double.init)
            rejected(id,layer:layer,numbers:numbers);fail(coarse);return nil
        }
        guard phase == .settingsAcknowledged else{return stop("phaseNotSettingsAcknowledged")}
        guard settingsStreamCurrent() else{return stop("settingsStreamIntegrity")}
        if settingsV3Rejection(layer:layer) != nil {return stop("settingsNotReady")}
        guard finalObservation === observation else{return stop("foreignFinalObservation")}
        let requested=bridge.now()
        guard readback.context==context else{return stop("readbackContext",host:requested)}
        guard readback.settingsEvidenceIDs==settingsEvidenceIDs else{return stop("settingsEvidenceOrder",host:requested)}
        guard let completed=settingsCompletedHost else{return stop("settingsCompletionMissing",host:requested)}
        guard readback.host>=completed else{return stop("readbackBeforeSettings",host:requested)}
        guard readback.host<=requested else{return stop("readbackFromFuture",host:requested)}
        guard selected.selectionID==context.selectionID else{return stop("selectionMismatch",host:requested)}
        guard selected.expectedCount==bridge.selection.expectedCount else{return stop("expectedCountMismatch",host:requested)}
        guard selectedOpportunityCurrent(selected,readback:readback,framePeriod:framePeriod,at:requested,observation:observation) else{return stop("selectedOpportunityNotCurrent",host:requested)}
        guard framePeriod.isFinite,framePeriod>0 else{return stop("framePeriodInvalid",host:requested)}
        if currentV3Rejection(at:requested,layer:layer) != nil {return stop("currentRejected",host:requested)}
        guard bridge.refreshClockProofs() else{return stop("clockProofRefreshRejected",host:requested)}
        guard let facts=freshV3(requestedHost:bridge.now(),readback:readback,observation:observation,stage:.admission,precommit:true) else{return stop("freshAdmissionRejected",host:requested)}
        guard capacityV3(selected,at:facts.checkedHost,observation:observation,input:input) else{return stop("initialCapacityRejected",host:facts.checkedHost)}
        let admittedHost=facts.checkedHost
        guard selectedOpportunityCurrent(selected,readback:readback,framePeriod:framePeriod,at:admittedHost,observation:observation) else {
            fail("finalObservationBeforeBind");return nil
        }
        guard let wireTags=fireWireTags(selected) else {return stop("fireDelayWireTag",host:admittedHost)}
        do {
            _=try bridge.owner.begin(runID:context.runID,photoID:context.photoID,cameraEpoch:context.cameraEpoch,
                originalRequestHost:context.originalRequestHost,at:admittedHost)
            let p=A2GroupExecutionPlan(planID:UUID(),selectionID:context.selectionID,ownerID:bridge.owner.ownerID,
                runID:context.runID,cameraEpoch:context.cameraEpoch,photoID:context.photoID,preparationEpoch:context.preparationEpoch,
                candidate:context.candidate,originHost:selected.queryHost,readbackHost:readback.host,boundaryHost:selected.boundaryHost,
                targetHost:selected.targetHost,framePeriod:framePeriod,peers:selected.peers.map {
                    .init(role:$0.role,deviceID:$0.deviceID,generation:$0.generation,clockEpoch:bridge.owner.clockEpochs[$0.role],targetTag:$0.tag)
                },geometryVersion:selected.geometryVersion,readbackSnapshotID:selected.readbackSnapshotID,
                opportunityID:selected.opportunityID,cycleIndex:selected.cycleIndex,boundaryOpportunity:selected.boundaryOpportunity,
                finalReadbackSnapshotID:selected.finalReadbackSnapshotID,finalReadbackHost:selected.finalReadbackHost,
                finalObservationProof:selected.finalObservationProof)
            guard let opportunity=p.boundaryOpportunity,
                  safety.finalObservationIdentityMatches(observation,readback:readback,opportunity:opportunity,
                    ownerID:bridge.owner.ownerID,at:admittedHost) else {fail("finalObservationCanonicalBinding");return nil}
            let admission=A2GroupFinalObservationBindAdmission(observation:observation,ownerID:bridge.owner.ownerID,
                planID:p.planID,context:context)
            try bridge.owner.bind(p,at:admittedHost,facts:facts,finalObservation:observation,finalObservationAdmission:admission)
            plan=p;lastReadback=readback;phase = .dispatching
        } catch {fail("immutablePlanOwnerBinding");return nil}
        for role in bridge.selection.peers.indices {
            guard phase == .dispatching else{return stop("generationPhase","perRoleFreshAdmission",role:role)}
            guard let facts=freshV3(requestedHost:bridge.now(),readback:readback,observation:observation,
                    stage:.generation,role:role,precommit:true) else{return stop("generationFreshRejected","perRoleFreshAdmission",role:role)}
            guard settings[role].ready(at:facts.checkedHost) else{return stop("generationSettingsExpired","perRoleFreshAdmission",host:facts.checkedHost,role:role)}
            guard remainingCapacityV3(selected,role:role,at:facts.checkedHost,observation:observation,input:input) else{return stop("generationRemainingCapacityRejected","perRoleFreshAdmission",host:facts.checkedHost,role:role)}
            guard bridge.supplemental.canGenerate(role:role,owner:bridge.owner,limit:bridge.generationWriteLimit) else{return stop("generationSupplementalRejected","perRoleFreshAdmission",host:facts.checkedHost,role:role)}
            let ticket:A2GroupWriteTicket
            do {
                lastGeneratedDecisionHost=facts.checkedHost
                ticket=try bridge.owner.authorize(.take,role:role,at:facts.checkedHost,facts:facts)
            } catch {fail("takeTicketRejected");return nil}
            guard let frozen=dispatchCapacityEnvelope else {fail("immutableDispatchEnvelopeMissing");return nil}
            let request=makeRequest(role:role,command:.take(wireTags[role]),
                expiry:min(ticket.expiryHost,frozen.finishLimitHost),plan:plan)
            let cap=A2GroupCaptureWriteCapability(request:request,v3Claim:{[weak self] requested in
                guard let self else{return nil}
                @MainActor func rejectClaim(_ id:String,at host:Double)->A2GroupCaptureWriteCapability.AdmissionDecision? {
                    self.rejected(id,layer:"dispatchV3.claim",numbers:["checkedHost":host,"role":Double(role)]);return nil
                }
                guard self.phase == .dispatching else{return rejectClaim("claimPhase",at:requested)}
                guard self.plan?.planID==request.planID else{return rejectClaim("claimPlanMismatch",at:requested)}
                guard let fresh=self.freshV3(requestedHost:requested,readback:readback,observation:observation,
                        stage:.claim,role:role,precommit:true) else{return rejectClaim("claimFreshRejected",at:requested)}
                guard fresh.checkedHost<ticket.expiryHost else{return rejectClaim("claimTicketExpired",at:fresh.checkedHost)}
                guard fresh.checkedHost<request.expiryHost else{return rejectClaim("claimRequestExpired",at:fresh.checkedHost)}
                guard self.remainingCapacityV3(selected,role:role,at:fresh.checkedHost,observation:observation,input:input) else{return rejectClaim("claimRemainingCapacityRejected",at:fresh.checkedHost)}
                do {
                    try self.bridge.owner.recordRequested(ticket,at:fresh.checkedHost,facts:fresh)
                    self.ownerClaimedRoles.insert(role);self.lastClaimDecisionHost=fresh.checkedHost
                    return .init(host:fresh.checkedHost)
                } catch {return rejectClaim("claimOwnerRejected",at:fresh.checkedHost)}
            },completion:{[weak self] receipt in
                guard let self else{return};self.append(receipt)
                if receipt.frameworkCallEntered {self.requestedRoles.insert(role)}
                if receipt.result == .returned,let at=receipt.returnedHost {
                    do {
                        try self.bridge.owner.recordReturned(ticket,at:at);self.returnedRoles.insert(role)
                        guard let requested=receipt.requestedHost,let frozen=self.dispatchCapacityEnvelope else {
                            self.fail("takeReturnTimingMissing");return
                        }
                        let timing=A2GroupTargetPlanner.ReturnedSend(role:role,deviceID:request.deviceID,
                            generation:request.generation,requestedHost:requested,returnedHost:at)
                        self.returnedDispatchTimings.append(timing)
                        guard A2GroupTargetPlanner.returnedSendFits(timing,in:frozen) else {
                            self.fail("takeReturnExceedsFrozenEnvelope");return
                        }
                    } catch {try? self.bridge.owner.markUncertain(ticket);self.fail("takeReturnJoin",uncertain:true)}
                } else if receipt.requestedHost != nil || receipt.result == .unknown {
                    try? self.bridge.owner.markUncertain(ticket);self.fail(receipt.reason,uncertain:true)
                } else {try? self.bridge.owner.abandonUnrequested(ticket);self.fail(receipt.reason)}
            })
            let receipt=bridge.lanes[role].executeCaptureWrite(cap)
            guard receipt.result == .returned,phase == .dispatching else{return nil}
        }
        guard requestedRoles==bridge.selection.roleSet,returnedRoles==bridge.selection.roleSet,bridge.owner.allRequestsReturned else {
            fail("incompleteGroup");return nil
        }
        phase = .allRequestsReturned
        if captureMode == .cold {
            guard bridge.lanes.allSatisfy({$0.suspendClockRepliesAfterCapture()}) else {fail("postSendClockDrainRejected");return nil}
        }
        let end=bridge.now()
        postSendSafetyStartedHost=end;postSendLastReturnHost=returnedDispatchTimings.last?.returnedHost
        let postSendFacts=freshV3(requestedHost:end,readback:readback,observation:observation,stage:.postcommit,precommit:false)
        postSendSafetyCompletedHost=bridge.now()
        guard let final=postSendFacts else {fail("postSendLiveSafety");return nil}
        do {
            let api=try bridge.owner.issueAPI(at:final.checkedHost,facts:final)
            if captureMode.retainsPhysicalSession {
                let continuation=try bridge.owner.issuePhotoClockContinuation(for:api,at:final.checkedHost)
                guard photoClockContinuationSink?(self,continuation)==true else {fail("photoClockContinuationRegistration");return nil}
            }
            let wrapper=A2GroupCameraAPIPermit(core:api,context:context)
            issuedCameraPermit=wrapper;phase = .apiCapabilityIssued;return wrapper
        } catch {fail("apiCapabilityRejected");return nil}
    }
    // R25: this Take's wire tags = planned tags + the frozen research delay, by role.
    // R30: the delay is per role (roleFireDelayMs, all equal to fireDelayMs unless a unit lateness is set).
    // The plan, its proofs and every geometry check keep the planned tags.
    private func fireWireTags(_ selected:A2GroupTargetPlanner.Plan)->[UInt32]? {
        let tags=selected.peers.map{A2GroupR25FireDelay.wireTag($0.tag,delay:roleFireDelay($0.role))}
        guard tags.count==bridge.selection.peers.count,tags.allSatisfy({$0 != nil}) else{return nil}
        return tags.compactMap{$0}
    }
    private func makeRequest(role:Int,command:A2GroupCaptureCommand,expiry:Double,plan:A2GroupExecutionPlan?)->A2GroupCaptureWriteRequest {
        let boundedExpiry:Double
        if captureMode.retainsPhysicalSession,command.isSettings {
            boundedExpiry=min(expiry,bridge.owner.idleDeadlineHost ?? -Double.greatestFiniteMagnitude)
        }else{boundedExpiry=expiry}
        return .init(id:UUID(),ownerID:bridge.owner.ownerID,selectionID:context.selectionID,runID:context.runID,cameraEpoch:context.cameraEpoch,
            photoID:context.photoID,preparationEpoch:context.preparationEpoch,candidate:context.candidate,role:role,
            deviceID:bridge.owner.bindings[role].deviceID,generation:bridge.owner.bindings[role].generation,
            clockEpoch:bridge.owner.clockEpochs[role],command:command,generatedHost:bridge.now(),
            expiryHost:min(boundedExpiry,bridge.owner.physicalDeadlineHost,context.originalRequestHost+15),planID:plan?.planID,targetHost:plan?.targetHost,
            observerID:captureMode.retainsPhysicalSession ? captureObserverID:nil)
    }
    // Read-only bridge eligibility; not an API claim or a fake camera call.
    func cameraBridgePermitCurrent(_ permit:A2GroupCameraAPIPermit)->Bool {
        guard captureMode.permitsCapture,!warmPhotoSealed else{return false}
        if permit.plan.geometryVersion == .boundaryAnchoredFreshReadbackV3 {
            return cameraFactsV3(permit,stage:.apiEligibility) != nil
        }
        guard issuedCameraPermit === permit,!permit.revoked,phase == .apiCapabilityIssued,
              permit.context==context,bridge.owner.intent==permit.intent,bridge.owner.plan==permit.plan else{return false}
        let host=bridge.now()
        guard host<permit.plan.boundaryHost+min(0.050,permit.plan.framePeriod),
              lastReadback.map({boundOpportunityCurrent(permit.plan,readback:$0,at:host)}) ?? false,
              current(at:host),let f=safety.freshFacts(context,ownerID:bridge.owner.ownerID,at:host) else{return false}
        return f.ownerID==bridge.owner.ownerID && f.selectionID==context.selectionID && f.runID==context.runID &&
            f.cameraEpoch==context.cameraEpoch && f.photoID==context.photoID && f.preparationEpoch==context.preparationEpoch &&
            f.checkedHost==host && f.peerBindings==bridge.owner.bindings && f.clockEpochs==bridge.owner.clockEpochs &&
            f.readyRoles==bridge.selection.roleSet && f.cameraReady && f.previewReady && f.settingsReadbackVerified &&
            f.restorationClear && f.registryClear
    }
    // Root calls this on Main at the selected boundary. The nonescaping sink
    // must synchronously join the real camera-queue fence and actual API call;
    // no asynchronous launch or default-positive implementation is supplied.
    func invokeCamera(_ permit:A2GroupCameraAPIPermit,sink:()->Bool)->Bool {
        guard captureMode.permitsCapture,!warmPhotoSealed else {
            rejected("warmCameraAPIDisabledPendingSettingsEvidence",layer:"warmKeeper");return false
        }
        if permit.plan.geometryVersion == .boundaryAnchoredFreshReadbackV3 {
            guard let facts=cameraFactsV3(permit,stage:.apiClaim),facts.checkedHost>=permit.plan.boundaryHost else{return false}
            do {try bridge.owner.claimAPI(permit.core,at:facts.checkedHost,facts:facts)}catch {fail("realCameraAPIClaimRejected");return false}
            let entered=sink()
            actualCameraAPIEntered=entered;actualCameraAPIReturned=entered
            guard entered else {try? bridge.owner.markAPIUncertain(permit.core);fail("cameraFenceRejectedAfterOwnerClaim",uncertain:true);return false}
            do {saveCapability=try bridge.owner.issueSave(permit.core);phase = .cameraInvoked;return true}
            catch {fail("singleSaveCapabilityUnavailable",uncertain:true);return false}
        }
        let host=bridge.now()
        guard cameraBridgePermitCurrent(permit),host>=permit.plan.boundaryHost,
              let facts=safety.freshFacts(context,ownerID:bridge.owner.ownerID,at:host) else{return false}
        do {try bridge.owner.claimAPI(permit.core,at:host,facts:facts)}catch {fail("realCameraAPIClaimRejected");return false}
        let entered=sink()
        actualCameraAPIEntered=entered;actualCameraAPIReturned=entered
        guard entered else {try? bridge.owner.markAPIUncertain(permit.core);fail("cameraFenceRejectedAfterOwnerClaim",uncertain:true);return false}
        do {saveCapability=try bridge.owner.issueSave(permit.core);phase = .cameraInvoked;return true}
        catch {fail("singleSaveCapabilityUnavailable",uncertain:true);return false}
    }
    private func cameraFactsV3(_ permit:A2GroupCameraAPIPermit,stage:FreshStage)->A2GroupFreshFacts? {
        guard issuedCameraPermit === permit,!permit.revoked,phase == .apiCapabilityIssued,
              permit.context==context,bridge.owner.intent==permit.intent,bridge.owner.plan==permit.plan,
              let observation=finalObservation,let readback=lastReadback,
              let facts=freshV3(requestedHost:bridge.now(),readback:readback,observation:observation,stage:stage,precommit:false),
              facts.checkedHost<permit.plan.boundaryHost+min(0.050,permit.plan.framePeriod),
              boundOpportunityCurrent(permit.plan,readback:readback,at:facts.checkedHost) else{return nil}
        return facts
    }
    // Bind the actual CM-created registry object once, before any Take/API.
    // No arbitrary snapshot, preservation Bool or decoded value is accepted.
    func bindCanonicalPhotoState(_ state:A2GroupNormalPhotoState,captureGeneration:UUID)->Bool {
        guard captureMode == .warmSavedCaptureV1,canonicalPhotoState==nil,canonicalPhotoGeneration==nil,
              [.idle,.settings,.settingsAcknowledged].contains(phase),!actualCameraAPIEntered,!actualCameraAPIReturned,
              issuedCameraPermit==nil,saveCapability==nil,state.context==context,state.captureGeneration==captureGeneration else{return false}
        canonicalPhotoState=state;canonicalPhotoGeneration=captureGeneration;return true
    }
    // Phase sealing is the MainActor linearization point against the one real
    // save claim. An Owner refusal remains held and cannot reopen that claim.
    func closeKnownUnsavedAfterAPI(state:A2GroupNormalPhotoState,cameraRestored:Bool,
                                  captureRegistryRetired:Bool,focusReleased:Bool)->Bool {
        func rejected(_ clause:String)->Bool {if knownUnsavedClosureFailure==nil {knownUnsavedClosureFailure=clause};return false}
        guard captureMode == .warmSavedCaptureV1 else{return rejected("mode")}
        guard phase == .cameraInvoked else{return rejected("phase_"+phase.rawValue)}
        guard actualCameraAPIEntered,actualCameraAPIReturned,!warmPhotoSealed,!hasUnknownWrites else{return rejected("apiOrUnknown")}
        guard canonicalPhotoState === state,let generation=canonicalPhotoGeneration,
              state.context==context,state.captureGeneration==generation else{return rejected("canonicalPhoto")}
        guard let saveCapability,let permit=issuedCameraPermit,saveCapability.api === permit.core,
              permit.context==context,saveCapability.api.ownerID==bridge.owner.ownerID else{return rejected("saveCapability")}
        let photo=state.snapshot()
        guard photo.captureFinished,photo.pipelineFinished,(!photo.captureSuccess || !photo.pipelineSuccess),
              photo.apiEntered,photo.apiReturned,!photo.saveClaimed,!photo.photosSaved,
              cameraRestored,captureRegistryRetired,focusReleased else{return rejected("actualTerminalOrRestoration")}
        phase = .knownUnsavedHeld;issuedCameraPermit?.revoked=true
        let host=bridge.now()
        let proof=A2GroupKnownUnsavedAfterAPIProof(ownerID:bridge.owner.ownerID,intentID:saveCapability.api.intent.intentID,
            planID:saveCapability.api.plan.planID,context:context,captureGeneration:generation,observedHost:host,
            captureFinished:photo.captureFinished,captureSuccess:photo.captureSuccess,
            pipelineFinished:photo.pipelineFinished,pipelineSuccess:photo.pipelineSuccess,
            apiEntered:photo.apiEntered,apiReturned:photo.apiReturned,saveClaimed:photo.saveClaimed,photosSaved:photo.photosSaved,
            originalPreserved:photo.originalVerified,cameraRestored:cameraRestored,captureRegistryRetired:captureRegistryRetired,focusReleased:focusReleased)
        do {
            try bridge.owner.closeKnownUnsavedAfterAPI(saveCapability,proof:proof,at:host)
            phase = .knownUnsavedClosed;detachObservers();return true
        }catch {return rejected("owner_"+((error as? A2GroupOwnershipError)?.rawValue ?? "other"))}
    }
    func claimOriginalSave(runID:UUID,photoID:Int64)->Bool {
        guard runID==context.runID,photoID==context.photoID,phase == .cameraInvoked,
              actualCameraAPIEntered,let saveCapability else{return false}
        do {try bridge.owner.claimSave(saveCapability,at:bridge.now());phase = .saveRequested;return true}
        catch {fail("singleSaveClaimRejected");return false}
    }
    // Narrow read-only predicate over the actual issued/claimed save path.
    // It mints no capability and is not an observational success Boolean.
    func hasAcquiredSaveForExpiredMaintenance(owner:A2GroupOwner)->Bool {
        expiredMaintenanceSaveDecision(owner:owner).leaf == .passed
    }
    func expiredMaintenanceSaveDecision(owner:A2GroupOwner)->A2GroupExpiredMaintenanceSaveDecision {
        let snapshot=A2GroupTransportDecisionSnapshot(phase:phase.rawValue,actualAPIEntered:actualCameraAPIEntered,
            actualAPIReturned:actualCameraAPIReturned,saveCapabilityPresent:saveCapability != nil,
            warmPhotoSealed:warmPhotoSealed,cancellationRequested:cancellationRequested)
        func result(_ leaf:A2GroupExpiredMaintenanceSaveDecision.Leaf)->A2GroupExpiredMaintenanceSaveDecision {.init(leaf:leaf,snapshot:snapshot)}
        guard captureMode == .warmSavedCaptureV1 else{return result(.mode)}
        guard bridge.owner === owner else{return result(.bridgeOwner)}
        guard phase == .saveRequested else{return result(.phase)}
        guard actualCameraAPIEntered else{return result(.apiEntered)}
        guard actualCameraAPIReturned else{return result(.apiReturned)}
        guard !warmPhotoSealed else{return result(.sealed)}
        guard !cancellationRequested else{return result(.cancelled)}
        guard !hasUnknownWrites else{return result(.unknownWrites)}
        guard owner.phase == .photoPending else{return result(.ownerPhase)}
        guard let current=owner.intent else{return result(.intentMissing)}
        guard let saveCapability else{return result(.saveCapabilityMissing)}
        guard let permit=issuedCameraPermit else{return result(.permitMissing)}
        guard saveCapability.api === permit.core else{return result(.apiIdentity)}
        guard saveCapability.api.intent==current else{return result(.intentIdentity)}
        guard current.ownerID==owner.ownerID else{return result(.intentOwner)}
        guard current.selectionID==context.selectionID else{return result(.selection)}
        guard current.runID==context.runID else{return result(.run)}
        guard current.cameraEpoch==context.cameraEpoch else{return result(.cameraEpoch)}
        guard current.photoID==context.photoID else{return result(.photo)}
        guard saveCapability.api.plan.preparationEpoch==context.preparationEpoch else{return result(.preparation)}
        guard saveCapability.api.plan.candidate==context.candidate else{return result(.candidate)}
        return result(.passed)
    }
    func finishSaved(_ proof:A2GroupSaveProof)->A2GroupFinishResult? {
        guard phase == .saveRequested,actualCameraAPIReturned,let saveCapability else{return nil}
        do {
            try bridge.owner.recordSaved(saveCapability,proof:proof,at:bridge.now())
            let result=try bridge.owner.finish(at:bridge.now())
            verifiedSavedProof=proof;qualifiedFinishedHost=bridge.owner.lastQualifiedFinishHost
            phase = .finished;return result
        }catch {fail("savedOriginalOrRestorationProofRejected");return nil}
    }
    func closeUnsentAfterRestoration(runID:UUID,cameraRestored:Bool,captureRegistryRetired:Bool)->Bool {
        guard !warmPhotoSealed,runID==context.runID,cameraRestored,captureRegistryRetired,requestedRoles.isEmpty,ownerClaimedRoles.isEmpty,
              !actualCameraAPIEntered,!bridge.owner.hasUnknown,!bridge.supplemental.hasUnknown else{return false}
        do {
            if bridge.owner.intent != nil {try bridge.owner.abortUnsent(cameraRestored:cameraRestored,captureRegistryRetired:captureRegistryRetired,at:bridge.now())}
            phase = .unsentClosed;return true
        }catch{return false}
    }
    func cancel() {
        cancellationRequested=true
        issuedCameraPermit?.revoked=true
        bridge.owner.revokePhotoClockContinuation()
        // Stop new transport/API authority while retaining the one acquired
        // photo's late-save ownership. Cancellation is never a drop decision.
        if actualCameraAPIEntered && [.cameraInvoked,.saveRequested,.finished,.knownUnsavedHeld,.knownUnsavedClosed].contains(phase) {detachObservers();return}
        guard ![.failed,.quarantined,.cancelled].contains(phase) else{return}
        phase = .cancelled;detachObservers()
    }
    var warmObserversDetached:Bool {
        captureMode.retainsPhysicalSession && observerRoles.isEmpty &&
            bridge.lanes.allSatisfy{$0.captureObserverDetached(ownerID:bridge.owner.ownerID,observerID:captureObserverID)}
    }
    func sealSavedPhotoForWarmReuse(camera:any A2GroupLegacyCameraPort,receiptSHA256:String)->A2GroupWarmPhotoClosure? {
        guard captureMode == .warmSavedCaptureV1,!warmPhotoSealed,phase == .finished,
              let proof=verifiedSavedProof,proof.complete,let p=plan,let finished=qualifiedFinishedHost,
              let retired=bridge.owner.retiredIntents.last,retired.intent.runID==context.runID,
              retired.intent.photoID==context.photoID,retired.plan==p,retired.apiInvoked,retired.saved,retired.reason=="saved",
              requestedRoles==bridge.selection.roleSet,returnedRoles==bridge.selection.roleSet,ownerClaimedRoles==bridge.selection.roleSet,
              bridge.owner.phase == .idle,bridge.owner.intent==nil,bridge.owner.pendingCount==0,
              !hasUnknownWrites,!cancellationRequested,actualCameraAPIEntered,actualCameraAPIReturned,
              camera.groupCaptureWorkClear(runID:context.runID,at:bridge.now()),
              receiptSHA256.utf8.count==64,receiptSHA256.utf8.allSatisfy({(48...57).contains($0) || (97...102).contains($0)}) else{return nil}
        issuedCameraPermit?.revoked=true;bridge.owner.revokePhotoClockContinuation()
        warmPhotoSealed=true;detachObservers()
        return .init(transport:self,owner:bridge.owner,kind:.savedPhoto,retired:retired,finishedHost:finished,receiptSHA256:receiptSHA256)
    }
    func sealUnlitPreparationForTurnover(camera:any A2GroupLegacyCameraPort,receiptSHA256:String)->A2GroupWarmPhotoClosure? {
        guard captureMode == .warmKeeperNonfiring,!warmPhotoSealed,phase == .settingsAcknowledged,
              plan==nil,dispatchCapacityEnvelope==nil,
              requestedRoles.isEmpty,returnedRoles.isEmpty,ownerClaimedRoles.isEmpty,
              !actualCameraAPIEntered,!actualCameraAPIReturned,issuedCameraPermit==nil,saveCapability==nil,
              bridge.owner.phase == .idle,bridge.owner.intent==nil,bridge.owner.pendingCount==0,!hasUnknownWrites,!cancellationRequested,
              bridge.supplemental.settingsRequested==bridge.supplemental.settingsReturned,
              camera.groupCaptureWorkClear(runID:context.runID,at:bridge.now()),
              receiptSHA256.utf8.count==64,receiptSHA256.utf8.allSatisfy({(48...57).contains($0) || (97...102).contains($0)}) else{return nil}
        let host=bridge.now()
        guard host.isFinite,host<bridge.owner.physicalDeadlineHost,
              let idle=bridge.owner.idleDeadlineHost,host<idle else{return nil}
        // Preparation is not an accepted/saved photo. In particular, no call
        // to finish/abort/begin or any idle/counter renewal occurs here.
        bridge.owner.revokePhotoClockContinuation();warmPhotoSealed=true;detachObservers();phase = .warmRetiredUnlit
        return .init(transport:self,owner:bridge.owner,kind:.unlitPreparation,retired:nil,finishedHost:host,receiptSHA256:receiptSHA256)
    }
    // R28: a warm SAVED logical capture refused at planning, before any Take/API, is sealed exactly like an
    // unlit preparation (same no-send proof via finalObservationKnownZero + the unlit terms) so the physical
    // session can be kept. Nothing is sent, finished, aborted or renewed here; the caller supplies the receipt.
    func sealUnsentRefusalForWarmReuse(camera:any A2GroupLegacyCameraPort,receiptSHA256:String)->A2GroupWarmPhotoClosure? {
        guard captureMode == .warmSavedCaptureV1,finalObservationKnownZero,!warmPhotoSealed,phase == .settingsAcknowledged,
              plan==nil,dispatchCapacityEnvelope==nil,
              requestedRoles.isEmpty,returnedRoles.isEmpty,ownerClaimedRoles.isEmpty,
              !actualCameraAPIEntered,!actualCameraAPIReturned,issuedCameraPermit==nil,saveCapability==nil,
              bridge.owner.phase == .idle,bridge.owner.intent==nil,bridge.owner.pendingCount==0,!hasUnknownWrites,!cancellationRequested,
              bridge.supplemental.settingsRequested==bridge.supplemental.settingsReturned,
              camera.groupCaptureWorkClear(runID:context.runID,at:bridge.now()),
              receiptSHA256.utf8.count==64,receiptSHA256.utf8.allSatisfy({(48...57).contains($0) || (97...102).contains($0)}) else{return nil}
        let host=bridge.now()
        guard host.isFinite,host<bridge.owner.physicalDeadlineHost,
              let idle=bridge.owner.idleDeadlineHost,host<idle else{return nil}
        bridge.owner.revokePhotoClockContinuation();warmPhotoSealed=true;detachObservers();phase = .warmRetiredUnsent
        return .init(transport:self,owner:bridge.owner,kind:.unsentRefusal,retired:nil,finishedHost:host,receiptSHA256:receiptSHA256)
    }
    func detachObservers() {
        for role in observerRoles {
            if captureMode.retainsPhysicalSession {bridge.lanes[role].removeCaptureObserver(ownerID:bridge.owner.ownerID,observerID:captureObserverID)}
            else {bridge.lanes[role].removeCaptureObserver(ownerID:bridge.owner.ownerID)}
        }
        observerRoles=[]
    }
}

