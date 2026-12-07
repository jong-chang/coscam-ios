import Foundation

// Pure target selection. No capture permission, wire payload, timers or I/O.
// Query time is an observed actual host time; only the target is future-valued.
// The capture binds this proof to one immutable frame boundary before entry.
struct A2ConsensusTargetPlanner {
    struct Window: Equatable, Codable, Sendable {
        let lower: Double, upper: Double
        func intersection(_ other: Window) -> Window? {
            let lo = max(lower, other.lower), hi = min(upper, other.upper)
            return lo < hi ? Window(lower: lo, upper: hi) : nil
        }
    }
    struct Model: Equatable, Codable, Sendable {
        let generation: UUID
        let status: String
        let fullOffsetBits: UInt64
        let recentOffsetBits: UInt64?
        let recentCount: Double?
    }
    struct Plan: Equatable, Codable, Sendable {
        let queryHost: Double, boundaryHost: Double, targetHost: Double
        let primaryDeadline: Double, secondaryDeadline: Double
        let primaryModel: Model, secondaryModel: Model
        let primaryTag: UInt32, secondaryTag: UInt32
        let preservedOriginalTarget: Bool
        let theoreticalIntersections: [Window]
        let candidatesEvaluated: Int
    }
    static let maximumBinsPerPeer = 8
    static let maximumIntersections = maximumBinsPerPeer * maximumBinsPerPeer

    private static func model(_ clock: A2ClockProjection, at now: Double) -> Model? {
        let q = clock.preparationQuality(at: now)
        guard q.ready, let generation = clock.generation,
              let full = q.values["a2ClockOffsetMs"], full.isFinite,
              q.values["a2ClockQueryHost"] == now else { return nil }
        if q.experimental {
            guard let recent = q.values["recent_a2ClockOffsetMs"], recent.isFinite,
                  let count = q.values["a2ClockRecentCount"], count >= 10 else { return nil }
            return .init(generation: generation, status: q.rawStatus.rawValue,
                fullOffsetBits: full.bitPattern, recentOffsetBits: recent.bitPattern, recentCount: count)
        }
        guard q.rawStatus == .usable else { return nil }
        return .init(generation: generation, status: q.rawStatus.rawValue,
            fullOffsetBits: full.bitPattern, recentOffsetBits: nil, recentCount: nil)
    }

    // Candidate generation only: approximate inverse arithmetic is never a grant.
    // Each final midpoint is checked using the existing exact, outward-bounded oracle.
    private static func windows(_ clock: A2ClockProjection, now: Double, domain: Window) -> [Window]? {
        let q = clock.preparationQuality(at: now)
        guard q.ready, let full = q.values["a2ClockDeviceAtQueryMs"], full.isFinite else { return nil }
        if !q.experimental { return [domain] }
        guard let recent = q.values["recent_a2ClockDeviceAtQueryMs"], recent.isFinite,
              abs(full - recent) < 1 else { return [] }
        let firstValue = min(full, recent) + (domain.lower - now) * 1000
        let lastValue = max(full, recent) + (domain.upper - now) * 1000
        guard firstValue.isFinite, lastValue.isFinite, firstValue >= 0,
              lastValue <= Double(UInt32.max), firstValue <= lastValue else { return nil }
        let first = Int(floor(firstValue)), last = Int(floor(lastValue))
        guard last >= first, last - first + 1 <= maximumBinsPerPeer else { return nil }
        var result: [Window] = []
        for bin in first...last {
            // Both projections must lie in the same [bin,bin+1) interval.
            let lower = now + max((Double(bin) - full) / 1000, (Double(bin) - recent) / 1000)
            let upper = now + min((Double(bin + 1) - full) / 1000, (Double(bin + 1) - recent) / 1000)
            guard lower.isFinite, upper.isFinite else { return nil }
            if let clipped = Window(lower: lower, upper: upper).intersection(domain) { result.append(clipped) }
        }
        return result
    }

    static func acceptedTag(_ clock: A2ClockProjection, now: Double, target: Double, deadline: Double) -> UInt32? {
        // Always regenerate for this exact target; never reuse another target's proof.
        let s = clock.exactTagConsensusSnapshot(at: now, targetHost: target, deadlineHost: deadline)
        guard s.values["a2ClockQueryHost"] == now else { return nil }
        if s.status == .experimentalConsensus {
            guard s.values["a2ClockConsensusTargetHost"] == target,
                  s.values["a2ClockConsensusProvisional"] == 0,
                  s.values["a2ClockExactTagAgreement"] == 1,
                  s.values["a2ClockConsensusQueryInvariant"] == 1 else { return nil }
        }
        return A2DualTimingPolicy.targetTag(snapshot: s, evaluatedHost: now, targetHost: target, deadlineHost: deadline)
    }

    static func select(primary: A2ClockProjection, secondary: A2ClockProjection,
        now: Double, boundary: Double, primaryDeadline: Double, secondaryDeadline: Double) -> Plan? {
        guard [now, boundary, primaryDeadline, secondaryDeadline].allSatisfy({ $0.isFinite }), now >= 0,
              boundary - now >= 0.074, boundary - now <= 0.077,
              let aModel = model(primary, at: now), let bModel = model(secondary, at: now) else { return nil }
        let lo = max(boundary + 0.001, now.nextUp)
        let hi = min(boundary + 0.004, now + 0.078,
                     (primaryDeadline - 1).nextDown, (secondaryDeadline - 1).nextDown)
        guard lo.isFinite, hi.isFinite, lo <= hi else { return nil }
        let domain = Window(lower: lo, upper: hi)
        func make(_ target: Double, original: Bool, intersections: [Window], checks: Int) -> Plan? {
            guard target >= lo, target <= hi,
                  let a = acceptedTag(primary, now: now, target: target, deadline: primaryDeadline),
                  let b = acceptedTag(secondary, now: now, target: target, deadline: secondaryDeadline) else { return nil }
            return .init(queryHost: now, boundaryHost: boundary, targetHost: target,
                primaryDeadline: primaryDeadline, secondaryDeadline: secondaryDeadline,
                primaryModel: aModel, secondaryModel: bModel, primaryTag: a, secondaryTag: b,
                preservedOriginalTarget: original, theoreticalIntersections: intersections, candidatesEvaluated: checks)
        }
        let original = now + 0.078
        if let unchanged = make(original, original: true, intersections: [], checks: 1) { return unchanged }
        guard lo < hi else { return nil }
        guard let aa = windows(primary, now: now, domain: domain),
              let bb = windows(secondary, now: now, domain: domain) else { return nil }
        var intersections: [Window] = []
        for a in aa { for b in bb { if let w = a.intersection(b) { intersections.append(w) } } }
        guard intersections.count <= maximumIntersections else { return nil }
        intersections.sort { $0.lower == $1.lower ? $0.upper < $1.upper : $0.lower < $1.lower }
        var checks = 1
        for w in intersections {
            let target = w.lower + (w.upper - w.lower) / 2
            // No sub-ULP endpoint guessing or fallback numerical search.
            guard target > w.lower, target < w.upper else { continue }
            checks += 1
            if let planned = make(target, original: false, intersections: intersections, checks: checks) { return planned }
        }
        return nil
    }

    // Read-only validation of this one plan, never selection/retry or authority.
    // Current camera/cancel/capacity/generation/run/once-only transport guards
    // remain the caller's responsibility and must be checked before actual writes.
    static func recheck(_ plan: Plan, primary: A2ClockProjection, secondary: A2ClockProjection,
                        now: Double, primaryDeadline: Double, secondaryDeadline: Double) -> Bool {
        guard now.isFinite, now >= plan.queryHost,
              primaryDeadline == plan.primaryDeadline, secondaryDeadline == plan.secondaryDeadline,
              // Phase is the committed origin/boundary geometry. Rechecking it
              // against a later write time would silently shrink the send window.
              plan.boundaryHost - plan.queryHost >= 0.074,
              plan.boundaryHost - plan.queryHost <= 0.077, now < plan.boundaryHost,
              model(primary, at: now) == plan.primaryModel,
              model(secondary, at: now) == plan.secondaryModel else { return false }
        return acceptedTag(primary, now: now, target: plan.targetHost, deadline: primaryDeadline) == plan.primaryTag &&
            acceptedTag(secondary, now: now, target: plan.targetHost, deadline: secondaryDeadline) == plan.secondaryTag
    }
}
