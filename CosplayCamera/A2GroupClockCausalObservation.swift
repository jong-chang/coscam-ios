import Foundation
import CryptoKit

// Observation only. Neither clock qualification nor planning reads these types.
enum A2ClockCausalConfiguration {
    static let enabled:Bool = {
        #if COSCAM_A2_CLOCK_CAUSAL_OBSERVATION && COSCAM_A2_NORMAL_WARM_SAVED
        return true
        #else
        return false
        #endif
    }()
}
enum A2ClockCausalPhase:String,Encodable,Sendable,CaseIterable {
    case clockBootstrap,idle,cameraPreparation,settingsOutstanding,preview,qualityWait,captureAndSave,restoration
}
enum A2ClockDeltaPattern:String,Encodable,Sendable {
    case callbackLate = "callback-late-delta-pattern"
    case deviceIrregular = "device-irregular-delta-pattern"
    case ambiguous
    // Observable delta pattern only; duplicates do not imply clock irregularity.
    static func describe(callbackBeforeMs:Double,callbackAfterMs:Double,deviceBeforeMs:Double,deviceAfterMs:Double,
                         duplicateDevice:Bool=false)->Self {
        guard !duplicateDevice,[callbackBeforeMs,callbackAfterMs,deviceBeforeMs,deviceAfterMs].allSatisfy(\.isFinite),
              deviceBeforeMs-callbackBeforeMs < -5,deviceAfterMs-callbackAfterMs > 5 else{return .ambiguous}
        if abs(deviceBeforeMs-deviceAfterMs)<=1,callbackBeforeMs-callbackAfterMs>10 {return .callbackLate}
        if abs(callbackBeforeMs-callbackAfterMs)<=1,deviceAfterMs-deviceBeforeMs>10 {return .deviceIrregular}
        return .ambiguous
    }
}
// Layer-local value records. They are never read by authority, clock quality
// or planning. Existing request IDs join them only during terminal encoding.
struct A2GroupTransportDecisionSnapshot:Encodable,Sendable {
    let phase:String,actualAPIEntered:Bool,actualAPIReturned:Bool
    let saveCapabilityPresent:Bool,warmPhotoSealed:Bool,cancellationRequested:Bool
    let saveCapabilityMeaning="presence only; neither acquired original nor claimed save"
}
struct A2GroupExpiredMaintenanceSaveDecision:Encodable,Sendable {
    enum Leaf:String,Encodable,Sendable {
        case passed,mode,bridgeOwner,phase,apiEntered,apiReturned,sealed,cancelled,unknownWrites,ownerPhase,intentMissing
        case saveCapabilityMissing,permitMissing,apiIdentity,intentIdentity,intentOwner,selection,run,cameraEpoch,photo,preparation,candidate
    }
    let leaf:Leaf,snapshot:A2GroupTransportDecisionSnapshot
}
struct A2GroupExpiredMaintenanceRouteDecision:Encodable,Sendable {
    enum Leaf:String,Encodable,Sendable {
        case passed,mode,automaticIdlePause,ownerIdentity,selection,coordinatorPhase,physicalScopeMissing,scopeMissing
        case scopeSelection,scopeRoster,hostWindow,deadlineMissing,deadline,selectedNow,retirementUnknown,peer
        case idleIntent,idleDeadline,captureLifecycle,ownerPhase,transport
    }
    let leaf:Leaf,peerRole:Int?,transport:A2GroupExpiredMaintenanceSaveDecision?
    init(_ leaf:Leaf,peerRole:Int?=nil,transport:A2GroupExpiredMaintenanceSaveDecision?=nil){
        self.leaf=leaf;self.peerRole=peerRole;self.transport=transport
    }
}
struct A2GroupExpiredMaintenanceRefusal:Encodable,Sendable {
    enum Producer:String,Encodable,Sendable {case finalNoClaim,positiveClaimUnknown,returnedRecordRejected,discardedUnrequested}
    struct WillRequest:Encodable,Sendable {
        enum Stage:String,Encodable,Sendable {case notCalled,extraCall,hostOutsideWindow,continuationNotCurrent,recordRequestedThrew,claimed}
        var stage:Stage = .notCalled
        var calls=0,host:Double?,error:String?
    }
    enum Precondition:String,Encodable,Sendable {case passed,sinkReturned,willRequestEntered,requestKind,commandKind,laneIdentity,nonFiniteHost,hostBeforeExpiry}
    struct OwnerDiscard:Encodable,Sendable {let succeeded:Bool,error:String?}
    let producer:Producer,requestID:UUID,role:Int,kind:String,generation:UUID,clockEpoch:UUID
    let generatedHost:Double,expiryHost:Double,sourceCallbackHost:Double?,sourceNumericSequence:UInt64?
    let rootCheckHost:Double,ticketIssuedHost:Double,ticketExpiryHost:Double,photoContinuation:Bool,sinkReturned:Bool
    let willRequest:WillRequest,claimedHost:Double?,decisionHost:Double?,ownerPhaseAtRecord:String
    let precondition:Precondition?,route:A2GroupExpiredMaintenanceRouteDecision?,ownerDiscard:OwnerDiscard?,laneAccept:Bool?
    var providerReturnedHost:Double?=nil
    let rootCheckHostMeaning="existing injected pre-provider read; optional providerReturnedHost is first observed after provider returns"
}
// No request/ticket identity is minted when the original pending Numeric
// expires during the provider. This row describes that one non-generation.
struct A2GroupMaintenancePreflightObservation:Encodable,Sendable {
    let role:Int,generation:UUID,clockEpoch:UUID,sourceNumericSequence:UInt64
    let sourceCallbackHost:Double,expiryHost:Double,rootCheckHost:Double,providerReturnedHost:Double,result:String
    let cameraSampledHost:A2GroupAdmissionNumber?,cameraCompletedHost:A2GroupAdmissionNumber?,cameraObservationBinding:String
    let meaning="same-stack provider return followed by notGenerated; no request, ticket or write proof"
    let cameraSampledHostMeaning="already-read bound camera sample; sampled minus rootCheck includes Main prechecks and camera queue wait, not pure queue waiting"
    let cameraCompletedHostMeaning="already-read bound camera queue return; absent fields are unavailable/unbound, never zero"
}
struct A2GroupLaneAuthorizationFailure:Encodable,Sendable {
    enum Leaf:String,Encodable,Sendable {
        case passed,preWillRequestCompound,claimIdentity,hostWindow,willRequestRejected,postWillRequestCompound,joinReturned
        case acceptClassCompound,acceptTokenPresent,acceptPaused,acceptKind,acceptIdentity,acceptReturned,acceptCounter,acceptHostWindow,acceptCurrent
        case discardLinkChanged
    }
    let requestID:UUID,role:Int,generation:UUID,clockEpoch:UUID
    var sinkEntries=0,sinkEntryHost:Double?,sinkHost:Double?,sinkLeaf:Leaf?,acceptLeaf:Leaf?
    let writeRequestsAtEntry:UInt64
    var writeRequestsAfter:UInt64?,result:String?,classificationHost:Double?
    let classificationHostMeaning="post-authorize and after any synchronous Coordinator stop; not a decision/provider duration"
    let sinkEntryHostMeaning="optional raw CaptureTiming stamp; never an admission input"
    init(request:A2GroupClockWriteRequest,writeRequests:UInt64){
        requestID=request.id;role=request.role;generation=request.generation;clockEpoch=request.clockEpoch;writeRequestsAtEntry=writeRequests
    }
}
struct A2GroupClockAuthorizationJoin:Encodable,Sendable {
    let requestID:UUID,role:Int,status:String
    let coordinator:A2GroupExpiredMaintenanceRefusal?,lane:A2GroupLaneAuthorizationFailure?
    static func joined(coordinator:[A2GroupExpiredMaintenanceRefusal],lanes:[A2GroupLaneAuthorizationFailure])->[Self]{
        var c:[UUID:A2GroupExpiredMaintenanceRefusal]=[:],l:[UUID:A2GroupLaneAuthorizationFailure]=[:]
        for row in coordinator where c[row.requestID]==nil {c[row.requestID]=row}
        for row in lanes where l[row.requestID]==nil {l[row.requestID]=row}
        return Set(c.keys).union(l.keys).map {id in
            let a=c[id],b=l[id],matched=a != nil && b != nil && a!.role==b!.role && a!.generation==b!.generation && a!.clockEpoch==b!.clockEpoch
            let status = matched ? "matched-existing-request-identity":(a==nil ? "coordinator-unavailable":b==nil ? "lane-unavailable":"scope-mismatch")
            return Self(requestID:id,role:a?.role ?? b!.role,status:status,coordinator:a,lane:b)
        }.sorted{a,b in a.role==b.role ? a.requestID.uuidString<b.requestID.uuidString:a.role<b.role}
    }
}
struct A2ClockCausalLaneRecorder:Sendable {
    struct Numeric:Encodable,Sendable {
        let sequence:UInt64,device:UInt32,callbackHost:Double,handledHost:Double,originHost:Double,phase:A2ClockCausalPhase
        let duplicateDevice:Bool,repliesSuspended:Bool,segment:UInt64
        var offset:Double {Double(device)-(callbackHost-originHost)*1000}
    }
    struct Excursion:Encodable,Sendable {
        let sequence:UInt64,phase:A2ClockCausalPhase,callbackHost:Double,handledHost:Double,downFromWindowMaximumMs:Double
        let duplicateDevice:Bool,repliesSuspended:Bool,callbackBeforeMs:Double?,deviceBeforeMs:Double?
        var callbackAfterMs:Double?,deviceAfterMs:Double?,pattern:A2ClockDeltaPattern = .ambiguous
    }
    struct PhaseNumeric:Encodable,Sendable {
        var count:UInt64=0,duplicateDeviceCount:UInt64=0,repliesSuspendedCount:UInt64=0,contiguousIntervalCount:UInt64=0
        var firstCallbackHost:Double?,lastCallbackHost:Double?
        var contiguousCallbackSpanSeconds:Double=0
    }
    struct TimeEvent:Encodable,Sendable {
        let kind:String,host:Double,requestID:UUID?,sourceNumericSequence:UInt64?,sourceCallbackHost:Double?
        let generatedHost:Double?,expiryHost:Double?,clockEpoch:UUID?,phase:A2ClockCausalPhase,repliesSuspended:Bool
    }
    struct LateNumericRefusal:Encodable,Sendable {
        let callbackHost:A2GroupAdmissionNumber,handledHost:A2GroupAdmissionNumber,handlingLagMilliseconds:A2GroupAdmissionNumber
        let phase:A2ClockCausalPhase
        let meaning="existing handled-minus-callback reply-window refusal; values reused from the same receiveClock evaluation, not device/radio latency"
    }
    struct Evidence:Encodable,Sendable {
        let role:Int,deviceID:UUID,generation:UUID,phase:A2ClockCausalPhase,repliesSuspended:Bool,clockOriginHost:Double?
        let numericCount:UInt64,numericCountByPhase:[String:UInt64],phaseNumeric:[String:PhaseNumeric]
        let excursionCounts:[String:UInt64],timeCounts:[String:UInt64]
        let excursions:[Excursion],timeEvents:[TimeEvent],excursionDrops:UInt64,timeDrops:UInt64,overflow:Bool
        let suppressedPreviewTransitions:UInt64
        let lateNumericRefusalCount:UInt64,firstLateNumericRefusal:LateNumericRefusal?,lateNumericRefusalOverflow:Bool
        let lateNumericRefusalMeaning="count exists only for this live recorder; no recorder means unavailable, not zero; counter saturates without affecting policy"
        let previewMeaning="settings-ready observed until quality-wait start; not measured preview work"
        let numericCountMeaning="post-bootstrap parsed inputs, including possible duplicate/regression inputs"
        let excursionCountMeaning="downward samples, not distinct causal events; group adjacent sequences for descriptive runs"
        let returnedMeansHostAPIReturned=true,temporalAdjacencyOnly=true,causalResponseVerified=false,captureAuthority=false
    }
    static let maximumExcursions=64,maximumTimeEvents=512
    let role:Int,deviceID:UUID,generation:UUID
    private(set) var phase:A2ClockCausalPhase = .clockBootstrap
    private var repliesSuspended=false,clockOriginHost:Double?
    private var segment:UInt64=0
    private var recent:[Numeric]=[],excursions:[Excursion]=[],timeEvents:[TimeEvent]=[]
    private var numericCount:UInt64=0,excursionCounts:[String:UInt64]=[:],timeCounts:[String:UInt64]=[:]
    private var phaseNumeric:[String:PhaseNumeric]=[:]
    private var excursionDrops:UInt64=0,timeDrops:UInt64=0,suppressedPreviewTransitions:UInt64=0,overflow=false
    private var lateNumericRefusalCount:UInt64=0,firstLateNumericRefusal:LateNumericRefusal?,lateNumericRefusalOverflow=false
    init(role:Int,deviceID:UUID,generation:UUID){self.role=role;self.deviceID=deviceID;self.generation=generation}
    private mutating func increased(_ value:UInt64)->UInt64 {if value==UInt64.max {overflow=true;return value};return value+1}
    mutating func setPhase(_ value:A2ClockCausalPhase){
        if value == .preview,phase != .settingsOutstanding {
            suppressedPreviewTransitions=increased(suppressedPreviewTransitions);return
        }
        if phase != value {segment=increased(segment)}
        phase=value
    }
    mutating func setReplySuspension(_ value:Bool){
        if repliesSuspended != value {segment=increased(segment)}
        repliesSuspended=value
    }
    mutating func observeNumeric(device:UInt32,callbackHost:Double,handledHost:Double,originHost:Double,repliesSuspended:Bool=false){
        // Parsed post-bootstrap inputs, not necessarily Projection-accepted
        // distinct samples. Invalid/duplicate descriptors never affect policy.
        setReplySuspension(repliesSuspended)
        if clockOriginHost==nil {clockOriginHost=originHost}
        let previous=recent.last,duplicate=previous.map{$0.device==device} ?? false
        numericCount=increased(numericCount)
        var stats=phaseNumeric[phase.rawValue] ?? PhaseNumeric()
        stats.count=increased(stats.count)
        if duplicate {stats.duplicateDeviceCount=increased(stats.duplicateDeviceCount)}
        if repliesSuspended {stats.repliesSuspendedCount=increased(stats.repliesSuspendedCount)}
        if stats.firstCallbackHost==nil {stats.firstCallbackHost=callbackHost};stats.lastCallbackHost=callbackHost
        if let previous,previous.segment==segment,
           callbackHost.isFinite,previous.callbackHost.isFinite,callbackHost>=previous.callbackHost {
            stats.contiguousIntervalCount=increased(stats.contiguousIntervalCount)
            stats.contiguousCallbackSpanSeconds+=callbackHost-previous.callbackHost
        }
        phaseNumeric[phase.rawValue]=stats
        let row=Numeric(sequence:numericCount,device:device,callbackHost:callbackHost,handledHost:handledHost,
            originHost:originHost,phase:phase,duplicateDevice:duplicate,repliesSuspended:repliesSuspended,segment:segment)
        if let previous,let i=excursions.indices.last,excursions[i].sequence==previous.sequence,
           let cb=excursions[i].callbackBeforeMs,let db=excursions[i].deviceBeforeMs {
            let ca=(callbackHost-previous.callbackHost)*1000,da=Double(device)-Double(previous.device)
            excursions[i].callbackAfterMs=ca;excursions[i].deviceAfterMs=da
            excursions[i].pattern=A2ClockDeltaPattern.describe(callbackBeforeMs:cb,callbackAfterMs:ca,deviceBeforeMs:db,
                deviceAfterMs:da,duplicateDevice:excursions[i].duplicateDevice)
        }
        let maximum=max(recent.suffix(A2ClockProjection.capacity-1).map(\.offset).max() ?? row.offset,row.offset),down=maximum-row.offset
        if down.isFinite,down>5 {
            var count=excursionCounts[phase.rawValue] ?? 0;count=increased(count);excursionCounts[phase.rawValue]=count
            if excursions.count==Self.maximumExcursions {excursions.removeFirst();excursionDrops=increased(excursionDrops)}
            excursions.append(.init(sequence:numericCount,phase:phase,callbackHost:callbackHost,handledHost:handledHost,
                downFromWindowMaximumMs:down,duplicateDevice:duplicate,repliesSuspended:repliesSuspended,
                callbackBeforeMs:previous.map{(callbackHost-$0.callbackHost)*1000},deviceBeforeMs:previous.map{Double(device)-Double($0.device)}))
        }
        if recent.count==A2ClockProjection.capacity {recent.removeFirst()};recent.append(row)
    }
    mutating func observeLateNumericRefusal(callbackHost:Double,handledHost:Double){
        if lateNumericRefusalCount==UInt64.max {lateNumericRefusalOverflow=true;overflow=true}
        else {lateNumericRefusalCount+=1}
        if firstLateNumericRefusal==nil {
            firstLateNumericRefusal = .init(callbackHost:.init(raw:callbackHost),handledHost:.init(raw:handledHost),
                handlingLagMilliseconds:.init(raw:(handledHost-callbackHost)*1000),phase:phase)
        }
    }
    mutating func time(_ kind:String,host:Double,request:A2GroupClockWriteRequest?=nil,
                       sourceNumericSequence:UInt64?=nil,sourceCallbackHost:Double?=nil,expiryHost:Double?=nil,clockEpoch:UUID?=nil){
        var count=timeCounts[kind] ?? 0;count=increased(count);timeCounts[kind]=count
        if timeEvents.count==Self.maximumTimeEvents {timeEvents.removeFirst();timeDrops=increased(timeDrops)}
        timeEvents.append(.init(kind:kind,host:host,requestID:request?.id,
            sourceNumericSequence:request?.sourceNumericSequence ?? sourceNumericSequence,
            sourceCallbackHost:request?.sourceCallbackHost ?? sourceCallbackHost,generatedHost:request?.generatedHost,
            expiryHost:request?.expiryHost ?? expiryHost,clockEpoch:request?.clockEpoch ?? clockEpoch,
            phase:phase,repliesSuspended:repliesSuspended))
    }
    var evidence:Evidence {
        let counts=Dictionary(uniqueKeysWithValues:A2ClockCausalPhase.allCases.map{($0.rawValue,phaseNumeric[$0.rawValue]?.count ?? 0)})
        return .init(role:role,deviceID:deviceID,generation:generation,phase:phase,repliesSuspended:repliesSuspended,
            clockOriginHost:clockOriginHost,numericCount:numericCount,numericCountByPhase:counts,phaseNumeric:phaseNumeric,
            excursionCounts:excursionCounts,timeCounts:timeCounts,excursions:excursions,timeEvents:timeEvents,
            excursionDrops:excursionDrops,timeDrops:timeDrops,overflow:overflow,suppressedPreviewTransitions:suppressedPreviewTransitions,
            lateNumericRefusalCount:lateNumericRefusalCount,firstLateNumericRefusal:firstLateNumericRefusal,
            lateNumericRefusalOverflow:lateNumericRefusalOverflow)
    }
}
struct A2ClockCausalLaneSnapshot:Encodable,Sendable {
    enum Source:String,Encodable,Sendable {case liveTerminal,preRetirement,preRetirementFallback,unavailable,admissionRefusal}
    // R20: admissionRefusal = live lane state captured at a pre-session refusal host
    // (observedHost); never terminal, so throughTerminalObserved stays false.
    let source:Source,observedHost:Double?,expectedRoles:[Int],rolesWithRecorder:[Int],liveRolesWithRecorder:[Int]
    let lanes:[A2ClockCausalLaneRecorder.Evidence],expectedBindingsMatched:Bool,coverageComplete:Bool
    let throughTerminalObserved:Bool
    let coordinatorAuthorizations:[A2GroupExpiredMaintenanceRefusal],laneAuthorizations:[A2GroupLaneAuthorizationFailure]
    let bootstrapClockRejectionRole:Int?
    let maintenancePreflightExpiries:[A2GroupMaintenancePreflightObservation]
    init(source:Source,observedHost:Double?,expectedRoles:[Int],lanes:[A2ClockCausalLaneRecorder.Evidence],
         expectedBindingsMatched:Bool,liveRolesWithRecorder:[Int]?=nil,
         coordinatorAuthorizations:[A2GroupExpiredMaintenanceRefusal]=[],laneAuthorizations:[A2GroupLaneAuthorizationFailure]=[],
         bootstrapClockRejectionRole:Int?=nil,maintenancePreflightExpiries:[A2GroupMaintenancePreflightObservation]=[]){
        self.coordinatorAuthorizations=coordinatorAuthorizations;self.laneAuthorizations=laneAuthorizations
        self.bootstrapClockRejectionRole=bootstrapClockRejectionRole
        self.maintenancePreflightExpiries=maintenancePreflightExpiries
        self.source=source;self.observedHost=observedHost;self.expectedRoles=expectedRoles.sorted();self.lanes=lanes
        let actualRoles=lanes.map(\.role).sorted()
        rolesWithRecorder=actualRoles;self.liveRolesWithRecorder=liveRolesWithRecorder ?? actualRoles
        self.expectedBindingsMatched=expectedBindingsMatched
        let complete = !expectedRoles.isEmpty && Set(expectedRoles).count==expectedRoles.count &&
            lanes.count==expectedRoles.count && Set(actualRoles)==Set(expectedRoles) && expectedBindingsMatched
        coverageComplete=complete;throughTerminalObserved = source == .liveTerminal && complete
    }
    static func missing(expectedRoles:[Int]=[])->Self {
        .init(source:.unavailable,observedHost:nil,expectedRoles:expectedRoles,lanes:[],expectedBindingsMatched:false)
    }
}

@MainActor final class A2ClockCausalPhotoRecorder {
    struct Role:Encodable,Sendable {
        let role:Int,rawStatus:String,ready:Bool,experimental:Bool,plannerModelReady:Bool
        let recentCount:Double?,recentSpreadMs:Double?
        let recentMetricsComputed:Bool
    }
    struct Poll:Encodable,Sendable {let ordinal:Int,host:Double,decision:String,reason:String,roles:[Role],assessQueriedRoles:Bool}
    struct Ring:Sendable {let label:String,host:Double,clocks:[A2ClockProjection],pollOrdinal:Int?,assessQueriedRoles:Bool?}
    struct EncodedRing:Encodable {let label:String,host:Double,roles:[A2ClockProjection.ObservationEvidence],pollOrdinal:Int?,assessQueriedRoles:Bool?
        let statusComputedOnlyDuringTerminalEncoding=true
    }
    struct Stage:Encodable {let name:String,host:Double,meaning:String}
    struct AdmissionIdentity:Encodable {let ownerID:UUID,physicalLeaseID:UUID,selectionID:UUID,physicalDeadlineHost:Double
        let physicalSessionID:UUID?,coordinatorID:UUID?
    }
    struct SettingCall:Encodable {let role:Int,command:String,generatedHost:Double,requestedHost:Double?,returnedHost:Double?}
    struct SettingCallback:Encodable {let role:Int,phaseBefore:String?,matched:Bool,callbackHost:Double,handledHost:Double}
    struct Context:Encodable {
        let selectionID:UUID,runID:UUID,cameraEpoch:UUID,photoID:Int64,preparationEpoch:Int,candidate:String,originalRequestHost:Double
        init(_ c:A2GroupCaptureContext){selectionID=c.selectionID;runID=c.runID;cameraEpoch=c.cameraEpoch;photoID=c.photoID;preparationEpoch=c.preparationEpoch;candidate=c.candidate;originalRequestHost=c.originalRequestHost}
    }
    struct TerminalFacts:Encodable,Sendable {
        let logicalTailClosed:Bool,actualTerminalObserved:Bool,finalizationFinished:Bool,observationTimedOut:Bool
        let restorationConfirmed:Bool,registryRetirementConfirmed:Bool,observedSavedPhoto:Bool?
        let stopRequired:Bool,stopReason:String?
    }
    struct Record:Encodable {
        let schema="coscam-N-clock-causal-observation-v3",context:Context
        let admissionIdentity:AdmissionIdentity?,admission:EncodedRing?,firstPoll:EncodedRing?,lastPoll:EncodedRing?,polls:[Poll],pollDrops:Int
        let transportAvailable:Bool,laneEvidenceAvailable:Bool,pollsObserved:Int
        let expectedRoles:[Int],rolesWithRecorder:[Int],laneEvidenceSource:String,laneEvidenceObservedHost:Double?,liveRolesWithRecorder:[Int]
        let laneCoverageThroughTerminal:Bool,writeStartHost:Double,terminalFacts:TerminalFacts
        let authorizationDecisions:[A2GroupClockAuthorizationJoin],bootstrapClockRejectionRole:Int?
        let maintenancePreflightExpiries:[A2GroupMaintenancePreflightObservation]
        let transportReceiptDrops:Int?,settingsNotificationDrops:Int?
        let stages:[Stage],stageDrops:Int,lanes:[A2ClockCausalLaneRecorder.Evidence],focusValues:[String:Double]
        let settings:[SettingCall],settingsCallbacks:[SettingCallback],terminalKind:String
        let callbackQueue="per-role serial DispatchQueue, userInitiated; callbackHost before MainActor delivery"
        let interpretation="delta patterns and temporal adjacency only; no causal Time/Numeric ACK or physical-clock claim"
        let captureAuthority=false,policyReadsRecorder=false,pollRolesAreActualAssessResults=true
        let writeStartMeaning="first observed before lane snapshot and terminal encoding, not radio/camera callback"
        let writeOutcomeMeaning="post-write parse/hash/missing/partial verified externally by collector; no self-rewrite"
    }
    static let maximumPolls=64,maximumStages=16
    let context:A2GroupCaptureContext
    private(set) var expectedRoles:[Int]=[]
    func expectRoles(_ roles:[Int]){if expectedRoles.isEmpty {expectedRoles=roles.sorted()}}
    private var admissionIdentity:AdmissionIdentity?
    private var admission:Ring?,firstPoll:Ring?,lastPoll:Ring?,polls:[Poll]=[],stages:[Stage]=[]
    private var pollDrops=0,stageDrops=0,pollTotal=0
    private(set) var writeAttempted=false,writeSHA256:String?,writeFailure:String?
    init(context:A2GroupCaptureContext){self.context=context}
    func stage(_ name:String,host:Double,meaning:String="first observed after operation returned"){
        guard !stages.contains(where:{$0.name==name}) else{return}
        guard stages.count<Self.maximumStages else{stageDrops+=1;return}
        stages.append(.init(name:name,host:host,meaning:meaning))
    }
    func admit(_ snapshot:A2GroupPlanningSnapshot,physicalSessionID:UUID?=nil,coordinatorID:UUID?=nil){
        guard admission==nil else{return}
        admissionIdentity = .init(ownerID:snapshot.ownerID,physicalLeaseID:snapshot.physicalLeaseID,
            selectionID:snapshot.selection.selectionID,physicalDeadlineHost:snapshot.physicalDeadlineHost,
            physicalSessionID:physicalSessionID,coordinatorID:coordinatorID)
        expectRoles(snapshot.selection.peers.map(\.role))
        admission = .init(label:"existing logical admission snapshot",host:snapshot.observedHost,clocks:snapshot.peers.map(\.clock),pollOrdinal:nil,assessQueriedRoles:nil)
    }
    func poll(_ value:A2GroupClockQualityPreparation.Assessment,clocks:[A2ClockProjection],host:Double){
        pollTotal+=1
        let queried = !value.roles.isEmpty
        let ring=Ring(label:"existing poll clock value copies",host:host,clocks:clocks,pollOrdinal:pollTotal,assessQueriedRoles:queried)
        if firstPoll==nil {firstPoll=ring};lastPoll=ring
        let row=Poll(ordinal:pollTotal,host:host,decision:value.decision.rawValue,reason:value.reason.rawValue,
            roles:value.roles.map{.init(role:$0.role,rawStatus:$0.rawStatus.rawValue,ready:$0.ready,
                experimental:$0.experimental,plannerModelReady:$0.plannerModelReady,recentCount:$0.recentCount,recentSpreadMs:$0.recentSpreadMs,
                recentMetricsComputed:$0.recentCount != nil)},assessQueriedRoles:queried)
        if polls.count==Self.maximumPolls {polls.remove(at:1);pollDrops+=1};polls.append(row)
    }
    // Called only after an existing terminal disposition. This independent
    // once-attempt IO result is never returned to save/readiness/retirement.
    func writeOnce(folder:URL,terminalKind:String,transport:A2GroupCaptureTransport?,
                   laneSnapshot:A2ClockCausalLaneSnapshot,writeStartHost:Double,terminalFacts:TerminalFacts,focusValues:[String:Double]){
        guard !writeAttempted else{return};writeAttempted=true
        func encoded(_ ring:Ring?)->EncodedRing? {guard let value=ring else{return nil};return .init(label:value.label,host:value.host,
            roles:value.clocks.map{$0.observationEvidence(at:value.host)},pollOrdinal:value.pollOrdinal,assessQueriedRoles:value.assessQueriedRoles)}
        func commandName(_ command:A2GroupCaptureCommand)->String {
            return command.description // R23v2: same text as v7 for manualMode/1/128/take
        }
        let settings=(transport?.receipts ?? []).filter{$0.request.command.isSettings}.map{row in
            SettingCall(role:row.request.role,command:commandName(row.request.command),generatedHost:row.request.generatedHost,requestedHost:row.requestedHost,returnedHost:row.returnedHost)}
        let callbacks=(transport?.settingsNotificationTrace ?? []).map{row in SettingCallback(role:row.notification.role,
            phaseBefore:row.phaseBefore,matched:row.matched,callbackHost:row.notification.callbackHost,handledHost:row.notification.handledHost)}
        let expected = expectedRoles.isEmpty ? laneSnapshot.expectedRoles:expectedRoles
        let complete = laneSnapshot.coverageComplete && !expected.isEmpty && Set(expected)==Set(laneSnapshot.expectedRoles)
        let record=Record(context:Context(context),admissionIdentity:admissionIdentity,admission:encoded(admission),firstPoll:encoded(firstPoll),lastPoll:encoded(lastPoll),
            polls:polls,pollDrops:pollDrops,transportAvailable:transport != nil,laneEvidenceAvailable:complete,pollsObserved:pollTotal,
            expectedRoles:expected,rolesWithRecorder:laneSnapshot.rolesWithRecorder,laneEvidenceSource:laneSnapshot.source.rawValue,
            laneEvidenceObservedHost:laneSnapshot.observedHost,liveRolesWithRecorder:laneSnapshot.liveRolesWithRecorder,
            laneCoverageThroughTerminal:complete && laneSnapshot.throughTerminalObserved,writeStartHost:writeStartHost,terminalFacts:terminalFacts,
            authorizationDecisions:A2GroupClockAuthorizationJoin.joined(coordinator:laneSnapshot.coordinatorAuthorizations,lanes:laneSnapshot.laneAuthorizations),
            bootstrapClockRejectionRole:laneSnapshot.bootstrapClockRejectionRole,
            maintenancePreflightExpiries:laneSnapshot.maintenancePreflightExpiries,
            transportReceiptDrops:transport?.receiptDrops,settingsNotificationDrops:transport?.settingsNotificationDrops,
            stages:stages,stageDrops:stageDrops,lanes:laneSnapshot.lanes,focusValues:focusValues,
            settings:settings,settingsCallbacks:callbacks,terminalKind:terminalKind)
        do {
            let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
            encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity:"+Infinity",negativeInfinity:"-Infinity",nan:"NaN")
            let data=try encoder.encode(record)
            try data.write(to:folder.appendingPathComponent("clock-causal-observation.json"),options:.withoutOverwriting)
            writeSHA256=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
        }catch{writeFailure="observationWriteUnverified"}
    }
}
