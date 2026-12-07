import Foundation

// Bounded ordinary-only pair ownership. This value never writes, connects, or
// grants optical qualification. The main-actor owner keeps the authoritative
// instance; copied observations and UUIDs cannot replace its active shot.
struct A2OrdinarySession: Sendable {
    static let maximumShots = 2
    static let maximumSeconds = 15.0
    enum Role: String, Codable, Sendable { case primary, secondary }
    enum Phase: String, Codable, Sendable { case warming, prepared, shotActive, closed }
    enum Closure: String, Codable, Sendable {
        case cancelled, failedFinalization, invalidClock, deadline, invalidCounters
        case invalidated, shotLimit
    }
    struct PeerBinding: Codable, Equatable, Sendable {
        let deviceID: UUID
        let generation: UUID
    }
    struct Counters: Codable, Equatable, Sendable {
        let primaryPermits: Int
        let secondaryPermits: Int
        let primaryRequests: Int
        let secondaryRequests: Int
        static let zero = Self(primaryPermits: 0, secondaryPermits: 0, primaryRequests: 0, secondaryRequests: 0)
        var valid: Bool {
            primaryPermits >= 0 && secondaryPermits >= 0 &&
            primaryRequests >= 0 && secondaryRequests >= 0 &&
            primaryRequests <= primaryPermits && secondaryRequests <= secondaryPermits
        }
        func monotonic(after earlier: Self) -> Bool {
            valid && earlier.valid && primaryPermits >= earlier.primaryPermits &&
                secondaryPermits >= earlier.secondaryPermits &&
                primaryRequests >= earlier.primaryRequests && secondaryRequests >= earlier.secondaryRequests
        }
        func oneShotAfter(_ earlier: Self) -> Bool {
            guard valid, earlier.valid else { return false }
            return primaryPermits > earlier.primaryPermits && primaryPermits - earlier.primaryPermits == 1 &&
                secondaryPermits > earlier.secondaryPermits && secondaryPermits - earlier.secondaryPermits == 1 &&
                primaryRequests > earlier.primaryRequests && primaryRequests - earlier.primaryRequests == 1 &&
                secondaryRequests > earlier.secondaryRequests && secondaryRequests - earlier.secondaryRequests == 1
        }
    }
    typealias CounterSnapshot = Counters
    struct Readiness: Sendable {
        let foreground: Bool
        let identitiesCurrent: Bool
        let settingsPrepared: Bool
        let clocksReady: Bool
        let cameraReady: Bool
        let restorationClear: Bool
        let registryEmpty: Bool
        var sessionReady: Bool { foreground && identitiesCurrent && settingsPrepared && clocksReady }
        var shotReady: Bool { sessionReady && cameraReady && restorationClear && registryEmpty }
    }
    struct Completion: Sendable {
        let apiCommitted: Bool
        let normalSaveCompleted: Bool
        let originalVerified: Bool
        let restorationVerified: Bool
        let resultSaved: Bool
        let registryRetired: Bool
        let failureFree: Bool
        var verified: Bool {
            apiCommitted && normalSaveCompleted && originalVerified && restorationVerified &&
                resultSaved && registryRetired && failureFree
        }
    }
    // Construction is restricted to this file. Transport/peer compare the entire
    // issued value, including role, baseline, time and the unguessable token.
    struct RolePermit: Encodable, Equatable, Sendable {
        let token: UUID
        let sessionID: UUID
        let runID: UUID
        let ordinal: Int
        let role: Role
        let peer: PeerBinding
        let issuedHost: Double
        let deadlineHost: Double
        let baselinePermits: Int
        let baselineRequests: Int
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        fileprivate init(importing permit:PhysicalOwner.RolePermit,baseline:Int,ordinal:Int) {
            token=permit.token;sessionID=permit.intent.physicalSession;runID=permit.intent.run;self.ordinal=ordinal
            role=permit.role == .primary ? .primary:.secondary
            peer = .init(deviceID:permit.peer.device,generation:permit.peer.generation)
            issuedHost=permit.intent.started;deadlineHost=permit.intent.deadline
            baselinePermits=baseline;baselineRequests=baseline
        }
#endif
        fileprivate init(sessionID: UUID, runID: UUID, ordinal: Int, role: Role,
                         peer: PeerBinding, issuedHost: Double, deadlineHost: Double,
                         baselinePermits: Int, baselineRequests: Int) {
            token = UUID(); self.sessionID = sessionID; self.runID = runID; self.ordinal = ordinal
            self.role = role; self.peer = peer; self.issuedHost = issuedHost; self.deadlineHost = deadlineHost
            self.baselinePermits = baselinePermits; self.baselineRequests = baselineRequests
        }
    }
    struct Shot: Encodable, Equatable, Sendable {
        let sessionID: UUID
        let runID: UUID
        let ordinal: Int
        let issuedHost: Double
        let deadlineHost: Double
        let baseline: Counters
        let primaryPermit: RolePermit
        let secondaryPermit: RolePermit
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        fileprivate init(importing shot:PhysicalOwner.Shot,ordinal:Int,baseline:Counters,primary:RolePermit,secondary:RolePermit) {
            sessionID=shot.intent.physicalSession;runID=shot.intent.run;self.ordinal=ordinal
            issuedHost=shot.intent.started;deadlineHost=shot.intent.deadline;self.baseline=baseline
            primaryPermit=primary;secondaryPermit=secondary
        }
#endif
        fileprivate init(sessionID: UUID, runID: UUID, ordinal: Int, at host: Double,
                         deadlineHost: Double, baseline: Counters,
                         primary: PeerBinding, secondary: PeerBinding) {
            self.sessionID = sessionID; self.runID = runID; self.ordinal = ordinal
            issuedHost = host; self.deadlineHost = deadlineHost; self.baseline = baseline
            primaryPermit = .init(sessionID: sessionID, runID: runID, ordinal: ordinal,
                role: .primary, peer: primary, issuedHost: host, deadlineHost: deadlineHost,
                baselinePermits: baseline.primaryPermits, baselineRequests: baseline.primaryRequests)
            secondaryPermit = .init(sessionID: sessionID, runID: runID, ordinal: ordinal,
                role: .secondary, peer: secondary, issuedHost: host, deadlineHost: deadlineHost,
                baselinePermits: baseline.secondaryPermits, baselineRequests: baseline.secondaryRequests)
        }
    }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    static func compatibilityShot(_ shot:PhysicalOwner.Shot)->Shot? {
        guard shot.permits.count==2,let ordinal=Int(exactly:shot.intent.ordinal),ordinal>0,
              shot.intent.baseline.count==2,
              let pp=Int(exactly:shot.intent.baseline[0].take),let sp=Int(exactly:shot.intent.baseline[1].take) else {return nil}
        let baseline=Counters(primaryPermits:pp,secondaryPermits:sp,primaryRequests:pp,secondaryRequests:sp)
        let p=shot.permits[0],s=shot.permits[1]
        let primary=RolePermit(importing:p,baseline:pp,ordinal:ordinal)
        let secondary=RolePermit(importing:s,baseline:sp,ordinal:ordinal)
        return Shot(importing:shot,ordinal:ordinal,baseline:baseline,primary:primary,secondary:secondary)
    }
#endif
    struct Snapshot: Encodable, Sendable {
        let sessionID: UUID
        let primary: PeerBinding
        let secondary: PeerBinding
        let startedHost: Double
        let deadlineHost: Double
        let phase: Phase
        let closure: Closure?
        let lastOrdinal: Int
        let activeShot: Shot?
        let counters: Counters
        let lastCompletedHost: Double?
        let minimumShotInterval: Double?
        let rechargeVerified = false
    }
    struct FFE1Binding: Sendable {
        let permit: RolePermit
        let targetTag: UInt32
        let requestedHost: Double
        func matches(secondBCDValue: UInt64, callbackHost: Double, handledHost: Double) -> Bool {
            requestedHost.isFinite && requestedHost >= permit.issuedHost &&
                callbackHost.isFinite && handledHost.isFinite && callbackHost >= requestedHost &&
                handledHost >= callbackHost && secondBCDValue == UInt64(targetTag) * 1000
        }
    }
    enum FFE1Attribution: Equatable, Sendable { case active, retired(Int), unassigned }
    // Metadata attribution only. Never a send, discharge or recharge permit.
    static func attributeFFE1(secondBCDValue: UInt64, callbackHost: Double, handledHost: Double,
        active: FFE1Binding?, retired: [FFE1Binding]) -> FFE1Attribution {
        guard retired.count <= maximumShots else { return .unassigned }
        let current = active?.matches(secondBCDValue: secondBCDValue, callbackHost: callbackHost, handledHost: handledHost) == true
        let old = retired.indices.filter { retired[$0].matches(secondBCDValue: secondBCDValue,
            callbackHost: callbackHost, handledHost: handledHost) }
        guard (current ? 1 : 0) + old.count == 1 else { return .unassigned }
        return current ? .active : .retired(old[0])
    }
    let sessionID: UUID
    let primary: PeerBinding
    let secondary: PeerBinding
    let startedHost: Double
    let deadlineHost: Double
    // nil deliberately forbids shot two: no recharge interval has been qualified.
    // Explicit finite values are bounded test policy, never a recharge claim.
    let minimumShotInterval: Double?
    private(set) var phase: Phase = .warming
    private(set) var closure: Closure?
    private(set) var activeShot: Shot?
    private(set) var lastOrdinal = 0
    private(set) var counters: Counters = .zero
    private(set) var lastCompletedHost: Double?
    private var lastHost: Double
    private var issuedRunIDs: [UUID] = [] // At most two, including cancelled runs.

    init?(sessionID: UUID, primary: PeerBinding, secondary: PeerBinding,
          startedHost: Double, deadlineHost: Double, minimumShotInterval: Double? = nil) {
        guard primary.deviceID != secondary.deviceID, primary.generation != secondary.generation,
              startedHost.isFinite, startedHost >= 0, deadlineHost.isFinite,
              deadlineHost > startedHost, deadlineHost - startedHost <= Self.maximumSeconds,
              minimumShotInterval.map({ $0.isFinite && $0 >= 0 }) ?? true else { return nil }
        self.sessionID = sessionID; self.primary = primary; self.secondary = secondary
        self.startedHost = startedHost; self.deadlineHost = deadlineHost
        self.minimumShotInterval = minimumShotInterval; lastHost = startedHost
    }
    var snapshot: Snapshot {
        .init(sessionID: sessionID, primary: primary, secondary: secondary,
            startedHost: startedHost, deadlineHost: deadlineHost, phase: phase,
            closure: closure, lastOrdinal: lastOrdinal, activeShot: activeShot,
            counters: counters, lastCompletedHost: lastCompletedHost,
            minimumShotInterval: minimumShotInterval)
    }
    var isClosed: Bool { phase == .closed }
    // Identity/counter scope for observing an idle pair's live preparation
    // readiness. Warming is allowed so observation does not require a shot
    // permit first. This does not assert clock/camera readiness, advance time,
    // extend a deadline, consume a slot, or authorize a Take.
    func matchesPreparedPair(sessionID: UUID, primary: PeerBinding, secondary: PeerBinding,
                             counters observed: Counters, at host: Double) -> Bool {
        !isClosed && (phase == .warming || phase == .prepared) && activeShot == nil &&
            self.sessionID == sessionID && self.primary == primary && self.secondary == secondary &&
            observed.valid && observed == counters && host.isFinite &&
            host >= startedHost && host >= lastHost && host < deadlineHost
    }
    private mutating func advance(to host: Double) -> Bool {
        guard !isClosed else { return false }
        guard host.isFinite, host >= lastHost else { close(.invalidClock); return false }
        lastHost = host
        guard host < deadlineHost else { close(.deadline); return false }
        return true
    }
    @discardableResult mutating func updateReadiness(at host: Double, readiness: Readiness) -> Bool {
        guard advance(to: host) else { return false }
        guard readiness.foreground, readiness.identitiesCurrent else { close(.invalidated); return false }
        guard activeShot == nil else { return false }
        phase = readiness.sessionReady ? .prepared : .warming
        return phase == .prepared
    }
    mutating func beginShot(runID: UUID, at host: Double, counters observed: Counters,
                           readiness: Readiness) -> Shot? {
        guard advance(to: host), activeShot == nil else { return nil }
        guard readiness.foreground, readiness.identitiesCurrent else { close(.invalidated); return nil }
        guard observed.valid, observed == counters else { close(.invalidCounters); return nil }
        guard readiness.shotReady else { phase = .warming; return nil }
        guard lastOrdinal < Self.maximumShots, deadlineHost - host > 3,
              !issuedRunIDs.contains(runID) else { return nil }
        if let lastCompletedHost {
            guard let minimumShotInterval, host >= lastCompletedHost,
                  host - lastCompletedHost >= minimumShotInterval else { return nil }
        }
        let shot = Shot(sessionID: sessionID, runID: runID, ordinal: lastOrdinal + 1,
            at: host, deadlineHost: deadlineHost, baseline: observed, primary: primary, secondary: secondary)
        lastOrdinal = shot.ordinal; issuedRunIDs.append(runID); activeShot = shot; phase = .shotActive
        return shot
    }
    func matches(_ shot: Shot) -> Bool { !isClosed && activeShot == shot }
    // A true result acknowledges successful finalization, not permission for a
    // next photo. Inspect phase and perform fresh beginShot readiness checks.
    @discardableResult mutating func finalizeShot(_ shot: Shot, at host: Double,
        counters observed: Counters, completion: Completion) -> Bool {
        guard matches(shot) else { return false }
        guard host.isFinite, host >= lastHost else { close(.invalidClock); return false }
        lastHost = host
        guard observed.monotonic(after: counters) else { close(.invalidCounters); return false }
        counters = observed // Preserve partial/unknown consumption before rejecting.
        guard observed.oneShotAfter(shot.baseline) else { close(.invalidCounters); return false }
        guard completion.verified else { close(.failedFinalization); return false }
        activeShot = nil; lastCompletedHost = host
        if host >= deadlineHost { close(.deadline) }
        else if lastOrdinal == Self.maximumShots { close(.shotLimit) }
        else { phase = .warming } // Live readiness must be re-observed.
        return true
    }
    mutating func cancelShot(_ shot: Shot, counters observed: Counters? = nil) {
        guard activeShot == shot else { return }
        close(.cancelled, counters: observed)
    }
    mutating func close(_ reason: Closure = .invalidated, counters observed: Counters? = nil) {
        guard !isClosed else { return }
        if let observed {
            guard observed.monotonic(after: counters) else { phase = .closed; closure = .invalidCounters; return }
            counters = observed
        }
        phase = .closed; closure = reason
        // Preserve the active consumed identity for terminal evidence.
    }
}


// Narrow recovery evidence for an explicitly rejected FIRST binding, before any
// context or role permit exists. No decoder can mint this live observation.
// This does not qualify a photo, retain a session, or permit an automatic retry.
struct A2PreContextAbort: Encodable, Equatable, Sendable {
    let stage = "sessionBindRejectedBeforePermit"
    let runID: UUID
    let sessionID: UUID
    let primary: A2OrdinarySession.PeerBinding
    let secondary: A2OrdinarySession.PeerBinding
    let rejectedHost: Double
    let counters: A2OrdinarySession.Counters
    init?(runID: UUID, sessionID: UUID, primary: A2OrdinarySession.PeerBinding,
        secondary: A2OrdinarySession.PeerBinding, rejectedHost: Double,
        counters: A2OrdinarySession.Counters, identityCurrent: Bool, noIssuedRole: Bool) {
        guard identityCurrent, noIssuedRole, counters == .zero,
              primary.deviceID != secondary.deviceID, primary.generation != secondary.generation,
              rejectedHost.isFinite, rejectedHost >= 0 else { return nil }
        self.runID = runID; self.sessionID = sessionID; self.primary = primary; self.secondary = secondary
        self.rejectedHost = rejectedHost; self.counters = counters
    }
    struct Closed: Encodable, Equatable, Sendable {
        let rejection: A2PreContextAbort
        let closedHost: Double
        let scope = "local owners and write authority retired; physical disconnect completion is not asserted"
        init?(rejection: A2PreContextAbort, closedHost: Double,
            primaryGeneration: UUID?, secondaryGeneration: UUID,
            primaryPermits: Int, primaryRequests: Int, secondaryPermits: Int, secondaryRequests: Int,
            ownershipCleared: Bool, primaryInactive: Bool, secondaryInactive: Bool) {
            guard closedHost.isFinite, closedHost >= rejection.rejectedHost,
                  primaryGeneration == rejection.primary.generation, secondaryGeneration == rejection.secondary.generation,
                  primaryPermits == 0, primaryRequests == 0, secondaryPermits == 0, secondaryRequests == 0,
                  ownershipCleared, primaryInactive, secondaryInactive else { return nil }
            self.rejection = rejection; self.closedHost = closedHost
        }
    }
    struct Recovery: Encodable, Sendable {
        let closed: Closed
        let verifiedHost: Double
        let operationSucceeded = false
        let nextAdmission = "freshManualOnly"
        let automaticRetry = false
        let photoSaved = false
        init?(closed: Closed, at host: Double, explicitRejectionCurrent: Bool,
            contextNeverCreated: Bool, completionNeverStarted: Bool, noCaptureInFlight: Bool,
            registryEmpty: Bool, originalOwnerCurrent: Bool, hardwareRestored: Bool,
            originalIntentRestored: Bool, pendingRestoreClear: Bool, foreground: Bool,
            closureStillCurrent: Bool, resultSaved: Bool, ordinaryOutcomeSaved: Bool) {
            guard host.isFinite, host >= closed.closedHost, explicitRejectionCurrent,
                  contextNeverCreated, completionNeverStarted, noCaptureInFlight, registryEmpty,
                  originalOwnerCurrent, hardwareRestored, originalIntentRestored,
                  pendingRestoreClear, foreground, closureStillCurrent, resultSaved, ordinaryOutcomeSaved else { return nil }
            self.closed = closed; self.verifiedHost = host
        }
    }
}
