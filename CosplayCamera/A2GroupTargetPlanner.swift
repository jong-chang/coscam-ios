import Foundation

// N-peer planning only. This value does not grant transport, capture, or retry
// authority. The old one/two-peer route and its serialization remain unchanged.
// A group caller must additionally bind selection/run/photo/epoch, fresh camera
// readback, cancellation, per-device ownership and once-only write capabilities.
struct A2GroupTargetPlanner {
    typealias Window = A2ConsensusTargetPlanner.Window
    typealias Model = A2ConsensusTargetPlanner.Model

    struct Peer: Sendable {
        let role: Int
        let deviceID: UUID
        let expectedGeneration: UUID
        let clock: A2ClockProjection
        let deadlineHost: Double
    }

    // These are software work/storage limits supplied by the caller. They are
    // not a claimed BLE hardware maximum or a validated device-count guarantee.
    struct Limits: Equatable, Codable, Sendable {
        let maximumPeers: Int
        let maximumIntersections: Int
        let maximumCandidates: Int
        var valid: Bool {
            maximumPeers >= 2 && maximumIntersections >= 1 && maximumCandidates >= 1
        }
    }

    struct PeerProof: Equatable, Codable, Sendable {
        let role: Int
        let deviceID: UUID
        let generation: UUID
        let deadlineHost: Double
        let model: Model
        let tag: UInt32
    }

    struct Plan: Equatable, Codable, Sendable {
        let selectionID: UUID
        let expectedCount: Int
        let queryHost: Double
        let boundaryHost: Double
        let targetHost: Double
        let peers: [PeerProof] // Canonical role order, never discovery order.
        // In V2 this reports selection of the unchanged h+78 primary
        // candidate, not preservation of an earlier opportunity's wire target.
        let preservedOriginalTarget: Bool
        let theoreticalIntersections: [Window]
        let candidatesEvaluated: Int
        let resourceLimits: Limits
        let geometryVersion: A2GroupGeometryVersion?
        let readbackHost: Double?
        let readbackSnapshotID: UUID?
        let opportunityID: UUID?
        let cycleIndex: Int?
        let boundaryOpportunity: A2GroupBoundaryOpportunity?
        let finalReadbackSnapshotID: UUID?
        let finalReadbackHost: Double?
        let finalObservationProof: A2GroupFinalObservationProof?

        init(selectionID: UUID, expectedCount: Int, queryHost: Double, boundaryHost: Double,
             targetHost: Double, peers: [PeerProof], preservedOriginalTarget: Bool,
             theoreticalIntersections: [Window], candidatesEvaluated: Int, resourceLimits: Limits,
             geometryVersion: A2GroupGeometryVersion? = nil, readbackHost: Double? = nil,
             readbackSnapshotID: UUID? = nil, opportunityID: UUID? = nil, cycleIndex: Int? = nil,
             boundaryOpportunity: A2GroupBoundaryOpportunity? = nil,
             finalReadbackSnapshotID: UUID? = nil, finalReadbackHost: Double? = nil,
             finalObservationProof: A2GroupFinalObservationProof? = nil) {
            self.selectionID = selectionID; self.expectedCount = expectedCount; self.queryHost = queryHost
            self.boundaryHost = boundaryHost; self.targetHost = targetHost; self.peers = peers
            self.preservedOriginalTarget = preservedOriginalTarget; self.theoreticalIntersections = theoreticalIntersections
            self.candidatesEvaluated = candidatesEvaluated; self.resourceLimits = resourceLimits
            self.geometryVersion = geometryVersion; self.readbackHost = readbackHost
            self.readbackSnapshotID = readbackSnapshotID; self.opportunityID = opportunityID
            self.cycleIndex = cycleIndex; self.boundaryOpportunity = boundaryOpportunity
            self.finalReadbackSnapshotID = finalReadbackSnapshotID; self.finalReadbackHost = finalReadbackHost
            self.finalObservationProof = finalObservationProof
        }
        var grantsCaptureAuthority: Bool { false }
        var physicalSynchronizationVerified: Bool { false }
    }

    static let maximumBinsPerPeer = A2ConsensusTargetPlanner.maximumBinsPerPeer
    static let maximumReadbackAgeSeconds = 0.040
    static let maximumBudgetSamplesPerPeer = 64 // Bounded observation history, not a radio limit.

    private static func ordered(_ peers: [Peer], expectedCount: Int, limits: Limits) -> [Peer]? {
        guard limits.valid, expectedCount >= 2, expectedCount <= limits.maximumPeers,
              peers.count == expectedCount, Set(peers.map(\.deviceID)).count == expectedCount,
              Set(peers.map(\.expectedGeneration)).count == expectedCount else { return nil }
        let sorted = peers.sorted { $0.role < $1.role }
        guard sorted.enumerated().allSatisfy({ $0.offset == $0.element.role }),
              sorted.allSatisfy({ $0.clock.generation == $0.expectedGeneration && $0.deadlineHost.isFinite }) else { return nil }
        return sorted
    }

    // Same immutable full/recent model identity as the legacy two-peer planner.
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

    // Read-only preparation order check using the EXACT immutable model
    // predicate that select()/recheck() already use. This is not a target,
    // common-bin feasibility, acceptedTag, write or capture permission.
    static func preparationModelReady(_ clock:A2ClockProjection,at host:Double)->Bool {
        model(clock,at:host) != nil
    }

    // Approximate inversion produces candidates only. Every selected midpoint
    // goes through A2ConsensusTargetPlanner.acceptedTag's original exact oracle.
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
            let lower = now + max((Double(bin) - full) / 1000, (Double(bin) - recent) / 1000)
            let upper = now + min((Double(bin + 1) - full) / 1000, (Double(bin + 1) - recent) / 1000)
            guard lower.isFinite, upper.isFinite else { return nil }
            if let w = Window(lower: lower, upper: upper).intersection(domain) { result.append(w) }
        }
        return result
    }

    private static func validWindows(_ list: [Window]) -> Bool {
        for i in list.indices {
            let w = list[i]
            guard w.lower.isFinite, w.upper.isFinite, w.lower < w.upper else { return false }
            if i > 0, list[i - 1].upper > w.lower { return false }
        }
        return true
    }

    // If all N lists are nonempty and have m_i disjoint sorted intervals,
    // their intersection has at most sum(m_i) - N + 1 components: each pairwise
    // emitted overlap advances at least one pointer. For m_i<=8 this is 7N+1,
    // NOT eight, and not 8^N. Any empty list gives the empty intersection.
    // Sequential linear sweeps use bounded intermediate storage; their total
    // running time can be quadratic in N, still no Cartesian product search.
    // nil means invalid input/resource overflow; [] means valid but infeasible.
    static func intersectSorted(_ lists: [[Window]], maximumIntersections: Int) -> [Window]? {
        guard !lists.isEmpty, maximumIntersections >= 1,
              lists.allSatisfy(validWindows) else { return nil }
        if lists.contains(where: { $0.isEmpty }) { return [] }
        guard lists[0].count <= maximumIntersections else { return nil }
        var result = lists[0]
        for next in lists.dropFirst() {
            var merged: [Window] = []
            var i = 0, j = 0
            while i < result.count && j < next.count {
                let a = result[i], b = next[j]
                if let w = a.intersection(b) {
                    // Never truncate a result to make an unsafe plan look valid.
                    guard merged.count < maximumIntersections else { return nil }
                    merged.append(w)
                }
                if a.upper <= b.upper { i += 1 }
                if b.upper <= a.upper { j += 1 }
            }
            result = merged
            if result.isEmpty { break }
        }
        return result
    }

    static func componentCountUpperBound(counts: [Int]) -> Int? {
        guard !counts.isEmpty, counts.allSatisfy({ $0 >= 0 }) else { return nil }
        if counts.contains(0) { return 0 }
        var total = 1
        for count in counts {
            let (sum, overflow) = total.addingReportingOverflow(count - 1)
            guard !overflow else { return nil }
            total = sum
        }
        return total
    }

    static func select(selectionID: UUID, expectedCount: Int, peers: [Peer],
                       now: Double, boundary: Double, limits: Limits) -> Plan? {
        guard now.isFinite, boundary.isFinite, now >= 0,
              boundary - now >= 0.074, boundary - now <= 0.077,
              let peers = ordered(peers, expectedCount: expectedCount, limits: limits) else { return nil }
        var models: [Model] = []
        for peer in peers {
            guard let m = model(peer.clock, at: now) else { return nil }
            models.append(m)
        }
        let lo = max(boundary + 0.001, now.nextUp)
        var hi = min(boundary + 0.004, now + 0.078)
        for peer in peers { hi = min(hi, (peer.deadlineHost - 1).nextDown) }
        guard lo.isFinite, hi.isFinite, lo <= hi else { return nil }
        let domain = Window(lower: lo, upper: hi)
        func make(_ target: Double, original: Bool, intersections: [Window], checks: Int) -> Plan? {
            guard checks <= limits.maximumCandidates, target >= lo, target <= hi else { return nil }
            var proofs: [PeerProof] = []
            for (peer, m) in zip(peers, models) {
                guard let tag = A2ConsensusTargetPlanner.acceptedTag(peer.clock, now: now,
                    target: target, deadline: peer.deadlineHost) else { return nil }
                proofs.append(.init(role: peer.role, deviceID: peer.deviceID, generation: peer.expectedGeneration,
                    deadlineHost: peer.deadlineHost, model: m, tag: tag))
            }
            return .init(selectionID: selectionID, expectedCount: expectedCount, queryHost: now,
                boundaryHost: boundary, targetHost: target, peers: proofs, preservedOriginalTarget: original,
                theoreticalIntersections: intersections, candidatesEvaluated: checks, resourceLimits: limits)
        }
        if let original = make(now + 0.078, original: true, intersections: [], checks: 1) { return original }
        guard lo < hi, limits.maximumCandidates > 1 else { return nil }
        var intervals: [[Window]] = []
        for peer in peers {
            guard let w = windows(peer.clock, now: now, domain: domain) else { return nil }
            intervals.append(w)
        }
        guard let intersections = intersectSorted(intervals, maximumIntersections: limits.maximumIntersections) else { return nil }
        var checks = 1
        for w in intersections {
            guard checks < limits.maximumCandidates else { return nil }
            let target = w.lower + (w.upper - w.lower) / 2
            guard target > w.lower, target < w.upper else { continue }
            checks += 1
            if let plan = make(target, original: false, intersections: intersections, checks: checks) { return plan }
        }
        return nil
    }

    // Same deterministic V1 candidate rule and exact tag oracle, using the
    // frozen boundary instead of requiring h to remain in a 3ms origin band.
    static func selectBoundaryAnchored(selectionID: UUID, expectedCount: Int, peers: [Peer],
        now: Double, opportunity: A2GroupBoundaryOpportunity, limits: Limits) -> Plan? {
        guard opportunity.admitsPlanning(at: now),
              let peers = ordered(peers, expectedCount: expectedCount, limits: limits) else { return nil }
        let boundary = opportunity.boundaryHost
        var models: [Model] = []
        for peer in peers {
            guard let m = model(peer.clock, at: now) else { return nil }
            models.append(m)
        }
        let lo = max(boundary + 0.001, now.nextUp)
        var hi = min(boundary + 0.004, now + 0.078)
        for peer in peers { hi = min(hi, (peer.deadlineHost - 1).nextDown) }
        guard lo.isFinite, hi.isFinite, lo <= hi else { return nil }
        let domain = Window(lower: lo, upper: hi)
        func make(_ target: Double, original: Bool, intersections: [Window], checks: Int) -> Plan? {
            guard checks <= limits.maximumCandidates, target >= lo, target <= hi else { return nil }
            var proofs: [PeerProof] = []
            for (peer, m) in zip(peers, models) {
                guard let tag = A2ConsensusTargetPlanner.acceptedTag(peer.clock, now: now,
                    target: target, deadline: peer.deadlineHost) else { return nil }
                proofs.append(.init(role: peer.role, deviceID: peer.deviceID, generation: peer.expectedGeneration,
                    deadlineHost: peer.deadlineHost, model: m, tag: tag))
            }
            return .init(selectionID: selectionID, expectedCount: expectedCount, queryHost: now,
                boundaryHost: boundary, targetHost: target, peers: proofs, preservedOriginalTarget: original,
                theoreticalIntersections: intersections, candidatesEvaluated: checks, resourceLimits: limits,
                geometryVersion: .boundaryAnchoredV2, readbackHost: opportunity.readbackHost,
                readbackSnapshotID: opportunity.readbackSnapshotID, opportunityID: opportunity.opportunityID,
                cycleIndex: opportunity.cycleIndex, boundaryOpportunity: opportunity)
        }
        if let original = make(now + 0.078, original: true, intersections: [], checks: 1) { return original }
        guard lo < hi, limits.maximumCandidates > 1 else { return nil }
        var intervals: [[Window]] = []
        for peer in peers {
            guard let w = windows(peer.clock, now: now, domain: domain) else { return nil }
            intervals.append(w)
        }
        guard let intersections = intersectSorted(intervals, maximumIntersections: limits.maximumIntersections) else { return nil }
        var checks = 1
        for w in intersections {
            guard checks < limits.maximumCandidates else { return nil }
            let target = w.lower + (w.upper - w.lower) / 2
            guard target > w.lower, target < w.upper else { continue }
            checks += 1
            if let plan = make(target, original: false, intersections: intersections, checks: checks) { return plan }
        }
        return nil
    }

    // V3 keeps the exact candidate rule while R1 supplies the live age anchor.
    static func selectBoundaryAnchoredFreshReadback(selectionID: UUID, expectedCount: Int, peers: [Peer],
        now: Double, opportunity: A2GroupBoundaryOpportunity,
        finalObservationProof: A2GroupFinalObservationProof, limits: Limits) -> Plan? {
        guard finalObservationProof.selectionID == selectionID,
              finalObservationProof.admitsPlanning(at: now, opportunity: opportunity),
              let peers = ordered(peers, expectedCount: expectedCount, limits: limits) else { return nil }
        let boundary = opportunity.boundaryHost
        var models: [Model] = []
        for peer in peers {
            guard let m = model(peer.clock, at: now) else { return nil }
            models.append(m)
        }
        let lo = max(boundary + 0.001, now.nextUp)
        var hi = min(boundary + 0.004, now + 0.078)
        for peer in peers { hi = min(hi, (peer.deadlineHost - 1).nextDown) }
        guard lo.isFinite, hi.isFinite, lo <= hi else { return nil }
        let domain = Window(lower: lo, upper: hi)
        func make(_ target: Double, original: Bool, intersections: [Window], checks: Int) -> Plan? {
            guard checks <= limits.maximumCandidates, target >= lo, target <= hi else { return nil }
            var proofs: [PeerProof] = []
            for (peer, m) in zip(peers, models) {
                guard let tag = A2ConsensusTargetPlanner.acceptedTag(peer.clock, now: now,
                    target: target, deadline: peer.deadlineHost) else { return nil }
                proofs.append(.init(role: peer.role, deviceID: peer.deviceID, generation: peer.expectedGeneration,
                    deadlineHost: peer.deadlineHost, model: m, tag: tag))
            }
            return .init(selectionID: selectionID, expectedCount: expectedCount, queryHost: now,
                boundaryHost: boundary, targetHost: target, peers: proofs, preservedOriginalTarget: original,
                theoreticalIntersections: intersections, candidatesEvaluated: checks, resourceLimits: limits,
                geometryVersion: .boundaryAnchoredFreshReadbackV3, readbackHost: opportunity.readbackHost,
                readbackSnapshotID: opportunity.readbackSnapshotID, opportunityID: opportunity.opportunityID,
                cycleIndex: opportunity.cycleIndex, boundaryOpportunity: opportunity,
                finalReadbackSnapshotID: finalObservationProof.snapshotID, finalReadbackHost: finalObservationProof.sampledHost,
                finalObservationProof: finalObservationProof)
        }
        if let original = make(now + 0.078, original: true, intersections: [], checks: 1) { return original }
        guard lo < hi, limits.maximumCandidates > 1 else { return nil }
        var intervals: [[Window]] = []
        for peer in peers {
            guard let w = windows(peer.clock, now: now, domain: domain) else { return nil }
            intervals.append(w)
        }
        guard let intersections = intersectSorted(intervals, maximumIntersections: limits.maximumIntersections) else { return nil }
        var checks = 1
        for w in intersections {
            guard checks < limits.maximumCandidates else { return nil }
            let target = w.lower + (w.upper - w.lower) / 2
            guard target > w.lower, target < w.upper else { continue }
            checks += 1
            if let plan = make(target, original: false, intersections: intersections, checks: checks) { return plan }
        }
        return nil
    }

    private static func geometryValid(_ plan: Plan) -> Bool {
        switch plan.geometryVersion {
        case nil:
            return plan.readbackHost == nil && plan.readbackSnapshotID == nil && plan.opportunityID == nil &&
                plan.cycleIndex == nil && plan.boundaryOpportunity == nil &&
                plan.finalReadbackSnapshotID == nil && plan.finalReadbackHost == nil && plan.finalObservationProof == nil &&
                plan.boundaryHost - plan.queryHost >= 0.074 && plan.boundaryHost - plan.queryHost <= 0.077
        case .boundaryAnchoredV2:
            guard plan.finalReadbackSnapshotID == nil, plan.finalReadbackHost == nil, plan.finalObservationProof == nil,
                  let opportunity = plan.boundaryOpportunity, opportunity.valid,
                  plan.readbackHost == opportunity.readbackHost,
                  plan.readbackSnapshotID == opportunity.readbackSnapshotID,
                  plan.opportunityID == opportunity.opportunityID, plan.cycleIndex == opportunity.cycleIndex,
                  plan.boundaryHost == opportunity.boundaryHost,
                  opportunity.admitsPlanning(at: plan.queryHost) else { return false }
            return true
        case .boundaryAnchoredFreshReadbackV3:
            guard let opportunity = plan.boundaryOpportunity, let proof = plan.finalObservationProof,
                  proof.selectionID == plan.selectionID,
                  plan.readbackHost == opportunity.readbackHost,
                  plan.readbackSnapshotID == opportunity.readbackSnapshotID,
                  plan.opportunityID == opportunity.opportunityID, plan.cycleIndex == opportunity.cycleIndex,
                  plan.boundaryHost == opportunity.boundaryHost,
                  plan.finalReadbackSnapshotID == proof.snapshotID, plan.finalReadbackHost == proof.sampledHost,
                  proof.admitsPlanning(at: plan.queryHost, opportunity: opportunity) else { return false }
            return true
        }
    }

    static func recheck(_ plan: Plan, selectionID: UUID, expectedCount: Int,
                        peers: [Peer], now: Double) -> Bool {
        guard selectionID == plan.selectionID, expectedCount == plan.expectedCount,
              plan.queryHost.isFinite, plan.queryHost >= 0, plan.boundaryHost.isFinite,
              plan.targetHost.isFinite, now.isFinite, now >= plan.queryHost, now < plan.boundaryHost,
              geometryValid(plan),
              let peers = ordered(peers, expectedCount: expectedCount, limits: plan.resourceLimits),
              peers.count == plan.peers.count,
              plan.candidatesEvaluated >= 1,
              plan.candidatesEvaluated <= plan.resourceLimits.maximumCandidates,
              plan.theoreticalIntersections.count <= plan.resourceLimits.maximumIntersections,
              validWindows(plan.theoreticalIntersections) else { return false }
        // Restore selection's original geometry even for a decoded/constructed
        // value. An exact tag for an arbitrary earlier target is insufficient.
        let lower = max(plan.boundaryHost + 0.001, plan.queryHost.nextUp)
        var upper = min(plan.boundaryHost + 0.004, plan.queryHost + 0.078)
        for proof in plan.peers { upper = min(upper, (proof.deadlineHost - 1).nextDown) }
        guard lower.isFinite, upper.isFinite, plan.targetHost >= lower, plan.targetHost <= upper else { return false }
        if plan.preservedOriginalTarget {
            guard plan.targetHost == plan.queryHost + 0.078, plan.candidatesEvaluated == 1,
                  plan.theoreticalIntersections.isEmpty else { return false }
        } else {
            guard plan.candidatesEvaluated >= 2,
                  plan.theoreticalIntersections.contains(where: {
                      let midpoint = $0.lower + ($0.upper - $0.lower) / 2
                      return midpoint == plan.targetHost && midpoint > $0.lower && midpoint < $0.upper
                  }) else { return false }
        }
        for (peer, proof) in zip(peers, plan.peers) {
            guard peer.role == proof.role, peer.deviceID == proof.deviceID,
                  peer.expectedGeneration == proof.generation, peer.deadlineHost == proof.deadlineHost,
                  model(peer.clock, at: now) == proof.model,
                  A2ConsensusTargetPlanner.acceptedTag(peer.clock, now: now, target: plan.targetHost,
                      deadline: peer.deadlineHost) == proof.tag else { return false }
        }
        return true
    }

    // Timing observations are identified per role/device/physical generation.
    // A host write return is not a receipt, BLE delivery, recharge or light pulse.
    enum MeasurementKind: String, Codable, Sendable { case hostCallReturn, writeAcknowledgement }
    struct SendMeasurement: Equatable, Codable, Sendable {
        let id: UUID
        let role: Int
        let deviceID: UUID
        let generation: UUID
        let requestedHost: Double
        let completedHost: Double
        let kind: MeasurementKind
    }
    struct SuppliedSendBound: Equatable, Codable, Sendable {
        let role: Int
        let deviceID: UUID
        let generation: UUID
        let upperSeconds: Double
        let establishedHost: Double
        let validUntilHost: Double
        let kind: MeasurementKind
        let justificationID: String
    }
    struct SendBudgetPolicy: Equatable, Codable, Sendable {
        let minimumSamplesPerPeer: Int
        let maximumSampleAgeSeconds: Double
        let perPeerMarginSeconds: Double
        let aggregateMarginSeconds: Double
        let requiredBeforeTargetSeconds: Double
    }
    struct CameraReadback: Equatable, Codable, Sendable {
        let snapshotID: UUID
        let selectionID: UUID
        let host: Double
    }
    struct CapacityDecision: Equatable, Codable, Sendable {
        enum Status: String, Codable, Sendable { case acceptedHostEnvelope, unverified, rejected }
        let status: Status
        let reason: String
        let sampleCounts: [Int: Int]
        let observedMaximumSeconds: [Int: Double]
        let suppliedUpperSeconds: [Int: Double]
        let predictedFinishHost: Double?
        let finishLimitHost: Double?
        let cameraReadbackSnapshotID: UUID
        var grantsCaptureAuthority: Bool { false }
        var radioCapacityVerified: Bool { false }
        var assurance: String { "Conditional host-time envelope from supplied conservative bounds; observed maxima are not worst-case guarantees or optical evidence" }
    }

    static func capacityAdmission(_ plan: Plan, selectionID: UUID, expectedCount: Int,
        peers: [Peer], now: Double, readback: CameraReadback,
        measurements: [SendMeasurement], bounds: [SuppliedSendBound], policy: SendBudgetPolicy) -> CapacityDecision {
        assessCapacity(plan, selectionID: selectionID, expectedCount: expectedCount, peers: peers,
            now: now, readback: readback, measurements: measurements, bounds: bounds, policy: policy, firstRemainingRole: 0)
    }

    private static func readbackMatchesGeometry(_ readback: CameraReadback, plan: Plan) -> Bool {
        switch plan.geometryVersion {
        case nil: return true
        case .boundaryAnchoredV2:
            return readback.selectionID == plan.selectionID && plan.readbackHost == readback.host &&
                plan.readbackSnapshotID == readback.snapshotID
        case .boundaryAnchoredFreshReadbackV3:
            guard geometryValid(plan), let proof = plan.finalObservationProof else { return false }
            return readback.selectionID == plan.selectionID && readback.host == proof.sampledHost &&
                readback.snapshotID == proof.snapshotID && plan.finalReadbackHost == readback.host &&
                plan.finalReadbackSnapshotID == readback.snapshotID
        }
    }

    private static func readbackAgeCurrentForGeometry(_ readback: CameraReadback, plan: Plan, at host: Double) -> Bool {
        switch plan.geometryVersion {
        case nil, .boundaryAnchoredV2: return true // Preserve their existing subtraction check below.
        case .boundaryAnchoredFreshReadbackV3:
            return host >= readback.host && host < readback.host + A2GroupFreshReadbackTiming.maximumReadbackAgeSeconds
        }
    }

    private static func assessCapacity(_ plan: Plan, selectionID: UUID, expectedCount: Int,
        peers: [Peer], now: Double, readback: CameraReadback,
        measurements: [SendMeasurement], bounds: [SuppliedSendBound], policy: SendBudgetPolicy,
        firstRemainingRole: Int) -> CapacityDecision {
        var counts: [Int: Int] = [:], maxima: [Int: Double] = [:], uppers: [Int: Double] = [:]
        func decision(_ status: CapacityDecision.Status, _ reason: String,
                      finish: Double? = nil, limit: Double? = nil) -> CapacityDecision {
            .init(status: status, reason: reason, sampleCounts: counts, observedMaximumSeconds: maxima,
                suppliedUpperSeconds: uppers, predictedFinishHost: finish, finishLimitHost: limit,
                cameraReadbackSnapshotID: readback.snapshotID)
        }
        guard firstRemainingRole >= 0, firstRemainingRole < expectedCount,
              recheck(plan, selectionID: selectionID, expectedCount: expectedCount, peers: peers, now: now),
              readback.selectionID == plan.selectionID, readback.host.isFinite,
              readback.host >= 0, readback.host <= now,
              (now - readback.host).nextUp <= maximumReadbackAgeSeconds,
              readbackMatchesGeometry(readback, plan: plan),
              readbackAgeCurrentForGeometry(readback, plan: plan, at: now),
              policy.minimumSamplesPerPeer >= 1, policy.minimumSamplesPerPeer <= maximumBudgetSamplesPerPeer,
              policy.maximumSampleAgeSeconds.isFinite,
              policy.maximumSampleAgeSeconds > 0,
              [policy.perPeerMarginSeconds, policy.aggregateMarginSeconds, policy.requiredBeforeTargetSeconds]
                .allSatisfy({ $0.isFinite && $0 >= 0 }) else { return decision(.rejected, "invalidPlanReadbackOrPolicy") }
        let (maximumMeasurements, measurementCountOverflow) = expectedCount.multipliedReportingOverflow(by: maximumBudgetSamplesPerPeer)
        guard !measurementCountOverflow, measurements.count <= maximumMeasurements,
              bounds.count <= expectedCount,
              Set(measurements.map(\.id)).count == measurements.count,
              Set(bounds.map(\.role)).count == bounds.count else { return decision(.rejected, "duplicateMeasurementOrBound") }
        let proofs = Dictionary(uniqueKeysWithValues: plan.peers.map { ($0.role, $0) })
        for m in measurements {
            guard let p = proofs[m.role], m.deviceID == p.deviceID, m.generation == p.generation,
                  m.requestedHost.isFinite, m.completedHost.isFinite,
                  m.requestedHost >= 0, m.completedHost >= m.requestedHost,
                  m.completedHost <= now else { return decision(.rejected, "measurementIdentityGenerationOrTime") }
        }
        for b in bounds {
            guard let p = proofs[b.role], b.deviceID == p.deviceID, b.generation == p.generation,
                  b.upperSeconds.isFinite, b.upperSeconds > 0,
                  b.establishedHost.isFinite, b.validUntilHost.isFinite,
                  b.establishedHost >= 0, b.establishedHost <= now, b.validUntilHost > b.establishedHost,
                  !b.justificationID.isEmpty else { return decision(.rejected, "invalidSuppliedBound") }
        }
        guard bounds.count == expectedCount else { return decision(.unverified, "missingConservativeBound") }
        var predicted = now
        for p in plan.peers {
            guard let b = bounds.first(where: { $0.role == p.role }) else { return decision(.unverified, "missingConservativeBound") }
            guard now < b.validUntilHost else { return decision(.unverified, "expiredConservativeBound") }
            let samples = measurements.filter {
                $0.role == p.role && $0.kind == b.kind &&
                    (now - $0.completedHost).nextUp <= policy.maximumSampleAgeSeconds
            }
            guard measurements.filter({ $0.role == p.role }).count <= maximumBudgetSamplesPerPeer else {
                return decision(.rejected, "observationHistoryLimit")
            }
            counts[p.role] = samples.count
            guard samples.count >= policy.minimumSamplesPerPeer else { return decision(.unverified, "insufficientFreshMeasurements") }
            let maximum = samples.map { ($0.completedHost - $0.requestedHost).nextUp }.max()!
            maxima[p.role] = maximum; uppers[p.role] = b.upperSeconds
            guard b.upperSeconds >= maximum,
                  samples.allSatisfy({ $0.completedHost <= b.establishedHost }) else {
                return decision(.rejected, "boundBelowObservationOrPredatesSamples")
            }
            // Outward rounding preserves a conservative arithmetic envelope.
            if p.role >= firstRemainingRole {
                predicted = ((predicted + b.upperSeconds).nextUp + policy.perPeerMarginSeconds).nextUp
            }
            guard predicted.isFinite else { return decision(.rejected, "sendBudgetOverflow") }
            guard predicted < b.validUntilHost else { return decision(.rejected, "boundExpiresDuringDispatch") }
        }
        predicted = (predicted + policy.aggregateMarginSeconds).nextUp
        let limit = finishLimit(plan, readback: readback, policy: policy)
        guard predicted.isFinite, limit.isFinite, predicted < limit else {
            return decision(.rejected, "insufficientSerialDispatchOrReadbackMargin", finish: predicted, limit: limit)
        }
        return decision(.acceptedHostEnvelope, "conditionalHostEnvelopeAccepted", finish: predicted, limit: limit)
    }

    // Fixed at initial all-role admission. Finish slots are deadlines for the
    // CURRENT role's RETURN, not an extra allowance to begin a write late.
    // Supplied bounds exclude the intervening live guard/queue/JSON work; none
    // of this value or its host tests establishes a hard execution/radio bound.
    struct SerialDispatchEnvelope: Equatable, Codable, Sendable {
        let plan: Plan
        let admittedHost: Double
        let readback: CameraReadback
        let measurements: [SendMeasurement]
        let bounds: [SuppliedSendBound]
        let policy: SendBudgetPolicy
        let initialAdmission: CapacityDecision
        let finishLimitHost: Double
        let roleFinishSlots: [Double]
        var grantsCaptureAuthority: Bool { false }
        var includesMeasuredGuardOverhead: Bool { false }
    }
    struct ReturnedSend: Equatable, Codable, Sendable {
        let role: Int
        let deviceID: UUID
        let generation: UUID
        let requestedHost: Double
        let returnedHost: Double
    }
    private static func finishLimit(_ plan: Plan, readback: CameraReadback, policy: SendBudgetPolicy) -> Double {
        switch plan.geometryVersion {
        case nil, .boundaryAnchoredV2:
            return min(plan.boundaryHost, (plan.targetHost - policy.requiredBeforeTargetSeconds).nextDown,
                (readback.host + maximumReadbackAgeSeconds).nextDown)
        case .boundaryAnchoredFreshReadbackV3:
            return A2GroupFreshReadbackTiming.finishLimit(boundaryHost: plan.boundaryHost,
                targetHost: plan.targetHost, finalReadbackHost: readback.host,
                requiredBeforeTargetSeconds: policy.requiredBeforeTargetSeconds)
        }
    }
    private static func finishSlots(_ plan: Plan, bounds: [SuppliedSendBound], policy: SendBudgetPolicy,
                                    limit: Double) -> [Double]? {
        guard bounds.count == plan.expectedCount, Set(bounds.map(\.role)).count == bounds.count,
              limit.isFinite, policy.aggregateMarginSeconds.isFinite, policy.aggregateMarginSeconds >= 0,
              policy.perPeerMarginSeconds.isFinite, policy.perPeerMarginSeconds >= 0 else { return nil }
        var suffix = 0.0
        var result = Array(repeating: 0.0, count: plan.expectedCount)
        for role in (0..<plan.expectedCount).reversed() {
            guard let b = bounds.first(where: { $0.role == role }), b.upperSeconds.isFinite, b.upperSeconds > 0 else { return nil }
            // Outward subtraction fixes slot_k = limit - aggregate - sum(j>k).
            result[role] = ((limit - policy.aggregateMarginSeconds).nextDown - suffix).nextDown
            suffix = ((suffix + b.upperSeconds).nextUp + policy.perPeerMarginSeconds).nextUp
            guard result[role].isFinite, suffix.isFinite else { return nil }
        }
        return result
    }
    static func freezeSerialDispatchEnvelope(_ plan: Plan, at host: Double, readback: CameraReadback,
        measurements: [SendMeasurement], bounds: [SuppliedSendBound], policy: SendBudgetPolicy,
        admitted: CapacityDecision) -> SerialDispatchEnvelope? {
        let limit = finishLimit(plan, readback: readback, policy: policy)
        guard readbackMatchesGeometry(readback, plan: plan),
              admitted.status == .acceptedHostEnvelope, admitted.finishLimitHost == limit,
              admitted.cameraReadbackSnapshotID == readback.snapshotID, host.isFinite, host >= plan.queryHost,
              host >= readback.host, let prediction = admitted.predictedFinishHost, prediction < limit,
              let slots = finishSlots(plan, bounds: bounds, policy: policy, limit: limit),
              let first = bounds.first(where: { $0.role == 0 }),
              ((host + first.upperSeconds).nextUp + policy.perPeerMarginSeconds).nextUp < slots[0] else { return nil }
        return .init(plan: plan, admittedHost: host, readback: readback, measurements: measurements,
            bounds: bounds, policy: policy, initialAdmission: admitted, finishLimitHost: limit, roleFinishSlots: slots)
    }
    private static func envelopeCurrent(_ envelope: SerialDispatchEnvelope, plan: Plan, readback: CameraReadback,
        measurements: [SendMeasurement], bounds: [SuppliedSendBound], policy: SendBudgetPolicy) -> Bool {
        envelope.plan == plan && envelope.readback == readback && envelope.measurements == measurements &&
        envelope.bounds == bounds && envelope.policy == policy &&
        envelope.initialAdmission.status == .acceptedHostEnvelope &&
        envelope.initialAdmission.cameraReadbackSnapshotID == readback.snapshotID &&
        envelope.finishLimitHost == finishLimit(plan, readback: readback, policy: policy) &&
        envelope.roleFinishSlots == finishSlots(plan, bounds: bounds, policy: policy, limit: envelope.finishLimitHost)
    }
    // Exact host-return fact, not a generated ticket or a caller-invented count.
    // This is also called for the final role before an API capability is issued.
    // Completed duration is retained in ReturnedSend and evidence, not forecast
    // again. An observed upper overrun does not invalidate a return that already
    // fits its fixed finish slot. All pending-role upper/slot admission remains.
    static func returnedSendFits(_ sent: ReturnedSend, in envelope: SerialDispatchEnvelope) -> Bool {
        guard envelope.plan.peers.indices.contains(sent.role), envelope.roleFinishSlots.indices.contains(sent.role),
              let b = envelope.bounds.first(where: { $0.role == sent.role }),
              sent.deviceID == envelope.plan.peers[sent.role].deviceID,
              sent.generation == envelope.plan.peers[sent.role].generation,
              sent.requestedHost.isFinite, sent.returnedHost.isFinite,
              sent.requestedHost >= envelope.admittedHost, sent.requestedHost >= envelope.readback.host,
              sent.returnedHost >= sent.requestedHost, sent.returnedHost < b.validUntilHost,
              sent.returnedHost < envelope.roleFinishSlots[sent.role] else { return false }
        return true
    }
    static func remainingCapacityAdmission(_ plan: Plan, selectionID: UUID, expectedCount: Int,
        peers: [Peer], now: Double, readback: CameraReadback,
        measurements: [SendMeasurement], bounds: [SuppliedSendBound], policy: SendBudgetPolicy,
        envelope: SerialDispatchEnvelope, nextRole: Int, completed: [ReturnedSend]) -> CapacityDecision {
        func invalid(_ reason: String) -> CapacityDecision {
            .init(status: .rejected, reason: reason, sampleCounts: [:], observedMaximumSeconds: [:],
                suppliedUpperSeconds: [:], predictedFinishHost: nil, finishLimitHost: envelope.finishLimitHost,
                cameraReadbackSnapshotID: readback.snapshotID)
        }
        guard nextRole >= 0, nextRole < expectedCount, now.isFinite, now >= envelope.admittedHost,
              envelopeCurrent(envelope, plan: plan, readback: readback, measurements: measurements, bounds: bounds, policy: policy),
              completed.count == nextRole, completed.map(\.role) == Array(0..<nextRole),
              completed.allSatisfy({ returnedSendFits($0, in: envelope) && $0.returnedHost <= now }),
              zip(completed, completed.dropFirst()).allSatisfy({ pair in pair.0.returnedHost <= pair.1.requestedHost }),
              let current = bounds.first(where: { $0.role == nextRole }),
              ((now + current.upperSeconds).nextUp + policy.perPeerMarginSeconds).nextUp < envelope.roleFinishSlots[nextRole]
              else { return invalid("immutableDispatchEnvelopeOrReturnedPrefix") }
        // ALL original clock, readback, per-role sample and bound freshness gates
        // remain. Only already-returned roles stop being forecast from 'now'.
        return assessCapacity(plan, selectionID: selectionID, expectedCount: expectedCount, peers: peers,
            now: now, readback: readback, measurements: measurements, bounds: bounds, policy: policy,
            firstRemainingRole: nextRole)
    }
}
