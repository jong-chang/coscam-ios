import Foundation

// nil on an older record means the unchanged origin-band geometry (V1).
enum A2GroupGeometryVersion: String, Codable, Sendable {
    case boundaryAnchoredV2
    case boundaryAnchoredFreshReadbackV3
}

// An immutable N-only camera opportunity, never a selected wire target or a
// transport/capture capability. Late callbacks retain this exact frame grid.
struct A2GroupBoundaryOpportunity: Codable, Equatable, Sendable {
    let opportunityID: UUID
    let readbackHost: Double
    let readbackSnapshotID: UUID
    let observerID: UUID
    let referencePTS: Double
    let period: Double
    let cycleIndex: Int
    let boundaryHost: Double
    let wakeHost: Double

    init?(snapshot: A2FrameBoundarySnapshot, gate: A2PhaseGatePlan,
          readbackHost: Double, readbackSnapshotID: UUID, opportunityID: UUID = UUID()) {
        guard gate.snapshot == snapshot, gate.band == .early,
              gate.originalReadbackHost == readbackHost,
              gate.hypotheticalBoundaryHost.isFinite,
              snapshot.validForFreeze(at: gate.evaluationHost) else { return nil }
        // Reconstruct the genuine gate, including its waited/no-wait branch.
        // Its deadline only limits admission; it is not part of the geometry.
        let boundary = gate.plannedBoundaryHost ?? gate.hypotheticalBoundaryHost
        let reconstructionDeadline = max(boundary, gate.hypotheticalBoundaryHost) + 2
        guard reconstructionDeadline.isFinite,
              let reconstructed = A2PhaseGatePlan(snapshot: snapshot, band: .early,
                at: gate.evaluationHost, readbackHost: readbackHost, deadlineHost: reconstructionDeadline),
              reconstructed == gate else { return nil }
        let cycle: Int
        if let planned = gate.plannedCycleIndex {
            cycle = planned
        } else {
            // The quotient can round either side of an integer. Membership is
            // proved by exact grid reconstruction, not quotient tolerance.
            guard let exact = (1...32).first(where: {
                snapshot.referencePTS + Double($0) * snapshot.period == boundary
            }) else { return nil }
            cycle = exact
        }
        self.opportunityID = opportunityID
        self.readbackHost = readbackHost
        self.readbackSnapshotID = readbackSnapshotID
        observerID = snapshot.observerID
        referencePTS = snapshot.referencePTS
        period = snapshot.period
        cycleIndex = cycle
        boundaryHost = boundary
        wakeHost = gate.plannedWakeHost ?? gate.evaluationHost
        guard valid, matches(snapshot: snapshot) else { return nil }
    }

    var valid: Bool {
        guard [readbackHost, referencePTS, period, boundaryHost, wakeHost].allSatisfy(\.isFinite),
              readbackHost >= 0, referencePTS >= 0, (0.013...0.101).contains(period),
              A2PhaseBand.early.reachable(period: period),
              (1...32).contains(cycleIndex),
              boundaryHost == referencePTS + Double(cycleIndex) * period,
              boundaryHost - readbackHost >= 0.074,
              boundaryHost - readbackHost < 0.117,
              wakeHost >= readbackHost, wakeHost < readbackHost + 0.040,
              wakeHost == boundaryHost - 0.077 || A2PhaseBand.early.contains(seconds: boundaryHost - wakeHost)
              else { return false }
        // Test the exact last available host rather than a rounded inverse of
        // B+1 <= h+78. Until R+40, h < B and the coordinate target domain only
        // widens with h; its nonemptiness here proves a representable h exists.
        // A rounded B-77 wake can itself still fail admission by one host ULP.
        let last = (readbackHost + 0.040).nextDown
        return last >= wakeHost && coordinateDomainExists(at: last)
    }

    func matches(snapshot: A2FrameBoundarySnapshot) -> Bool {
        valid && snapshot.validForFreeze(at: snapshot.sampledHost) &&
            observerID == snapshot.observerID && referencePTS == snapshot.referencePTS && period == snapshot.period &&
            boundaryHost == snapshot.referencePTS + Double(cycleIndex) * snapshot.period
    }

    private func coordinateDomainExists(at host: Double) -> Bool {
        guard host.isFinite, host >= readbackHost, host < readbackHost + 0.040,
              boundaryHost - host <= 0.077 else { return false }
        let lower = max(boundaryHost + 0.001, host.nextUp)
        let upper = min(boundaryHost + 0.004, host + 0.078)
        return lower.isFinite && upper.isFinite && lower <= upper
    }

    func admitsPlanning(at host: Double) -> Bool {
        valid && host >= wakeHost && coordinateDomainExists(at: host)
    }
}
