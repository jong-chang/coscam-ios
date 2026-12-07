#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
import Foundation

// The key never leaves this owner implementation file. Tests/other adapters
// cannot construct a delegated capability without an actual owner issuance.
final class PhysicalAPIIssuerKey: @unchecked Sendable {fileprivate init(){}}

// OFFLINE prototype only. No defaults, device API, timers, persistence or app target.
// Main-actor reference authority. Aliases share one ledger; actual I/O must be synchronous with pre-claim.
@MainActor final class PhysicalOwner {
    enum Role: Int, CaseIterable, Codable, Sendable { case primary, secondary }
    enum Phase: String { case warming, idle, linkedWarmUnowned, preparing, armed, closed, quarantined, replaced }
    enum Stop: String { case lifetime, idle, intentDeadline, budget, maintenanceQuota, invalidClock, peerLost, cancelled, unknown, badCompletion, limit }
    enum Command: String { case sync, initialTime, time, take }
    struct Peer: Equatable, Sendable { let device: UUID, generation: UUID; let clockOrigin: Double }
    struct Policy {
        let lifetime: Double, intentLifetime: Double, idleLifetime: Double, replyLifetime: Double
        let maximumIntents: UInt64, lifetimeWritesPerRole: UInt64, maintenancePerIntent: UInt64
        let idleMaintenancePerInterval: UInt64
        var valid: Bool {
            [lifetime,intentLifetime,idleLifetime,replyLifetime].allSatisfy { $0.isFinite && $0 > 0 } &&
                maximumIntents > 0 && maximumIntents < UInt64(Int.max) && lifetimeWritesPerRole > 0 &&
                maintenancePerIntent < UInt64.max && maintenancePerIntent + 1 <= lifetimeWritesPerRole && idleMaintenancePerInterval <= lifetimeWritesPerRole
        }
    }
    struct Counts: Equatable, Sendable {
        var generated: UInt64 = 0, requested: UInt64 = 0, uncertain: UInt64 = 0, discarded: UInt64 = 0
        var sync: UInt64 = 0, initialTime: UInt64 = 0, time: UInt64 = 0, take: UInt64 = 0
        var otherSetup: UInt64 = 0, numeric: UInt64 = 0, coalesced: UInt64 = 0
        var spent: UInt64 { requested + uncertain + discarded } // Validated, bounded by lifetime cap.
        var validBaseline: Bool {
            func sum(_ values:[UInt64])->UInt64? {var result:UInt64=0;for n in values {let (v,o)=result.addingReportingOverflow(n);if o{return nil};result=v};return result}
            guard let requests=sum([sync,time,take,otherSetup]),let used=sum([requested,uncertain,discarded]),
                  requests==requested,used==generated,sync<=1,initialTime<=1,initialTime<=time,
                  time-initialTime<=numeric,take==0,uncertain==0 else {return false}
            return true // First normal-owner adoption only, no prior intent/shot/retired history.
            // The real registry must verify first adoption for this generation.
        }
    }
    struct Intent: Equatable, Sendable {
        let id: UUID, run: UUID, owner: UUID, cameraEpoch: UUID
        let physicalSession: UUID, ordinal: UInt64
        let started: Double, deadline: Double
        let baseline: [Counts], apiBaseline: UInt64
    }
    struct RolePermit: Equatable, Sendable {
        let token: UUID, intent: Intent, role: Role, peer: Peer
    }
    struct Shot: Equatable, Sendable { let intent: Intent, permits: [RolePermit] }
    struct Plan: Equatable, Sendable {
        let id: UUID, cameraEpoch: UUID
        let origin: Double, readback: Double, boundary: Double, target: Double, framePeriod: Double
        let tags: [UInt32]
        var apiWindow: Double { min(0.050,framePeriod) }
        var geometry: Bool {
            [origin,readback,boundary,target,framePeriod].allSatisfy(\.isFinite) && framePeriod > 0 && origin >= readback &&
                origin-readback < 0.040 && (0.074...0.077).contains(boundary-origin) &&
                (0.001...0.004).contains(target-boundary) && target > origin && target-origin <= 0.078 + max(target.ulp,origin.ulp) && tags.count == 2
        }
    }
    // Explicit inert ports: the pure ledger does not validate the physical camera,
    // clock consensus, pixels, focus, settings, or recharge. Adapter must do so.
    struct FreshFacts {
        let owner: UUID, cameraEpoch: UUID
        let checkedHost: Double
        let identities, camera, clock, preview, restorationClear, registryClear, spacing: Bool
        var complete: Bool { identities && camera && clock && preview && restorationClear && registryClear && spacing }
    }
    struct Cleanup {
        let ownerCurrent, cameraRestored, intentRestored, registryEmpty, receiptSaved, writersQuiet: Bool
        var verified: Bool { ownerCurrent && cameraRestored && intentRestored && registryEmpty && receiptSaved && writersQuiet }
    }
    struct PhotoOutcome: Equatable {
        let apiOnce, saved, original, restored, registryRetired, resultSaved, failureFree: Bool
        var verified: Bool { apiOnce && saved && original && restored && registryRetired && resultSaved && failureFree }
    }
    struct RequestFact: Equatable { let tag: UInt32, requestedHost: Double }
    struct Retired {
        let intent: Intent, shot: Shot?, plan: Plan?, counters: [Counts], apiCount: UInt64
        let outcome: PhotoOutcome?, reason: String, requestFacts: [RequestFact?]
        let releasedUnused: [UInt64]
    }
    struct Ticket: Equatable {
        let id: UUID, session: UUID, generation: UUID, intentID: UUID?
        let role: Role, command: Command, authorizedHost: Double
        let numericSequence: UInt64?
        let expiryHost: Double
        let parkedMaintenance: Bool
    }
    struct TicketSummary: Equatable {
        let id:UUID, generation:UUID, intentID:UUID?
        let role:Role, command:Command, requested:Bool
    }
    struct NumericBaseline {
        let sequence:UInt64?, value:UInt32?
        static let empty=NumericBaseline(sequence:nil,value:nil)
        var valid:Bool {(sequence == nil) == (value == nil)}
    }
    struct IOReceipt {
        let ticketID:UUID?, kind:String, callbackHost:Double, handledHost:Double, timeValid:Bool
    }
    struct PhotoFact {let intent:Intent, outcome:PhotoOutcome, observedHost:Double, phaseBeforeObservation:Phase}
    private struct Outstanding { let ticket: Ticket; var requestedHost: Double? }
    private struct Numeric { let sequence: UInt64, callback: Double }
    private struct Active {
        let intent: Intent
        var shot: Shot?, plan: Plan?
        var remaining: [UInt64], maintenanceRemaining: [UInt64]
        var requestFacts: [RequestFact?] = [nil,nil]
        var admittedFromRetainedLink = false
    }
    enum Attribution: Equatable { case active(UUID), retired(UUID), unassigned }
    let session: UUID, peers: [Peer], started: Double, lifetimeDeadline: Double, policy: Policy
    private(set) var phase: Phase = .warming
    private(set) var stop: Stop?
    private(set) var counters: [Counts] = [Counts(),Counts()]
    private(set) var apiCount: UInt64 = 0, ordinal: UInt64 = 0
    private(set) var apiAuthorityCount:UInt64=0
    private(set) var apiFacts:[PhysicalAPIInvocationCapability.Fact]=[]
    private(set) var apiFactDiagnostics:[String]=[]
    private let apiIssuerKey=PhysicalAPIIssuerKey()
    private var apiCapabilities:[UUID:PhysicalAPIInvocationCapability]=[:]
    private var acceptedAPIFactIDs:Set<UUID>=[]
    private var qualifiedAPIIntents:Set<UUID>=[]
    private(set) var retired: [Retired] = [] // All issued intents retained, no eviction before N.
    private(set) var lastPhotoOutcome: PhotoOutcome?
    private(set) var photoFacts:[PhotoFact]=[]
    private(set) var ioReceipts:[IOReceipt]=[]
    private(set) var accountingIntegrity=true
    private(set) var replacementConsumed=false
    private var active: Active?
    private var outstanding: [Outstanding?] = [nil,nil]
    private var pending: [Numeric?] = [nil,nil]
    private var lastSequence: [UInt64?] = [nil,nil]
    private var lastNumericValue: [UInt32?] = [nil,nil]
    private var lastHost: Double, idleSince: Double
    private var cleanTeardownVerified = false
    private var controlWritesQuiescent: Bool
    private var idleMaintenanceRemaining:[UInt64]
    // Root-proposed research cap: about32Hz *120s plus bounded headroom.
    // This is a separate NON-REFILLABLE physical-generation clock-only pool;
    // every request/discard/unknown still spends the shared16384 lifetime cap.
    // It is not a measured radio, recharge, or timing guarantee.
    static let maximumParkedMaintenancePerPhysicalLease:UInt64=4096
    let parkedMaintenanceLimit:UInt64
    private var parkedMaintenanceRemaining:[UInt64]
    private(set) var parkedAtHost:Double?
    private(set) var parkCount:UInt64=0
    // Host preclaims only, not proof of framework delivery or optical pulses.
    private(set) var idleTimeRequestsAfterPark:[UInt64]=[0,0]
    var parkedMaintenanceForEvidence:[UInt64] {parkedMaintenanceRemaining}
    var parkedMaintenanceSpentForEvidence:[UInt64] {parkedMaintenanceRemaining.map{parkedMaintenanceLimit-$0}}
    private func inactiveMaintenanceRemaining(keeper:Bool,index:Int)->UInt64 {
        keeper ? parkedMaintenanceRemaining[index]:idleMaintenanceRemaining[index]
    }
    private func chargeInactiveMaintenance(_ ticket:Ticket) {
        if ticket.parkedMaintenance {parkedMaintenanceRemaining[ticket.role.rawValue]-=1}
        else {idleMaintenanceRemaining[ticket.role.rawValue]-=1}
    }
    // Historical proof that the preceding owned camera work retired through
    // finish/abort. It is never a fresh camera-readiness assertion.
    private var priorIdleWorkRetired=false
    private var lastUnenteredRetirement:UUID?
    // One canonical rounded deadline; never compare subtract-vs-add forms.
    private var canonicalIdleDeadlineHost:Double {min(lifetimeDeadline,idleSince+policy.idleLifetime)}
    var idleDeadlineForEvidence:Double? {phase == .idle ? canonicalIdleDeadlineHost:nil}
    var continuityDeadlineForEvidence:Double? {phase == .linkedWarmUnowned ? lifetimeDeadline:idleDeadlineForEvidence}
    var closedIdleLinkWithoutLogicalWork:Bool {
        phase == .closed && active==nil && priorIdleWorkRetired && noPhotoClosePending==nil &&
        accountingIntegrity && controlWritesQuiescent && outstandingCount==0 &&
        !irreversibleRisk && !unreconciledAPIClaim && counters.allSatisfy{$0.uncertain==0}
    }
    var idleMaintenanceForEvidence:[UInt64] {idleMaintenanceRemaining}
    var retainedIntentForEvidence: Intent? {active?.intent}
    var retainedShotForEvidence: Shot? {active?.shot}
    var outstandingTicketsForEvidence: [TicketSummary] {outstanding.compactMap {o in o.map { .init(id:$0.ticket.id,generation:$0.ticket.generation,intentID:$0.ticket.intentID,role:$0.ticket.role,command:$0.ticket.command,requested:$0.requestedHost != nil) }}}
    var currentShot: Shot? { phase == .armed ? active?.shot : nil }
    var currentIntent: Intent? { live ? active?.intent : nil }
    var reservedRemaining: [UInt64] { active?.remaining ?? [0,0] }
    var pendingSequences: [UInt64?] { pending.map { $0?.sequence } }
    var outstandingCount: Int { outstanding.compactMap { $0 }.count }
    private var live: Bool { phase == .warming || phase == .idle || phase == .linkedWarmUnowned || phase == .preparing || phase == .armed }

    private(set) var noPhotoClosePending: NoPhotoCloseDeferral?

    // A single-use cleanup fence. It revokes all further write/plan/API entry
    // immediately, while leaving only cancelAfterRole and physical close alive.
    // Inert observation used only to postpone connection teardown until an
    // already-cancelled, strictly pre-sender camera attempt has restored and
    // persisted its ordinary outcome. It grants no I/O, renews nothing, and
    // cannot turn a closed/quarantined owner back into a live one.
    struct NoPhotoCloseDeferral: Equatable, Sendable {
        let id = UUID()
        let sessionID: UUID, intentID: UUID, runID: UUID
        let ordinal: UInt64, observedHost: Double
        fileprivate init(sessionID: UUID, intentID: UUID, runID: UUID, ordinal: UInt64, observedHost: Double) {
            self.sessionID=sessionID; self.intentID=intentID; self.runID=runID
            self.ordinal=ordinal; self.observedHost=observedHost
        }
    }
    func noPhotoCloseDeferral(for shot: Shot, workflowOwner: UUID, cameraEpoch: UUID,
        at host: Double) -> NoPhotoCloseDeferral? {
        guard noPhotoClosePending == nil, phase == .armed, let active, active.shot == shot, active.plan == nil,
              shot.intent.owner == workflowOwner, shot.intent.cameraEpoch == cameraEpoch,
              host.isFinite, host >= lastHost, host < shot.intent.deadline, host < lifetimeDeadline,
              accountingIntegrity, controlWritesQuiescent, outstandingCount == 0,
              !replacementConsumed, !irreversibleRisk, !unreconciledAPIClaim,
              apiCount == shot.intent.apiBaseline,
              !apiCapabilities.values.contains(where: { $0.binding.shot.intent.id == shot.intent.id }),
              active.requestFacts.allSatisfy({ $0 == nil }),
              counters.indices.allSatisfy({ i in
                  counters[i].uncertain == 0 && counters[i].take == shot.intent.baseline[i].take &&
                    counters[i].sync == shot.intent.baseline[i].sync &&
                    counters[i].initialTime == shot.intent.baseline[i].initialTime &&
                    counters[i].otherSetup == shot.intent.baseline[i].otherSetup
              }) else { return nil }
        let token=NoPhotoCloseDeferral(sessionID: session, intentID: shot.intent.id, runID: shot.intent.run,
            ordinal: shot.intent.ordinal, observedHost: host)
        noPhotoClosePending=token
        revokeUnclaimedAPIAuthority()
        return token
    }

    init?(session: UUID, peers: [Peer], physicalStartedHost: Double, at host: Double,
          alreadySpent baseline: [Counts], numericBaseline:[NumericBaseline], alreadySpentIdleMaintenance:[UInt64],
          controlWritesQuiescent: Bool, policy: Policy) {
        guard policy.valid,peers.count == 2, peers[0].device != peers[1].device,
              peers[0].generation != peers[1].generation, host.isFinite, physicalStartedHost.isFinite,
              physicalStartedHost>=0,host>=physicalStartedHost,
              peers.allSatisfy({ $0.clockOrigin.isFinite && $0.clockOrigin >= physicalStartedHost && $0.clockOrigin <= host }),
              (physicalStartedHost+policy.lifetime).isFinite,host<physicalStartedHost+policy.lifetime,
              baseline.count==2,baseline.allSatisfy({$0.validBaseline && $0.spent<=policy.lifetimeWritesPerRole}),
              numericBaseline.count==2,numericBaseline.allSatisfy(\.valid),
              baseline.indices.allSatisfy({baseline[$0].numeric==0 ? numericBaseline[$0].sequence==nil : numericBaseline[$0].sequence != nil}),
              alreadySpentIdleMaintenance.count==2,alreadySpentIdleMaintenance.allSatisfy({$0<=policy.idleMaintenancePerInterval}),
              controlWritesQuiescent else { return nil }
        self.parkedMaintenanceLimit=min(Self.maximumParkedMaintenancePerPhysicalLease,policy.lifetimeWritesPerRole)
        self.parkedMaintenanceRemaining=Array(repeating:parkedMaintenanceLimit,count:2)
        self.idleMaintenanceRemaining=alreadySpentIdleMaintenance.map {policy.idleMaintenancePerInterval-$0}
        self.lastSequence=numericBaseline.map(\.sequence);self.lastNumericValue=numericBaseline.map(\.value)
        self.session=session;self.peers=peers;self.policy=policy;started=physicalStartedHost
        lifetimeDeadline=physicalStartedHost+policy.lifetime;lastHost=host;idleSince=host
        counters=baseline;self.controlWritesQuiescent=controlWritesQuiescent
        if baseline.allSatisfy({$0.sync==1 && $0.initialTime==1}) {phase = .idle}
    }
    // Any unaccounted control I/O makes progress unknown. A later true flag does
    // not clear quarantine or repair budget history. The adapter must attest it.
    func observeUnknownControlWrite(at host: Double) {
        let valid=host.isFinite && host>=lastHost
        ioReceipts.append(.init(ticketID:nil,kind:"unknownControl",callbackHost:host,handledHost:host,timeValid:valid))
        if valid {lastHost=host}
        quarantineUnknown()
    }
    private var unreconciledAPIClaim:Bool {
        apiCapabilities.values.contains {cap in cap.claimObserved && !acceptedAPIFactIDs.contains(cap.id)}
    }
    private func revokeUnclaimedAPIAuthority() {for cap in apiCapabilities.values {cap.revoke()}}
    private var irreversibleRisk: Bool {
        if unreconciledAPIClaim {return true}
        guard let a=active else { return outstanding.contains { $0?.requestedHost != nil } }
        return apiCount != a.intent.apiBaseline || counters.indices.contains {
            counters[$0].take != a.intent.baseline[$0].take ||
            counters[$0].uncertain != a.intent.baseline[$0].uncertain
        } || outstanding.contains { $0?.requestedHost != nil }
    }
    private func halt(_ reason: Stop, forceUnknown: Bool = false) {
        guard live else { return }
        revokeUnclaimedAPIAuthority()
        // The authoritative serial port guarantees these never reached I/O.
        for value in outstanding.compactMap({$0}) where value.requestedHost == nil {discardUnrequested(value.ticket)}
        phase = forceUnknown || irreversibleRisk ? .quarantined : .closed
        stop=reason;pending=[nil,nil] // No authority survives; reservations are NOT refunded here.
    }
    private func quarantineUnknown() {
        revokeUnclaimedAPIAuthority()
        controlWritesQuiescent=false;cleanTeardownVerified=false
        phase = .quarantined;stop = .unknown;pending=[nil,nil]
    }
    @discardableResult private func advance(_ host: Double) -> Bool {
        guard live else { return false }
        guard host.isFinite, host >= lastHost else { halt(.invalidClock);return false }
        lastHost=host
        guard host < lifetimeDeadline else { halt(.lifetime);return false }
        if let a=active, host >= a.intent.deadline { halt(.intentDeadline);return false }
        if active == nil, phase == .idle,host>=canonicalIdleDeadlineHost {
            guard parkIdleLease(at:host) else {halt(.idle);return false}
        }
        return true
    }
    // Proposed only: retire logical idle eligibility without stopping the SAME
    // physical clock writer. No counter, epoch, quota or deadline is renewed.
    private func onlyBoundaryIdleTimeOutstanding()->Bool {
        let entries=outstanding.compactMap{$0}
        if entries.isEmpty {return true}
        guard entries.count==1,let stored=entries.first else {return false}
        let ticket=stored.ticket
        guard ticket.command == .time,!ticket.parkedMaintenance,ticket.intentID==nil,
              ticket.session==session,ticket.generation==peers[ticket.role.rawValue].generation,
              outstanding[ticket.role.rawValue]?.ticket==ticket,
              stored.requestedHost==nil else {return false}
        return true
    }
    @discardableResult private func parkIdleLease(at host:Double)->Bool {
        guard phase == .idle,active==nil,priorIdleWorkRetired,
              host.isFinite,host>=lastHost,host>=canonicalIdleDeadlineHost,
              host<lifetimeDeadline,ordinal<policy.maximumIntents,
              noPhotoClosePending==nil,accountingIntegrity,controlWritesQuiescent,
              onlyBoundaryIdleTimeOutstanding(),!irreversibleRisk,!unreconciledAPIClaim,!replacementConsumed,
              counters.allSatisfy({$0.uncertain==0}),idleMaintenanceRemaining.allSatisfy({$0>0}),
              parkedMaintenanceRemaining.allSatisfy({$0>0}) else {return false}
        guard parkCount<UInt64.max else {return false}
        lastHost=host;phase = .linkedWarmUnowned;parkedAtHost=host;parkCount+=1;return true
    }
    func tick(at host: Double) { _=advance(host) }
    func closeContinuation(_ reason:Stop,at host:Double) {
        guard live else {return}
        guard host.isFinite,host>=lastHost else {halt(.invalidClock);return}
        lastHost=host;halt(reason)
    }
    func reconcileSavedPhotoAfterKnownLeaseEnd(_ shot:Shot,outcome:PhotoOutcome,cleanup:Cleanup)->Bool {
        guard (phase == .closed || phase == .quarantined),active?.shot==shot,
              stop == .lifetime || stop == .intentDeadline || stop == .idle || stop == .limit,
              outcome.verified,cleanup.verified,accountingIntegrity,controlWritesQuiescent,
              outstandingCount==0,!unreconciledAPIClaim,qualifiedAPIIntents.contains(shot.intent.id),
              apiCount-shot.intent.apiBaseline==1,
              counters.indices.allSatisfy({counters[$0].take-shot.intent.baseline[$0].take==1 && counters[$0].uncertain==shot.intent.baseline[$0].uncertain}) else {return false}
        lastPhotoOutcome=outcome
        if !photoFacts.contains(where:{$0.intent.id==shot.intent.id}) {
            photoFacts.append(.init(intent:shot.intent,outcome:outcome,observedHost:lastHost,phaseBeforeObservation:phase))
        }
        retire("completedAfterKnownLeaseEnd",outcome:outcome);phase = .closed;return true
    }

    func losePeer(_ generation: UUID, at host: Double) {
        guard peers.contains(where: { $0.generation == generation }), advance(host) else { return }
        halt(.peerLost)
    }
    private func available(_ i: Int) -> UInt64 { policy.lifetimeWritesPerRole-counters[i].spent }
    private func fresh(_ f: FreshFacts, intent: Intent, at host: Double) -> Bool {
        f.complete && f.owner==intent.owner && f.cameraEpoch==intent.cameraEpoch &&
            f.checkedHost.isFinite && f.checkedHost==host
    }
    func beginIntent(run: UUID, owner: UUID, cameraEpoch: UUID, logicalStartedHost:Double, at host: Double) -> Intent? {
        admitIntent(run:run,owner:owner,cameraEpoch:cameraEpoch,logicalStartedHost:logicalStartedHost,at:host,retained:false)
    }
    // New logical work on the same physical ledger. Caller must attest current
    // exact links/registry; bindShot still requires NEW current camera/clock facts.
    func beginRetainedLogicalIntent(run:UUID,owner:UUID,cameraEpoch:UUID,logicalStartedHost:Double,
        at host:Double,admission:A2RetainedLinkAdmission)->Intent? {
        guard admission.physicalOwner==ObjectIdentifier(self),admission.session==session,
              admission.peers==peers,admission.checkedHost==host,phase == .linkedWarmUnowned else {return nil}
        return admitIntent(run:run,owner:owner,cameraEpoch:cameraEpoch,logicalStartedHost:logicalStartedHost,at:host,retained:true)
    }
    private func admitIntent(run:UUID,owner:UUID,cameraEpoch:UUID,logicalStartedHost:Double,
        at host:Double,retained:Bool)->Intent? {
        guard advance(host),phase == (retained ? .linkedWarmUnowned:.idle),active == nil,
              outstandingCount==0,controlWritesQuiescent,noPhotoClosePending==nil,
              accountingIntegrity,!unreconciledAPIClaim,!replacementConsumed else { return nil }
        guard ordinal < policy.maximumIntents else { halt(.limit);return nil }
        guard !retired.contains(where: { $0.intent.run==run }) else { return nil }
        let cap=policy.maintenancePerIntent+1
        guard Role.allCases.allSatisfy({ available($0.rawValue) >= cap }) else { halt(.budget);return nil }
        guard logicalStartedHost.isFinite,logicalStartedHost>=0,logicalStartedHost<=host else {return nil}
        let deadline=min(lifetimeDeadline,logicalStartedHost+policy.intentLifetime)
        guard deadline.isFinite, deadline-host > 3 else { halt(.lifetime);return nil }
        ordinal+=1;lastUnenteredRetirement=nil
        let intent=Intent(id:UUID(),run:run,owner:owner,cameraEpoch:cameraEpoch,physicalSession:session,
            ordinal:ordinal,started:logicalStartedHost,deadline:deadline,baseline:counters,apiBaseline:apiCount)
        active=Active(intent:intent,remaining:[cap,cap],maintenanceRemaining:[policy.maintenancePerIntent,policy.maintenancePerIntent])
        active?.admittedFromRetainedLink=retained
        pending=[nil,nil];phase = .preparing;return intent
    }
    func bindShot(_ intent: Intent, at host: Double, facts: FreshFacts) -> Shot? {
        guard advance(host), phase == .preparing, let a=active, a.intent==intent,
              a.shot==nil, outstandingCount==0,controlWritesQuiescent, fresh(facts,intent:intent,at:host) else { return nil }
        let shot=Shot(intent:intent,permits:Role.allCases.map { RolePermit(token:UUID(),intent:intent,role:$0,peer:peers[$0.rawValue]) })
        active?.shot=shot;phase = .armed;return shot
    }
    func bindCommittedPlan(_ plan: Plan, shot: Shot, at host: Double, facts: FreshFacts) -> Bool {
        guard noPhotoClosePending == nil, advance(host), currentShot==shot, active?.plan==nil,controlWritesQuiescent, plan.geometry,
              plan.cameraEpoch==shot.intent.cameraEpoch,host>=plan.origin,
              host>=plan.readback,host-plan.readback<0.040,host<plan.boundary,host<plan.target,
              plan.target < shot.intent.deadline-1, fresh(facts,intent:shot.intent,at:host),
              !retired.contains(where: { $0.plan?.id==plan.id }),
              Role.allCases.allSatisfy({role in !retired.contains { $0.plan?.tags[role.rawValue]==plan.tags[role.rawValue] }}) else { return false }
        active?.plan=plan;return true
    }
    // Latest-only observation, never a clock-ready assertion or writer loop.
    func offerNumeric(role: Role, generation: UUID, sequence: UInt64, value: UInt32,
                              callbackHost: Double, at host: Double) -> Bool {
        let i=role.rawValue
        guard generation==peers[i].generation, advance(host), callbackHost.isFinite,
              callbackHost>=peers[i].clockOrigin, callbackHost<=host,
              host-callbackHost < policy.replyLifetime else { return false }
        guard lastSequence[i].map({ sequence>$0 }) ?? true else { return false }
        guard lastNumericValue[i].map({ value >= $0 }) ?? true else { halt(.invalidClock);return false }
        guard counters[i].numeric < UInt64.max else { halt(.invalidClock);return false }
        if pending[i] != nil {
            guard counters[i].coalesced < UInt64.max else { halt(.invalidClock);return false }
            counters[i].coalesced+=1
        }
        // Generated but never requested old replies are revoked synchronously.
        // A requested write still awaits its receipt; at most one newer pending remains.
        if let old=outstanding[i],old.ticket.command == .time,old.requestedHost==nil {
            discardUnrequested(old.ticket)
        }
        counters[i].numeric+=1;lastSequence[i]=sequence;lastNumericValue[i]=value
        pending[i]=Numeric(sequence:sequence,callback:callbackHost);return true
    }
    private func discardUnrequested(_ ticket: Ticket) {
        let i=ticket.role.rawValue
        guard let old=outstanding[i],old.ticket==ticket,old.requestedHost==nil else {return}
        // Admission capability is consumed, although no actual request is invented.
        // Therefore notification floods cannot create unbounded free authorizations.
        counters[i].discarded+=1
        if active != nil {
            active?.remaining[i]-=1
            if ticket.command == .time {active?.maintenanceRemaining[i]-=1}
        } else if ticket.command == .time {chargeInactiveMaintenance(ticket)}
        outstanding[i]=nil
    }
    // Valid only on this owner/executor before I/O. False means no such authority.
    @discardableResult func abandonUnrequested(_ ticket:Ticket) -> Bool {
        let i=ticket.role.rawValue
        guard let o=outstanding[i],o.ticket==ticket,o.requestedHost==nil else {return false}
        discardUnrequested(ticket);return true
    }
    private func authorize(_ command: Command, role: Role, at host: Double) -> Ticket? {
        let i=role.rawValue
        guard noPhotoClosePending == nil, advance(host), outstanding[i]==nil,controlWritesQuiescent else { return nil }
        if let a=active {
            guard a.remaining[i]>0 else { halt(.budget);return nil }
            if command == .time, a.maintenanceRemaining[i]==0 { halt(.maintenanceQuota);return nil }
        } else {
            if available(i)==0 {halt(.budget);return nil}
            if command == .time && inactiveMaintenanceRemaining(keeper:phase == .linkedWarmUnowned,index:i)==0 {halt(.maintenanceQuota);return nil}
        }
        guard counters[i].generated < UInt64.max else { halt(.invalidClock);return nil }
        let sequence=command == .time ? pending[i]?.sequence : nil
        let t=Ticket(id:UUID(),session:session,generation:peers[i].generation,intentID:active?.intent.id,
            role:role,command:command,authorizedHost:host,numericSequence:sequence,
            expiryHost: command == .time ? pending[i]!.callback+policy.replyLifetime : min(lifetimeDeadline,host+policy.replyLifetime),
            parkedMaintenance:command == .time && active==nil && phase == .linkedWarmUnowned)
        counters[i].generated+=1;outstanding[i]=Outstanding(ticket:t)
        if command == .time { pending[i]=nil }
        return t
    }
    func authorizeSync(role: Role, at host: Double) -> Ticket? {
        guard phase == .warming, counters[role.rawValue].sync==0 else { return nil }
        return authorize(.sync,role:role,at:host)
    }
    func authorizeInitialTime(role: Role, at host: Double) -> Ticket? {
        guard phase == .warming,active==nil,counters[role.rawValue].sync==1,counters[role.rawValue].initialTime==0 else {return nil}
        return authorize(.initialTime,role:role,at:host)
    }
    enum TimeAuthorization {
        case authorized(Ticket)
        case expired(sequence:UInt64,callbackHost:Double,expiryHost:Double,checkedHost:Double)
        case rejected
    }
    // Only this typed result permits the transport to discard a reply whose
    // original 50ms deadline crossed between its check and this fresh turn.
    // Budget, identity, live-state and uncertain-I/O failures remain failures.
    func authorizeTimeDecision(role:Role,at host:Double)->TimeAuthorization {
        let i=role.rawValue
        guard noPhotoClosePending == nil, advance(host),counters[i].sync==1,counters[i].initialTime==1,
              let p=pending[i],host>=p.callback else {return .rejected}
        if host-p.callback>=policy.replyLifetime {
            guard outstanding[i]==nil,controlWritesQuiescent else {return .rejected}
            if let a=active {
                guard a.remaining[i]>0 else {halt(.budget);return .rejected}
                guard a.maintenanceRemaining[i]>0 else {halt(.maintenanceQuota);return .rejected}
            } else {
                guard available(i)>0 else {halt(.budget);return .rejected}
                guard inactiveMaintenanceRemaining(keeper:phase == .linkedWarmUnowned,index:i)>0 else {halt(.maintenanceQuota);return .rejected}
            }
            guard counters[i].generated<UInt64.max else {halt(.invalidClock);return .rejected}
            pending[i]=nil
            return .expired(sequence:p.sequence,callbackHost:p.callback,expiryHost:p.callback+policy.replyLifetime,checkedHost:host)
        }
        guard let ticket=authorizeTime(role:role,at:host) else {return .rejected}
        return .authorized(ticket)
    }
    func authorizeTime(role: Role, at host: Double) -> Ticket? {
        guard advance(host), counters[role.rawValue].sync==1,counters[role.rawValue].initialTime==1, let p=pending[role.rawValue] else { return nil }
        guard host>=p.callback, host-p.callback < policy.replyLifetime else { pending[role.rawValue]=nil;return nil }
        return authorize(.time,role:role,at:host)
    }
    func authorizeTake(_ permit: RolePermit, plan: Plan, at host: Double, facts: FreshFacts) -> Ticket? {
        let i=permit.role.rawValue
        guard advance(host), let shot=currentShot, shot.permits[i]==permit,
              active?.plan==plan, plan.geometry, host>=plan.origin,host<plan.target,
              host-plan.readback < 0.040, host<permit.intent.deadline-1,
              counters[i].take==permit.intent.baseline[i].take,
              fresh(facts,intent:permit.intent,at:host) else { return nil }
        return authorize(.take,role:permit.role,at:host)
    }
    // Call immediately BEFORE actual I/O. A false result forbids the request.
    // Actual adapter counts are pre-call claims, not proof the flash emitted.
    func recordRequested(_ ticket: Ticket, at host: Double) -> Bool {
        let i=ticket.role.rawValue
        guard noPhotoClosePending == nil,advance(host),var o=outstanding[i],o.ticket==ticket,o.requestedHost==nil,
              host>=ticket.authorizedHost, ticket.session==session,
              ticket.intentID==active?.intent.id, available(i)>0,controlWritesQuiescent else { return false }
        guard host<ticket.expiryHost,
              ticket.command != .time || ticket.numericSequence==lastSequence[i] else {
            discardUnrequested(ticket);return false
        }
        if ticket.command == .take {
            guard let p=active?.plan, host<p.target, host-p.readback<0.040,
                  host<(active?.intent.deadline ?? 0)-1 else {discardUnrequested(ticket);return false}
        }
        if let a=active {
            guard a.remaining[i]>0 else { return false }
            if ticket.command == .time { guard a.maintenanceRemaining[i]>0 else { return false };active?.maintenanceRemaining[i]-=1 }
            active?.remaining[i]-=1
        } else if ticket.command == .time {
            // Bucket is fixed at issuance. An idle Time may cross8s before
            // request; it still spends idle quota, never the keeper pool.
            guard inactiveMaintenanceRemaining(keeper:ticket.parkedMaintenance,index:i)>0 else {discardUnrequested(ticket);return false}
            chargeInactiveMaintenance(ticket)
        }
        counters[i].requested+=1
        if ticket.command == .time,!ticket.parkedMaintenance,phase == .linkedWarmUnowned {
            idleTimeRequestsAfterPark[i]+=1 // bounded by the same lifetime requested count
        }
        switch ticket.command {
        case .sync:counters[i].sync+=1
        case .initialTime:counters[i].initialTime+=1;counters[i].time+=1
        case .time:counters[i].time+=1
        case .take:
            counters[i].take+=1
            let tag=active!.plan!.tags[i]
            active?.requestFacts[i]=RequestFact(tag:tag,requestedHost:host)
        }
        o.requestedHost=host;outstanding[i]=o;return true
    }
    // These are event facts, not reuse authority. Async adapters supply separate
    // event and handler clocks; the without-response sender normally observes a
    // synchronous framework return. Neither means delivery or optical emission.
    @discardableResult func recordReturned(_ ticket: Ticket, callbackHost: Double, handledHost: Double) -> Bool {
        let i=ticket.role.rawValue
        guard let o=outstanding[i],o.ticket==ticket,let requested=o.requestedHost else {return false}
        let valid=callbackHost.isFinite && handledHost.isFinite && callbackHost>=requested && handledHost>=callbackHost && handledHost>=lastHost
        ioReceipts.append(.init(ticketID:ticket.id,kind:"returned",callbackHost:callbackHost,handledHost:handledHost,timeValid:valid))
        outstanding[i]=nil
        if !valid {
            cleanTeardownVerified=false
            if live {halt(.invalidClock,forceUnknown:true)}
            else if phase != .replaced {phase = .quarantined;stop = .invalidClock}
            return true // Preserve the positive receipt even when timing is invalid.
        }
        lastHost=handledHost
        if live {
            _=advance(handledHost)
            if phase == .warming,counters.allSatisfy({$0.sync==1 && $0.initialTime==1}),outstandingCount==0 {phase = .idle;idleSince=handledHost}
        }
        return true
    }
    // Any matching uncertain I/O is terminal even when callback time is stale,
    // invalid or the eligibility lease already ended. Never return to clean closed.
    func markUnknown(_ ticket:Ticket,callbackHost:Double,handledHost:Double) -> Bool {
        let i=ticket.role.rawValue
        guard let o=outstanding[i],o.ticket==ticket else {return false}
        let valid=callbackHost.isFinite && handledHost.isFinite && callbackHost>=ticket.authorizedHost && handledHost>=callbackHost && handledHost>=lastHost
        ioReceipts.append(.init(ticketID:ticket.id,kind:"unknown",callbackHost:callbackHost,handledHost:handledHost,timeValid:valid))
        if o.requestedHost==nil {
            // The capacity was reserved at authorization. A broken internal
            // invariant is recorded and quarantined; it cannot fail open.
            let room=available(i)>0 && counters[i].uncertain<UInt64.max &&
                (active.map {$0.remaining[i]>0 && (ticket.command != .time || $0.maintenanceRemaining[i]>0)} ?? (ticket.command != .time || inactiveMaintenanceRemaining(keeper:ticket.parkedMaintenance,index:i)>0))
            if room {
                if active != nil {
                    active?.remaining[i]-=1
                    if ticket.command == .time {active?.maintenanceRemaining[i]-=1}
                } else if ticket.command == .time {chargeInactiveMaintenance(ticket)}
                counters[i].uncertain+=1
            } else {accountingIntegrity=false}
        }
        outstanding[i]=nil
        if handledHost.isFinite && handledHost>=lastHost {lastHost=handledHost}
        quarantineUnknown();return true
    }
    // Issuance is NOT API invocation. The existing camera executor consumes
    // this unique delegated reference under its actual context/fence/observer.
    func issueAPICapability(_ shot:Shot,plan:Plan,candidate:String,photoID:Int64,captureGeneration:UUID,
                            at host:Double) -> PhysicalAPIInvocationCapability? {
        guard noPhotoClosePending == nil, advance(host),currentShot==shot,active?.plan==plan,plan.geometry,
              host>=plan.origin,host<plan.boundary+plan.apiWindow,host<shot.intent.deadline-1,
              !candidate.isEmpty,candidate.utf8.count<=128,
              outstandingCount==0,controlWritesQuiescent,accountingIntegrity,
              apiCount==shot.intent.apiBaseline,apiAuthorityCount<UInt64.max,
              !apiCapabilities.values.contains(where:{$0.binding.shot.intent.id==shot.intent.id}),
              Role.allCases.allSatisfy({counters[$0.rawValue].take-shot.intent.baseline[$0.rawValue].take==1}) else {return nil}
        let binding=PhysicalAPIInvocationCapability.Binding(shot:shot,plan:plan,candidate:candidate,
            photoID:photoID,captureGeneration:captureGeneration,physicalDeadline:lifetimeDeadline)
        let cap=PhysicalAPIInvocationCapability(binding:binding,issuer:apiIssuerKey)
        apiCapabilities[cap.id]=cap;apiAuthorityCount+=1;return cap
    }
    enum APIFactDisposition:String {case recordedCurrent,recordedHistorical,recordedUnqualified,duplicate,foreign}
    // Called later on Main. Actual facts are retained independently of current
    // lease/phase/time; this method never authorizes I/O or reopens an owner.
    @discardableResult func receiveAPIFact(_ fact:PhysicalAPIInvocationCapability.Fact,handledHost:Double) -> APIFactDisposition {
        guard let cap=apiCapabilities[fact.capabilityID],cap.binding==fact.binding,
              fact.binding.shot.intent.physicalSession==session,
              cap.recordedFact.map({$0.sameObservation(as:fact)})==true else {
            apiFactDiagnostics.append("foreign_or_unproven_fact");return .foreign
        }
        if acceptedAPIFactIDs.contains(cap.id) {apiFactDiagnostics.append("duplicate_fact");return .duplicate}
        acceptedAPIFactIDs.insert(cap.id);apiFacts.append(fact)
        if apiCount<UInt64.max {apiCount+=1} else {accountingIntegrity=false}
        let requestQualified=fact.outcome == .returned && fact.requestHost.isFinite &&
            fact.requestHost>=fact.binding.plan.boundary &&
            fact.requestHost-fact.binding.plan.boundary<fact.binding.plan.apiWindow &&
            fact.requestHost<fact.binding.shot.intent.deadline-1 && fact.requestHost<lifetimeDeadline &&
            fact.returnedHost.map({$0.isFinite && $0>=fact.requestHost})==true
        if requestQualified {qualifiedAPIIntents.insert(fact.binding.shot.intent.id)}
        let handledValid=handledHost.isFinite && handledHost>=lastHost &&
            fact.returnedHost.map({handledHost >= $0})==true
        if !requestQualified || !handledValid || !accountingIntegrity {
            revokeUnclaimedAPIAuthority();cleanTeardownVerified=false
            phase = .quarantined;stop = fact.outcome == .unknown ? .unknown:.badCompletion;pending=[nil,nil]
            return .recordedUnqualified
        }
        if live {_=advance(handledHost)} // May close/quarantine, never repair it.
        if live,active?.intent.id==fact.binding.shot.intent.id {return .recordedCurrent}
        return .recordedHistorical
    }
    private func retire(_ reason: String, outcome: PhotoOutcome?) {
        guard let a=active else { return }
        retired.append(Retired(intent:a.intent,shot:a.shot,plan:a.plan,counters:counters,apiCount:apiCount,
            outcome:outcome,reason:reason,requestFacts:a.requestFacts,releasedUnused:a.remaining))
        active=nil;pending=[nil,nil]
    }
    func finish(_ shot: Shot, at host: Double, outcome: PhotoOutcome, cleanup: Cleanup) -> Bool {
        guard active?.shot==shot else {return false}
        lastPhotoOutcome=outcome // Keep this shot’s photo facts even if eligibility fails.
        if !photoFacts.contains(where:{$0.intent.id==shot.intent.id}) {
            photoFacts.append(.init(intent:shot.intent,outcome:outcome,observedHost:host,phaseBeforeObservation:phase))
        }
        guard advance(host),currentShot==shot else { return false }
        guard outcome.verified,cleanup.verified,outstandingCount==0,controlWritesQuiescent,
              qualifiedAPIIntents.contains(shot.intent.id),!unreconciledAPIClaim,
              apiCount-shot.intent.apiBaseline==1,
              Role.allCases.allSatisfy({let i=$0.rawValue;return counters[i].take-shot.intent.baseline[i].take==1 && counters[i].uncertain==shot.intent.baseline[i].uncertain}) else {
            halt(.badCompletion,forceUnknown:true);return false
        }
        retire("completed",outcome:outcome);priorIdleWorkRetired=true
        phase = .idle;idleSince=host;idleMaintenanceRemaining=[policy.idleMaintenancePerInterval,policy.idleMaintenancePerInterval]
        if ordinal==policy.maximumIntents { phase = .closed;stop = .limit }
        return true
    }
    func abortBeforeRole(_ intent: Intent, at host: Double, cleanup: Cleanup) -> Bool {
        guard advance(host),phase == .preparing,active?.intent==intent,active?.shot==nil,
              cleanup.verified,outstandingCount==0,controlWritesQuiescent,apiCount==intent.apiBaseline,
              Role.allCases.allSatisfy({let i=$0.rawValue;return counters[i].take==intent.baseline[i].take && counters[i].uncertain==intent.baseline[i].uncertain}) else { return false }
        retire("abortedBeforeRole",outcome:nil);priorIdleWorkRetired=true
        phase = .idle;idleSince=host;idleMaintenanceRemaining=[policy.idleMaintenancePerInterval,policy.idleMaintenancePerInterval]
        if ordinal==policy.maximumIntents { phase = .closed;stop = .limit }
        return true
    }
    // The actual adapter may call this only with its private proof that this
    // logical intent never entered owned camera work. No Cleanup flags are
    // accepted here: the previous idle retirement is historical, not current
    // camera/registry readiness. All physical counts and idle anchors survive.
    func abortUnenteredIntent(_ intent:Intent,at host:Double)->Bool {
        guard let a=active,a.intent==intent,a.shot==nil,a.plan==nil,priorIdleWorkRetired,
              host.isFinite,host>=lastHost,accountingIntegrity,controlWritesQuiescent,
              outstandingCount==0,!unreconciledAPIClaim,apiCount==intent.apiBaseline,
              !apiCapabilities.values.contains(where:{$0.binding.shot.intent.id==intent.id}),
              Role.allCases.allSatisfy({let i=$0.rawValue;return counters[i].take==intent.baseline[i].take && counters[i].uncertain==intent.baseline[i].uncertain}),
              phase == .preparing || (phase == .closed && (stop == .cancelled || stop == .idle || stop == .lifetime || stop == .intentDeadline || stop == .limit)) else {return false}
        let wasPreparing=phase == .preparing
        if wasPreparing {_=advance(host)} else {lastHost=host}
        guard phase == .preparing || phase == .closed else {return false}
        retire("unenteredNoOwnedCameraWork",outcome:nil);lastUnenteredRetirement=intent.id
        // Do not reset idleSince or idleMaintenanceRemaining. A failed user
        // press cannot extend a lease, replenish idle budget, or resurrect it.
        if wasPreparing,phase == .preparing,host<lifetimeDeadline,ordinal<policy.maximumIntents,
           a.admittedFromRetainedLink || host<canonicalIdleDeadlineHost {
            phase = a.admittedFromRetainedLink ? .linkedWarmUnowned:.idle
        } else {
            phase = .closed
            if stop == nil {stop=host>=lifetimeDeadline ? .lifetime:ordinal>=policy.maximumIntents ? .limit:.idle}
        }
        return true
    }
    func verifyClosedAfterUnenteredIntent(connectionOwnershipCleared:Bool)->Bool {
        guard phase == .closed,active==nil,let id=lastUnenteredRetirement,
              retired.last?.intent.id==id,retired.last?.reason=="unenteredNoOwnedCameraWork",
              priorIdleWorkRetired,accountingIntegrity,controlWritesQuiescent,
              outstandingCount==0,!irreversibleRisk,!unreconciledAPIClaim,connectionOwnershipCleared else {return false}
        cleanTeardownVerified=true;return true
    }
    func cancelAfterRole(_ shot: Shot, at host: Double, cleanup: Cleanup) -> Bool {
        guard advance(host),currentShot==shot else { return false }
        guard cleanup.verified,outstandingCount==0,controlWritesQuiescent,apiCount==shot.intent.apiBaseline,
              Role.allCases.allSatisfy({let i=$0.rawValue;return counters[i].take==shot.intent.baseline[i].take && counters[i].uncertain==shot.intent.baseline[i].uncertain}) else {
            halt(.cancelled,forceUnknown:true);return false
        }
        retire("cancelledAfterRole",outcome:nil);phase = .closed;stop = .cancelled;return true
    }
    func verifyClosedCleanup(_ cleanup: Cleanup, connectionOwnershipCleared: Bool) -> Bool {
        guard phase == .closed,cleanup.verified,outstandingCount==0,!irreversibleRisk,!unreconciledAPIClaim,controlWritesQuiescent,connectionOwnershipCleared else { return false }
        if active != nil { retire("cleanTeardown",outcome:nil) }
        cleanTeardownVerified=true;return true
    }
    private func replacementAllowed(session newSession: UUID, peers newPeers: [Peer], at host: Double, physicalReconnectObserved: Bool) -> Bool {
        phase == .closed && cleanTeardownVerified && physicalReconnectObserved && newSession != session && newPeers.count==2 &&
            host.isFinite && host>=lastHost && Set(newPeers.map(\.device))==Set(peers.map(\.device)) &&
            Set(newPeers.map(\.generation)).count==2 &&
            newPeers.allSatisfy { p in !peers.contains(where: {$0.generation==p.generation}) && p.clockOrigin>=lastHost && p.clockOrigin<=host }
    }
    // Consume once. A registry-backed adapter must create/adopt the replacement
    // owner only from this exact observed physical transition, not a caller UUID.
    func consumeReplacement(session newSession:UUID,peers newPeers:[Peer],at host:Double,physicalReconnectObserved:Bool) -> Bool {
        guard !replacementConsumed,replacementAllowed(session:newSession,peers:newPeers,at:host,physicalReconnectObserved:physicalReconnectObserved) else {return false}
        replacementConsumed=true;cleanTeardownVerified=false;phase = .replaced;return true
    }
    func attribute(role: Role, generation: UUID, tag: UInt32, callbackHost: Double, handledHost: Double) -> Attribution {
        guard generation==peers[role.rawValue].generation,callbackHost.isFinite,handledHost.isFinite,handledHost>=callbackHost else {return .unassigned}
        func matches(_ fact: RequestFact?) -> Bool {fact.map {$0.tag==tag && callbackHost >= $0.requestedHost} ?? false}
        let i=role.rawValue
        let current=matches(active?.requestFacts[i]) ? active?.intent.run : nil
        let old=retired.filter {matches($0.requestFacts[i])}
        guard (current == nil ? 0:1)+old.count==1 else {return .unassigned}
        return current.map(Attribution.active) ?? .retired(old[0].intent.run)
    }
}

#endif
