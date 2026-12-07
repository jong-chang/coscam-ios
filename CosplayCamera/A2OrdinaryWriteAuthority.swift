import Foundation
import Dispatch

// The old bounded ordinary port remains unchanged when the continuous trial is
// disabled. Under the explicit research flag, the bootstrap ledger seals once
// into one PhysicalOwner; this port serializes actual synchronous CB writes.
// Request/return facts do not prove delivery, recharge, or optical synchronization.
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
// Only this canonical authority file can create retained-link admission after
// matching the controller's private observation. No public Bool fallback.
struct A2RetainedLinkAdmission {
    let physicalOwner:ObjectIdentifier,session:UUID,peers:[PhysicalOwner.Peer],checkedHost:Double
    @MainActor fileprivate init(owner:PhysicalOwner,at host:Double) {
        physicalOwner=ObjectIdentifier(owner);session=owner.session;peers=owner.peers;checkedHost=host
    }
}
#endif

final class A2OrdinaryWriteAuthority {
    enum Role: String, CaseIterable { case primary, secondary
        var index:Int {self == .primary ? 0 : 1}
    }
    enum Command: String, CaseIterable { case sync, initialTime, time, mode, power, take }
    enum Phase: String { case active, closed, quarantined }
    struct Ticket: Equatable {
        fileprivate let id:UUID,authority:UUID,session:UUID,generation:UUID
        fileprivate let role:Role,command:Command,intent:UUID?
        fileprivate let generatedHost:Double
    }
    enum Preparation {
        case unscoped,owned(Ticket),rejected
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        case physical(PhysicalOwner.Ticket)
#endif
    }
    private struct Counts {
        var sync=0,initialTime=0,time=0,mode=0,power=0,take=0
        subscript(_ c:Command)->Int {
            get {switch c {case .sync:return sync;case .initialTime:return initialTime;case .time:return time;case .mode:return mode;case .power:return power;case .take:return take}}
            set {switch c {case .sync:sync=newValue;case .initialTime:initialTime=newValue;case .time:time=newValue;case .mode:mode=newValue;case .power:power=newValue;case .take:take=newValue}}
        }
        var ascii:Int {sync+initialTime+time+take}
        var evidence:[String:Int] {Dictionary(uniqueKeysWithValues:Command.allCases.map{($0.rawValue,self[$0])})}
    }
    private struct Peer {
        let device:UUID,generation:UUID
        var origin:Double?
        var generated=Counts(),requested=Counts(),returned=Counts()
        var discarded=0,unknown=0,rejectedGenerated=0,connectRequestCount=0
    }
    private struct Intent {
        let run:UUID,started:Double,deadline:Double
        var takes=[0,0],generatedTakes=[0,0]
    }
    private struct IntentSummary {let run:UUID,started:Double,deadline:Double,finished:Double}
    private enum EventState:String {case generated,requested,returned,discardedBeforeRequest,unknown}
    private struct Event {
        let id:UUID,role:Role,command:Command,generatedHost:Double,payloadGeneratedHost:Double?
        var state:EventState = .generated
        var requestedHost:Double?,returnedHost:Double?,discardedHost:Double?
        var rejection:String?,unknownReason:String?
        var returnedClockValid:Bool?
        var evidence:[String:Any] {
            ["commandID":id.uuidString,"role":role.rawValue,"command":command.rawValue,
             "generatedHost":generatedHost,"payloadGeneratedHost":payloadGeneratedHost as Any? ?? NSNull(),
             "state":state.rawValue,"requestedHost":requestedHost as Any? ?? NSNull(),
             "returnedHost":returnedHost as Any? ?? NSNull(),"discardedHost":discardedHost as Any? ?? NSNull(),
             "rejection":rejection as Any? ?? NSNull(),"unknownReason":unknownReason as Any? ?? NSNull(),
             "returnedClockValid":returnedClockValid as Any? ?? NSNull()]
        }
    }
    private struct Refusal {let reason:String,observedHost:Double?}
    let id=UUID(),session:UUID,primaryID:UUID,secondaryID:UUID
    let originalLogicalStartedHost:Double,originalLogicalDeadlineHost:Double
    private(set) var phase:Phase = .active
    private(set) var reason:String?
    private var peers:[Peer?]=[nil,nil]
    private var current:Intent?
    private var intentHistory:[IntentSummary]=[]
    private var runIDs:Set<UUID>=[]
    private var outstanding:Ticket?
    private var outstandingEventIndex:Int?
    private var executing=false,sinkInvoked=false
    private var lastHost:Double
    private var unknownObservations=0,localRefusals=0,requestTotal=0
    private var accountingIntegrity=true
    private var lastRefusal:Refusal?
    private var events:[Event]=[]
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    private(set) var continuousResearchScope:A2ContinuousResearchScope?
    private var physicalOwner:PhysicalOwner?
    private var continuousWorkflowOwner:QualifiedWorkOwner?
    private var continuousProof:A2ContinuousPreparationProof?
    private var continuousOwnerShot:PhysicalOwner.Shot?
    private var continuousOwnerPlan:PhysicalOwner.Plan?
    private var continuousReserved:[PhysicalOwner.Ticket?]=[nil,nil]
    private var continuousNoPhotoDeferral:PhysicalOwner.NoPhotoCloseDeferral?
    private var continuousNoPhotoDeferralConsumed=false
    var continuousNoPhotoClosePending:Bool {onMain();return continuousNoPhotoDeferral != nil}
    private var bootstrapSealAttempted=false
    private var sealedBootstrapEvidence:[String:Any]?
    private var continuousFinishDraft:A2ContinuousFinishDraft?
    private var continuousFactDispositions:[UUID:A2ContinuousAPIFactStatus]=[:]
    private var continuousAPICaps:[UUID:PhysicalAPIInvocationCapability]=[:]
    private var continuousLastCompletedHost:Double?
    private var continuousPhotoSuccessByRun:[UUID:Bool]=[:]
    private var continuousPendingRun:UUID?
    private var continuousPendingStarted:Double?
    private var continuousClosingWitness:A2ClosingPairWitness?
    private var continuousClosedCleanup:PhysicalOwner.Cleanup?
    private var continuousClosedVerified=false
    private var continuousPredecessor:A2OrdinaryWriteAuthority?
    private var continuousReplacementReservedSession:UUID?
    private var continuousRegistryClaimed=false
    private var continuousWritersRetired=false
    private var continuousUnenteredRetired=false
    private var continuousWarmUnenteredRuns:Set<UUID>=[]
    var continuousClosingObservation:(()->Void)?

#endif


    init?(session:UUID,primaryID:UUID,secondaryID:UUID,runID:UUID,at host:Double) {
        dispatchPrecondition(condition:.onQueue(.main))
        guard primaryID != secondaryID,host.isFinite,host>=0,(host+15).isFinite else {return nil}
        self.session=session;self.primaryID=primaryID;self.secondaryID=secondaryID
        originalLogicalStartedHost=host;originalLogicalDeadlineHost=host+15;lastHost=host
        current=Intent(run:runID,started:host,deadline:host+15);runIDs.insert(runID)
    }
    private func onMain(){dispatchPrecondition(condition:.onQueue(.main))}
    private func expected(_ r:Role)->UUID {r == .primary ? primaryID : secondaryID}
    private func discardOutstanding(at host:Double,reason:String?) {
        guard let t=outstanding,!sinkInvoked else {return}
        if var p=peers[t.role.index] {p.discarded+=1;peers[t.role.index]=p}
        if let i=outstandingEventIndex {
            events[i].state = .discardedBeforeRequest
            events[i].discardedHost=host.isFinite ? host : nil;events[i].rejection=reason
        }
        outstanding=nil;outstandingEventIndex=nil
    }
    // Local refusal is positive no-new-I/O, never physical unknown. A command
    // already in its synchronous sink is left to record its eventual return.
    private func rejectNoIO(_ why:String,at host:Double) {
        localRefusals+=1;lastRefusal=Refusal(reason:why,observedHost:host.isFinite ? host : nil)
        discardOutstanding(at:host,reason:why)
        if phase != .quarantined {phase = .closed;reason="rejectedNoIO_"+why}
    }
    private func checkClock(_ host:Double)->Bool {
        guard host.isFinite,host>=lastHost else {accountingIntegrity=false;rejectNoIO("invalidClock",at:host);return false}
        lastHost=host;return true
    }
    // Only uncertain invoked I/O or externally observed unaccounted I/O uses
    // this API. It poisons after closed/replaced/stale-clock states as well.
    func observeUnknown(reason:String,at host:Double) {
        onMain()
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if continuousResearchScope != nil {
            MainActor.assumeIsolated {
                let descendants=Set([primaryID,secondaryID].compactMap{A2ContinuousOwnerRegistry.deviceSessions[$0]})
                for currentID in descendants {
                    if let descendant=A2ContinuousOwnerRegistry.sessions[currentID],descendant !== self {
                        descendant.observeUnknown(reason:"retainedPredecessorPhysicalUnknown",at:host)
                    }
                }
            }
        }
        if let owner=physicalOwner {
            MainActor.assumeIsolated {
                owner.observeUnknownControlWrite(at:host)
                for i in continuousReserved.indices {if let ticket=continuousReserved[i] {_=owner.abandonUnrequested(ticket);continuousReserved[i]=nil}}
            }
            return
        }
#endif
        unknownObservations+=1;accountingIntegrity=false
        if sinkInvoked,let t=outstanding,var p=peers[t.role.index] {
            if let i=outstandingEventIndex,events[i].state != .unknown {
                p.unknown+=1;events[i].state = .unknown;events[i].unknownReason=reason
            }
            peers[t.role.index]=p
        } else {discardOutstanding(at:host,reason:"knownUnrequestedAlongsideExternalUnknown")}
        phase = .quarantined;self.reason=reason
    }
    @discardableResult func bind(role:Role,device:UUID,generation:UUID,at host:Double)->Bool {
        onMain()
        guard checkClock(host),phase == .active,!executing,outstanding == nil,device == expected(role) else {
            rejectNoIO("peerBindingRejected",at:host);return false
        }
        if let p=peers[role.index] {
            guard p.device == device,p.generation == generation else {rejectNoIO("generationReplacement",at:host);return false}
            return true
        }
        guard !peers.compactMap({$0}).contains(where:{$0.generation == generation}) else {rejectNoIO("generationCollision",at:host);return false}
        peers[role.index]=Peer(device:device,generation:generation);return true
    }
    @discardableResult func bindOrigin(role:Role,generation:UUID,origin:Double,at host:Double)->Bool {
        onMain()
        guard checkClock(host),phase == .active,!executing,outstanding == nil,
              var p=peers[role.index],p.generation == generation,origin.isFinite,
              origin>=originalLogicalStartedHost,origin<=host else {rejectNoIO("originBindingRejected",at:host);return false}
        if let old=p.origin {guard old == origin else {rejectNoIO("originReplacement",at:host);return false};return true}
        p.origin=origin;peers[role.index]=p;return true
    }
    @discardableResult func beginIntent(runID:UUID,at host:Double)->Bool {
        onMain()
        guard checkClock(host),phase == .active,current == nil,!executing,outstanding == nil,
              runIDs.count<2,!runIDs.contains(runID),(host+15).isFinite else {return false}
        current=Intent(run:runID,started:host,deadline:host+15);runIDs.insert(runID);return true
    }
    func generated(role:Role,generation:UUID,command:Command,at host:Double,payloadGeneratedHost:Double?=nil)->Preparation {
        onMain()
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if physicalOwner != nil {
            guard !executing else {closeContinuousLocally(reason:.badCompletion,at:host);return .rejected}
            guard let ticket=continuousReserved[role.index],ticket.generation==generation,
                  ticket.command.rawValue==command.rawValue || (ticket.command == .time && command == .time) else {
                closeContinuousLocally(reason:.badCompletion,at:host);return .rejected
            }
            continuousReserved[role.index]=nil;return .physical(ticket)
        }
        if continuousResearchScope != nil,command == .take {
            rejectNoIO("takeBeforePhysicalOwnerSeal",at:host);return .rejected
        }
#endif
        guard checkClock(host),phase == .active,!executing,outstanding == nil,
              var p=peers[role.index],p.generation == generation,p.origin != nil else {
            rejectNoIO("generationNotAdmitted_"+command.rawValue,at:host);return .rejected
        }
        let count=p.generated[command]
        let bounded=command == .time ? p.generated.ascii<512 : command == .take ? count<2 && p.generated.ascii<512 :
            command == .sync || command == .initialTime ? count==0 && p.generated.ascii<512 : count==0
        guard bounded,command != .take || (current != nil && current!.generatedTakes[role.index]==0) else {
            p.rejectedGenerated+=1;peers[role.index]=p;accountingIntegrity=false
            rejectNoIO("generatedCardinality_"+command.rawValue,at:host);return .rejected
        }
        p.generated[command]=count+1;peers[role.index]=p
        if command == .take {current?.generatedTakes[role.index]+=1}
        let t=Ticket(id:UUID(),authority:id,session:session,generation:generation,role:role,
            command:command,intent:current?.run,generatedHost:host)
        outstanding=t;outstandingEventIndex=events.count
        events.append(Event(id:t.id,role:role,command:command,generatedHost:host,
            payloadGeneratedHost:payloadGeneratedHost.flatMap{$0.isFinite ? $0 : nil}))
        // Maintenance follows the existing physical transport window/budget.
        // Only Take authority is additionally bounded by pre-await intent time.
        if command == .take,let intent=current,host>=intent.deadline {
            rejectNoIO("takeGenerationAfterIntentDeadline",at:host);return .rejected
        }
        return .owned(t)
    }
    func discard(_ preparation:Preparation?,at host:Double) {
        onMain()
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if physicalOwner != nil {
            MainActor.assumeIsolated {
                if case .physical(let ticket)?=preparation {_=physicalOwner?.abandonUnrequested(ticket)}
                for i in continuousReserved.indices {if let ticket=continuousReserved[i] {_=physicalOwner?.abandonUnrequested(ticket);continuousReserved[i]=nil}}
            }
            return
        }
#endif
        guard case .owned(let t)?=preparation,outstanding == t,!sinkInvoked else {return}
        guard checkClock(host) else {return};discardOutstanding(at:host,reason:nil)
    }
    @discardableResult func request(_ preparation:Preparation,at host:Double,returnedAt:()->Double,
        willRequest:()->Bool={true},sink:()->Void)->Bool {
        onMain()
        switch preparation {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        case .physical(let ticket):
            return MainActor.assumeIsolated {
                guard let owner=physicalOwner,owner.session==ticket.session else {return false}
                guard !executing else {
                    _=owner.abandonUnrequested(ticket)
                    owner.closeContinuation(.badCompletion,at:host);return false
                }
                // One shared serial transaction spans pure admission, the real
                // synchronous framework call, and its return. A refused nested
                // operation is known no-I/O, never a fabricated unknown event.
                executing=true
                defer {executing=false;sinkInvoked=false}
                guard willRequest(),owner.recordRequested(ticket,at:host) else {
                    _=owner.abandonUnrequested(ticket);return false
                }
                sinkInvoked=true;sink()
                let returned=returnedAt();sinkInvoked=false
                return owner.recordReturned(ticket,callbackHost:returned,handledHost:returned)
            }
#endif
        case .unscoped: rejectNoIO("unscopedInsideAuthority",at:host);return false
        case .rejected: return false
        case .owned(let t):
            guard checkClock(host),phase == .active,!executing,outstanding == t,
                  t.authority == id,t.session == session,t.intent == current?.run,host>=t.generatedHost,
                  (t.command != .take || current.map({host<$0.deadline}) == true),
                  var p=peers[t.role.index],p.generation == t.generation else {
                rejectNoIO("requestAuthorityRejected",at:host);return false
            }
            executing=true
            // Contract: pure synchronous admission/ledger only. Callers must
            // cancel/release AFTER request returns and explicit discard.
            let admitted=willRequest()
            guard admitted,phase == .active,outstanding == t else {
                executing=false;rejectNoIO("pureLedgerAdmissionRejected",at:host);return false
            }
            p.requested[t.command]+=1;peers[t.role.index]=p
            if t.command == .take {current?.takes[t.role.index]+=1}
            requestTotal+=1
            if let i=outstandingEventIndex {events[i].state = .requested;events[i].requestedHost=host}
            sinkInvoked=true;sink()
            let returnedHost=returnedAt();sinkInvoked=false;executing=false
            // Return is known even if a local reentrant refusal closed the port.
            // An explicit physical unknown observation remains sticky.
            if var returnedPeer=peers[t.role.index] {
                returnedPeer.returned[t.command]+=1;peers[t.role.index]=returnedPeer
            }
            if let i=outstandingEventIndex {
                if events[i].state != .unknown {events[i].state = .returned}
                events[i].returnedHost=returnedHost.isFinite ? returnedHost : nil
                events[i].returnedClockValid=returnedHost.isFinite && returnedHost>=lastHost
            }
            outstanding=nil;outstandingEventIndex=nil
            guard checkClock(returnedHost) else {return false}
            return phase == .active
        }
    }
    @discardableResult func finishIntent(runID:UUID,at host:Double)->Bool {
        onMain()
        guard checkClock(host),phase == .active,!executing,outstanding == nil,
              let i=current,i.run == runID,Role.allCases.allSatisfy({i.takes[$0.index]==1}) else {return false}
        intentHistory.append(IntentSummary(run:runID,started:i.started,deadline:i.deadline,finished:host))
        current=nil;return true
    }
    func close(reason:String,at host:Double) {
        onMain()
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if physicalOwner != nil {closeContinuousLocally(reason:.cancelled,at:host);return}
#endif
        guard phase != .quarantined else {return}
        if executing && sinkInvoked {observeUnknown(reason:"closeWhileSinkReturnUnobserved_"+reason,at:host);return}
        discardOutstanding(at:host,reason:"knownUnrequestedAtClose")
        guard phase == .active else {return}
        guard checkClock(host) else {return}
        phase = .closed
        self.reason=(current?.takes.contains(where:{$0>0}) == true ? "closedAfterKnownTake_finalizationUnverified_" : "cleanClosed_")+reason
    }
    // O(events) inert serialization is deliberately lazy and never used by the
    // generated/request/return critical path. No live capabilities are exported.
    var evidence:[String:Any] {
        onMain()
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if physicalOwner != nil {return ["schema":"coscam-continuous-write-authority-v1",
            "continuousOwner":continuousEvidence as Any? ?? NSNull(),"bootstrapLedger":sealedBootstrapEvidence as Any? ?? NSNull(),
            "physicalOwnerAdoptionVerified":true,"singleLiveAdmissionLedger":true,"liveTicketsExported":false,
            "opticalVerified":false,"rechargeVerified":false]}
#endif
        return ["schema":"coscam-ordinary-write-authority-v2","authorityID":id.uuidString,
            "sessionID":session.uuidString,"phase":phase.rawValue,"reason":reason as Any? ?? NSNull(),
            "originalLogicalStartedHost":originalLogicalStartedHost,"originalLogicalDeadlineHost":originalLogicalDeadlineHost,
            "activeRunID":current?.run.uuidString as Any? ?? NSNull(),"activeIntentStartedHost":current?.started as Any? ?? NSNull(),
            "activeIntentDeadlineHost":current?.deadline as Any? ?? NSNull(),"unknownObservations":unknownObservations,
            "localNoIORefusals":localRefusals,"lastLocalRefusal":lastRefusal.map{["reason":$0.reason,"observedHost":$0.observedHost as Any? ?? NSNull()]} as Any? ?? NSNull(),
            "accountingIntegrity":accountingIntegrity,"requestTotal":requestTotal,
            "writersQuiet":outstanding == nil && !executing,
            "finishedIntents":intentHistory.map{["runID":$0.run.uuidString,"startedHost":$0.started,"deadlineHost":$0.deadline,"finishedHost":$0.finished,"requestedTakes":2]},
            "commands":events.map{$0.evidence},"peers":Role.allCases.map{role -> [String:Any] in
                guard let p=peers[role.index] else {return ["role":role.rawValue,"bound":false]}
                return ["role":role.rawValue,"bound":true,"deviceID":p.device.uuidString,"generation":p.generation.uuidString,
                    "clockOrigin":p.origin as Any? ?? NSNull(),"generated":p.generated.evidence,"requested":p.requested.evidence,
                    "returned":p.returned.evidence,"discardedBeforeRequest":p.discarded,"unknown":p.unknown,
                    "rejectedGeneratedCapabilities":p.rejectedGenerated]
            },"policyScope":"existing bounded ordinary trial only; unchanged2shot/15physical/512ASCII; logical intent deadline gates Take only",
            "requestReturnScope":"synchronous CB API call/return, not device ACK or optical pulse",
            "writersQuietScope":"local generated/request/return only; settings ACK and camera final outcome require separate guards",
            "finishIntentScope":"write retirement only; durable ordinary-finalization remains separate",
            "transportGenerationAtomicWithPort":false,"physicalOwnerAdoptionVerified":false,
            "deviceAcknowledgementsInScope":false,"liveTicketsExported":false,"rechargeVerified":false,"opticalVerified":false]
    }
}

#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
enum A2ContinuousAPIFactStatus:String {case notIssued,pending,joined,unqualified}
struct A2ContinuousFinishDraft {
    let id:UUID,runID:UUID,sessionID:UUID,photoSucceeded:Bool
    fileprivate init(run:UUID,session:UUID,photo:Bool){id=UUID();runID=run;sessionID=session;photoSucceeded=photo}
}
struct A2ContinuousFinishResult {
    let photoSucceeded:Bool,leaseEligible:Bool,knownClosed:Bool,pendingAPIFact:Bool,reason:String
}
// File-private construction binds this one observed host/role to the exact
// coordinator, physical owner, current shot, committed plan and proof instance.
// It carries no ticket and grants no write by itself.
struct A2ContinuousTakeFacts {
    fileprivate let authority:ObjectIdentifier,owner:ObjectIdentifier,proof:ObjectIdentifier
    fileprivate let role:A2OrdinaryWriteAuthority.Role,host:Double
    fileprivate let shot:PhysicalOwner.Shot,plan:PhysicalOwner.Plan,facts:PhysicalOwner.FreshFacts
}

struct A2ContinuousRoleProjection {
    let permit:A2OrdinarySession.RolePermit
    let maximumOrdinal:Int
    fileprivate init(_ p:A2OrdinarySession.RolePermit,maximumOrdinal:Int){permit=p;self.maximumOrdinal=maximumOrdinal}
}
@MainActor private enum A2ContinuousOwnerRegistry {
    static var sessions:[UUID:A2OrdinaryWriteAuthority]=[:]
    static var pairs:[String:UUID]=[:]
    static var devices:[String:UUID]=[:]
    static var deviceSessions:[UUID:UUID]=[:]
    static func deviceKey(_ a:UUID,_ b:UUID)->String {[a.uuidString,b.uuidString].sorted().joined(separator:"/")}
    static func key(_ peers:[PhysicalOwner.Peer])->String {peers.map{$0.generation.uuidString}.sorted().joined(separator:"/")}
}
extension A2OrdinaryWriteAuthority {
    func enableContinuousScope(_ scope:A2ContinuousResearchScope)->Bool {
        onMain();guard continuousResearchScope==nil,scope.sessionID==session,
              scope.originalColdStartedHost==originalLogicalStartedHost,peers.allSatisfy({$0==nil}),events.isEmpty else {return false}
        continuousResearchScope=scope;return true
    }
    func continuousBeginLogicalIntent(runID:UUID,workflowOwner:QualifiedWorkOwner,started:Double,at host:Double,
        retainedLinkObservation:A2RetainedPairLinkObservation?=nil)->Bool {
        onMain();guard continuousResearchScope != nil,started.isFinite,started<=host else {return false}
        return MainActor.assumeIsolated {
            if let owner=physicalOwner {
                guard continuousFinishDraft==nil,!executing,outstanding==nil,
                      continuousReserved.allSatisfy({$0==nil}),continuousNoPhotoDeferral==nil,
                      !continuousFactDispositions.values.contains(.pending),
                      A2ContinuousOwnerRegistry.sessions[session] === self,
                      A2ContinuousOwnerRegistry.deviceSessions[primaryID]==session,
                      A2ContinuousOwnerRegistry.deviceSessions[secondaryID]==session else {return false}
                owner.tick(at:host)
                let intent:PhysicalOwner.Intent?
                if owner.phase == .linkedWarmUnowned {
                    guard let link=retainedLinkObservation,link.authority==ObjectIdentifier(self),link.session==session,
                          link.checkedHost==host,link.primaryGeneration==peers[0]?.generation,
                          link.secondaryGeneration==peers[1]?.generation,link.primaryOrigin==peers[0]?.origin,
                          link.secondaryOrigin==peers[1]?.origin,
                          link.physicalDeadline==continuousResearchScope?.physicalDeadlineHost else {return false}
                    intent=owner.beginRetainedLogicalIntent(run:runID,owner:workflowOwner.id,
                        cameraEpoch:workflowOwner.epoch.configuration,logicalStartedHost:started,at:host,
                        admission:A2RetainedLinkAdmission(owner:owner,at:host))
                } else {
                    intent=owner.beginIntent(run:runID,owner:workflowOwner.id,cameraEpoch:workflowOwner.epoch.configuration,
                        logicalStartedHost:started,at:host)
                }
                guard let intent else {return false}
                continuousPendingRun=intent.run;continuousPendingStarted=intent.started
                continuousWorkflowOwner=workflowOwner;continuousProof=nil;continuousOwnerShot=nil;continuousOwnerPlan=nil
                continuousClosedCleanup=nil;continuousClosedVerified=false
                return true
            }
            guard !bootstrapSealAttempted,current?.run==runID,current?.started==started else {return false}
            continuousPendingRun=runID;continuousPendingStarted=started;continuousWorkflowOwner=workflowOwner
            let key=A2ContinuousOwnerRegistry.deviceKey(primaryID,secondaryID)
            if !continuousRegistryClaimed {
                guard A2ContinuousOwnerRegistry.sessions[session]==nil else {phase = .closed;reason="existingRegistrySession";return false}
                let priorIDs=Set([primaryID,secondaryID].compactMap{A2ContinuousOwnerRegistry.deviceSessions[$0]})
                if !priorIDs.isEmpty {
                    // Stage R2 supports exact-pair replacement only. Even a clean
                    // mixed pair needs a separate multi-predecessor policy; it
                    // cannot erase an old device's unknown history by pairing C.
                    guard priorIDs.count==1,let priorID=priorIDs.first,
                          let prior=A2ContinuousOwnerRegistry.sessions[priorID],prior !== self,
                          Set([prior.primaryID,prior.secondaryID])==Set([primaryID,secondaryID]),
                          A2ContinuousOwnerRegistry.devices[key]==priorID else {
                        phase = .closed;reason="overlappingMixedPairReplacementUnsupported";return false
                    }
                    guard prior.reserveContinuousReplacement(newSession:session) else {phase = .closed;reason="predecessorOutcomeOrDisconnectUnverified";return false}
                    continuousPredecessor=prior
                }
                A2ContinuousOwnerRegistry.devices[key]=session
                A2ContinuousOwnerRegistry.deviceSessions[primaryID]=session;A2ContinuousOwnerRegistry.deviceSessions[secondaryID]=session
                A2ContinuousOwnerRegistry.sessions[session]=self;continuousRegistryClaimed=true
            }
            return true
        }
    }
    func continuousIntentDeadline(runID:UUID)->Double? {
        onMain();return MainActor.assumeIsolated {
            if let intent=physicalOwner?.currentIntent,intent.run==runID {return intent.deadline}
            guard continuousPendingRun==runID,let started=continuousPendingStarted,let scope=continuousResearchScope else {return nil}
            return min(started+15,scope.physicalDeadlineHost)
        }
    }
    func continuousRemainingSpacing(at host:Double)->Double {
        onMain();guard host.isFinite else {return 1}
        return continuousLastCompletedHost.map{max(0,1-(host-$0))} ?? 0
    }
    func continuousOwnsRun(_ runID:UUID)->Bool {
        onMain();return MainActor.assumeIsolated {
            continuousPendingRun==runID || continuousAPICaps[runID] != nil || physicalOwner?.retired.contains{$0.intent.run==runID}==true
        }
    }
    func continuousSpacingReady(runID:UUID,at host:Double)->Bool {
        onMain();guard continuousPendingRun==runID,host.isFinite else {return false}
        return continuousLastCompletedHost.map {host >= $0 && host-$0>=1} ?? true
    }
    func continuousPairCurrent(primary:UUID,secondary:UUID,at host:Double)->Bool {
        onMain();guard let scope=continuousResearchScope,host.isFinite,host<scope.physicalDeadlineHost,
            peers[0]?.generation==primary,peers[1]?.generation==secondary else {return false}
        return MainActor.assumeIsolated {
            if let owner=physicalOwner {return (owner.phase == .idle || owner.phase == .linkedWarmUnowned || owner.phase == .preparing || owner.phase == .armed) && owner.currentIntent.map({host < $0.deadline}) != false}
            return phase == .active && !bootstrapSealAttempted
        }
    }
    func continuousNumeric(role:Role,snapshot:A2OfficialTransportSession.NumericAdoptionSnapshot,at host:Double) {
        onMain();MainActor.assumeIsolated {
            guard let owner=physicalOwner else {return}
            _=owner.offerNumeric(role:role == .primary ? .primary:.secondary,generation:snapshot.generation,
                sequence:snapshot.sequence,value:snapshot.value,callbackHost:snapshot.callbackHost,at:host)
        }
    }
    // Provider evaluation must finish BEFORE any caller's mutating transport
    // borrow. This is an inert per-call observation, not a reservation/cache.
    func continuousTakeFacts(role:Role,at host:Double)->A2ContinuousTakeFacts? {
        onMain();return MainActor.assumeIsolated {
            guard host.isFinite,!executing,
                  A2ContinuousOwnerRegistry.deviceSessions[primaryID]==session,
                  A2ContinuousOwnerRegistry.deviceSessions[secondaryID]==session,
                  let owner=physicalOwner,let shot=continuousOwnerShot,owner.currentShot==shot,
                  let plan=continuousOwnerPlan,let proof=continuousProof,
                  let facts=proof.currentFacts(at:host),facts.checkedHost==host else {return nil}
            return .init(authority:ObjectIdentifier(self),owner:ObjectIdentifier(owner),proof:ObjectIdentifier(proof),
                role:role,host:host,shot:shot,plan:plan,facts:facts)
        }
    }
    // Borrow-safe: only immutable observed facts and reference-owner state. Never
    // re-enter the camera/provider, flash, peer or either value transport here.
    func continuousReserveTake(_ snapshot:A2ContinuousTakeFacts?,role:Role,at host:Double)->Bool {
        onMain();return MainActor.assumeIsolated {
            guard let snapshot,host.isFinite,snapshot.authority==ObjectIdentifier(self),
                  snapshot.role==role,snapshot.host==host,snapshot.facts.checkedHost==host else {return false}
            guard !executing else {closeContinuousLocally(reason:.badCompletion,at:host);return false}
            guard A2ContinuousOwnerRegistry.deviceSessions[primaryID]==session,
                  A2ContinuousOwnerRegistry.deviceSessions[secondaryID]==session else {
                closeContinuousLocally(reason:.badCompletion,at:host);return false
            }
            guard let owner=physicalOwner,snapshot.owner==ObjectIdentifier(owner),
                  let shot=continuousOwnerShot,owner.currentShot==shot,shot==snapshot.shot,
                  let plan=continuousOwnerPlan,plan==snapshot.plan,
                  let proof=continuousProof,snapshot.proof==ObjectIdentifier(proof) else {return false}
            guard continuousReserved[role.index]==nil else {owner.closeContinuation(.badCompletion,at:host);return false}
            let r:PhysicalOwner.Role=role == .primary ? .primary:.secondary
            let ticket=owner.authorizeTake(shot.permits[role.index],plan:plan,at:host,facts:snapshot.facts)
            continuousReserved[role.index]=ticket;return ticket != nil
        }
    }
    func continuousReserveGeneration(role:Role,command:Command,at host:Double)->Bool {
        if case .allow=continuousGenerationAdmission(role:role,command:command,at:host) {return true}
        return false
    }
    func continuousGenerationAdmission(role:Role,command:Command,at host:Double)->A2OfficialTransportSession.GenerationAdmission {
        onMain();return MainActor.assumeIsolated {
            // Generic transport callbacks must never invoke a Take provider.
            guard command != .take else {return .rejected}
            guard !executing else {closeContinuousLocally(reason:.badCompletion,at:host);return .rejected}
            guard A2ContinuousOwnerRegistry.deviceSessions[primaryID]==session,
                  A2ContinuousOwnerRegistry.deviceSessions[secondaryID]==session else {
                closeContinuousLocally(reason:.badCompletion,at:host);return .rejected
            }
            guard let owner=physicalOwner else {
                guard command != .take else {rejectNoIO("takeBeforePhysicalOwnerSeal",at:host);return .rejected}
                let admitted=continuousResearchScope != nil && phase == .active && !bootstrapSealAttempted &&
                    continuousWorkflowOwner != nil && peers[role.index]?.origin != nil &&
                    (continuousPredecessor?.continuousVerifiedPredecessorFrontier() ?? true)
                return admitted ? .allow:.rejected
            } // live exact bootstrap only, never missing/retired coordinator
            let r:PhysicalOwner.Role=role == .primary ? .primary:.secondary
            guard continuousReserved[role.index]==nil else {owner.closeContinuation(.badCompletion,at:host);return .rejected}
            let ticket:PhysicalOwner.Ticket?
            switch command {
            case .time:
                switch owner.authorizeTimeDecision(role:r,at:host) {
                case .authorized(let value):ticket=value
                case .expired(let sequence,let callback,let expiry,let checked):
                    return .expiredOrdinaryTime(sequence:sequence,callbackHost:callback,expiryHost:expiry,checkedHost:checked)
                case .rejected:return .rejected
                }
            case .take:return .rejected // typed pre-borrow facts path only; no provider fallback
            case .sync,.initialTime,.mode,.power:
                owner.closeContinuation(.badCompletion,at:host);return .rejected // no setup repeat after seal
            }
            continuousReserved[role.index]=ticket;return ticket != nil ? .allow:.rejected
        }
    }
    func sealContinuousBootstrap(primary:A2OfficialTransportSession.NumericAdoptionSnapshot,
        secondary:A2OfficialTransportSession.NumericAdoptionSnapshot,primaryACK:Bool,secondaryACK:Bool,
        proof:A2ContinuousPreparationProof,at host:Double)->A2OrdinarySession.Shot? {
        onMain();return MainActor.assumeIsolated {
            guard let scope=continuousResearchScope,continuousPendingRun==proof.runID,
                  continuousWorkflowOwner==proof.workflowOwner,let logical=continuousPendingStarted,
                  let facts=proof.currentFacts(at:host),continuousSpacingReady(runID:proof.runID,at:host) else {return nil}
            if physicalOwner == nil {
                guard !bootstrapSealAttempted,!executing,outstanding==nil,phase == .active,
                      accountingIntegrity,unknownObservations==0,primaryACK,secondaryACK,!primary.pending,!secondary.pending else {return nil}
                bootstrapSealAttempted=true
                let snapshots=[primary,secondary]
                var baselines:[PhysicalOwner.Counts]=[],numeric:[PhysicalOwner.NumericBaseline]=[],physicalPeers:[PhysicalOwner.Peer]=[]
                for i in 0..<2 {
                    guard let p=peers[i],p.generation==snapshots[i].generation,p.origin==snapshots[i].originHost,p.connectRequestCount==1,
                          snapshots[i].deadlineHost==scope.physicalDeadlineHost,
                          p.generated.sync==1,p.requested.sync==1,p.returned.sync==1,
                          p.generated.initialTime==1,p.requested.initialTime==1,p.returned.initialTime==1,
                          p.requested.mode==1,p.returned.mode==1,p.requested.power==1,p.returned.power==1,
                          p.generated.take==0,p.unknown==0,
                          Command.allCases.allSatisfy({p.requested[$0]==p.returned[$0]}) else {phase = .closed;return nil}
                    let gen=Command.allCases.reduce(0){$0+p.generated[$1]},req=Command.allCases.reduce(0){$0+p.requested[$1]}
                    guard gen==req+p.discarded,let g=UInt64(exactly:gen),let r=UInt64(exactly:req),let d=UInt64(exactly:p.discarded),
                          snapshots[i].timeWrites==p.requested.initialTime+p.requested.time else {phase = .closed;return nil}
                    var counts=PhysicalOwner.Counts();counts.generated=g;counts.requested=r;counts.discarded=d
                    counts.sync=1;counts.initialTime=1;counts.time=UInt64(p.requested.initialTime+p.requested.time)
                    counts.otherSetup=UInt64(p.requested.mode+p.requested.power);counts.numeric=snapshots[i].sequence
                    baselines.append(counts);numeric.append(.init(sequence:snapshots[i].sequence,value:snapshots[i].value))
                    physicalPeers.append(.init(device:p.device,generation:p.generation,clockOrigin:snapshots[i].originHost))
                }
                let key=A2ContinuousOwnerRegistry.key(physicalPeers)
                guard A2ContinuousOwnerRegistry.pairs[key]==nil else {phase = .closed;return nil}
                let policy=PhysicalOwner.Policy(lifetime:120,intentLifetime:15,idleLifetime:8,replyLifetime:0.050,
                    maximumIntents:8,lifetimeWritesPerRole:16384,maintenancePerIntent:512,idleMaintenancePerInterval:512)
                guard let owner=PhysicalOwner(session:session,peers:physicalPeers,physicalStartedHost:scope.originalColdStartedHost,
                    at:host,alreadySpent:baselines,numericBaseline:numeric,
                    alreadySpentIdleMaintenance:baselines.map{$0.time-$0.initialTime},controlWritesQuiescent:true,policy:policy),
                      owner.beginIntent(run:proof.runID,owner:proof.workflowOwner.id,cameraEpoch:proof.workflowOwner.epoch.configuration,
                        logicalStartedHost:logical,at:host) != nil else {phase = .closed;return nil}
                // Pure construction and first-intent admission precede the
                // one irreversible predecessor-consumption step. Publication
                // below is one synchronous Main transaction with no callbacks.
                if let prior=continuousPredecessor,
                   !prior.consumeContinuousReplacement(newSession:session,newPeers:physicalPeers,at:host) {phase = .closed;return nil}
                sealedBootstrapEvidence=evidence // only pre-seal, no recursion while physicalOwner nil
                physicalOwner=owner;A2ContinuousOwnerRegistry.pairs[key]=session;A2ContinuousOwnerRegistry.sessions[session]=self
                current=nil // immutable archived bootstrap; no second admission ledger after seal
            }
            guard let owner=physicalOwner,let intent=owner.currentIntent,intent.run==proof.runID,
                  let shot=owner.bindShot(intent,at:host,facts:facts),let projected=A2OrdinarySession.compatibilityShot(shot) else {return nil}
            continuousProof=proof;continuousOwnerShot=shot;continuousOwnerPlan=nil;return projected
        }
    }
    func continuousRoleProjection(_ role:Role)->A2ContinuousRoleProjection? {
        onMain();return MainActor.assumeIsolated {
            guard let shot=continuousOwnerShot,let legacy=A2OrdinarySession.compatibilityShot(shot),physicalOwner?.currentShot==shot else {return nil}
            return .init(role == .primary ? legacy.primaryPermit:legacy.secondaryPermit,
                maximumOrdinal:Int(physicalOwner!.policy.maximumIntents))
        }
    }
    func continuousMatches(_ shot:A2OrdinarySession.Shot)->Bool {
        onMain();return MainActor.assumeIsolated {
            guard let live=continuousOwnerShot,physicalOwner?.currentShot==live,
                  let p=A2OrdinarySession.compatibilityShot(live) else {return false};return p==shot
        }
    }
    func continuousBindPlan(_ capture:A2OpticalCapture,photoID:Int64,at host:Double)->Bool {
        onMain();return MainActor.assumeIsolated {
            guard let owner=physicalOwner,let shot=continuousOwnerShot,owner.currentShot==shot,
                  let committed=capture.committedPhasePlan,let facts=continuousProof?.currentFacts(at:host),
                  let binding=capture.continuousCameraBinding,binding.runID==shot.intent.run,
                  binding.photoID==photoID,binding.preparationOwner==continuousWorkflowOwner,
                  binding.workflowOwner.epoch==binding.preparationOwner.epoch,
                  (binding.workflowOwner.id==binding.preparationOwner.id || binding.workflowOwner.ancestorIDs.contains(binding.preparationOwner.id)),
                  let selected=committed.targetSelection else {return false}
            let plan=PhysicalOwner.Plan(id:committed.planID,cameraEpoch:shot.intent.cameraEpoch,
                origin:committed.originHost,readback:committed.readbackHost,boundary:committed.boundaryPlan.boundaryHost,target:committed.targetHost,
                framePeriod:committed.boundaryPlan.snapshot.period,tags:[selected.primaryTag,selected.secondaryTag])
            guard owner.bindCommittedPlan(plan,shot:shot,at:host,facts:facts) else {return false}
            continuousOwnerPlan=plan;return true
        }
    }
    func continuousIssueAPI(_ capture:A2OpticalCapture,at host:Double)->Bool {
        onMain();return MainActor.assumeIsolated {
            guard let owner=physicalOwner,let shot=continuousOwnerShot,let plan=continuousOwnerPlan,
                  let binding=capture.continuousCameraBinding,binding.runID==shot.intent.run,
                  binding.preparationOwner==continuousWorkflowOwner,
                  let cap=owner.issueAPICapability(shot,plan:plan,candidate:ExternalFlash.continuousCandidateIdentity,
                    photoID:binding.photoID,captureGeneration:binding.captureGeneration,at:host),
                  capture.installContinuousAPICapability(cap,binding:binding) else {return false}
            continuousAPICaps[binding.runID]=cap;continuousFactDispositions[binding.runID] = .pending;return true
        }
    }
    func continuousAPIFactStatus(runID:UUID)->A2ContinuousAPIFactStatus {
        onMain();return MainActor.assumeIsolated {
            guard let owner=physicalOwner else {return .notIssued}
            if continuousFactDispositions[runID] == .pending,let fact=continuousAPICaps[runID]?.recordedFact {
                continuousReceiveAPIFact(fact)
            }
            for fact in owner.apiFacts where fact.binding.shot.intent.run==runID {
                if continuousFactDispositions[runID] == nil {continuousFactDispositions[runID] = fact.outcome == .returned ? .joined:.unqualified}
            }
            return continuousFactDispositions[runID] ?? .notIssued
        }
    }
    func continuousNoPhotoCloseDeferral(runID: UUID, workflowOwner: QualifiedWorkOwner,
        at host: Double) -> PhysicalOwner.NoPhotoCloseDeferral? {
        onMain(); return MainActor.assumeIsolated {
            guard continuousResearchScope != nil, continuousPendingRun == runID,
                  continuousWorkflowOwner == workflowOwner, continuousProof != nil,
                  continuousFinishDraft == nil, continuousOwnerPlan == nil,
                  !continuousWritersRetired, !executing, outstanding == nil,
                  continuousReserved.allSatisfy({ $0 == nil }),
                  continuousAPICaps[runID] == nil, continuousFactDispositions[runID] == nil,
                  A2ContinuousOwnerRegistry.deviceSessions[primaryID] == session,
                  A2ContinuousOwnerRegistry.deviceSessions[secondaryID] == session,
                  let owner=physicalOwner, let shot=continuousOwnerShot,
                  owner.currentShot == shot, shot.intent.run == runID else { return nil }
            guard continuousNoPhotoDeferral == nil,
                  let token=owner.noPhotoCloseDeferral(for: shot, workflowOwner: workflowOwner.id,
                    cameraEpoch: workflowOwner.epoch.configuration, at: host) else {return nil}
            continuousNoPhotoDeferral=token
            return token
        }
    }
    func continuousConsumeNoPhotoClose(_ token:PhysicalOwner.NoPhotoCloseDeferral,
        runID:UUID,proof:A2ContinuousAbortProof)->Bool {
        onMain()
        return MainActor.assumeIsolated {
        guard continuousNoPhotoDeferral == token,!continuousNoPhotoDeferralConsumed,
              token.sessionID==session,token.runID==runID,
              physicalOwner?.noPhotoClosePending == token,
              !continuousWritersRetired else {return false}
        // Consume exactly once, including failed cleanup. No retry can reopen authority.
        continuousNoPhotoDeferralConsumed=true
        return continuousAbortBeforeRole(runID:runID,proof:proof)
        }
    }
    func continuousNoPhotoColdReady(_ token:PhysicalOwner.NoPhotoCloseDeferral,runID:UUID)->Bool {
        onMain()
        return continuousNoPhotoDeferral == token && continuousNoPhotoDeferralConsumed &&
            token.runID==runID && continuousKnownClosedAndDisconnected()
    }
    var continuousNoPhotoClosingEvidence:[[String:Any]] {onMain();return continuousClosingWitness?.evidence ?? []}
    func continuousReceiveAPIFact(_ fact:PhysicalAPIInvocationCapability.Fact) {
        onMain();MainActor.assumeIsolated {
            guard let owner=physicalOwner else {return}
            let status=owner.receiveAPIFact(fact,handledHost:CaptureTiming.now)
            switch status {
            case .recordedCurrent,.recordedHistorical:continuousFactDispositions[fact.binding.shot.intent.run] = .joined
            case .recordedUnqualified,.foreign:continuousFactDispositions[fact.binding.shot.intent.run] = .unqualified
            case .duplicate:break
            }
            continuousReevaluateClosedIfWritersRetired()
        }
    }
    static func continuousReceiveRetainedAPIFact(_ fact:PhysicalAPIInvocationCapability.Fact) {
        dispatchPrecondition(condition:.onQueue(.main));MainActor.assumeIsolated {
            A2ContinuousOwnerRegistry.sessions[fact.binding.shot.intent.physicalSession]?.continuousReceiveAPIFact(fact)
        }
    }
    func prepareContinuousFinish(runID:UUID,proof:A2ContinuousCompletionProof)->A2ContinuousFinishDraft? {
        onMain();return MainActor.assumeIsolated {
            guard continuousFinishDraft==nil,proof.runID==runID,proof.workflowOwner==continuousWorkflowOwner,
                  proof.outcome.verified,proof.cleanup.ownerCurrent,proof.cleanup.cameraRestored,
                  proof.cleanup.intentRestored,proof.cleanup.registryEmpty,proof.cleanup.writersQuiet,
                  continuousAPIFactStatus(runID:runID) == .joined,
                  physicalOwner?.retainedShotForEvidence?.intent.run==runID else {return nil}
            let draft=A2ContinuousFinishDraft(run:runID,session:session,photo:true);continuousFinishDraft=draft;return draft
        }
    }
    func commitContinuousFinish(_ draft:A2ContinuousFinishDraft,proof:A2ContinuousCompletionProof)->A2ContinuousFinishResult {
        onMain();return MainActor.assumeIsolated {
            let photo=proof.outcome.verified
            guard continuousFinishDraft?.id==draft.id,draft.sessionID==session,draft.runID==proof.runID,
                  proof.workflowOwner==continuousWorkflowOwner,proof.cleanup.verified,
                  let owner=physicalOwner,let shot=owner.retainedShotForEvidence else {
                return .init(photoSucceeded:photo,leaseEligible:false,knownClosed:false,pendingAPIFact:continuousAPIFactStatus(runID:proof.runID) == .pending,reason:"durableCompletionProofRejected")
            }
            let finalized=owner.finish(shot,at:CaptureTiming.now,outcome:proof.outcome,cleanup:proof.cleanup)
            if !finalized {_=owner.reconcileSavedPhotoAfterKnownLeaseEnd(shot,outcome:proof.outcome,cleanup:proof.cleanup)}
            continuousPhotoSuccessByRun[proof.runID]=photo;continuousFinishDraft=nil
            continuousClosedCleanup=proof.cleanup // verified last intent; rechecked with actual owner/write quiet at later idle close
            if finalized {continuousLastCompletedHost=CaptureTiming.now}
            return .init(photoSucceeded:photo,leaseEligible:finalized && owner.phase == .idle,
                knownClosed:owner.phase == .closed,pendingAPIFact:false,reason:finalized ? "photoCommitted":"photoFactsRetainedLeaseUnavailable")
        }
    }
    func continuousFinalReceiptFailed(runID:UUID) {
        onMain();continuousClosedVerified=false;continuousClosedCleanup=nil;phase = .quarantined
        reason="durableFinalReceiptFailed";closeContinuousLocally(reason:.badCompletion,at:CaptureTiming.now)
    }
    private func closeContinuousLocally(reason:PhysicalOwner.Stop,at host:Double) {
        MainActor.assumeIsolated {
            guard let owner=physicalOwner else {return}
            owner.closeContinuation(reason,at:host) // already accounts known unrequested discards
            // These are only adapter cache references, not a second ledger.
            // Requested/unknown facts remain in the same physical owner.
            for i in continuousReserved.indices {
                guard let ticket=continuousReserved[i] else {continue}
                if owner.abandonUnrequested(ticket) || !owner.outstandingTicketsForEvidence.contains(where:{$0.id==ticket.id}) {
                    continuousReserved[i]=nil
                }
            }
        }
    }
    func continuousObserveConnectRequest(role:Role,generation:UUID)->Bool {
        onMain();guard continuousResearchScope != nil,physicalOwner==nil,phase == .active,
              var p=peers[role.index],p.generation==generation,p.connectRequestCount==0,p.origin==nil else {return false}
        p.connectRequestCount=1;peers[role.index]=p;return true
    }
    func continuousConnectionRequestCount(_ role:Role)->Int {onMain();return peers[role.index]?.connectRequestCount ?? 0}
    func continuousRoleDidConnect(_ role:Role)->Bool {onMain();return peers[role.index]?.origin != nil}
    func continuousKnownGeneration(_ role:Role)->UUID? {onMain();return peers[role.index]?.generation}
    func continuousAttachClosingWitness(_ witness:A2ClosingPairWitness) {
        onMain();continuousClosingWitness=witness
        witness.onObservation = { [weak self] in
            self?.continuousReevaluateClosedIfWritersRetired();self?.continuousClosingObservation?()
        }
    }
    // Called only at the end of actual ExternalFlash.release after local writer
    // delegates, transports, work items and live owner references are retired.
    func continuousWriteOwnersRetired() {
        onMain();continuousWritersRetired=true
        continuousReevaluateClosedIfWritersRetired()
    }
    func continuousReevaluateClosedIfWritersRetired() {
        onMain();guard continuousWritersRetired else {return}
        MainActor.assumeIsolated {
            if let owner=physicalOwner,!continuousWarmUnenteredRuns.isEmpty,
               owner.verifyClosedAfterUnenteredIntent(connectionOwnershipCleared:true) {
                continuousClosedVerified=true;return
            }
            guard let cleanup=continuousClosedCleanup,cleanup.verified else {return}
            if let owner=physicalOwner {continuousClosedVerified=owner.verifyClosedCleanup(cleanup,connectionOwnershipCleared:true)}
            else {continuousClosedVerified=phase == .closed && unknownObservations==0 && accountingIntegrity &&
                outstanding==nil && !executing && peers.compactMap{$0}.allSatisfy{p in p.generated.take==0 && Command.allCases.allSatisfy{c in p.requested[c]==p.returned[c]}}}
        }
        continuousReleaseUnusedReservationIfKnown()
    }
    private func continuousKnownClosedAndDisconnected()->Bool {
        onMain();return MainActor.assumeIsolated {
            guard continuousClosedVerified,continuousClosingWitness?.pairedDisconnected == true else {return false}
            if let owner=physicalOwner {return owner.phase == .closed}
            return phase == .closed && unknownObservations==0
        }
    }
    private func continuousVerifiedPredecessorFrontier()->Bool {
        onMain();var cursor:A2OrdinaryWriteAuthority?=self;var seen=Set<UUID>()
        while let value=cursor {
            guard seen.insert(value.session).inserted,value.continuousKnownClosedAndDisconnected() else {return false}
            if value.physicalOwner != nil {return true}
            cursor=value.continuousPredecessor
        }
        return true
    }
    private func reserveContinuousReplacement(newSession:UUID)->Bool {
        continuousReleaseUnusedReservationIfKnown()
        guard continuousVerifiedPredecessorFrontier(),continuousReplacementReservedSession==nil else {return false}
        continuousReplacementReservedSession=newSession;return true
    }
    private func continuousReleaseUnusedReservationIfKnown() {
        onMain();guard physicalOwner==nil,continuousKnownClosedAndDisconnected(),let prior=continuousPredecessor,
              prior.continuousReplacementReservedSession==session else {return}
        prior.continuousReplacementReservedSession=nil // known no-Take/no-API, actual disconnect; never automatic photo/reconnect
    }
    private func consumeContinuousReplacement(newSession:UUID,newPeers:[PhysicalOwner.Peer],at host:Double)->Bool {
        onMain();return MainActor.assumeIsolated {
            guard continuousKnownClosedAndDisconnected(),continuousReplacementReservedSession==newSession else {return false}
            if let owner=physicalOwner {
                return owner.consumeReplacement(session:newSession,peers:newPeers,at:host,
                    physicalReconnectObserved:continuousClosingWitness?.pairedDisconnected == true)
            }
            // A fully verified no-photo bootstrap can precede the next manual
            // attempt; a prior actual physical owner is still consumed once.
            if let prior=continuousPredecessor {
                if prior.continuousReplacementReservedSession==nil {guard prior.reserveContinuousReplacement(newSession:newSession) else {return false}}
                return prior.consumeContinuousReplacement(newSession:newSession,newPeers:newPeers,at:host)
            }
            return true
        }
    }
    static func continuousColdReadiness(primary:UUID,secondary:UUID)->Bool {
        dispatchPrecondition(condition:.onQueue(.main));return MainActor.assumeIsolated {
            let key=A2ContinuousOwnerRegistry.deviceKey(primary,secondary)
            let ids=Set([primary,secondary].compactMap{A2ContinuousOwnerRegistry.deviceSessions[$0]})
            if ids.isEmpty {return true}
            guard ids.count==1,let id=ids.first,let prior=A2ContinuousOwnerRegistry.sessions[id],
                  A2ContinuousOwnerRegistry.devices[key]==id,
                  Set([prior.primaryID,prior.secondaryID])==Set([primary,secondary]) else {return false}
            return prior.continuousVerifiedPredecessorFrontier() && prior.continuousReplacementReservedSession==nil
        }
    }
    static func continuousAuthority(runID:UUID)->A2OrdinaryWriteAuthority? {
        dispatchPrecondition(condition:.onQueue(.main));return MainActor.assumeIsolated {
            A2ContinuousOwnerRegistry.sessions.values.first {a in a.continuousPendingRun==runID || a.physicalOwner?.retired.contains{$0.intent.run==runID}==true}
        }
    }
    func continuousRejectUnentered(runID:UUID,proof:A2ContinuousUnenteredProof)->Bool {
        onMain();return MainActor.assumeIsolated {
            guard proof.runID==runID,proof.workflowOwner==continuousWorkflowOwner else {return false}
            if let owner=physicalOwner {
                guard continuousPendingRun==runID,!executing,continuousReserved.allSatisfy({$0==nil}),
                      continuousAPICaps[runID]==nil,let intent=owner.retainedIntentForEvidence,intent.run==runID,
                      owner.abortUnenteredIntent(intent,at:proof.rejectedHost) else {return false}
                continuousWarmUnenteredRuns.insert(runID)
                continuousProof=nil;continuousOwnerShot=nil;continuousOwnerPlan=nil
                continuousReevaluateClosedIfWritersRetired()
                return true
            }
            guard !continuousUnenteredRetired,
                  current?.run==runID,continuousResearchScope != nil,!bootstrapSealAttempted,
                  phase != .quarantined,unknownObservations==0,accountingIntegrity,
                  peers.allSatisfy({$0==nil}),events.isEmpty,outstanding==nil,!executing,
                  continuousAPICaps.isEmpty else {return false}
            let key=A2ContinuousOwnerRegistry.deviceKey(primaryID,secondaryID)
            guard A2ContinuousOwnerRegistry.devices[key]==session,
                  A2ContinuousOwnerRegistry.deviceSessions[primaryID]==session,
                  A2ContinuousOwnerRegistry.deviceSessions[secondaryID]==session else {return false}
            if let prior=continuousPredecessor,prior.continuousReplacementReservedSession==session {
                prior.continuousReplacementReservedSession=nil
            }
            // Restore the unchanged predecessor frontier or remove only this
            // never-entered claim. Retain the session record as inert history.
            A2ContinuousOwnerRegistry.devices[key]=continuousPredecessor?.session
            A2ContinuousOwnerRegistry.deviceSessions[primaryID]=continuousPredecessor?.session
            A2ContinuousOwnerRegistry.deviceSessions[secondaryID]=continuousPredecessor?.session
            continuousRegistryClaimed=false;continuousUnenteredRetired=true
            phase = .closed;reason="unenteredZeroIOClaimRetired_cameraCleanupNotClaimed"
            return true
        }
    }
    func continuousHasPendingIntent(runID:UUID)->Bool {
        onMain();return MainActor.assumeIsolated {
            continuousPendingRun==runID && (physicalOwner?.retainedIntentForEvidence?.run==runID || (physicalOwner==nil && current?.run==runID))
        }
    }
    var continuousColdUnenteredClaimRetired:Bool {onMain();return physicalOwner==nil && continuousUnenteredRetired}
    var continuousClockOnlyParked:Bool {onMain();return MainActor.assumeIsolated{physicalOwner?.phase == .linkedWarmUnowned}}
    var continuousIdleDeadline:Double? {onMain();return MainActor.assumeIsolated{physicalOwner?.continuityDeadlineForEvidence}}
    var continuousStoppedIdlePairCanRelease:Bool {
        onMain();return MainActor.assumeIsolated {
            guard let owner=physicalOwner,owner.closedIdleLinkWithoutLogicalWork,
                  continuousNoPhotoDeferral==nil,continuousFinishDraft==nil,!executing,outstanding==nil,
                  continuousReserved.allSatisfy({$0==nil}),!continuousFactDispositions.values.contains(.pending),
                  A2ContinuousOwnerRegistry.sessions[session] === self,
                  A2ContinuousOwnerRegistry.deviceSessions[primaryID]==session,
                  A2ContinuousOwnerRegistry.deviceSessions[secondaryID]==session else {return false}
            return true
        }
    }
    func continuousAbortBeforeRole(runID:UUID,proof:A2ContinuousAbortProof)->Bool {
        onMain();return MainActor.assumeIsolated {
            guard proof.runID==runID,proof.workflowOwner==continuousWorkflowOwner,proof.noAPIStarted,
                  proof.resultSaved,proof.ordinaryOutcomeSaved,proof.cleanup.verified,
                  continuousAPIFactStatus(runID:runID) == .notIssued else {return false}
            let ok:Bool
            if let owner=physicalOwner,let intent=owner.currentIntent,intent.run==runID {
                if let shot=owner.currentShot {ok=owner.cancelAfterRole(shot,at:CaptureTiming.now,cleanup:proof.cleanup)}
                else {ok=owner.abortBeforeRole(intent,at:CaptureTiming.now,cleanup:proof.cleanup)}
                if ok {continuousClosedCleanup=proof.cleanup}
            } else {
                ok=proof.contextNeverCreated && !executing && outstanding==nil && unknownObservations==0 && accountingIntegrity &&
                    peers.compactMap{$0}.allSatisfy{p in p.generated.take==0 && Command.allCases.allSatisfy{p.requested[$0]==p.returned[$0]}}
                if ok {phase = .closed;reason="verifiedNoPhotoBootstrapAbort";continuousClosedCleanup=proof.cleanup}
            }
            return ok
        }
    }
    var continuousLeaseLive:Bool {
        onMain();return MainActor.assumeIsolated {guard let owner=physicalOwner else {return phase == .active};return owner.phase == .idle || owner.phase == .linkedWarmUnowned || owner.phase == .preparing || owner.phase == .armed}
    }
    func continuousTick(at host:Double) {onMain();MainActor.assumeIsolated{physicalOwner?.tick(at:host)}}
    enum ContinuousAttribution {case active(UUID),retired(UUID),unassigned}
    func continuousAttribute(role:Role,generation:UUID,tag:UInt32,callback:Double,handled:Double)->ContinuousAttribution? {
        onMain();return MainActor.assumeIsolated {
            guard let owner=physicalOwner else {return nil}
            switch owner.attribute(role:role == .primary ? .primary:.secondary,generation:generation,tag:tag,callbackHost:callback,handledHost:handled) {
            case .active(let id):return .active(id)
            case .retired(let id):return .retired(id)
            case .unassigned:return .unassigned
            }
        }
    }
    var continuousEvidence:[String:Any]? {
        onMain();return MainActor.assumeIsolated {
            guard let scope=continuousResearchScope else {return nil}
            guard let owner=physicalOwner else {return ["schema":"coscam-continuous-owner-v1","sessionID":session.uuidString,"phase":"bootstrap","physicalStartedHost":scope.originalColdStartedHost,"physicalDeadlineHost":scope.physicalDeadlineHost,"sealAttempted":bootstrapSealAttempted]}
            return ["schema":"coscam-continuous-owner-v1","sessionID":owner.session.uuidString,"phase":owner.phase.rawValue,
                "stop":owner.stop?.rawValue as Any? ?? NSNull(),"physicalStartedHost":owner.started,"physicalDeadlineHost":owner.lifetimeDeadline,
                "originalClockOrigins":owner.peers.map(\.clockOrigin),"generations":owner.peers.map{$0.generation.uuidString},
                "ordinal":owner.ordinal,"idleDeadline":owner.idleDeadlineForEvidence as Any? ?? NSNull(),
                "idleMaintenance":owner.idleMaintenanceForEvidence,"parkedMaintenance":owner.parkedMaintenanceForEvidence,
                "continuityDeadline":owner.continuityDeadlineForEvidence as Any? ?? NSNull(),
                "parkedAtHost":owner.parkedAtHost as Any? ?? NSNull(),"parkCount":owner.parkCount,
                "keeperSpent":owner.parkedMaintenanceSpentForEvidence,
                "idleTimeRequestsAfterPark":owner.idleTimeRequestsAfterPark,"unenteredRunCount":continuousWarmUnenteredRuns.count,
                "cachedUnrequestedReferences":continuousReserved.compactMap{$0}.count,
                "counters":owner.counters.map{c in ["generated":c.generated,"requested":c.requested,"uncertain":c.uncertain,"discarded":c.discarded,"sync":c.sync,"initialTime":c.initialTime,"time":c.time,"take":c.take,"otherSetup":c.otherSetup,"numeric":c.numeric]},
                "apiAuthorityCount":owner.apiAuthorityCount,"apiCount":owner.apiCount,"retiredCount":owner.retired.count,
                "pendingAPIFact":continuousFactDispositions.values.contains(.pending),"bootstrapLedgerSealed":sealedBootstrapEvidence != nil,
                "singleOwnerReference":true,"rechargeVerified":false,"opticalVerified":false]
        }
    }
}
#endif
