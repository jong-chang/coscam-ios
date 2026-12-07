import Foundation

// Isolated finite proposal, not connected to Bluetooth or the normal camera.
// The caller supplies the actual ordered per-role clocks and ORIGINAL settings
// expiry hosts (settings initialization + 1 s, never ACK/return + another 1 s).
// Identity, generation/epoch, current owner, cancellation, unknown I/O, and
// settingsReady remain mandatory caller checks on every poll. This helper
// grants no write, clock refresh, target, camera, or optical authority.
struct A2GroupClockQualityPreparation: Sendable {
    enum InitializationFailure: String, Error {
        case invalidCount, invalidRoster, invalidTime, settingsExpiryAssertion
    }
    enum Decision: String, Sendable { case pending, ready, stop }
    enum Reason: String, Sendable {
        case waitingForQuality, waitingForPlannerModel, allRolesReady, deadlineReached
        case ownerIdleReservationBudgetExhausted, ownerIdleDeadlineReached
        case invalidHost, hostRegression, invalidRoster, terminalProjection, inconsistentQuality, stoppedByOwner
    }
    struct RoleStatus: Sendable {
        let role: Int
        let rawStatus: A2ClockProjection.Status
        let ready: Bool, experimental: Bool, plannerModelReady: Bool
        // Observation metadata copied from existing qualities; nil = not computed.
        let recentCount:Double?,recentSpreadMs:Double?
        init(role:Int,rawStatus:A2ClockProjection.Status,ready:Bool,experimental:Bool,plannerModelReady:Bool,
             recentCount:Double?=nil,recentSpreadMs:Double?=nil){
            self.role=role;self.rawStatus=rawStatus;self.ready=ready;self.experimental=experimental
            self.plannerModelReady=plannerModelReady;self.recentCount=recentCount;self.recentSpreadMs=recentSpreadMs
        }
    }
    struct Assessment: Sendable {
        let decision: Decision, reason: Reason
        let checkedHost: Double?, deadlineHost: Double
        // Empty means no clock query was performed (e.g. expired/invalid host).
        let roles: [RoleStatus]
    }

    // A research scheduling allowance, not a measured radio/OS latency bound.
    static let researchSchedulingMarginSeconds = 0.040
    let expectedCount: Int
    let settingsExpiryHosts: [Double], settingsLastReturnedHosts: [Double], physicalPeerDeadlines: [Double]
    let originalRequestHost: Double, startHost: Double, ownerIdleDeadlineHost: Double
    let unreservedDeadlineHost: Double, reservationSeconds: Double, deadlineHost: Double
    let ownerIdleDeadlineDominates: Bool
    private var lastAssessmentHost: Double?
    private(set) var terminalReason: Reason?

    init(expectedCount: Int, settingsExpiryHosts: [Double], settingsLastReturnedHosts: [Double],
         originalRequestHost: Double, physicalPeerDeadlines: [Double], ownerIdleDeadlineHost: Double,
         startHost: Double) throws {
        guard expectedCount >= 2 else { throw InitializationFailure.invalidCount }
        guard settingsExpiryHosts.count == expectedCount,
              settingsLastReturnedHosts.count == expectedCount,
              physicalPeerDeadlines.count == expectedCount else { throw InitializationFailure.invalidRoster }
        guard originalRequestHost.isFinite, originalRequestHost >= 0,
              startHost.isFinite, startHost >= originalRequestHost,
              settingsExpiryHosts.allSatisfy({ $0.isFinite && $0 > originalRequestHost }),
              physicalPeerDeadlines.allSatisfy({ $0.isFinite && $0 > 0 }),
              settingsLastReturnedHosts.allSatisfy({ $0.isFinite && $0 >= originalRequestHost && $0 <= startHost }),
              ownerIdleDeadlineHost.isFinite, ownerIdleDeadlineHost > 0 else {
            throw InitializationFailure.invalidTime
        }
        let requestLimit = originalRequestHost + 15.0 - 1.0
        let reserve = Self.researchSchedulingMarginSeconds + A2GroupTargetPlanner.maximumReadbackAgeSeconds
        let physicalLimits = physicalPeerDeadlines.map { $0 - 1.0 }
        let returnAssertionLimits = settingsLastReturnedHosts.map { $0 + 1.0 }
        guard requestLimit.isFinite, requestLimit > originalRequestHost,
              reserve.isFinite, reserve > 0,
              physicalLimits.allSatisfy(\.isFinite),
              returnAssertionLimits.allSatisfy(\.isFinite),
              let settingsLimit = settingsExpiryHosts.min(), let physicalLimit = physicalLimits.min(),
              let minimumReturnAssertion = returnAssertionLimits.min() else {
            throw InitializationFailure.invalidTime
        }
        // Return + 1 is checked as an upper bound on supplied ORIGINAL expiry,
        // never selected as a replacement eligibility deadline.
        guard settingsExpiryHosts.indices.allSatisfy({
            settingsExpiryHosts[$0] > settingsLastReturnedHosts[$0] &&
            settingsExpiryHosts[$0] <= returnAssertionLimits[$0]
        }), settingsLimit <= minimumReturnAssertion else { throw InitializationFailure.settingsExpiryAssertion }
        let otherLimit = min(settingsLimit, requestLimit, physicalLimit)
        let unreserved = min(otherLimit, ownerIdleDeadlineHost)
        let deadline = unreserved - reserve
        guard unreserved.isFinite, deadline.isFinite, deadline < unreserved else {
            throw InitializationFailure.invalidTime
        }
        self.expectedCount = expectedCount; self.settingsExpiryHosts = settingsExpiryHosts
        self.settingsLastReturnedHosts = settingsLastReturnedHosts
        self.originalRequestHost = originalRequestHost; self.physicalPeerDeadlines = physicalPeerDeadlines
        self.ownerIdleDeadlineHost = ownerIdleDeadlineHost; self.startHost = startHost
        ownerIdleDeadlineDominates = ownerIdleDeadlineHost <= otherLimit
        unreservedDeadlineHost = unreserved; reservationSeconds = reserve; deadlineHost = deadline
        // An already exhausted original budget is valid evidence, not a reason
        // to mint a new deadline. assess() will stop before querying any clock.
    }

    mutating func stop() { terminalReason = terminalReason ?? .stoppedByOwner }

    mutating func assess(clocks: [A2ClockProjection], at host: Double) -> Assessment {
        func result(_ decision: Decision, _ reason: Reason, _ roles: [RoleStatus] = []) -> Assessment {
            .init(decision: decision, reason: reason, checkedHost: host.isFinite ? host : nil,
                  deadlineHost: deadlineHost, roles: roles)
        }
        if let terminalReason { return result(.stop, terminalReason) }
        guard host.isFinite, host >= startHost else {
            terminalReason = .invalidHost; return result(.stop, .invalidHost)
        }
        guard lastAssessmentHost.map({ host >= $0 }) ?? true else {
            terminalReason = .hostRegression; return result(.stop, .hostRegression)
        }
        lastAssessmentHost = host
        guard host < ownerIdleDeadlineHost else {
            terminalReason = .ownerIdleDeadlineReached; return result(.stop, .ownerIdleDeadlineReached)
        }
        guard host < deadlineHost else {
            let reason: Reason = ownerIdleDeadlineDominates ? .ownerIdleReservationBudgetExhausted : .deadlineReached
            terminalReason = reason; return result(.stop, reason)
        }
        guard clocks.count == expectedCount else {
            terminalReason = .invalidRoster; return result(.stop, .invalidRoster)
        }
        // Every actual projection is queried at this one immutable host time.
        // The projection's genuine experimental-ready decision is preserved;
        // no status threshold, sample window, or sample is changed here.
        let qualities = clocks.map { $0.preparationQuality(at: host) }
        let modelsReady = clocks.map { A2GroupTargetPlanner.preparationModelReady($0, at: host) }
        let roles = qualities.enumerated().map {
            RoleStatus(role: $0.offset, rawStatus: $0.element.rawStatus,
                       ready: $0.element.ready, experimental: $0.element.experimental,
                       plannerModelReady: modelsReady[$0.offset],recentCount:$0.element.values["a2ClockRecentCount"],
                       recentSpreadMs:$0.element.values["recent_a2ClockResidualSpanMs"])
        }
        if qualities.contains(where: { value in
            switch value.rawStatus {
            case .inactive, .regression, .invalidHost, .outOfRange: return true
            default: return false
            }
        }) {
            terminalReason = .terminalProjection; return result(.stop, .terminalProjection, roles)
        }
        if qualities.allSatisfy(\.ready) {
            return modelsReady.allSatisfy({ $0 }) ? result(.ready, .allRolesReady, roles) :
                result(.pending, .waitingForPlannerModel, roles)
        }
        let onlyRecognizedPending = qualities.allSatisfy { value in
            if value.ready { return true }
            switch value.rawStatus {
            case .warming, .unstableResidual, .stale, .delayedHandler: return true
            default: return false
            }
        }
        guard onlyRecognizedPending else {
            terminalReason = .inconsistentQuality; return result(.stop, .inconsistentQuality, roles)
        }
        return result(.pending, .waitingForQuality, roles)
    }
}
