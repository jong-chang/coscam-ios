import Foundation

// Coordinate arithmetic only. A shared target does not remove unknown per-peer
// BLE delivery bias and does not establish an optical synchronization tolerance.
enum A2DualTimingPolicy {
    static let experimentalLeadSeconds = 0.078
    static func targetTag(snapshot: A2ClockProjection.Snapshot, evaluatedHost: Double,
                          targetHost: Double, deadlineHost: Double) -> UInt32? {
        guard snapshot.usable, evaluatedHost.isFinite, targetHost.isFinite,
              deadlineHost.isFinite, targetHost > evaluatedHost, targetHost < deadlineHost - 1,
              targetHost - evaluatedHost <= experimentalLeadSeconds + max(targetHost.ulp, evaluatedHost.ulp),
              snapshot.values["a2ClockQueryHost"] == evaluatedHost,
              let device = snapshot.values["a2ClockDeviceAtQueryMs"], device.isFinite else { return nil }
        if snapshot.status == .experimentalConsensus {
            guard snapshot.values["a2ClockConsensusTargetHost"] == targetHost,
                  snapshot.values["a2ClockConsensusProvisional"] == 0,
                  snapshot.values["a2ClockExactTagAgreement"] == 1,
                  snapshot.values["a2ClockConsensusQueryInvariant"] == 1 else { return nil }
        }
        let target = device + (targetHost - evaluatedHost) * 1000
        guard target.isFinite, target >= 0, target <= Double(UInt32.max) else { return nil }
        return UInt32(target.rounded(.down))
    }
}

