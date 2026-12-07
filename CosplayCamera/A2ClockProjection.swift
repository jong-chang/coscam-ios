import Foundation

enum A2TakeTagMode: String, Codable, Sendable {
    case connectionClock, projectedDevicePlus78
    var experimentalLeadMilliseconds: Double { self == .projectedDevicePlus78 ? 78 : 0 }
}
struct A2TakeTagEvaluation: Codable, Sendable, Equatable {
    let mode: A2TakeTagMode
    let reason: String
    let values: [String: Double]
}

// Raw snapshot budgets classify local observations, not radio/optical tolerances.
// The explicit ordinary-dual experiment separates non-wire preparation quality
// from actual-target exact consensus. Neither claims physical clock accuracy.
struct A2ClockProjection: Sendable {
    enum Status: String, Sendable {
        case inactive, warming, usable, stale, regression, invalidHost, unstableResidual, delayedHandler, outOfRange, experimentalConsensus
    }
    static let capacity = 32
    static let minimumDistinct = 10
    static let minimumSpan = 0.200
    static let maximumAge = 0.100
    static let maximumResidualSpanMilliseconds = 10.0
    // R24v2: deepest dip below the window median that may be treated as a late
    // BLE delivery (~3 connection intervals). Deeper dips are never excluded.
    static let maximumLateDeliveryMilliseconds = 50.0
    static let maximumHandlerLag = 0.050
    struct Sample: Codable, Sendable, Equatable {
        let device: UInt32
        let callbackHost: Double
        let handledHost: Double
    }
    struct ObservationEvidence: Encodable, Sendable {
        let schema = "coscam-a2-clock-window-v1"
        let generation: UUID?
        let originHost: Double?
        let queryHost: Double?
        let lastArrivalHost: Double?
        let firstDistinctIndex: Int?
        let distinctTotal: Int, duplicates: Int, regressions: Int, invalidSamples: Int
        let maximumSamples = A2ClockProjection.capacity
        let sampleOrder = "accepted distinct notifications; oldest to newest"
        let samples: [Sample]
        let minimumOffsetWitness: OffsetWitness?
        let maximumOffsetWitness: OffsetWitness?
        let status: String
        let values: [String: Double]
        let physicalClockAccuracyVerified = false
    }
    struct OffsetWitness: Encodable, Sendable {
        let sampleIndex: Int
        let sample: Sample
        let offsetMilliseconds: Double
    }
    struct Snapshot: Sendable {
        let status: Status
        let values: [String: Double]
        var usable: Bool { status == .usable || status == .experimentalConsensus }
        var flags: [String: Bool] {
            ["a2ClockShadowOnly": status != .experimentalConsensus, "a2ClockProjectionUsable": usable,
             "a2ClockPhysicalAccuracyVerified": false, "a2ClockDeliveryLatencyUnknown": true,
             "a2ClockExperimentalConsensus": status == .experimentalConsensus,
             "a2ClockRawUnstableResidual": status == .unstableResidual || values["a2ClockRawUnstableResidual"] == 1]
        }
    }
    private(set) var generation: UUID?
    private var originHost: Double?
    private var samples: [Sample] = []
    private var lastArrivalHost: Double?
    private var terminalFault: Status?
    private var distinctTotal = 0, duplicates = 0, regressions = 0, invalidSamples = 0

    mutating func start(generation: UUID, originHost: Double) {
        self = Self()
        guard originHost.isFinite, originHost >= 0 else { return }
        self.generation = generation; self.originHost = originHost
        samples.reserveCapacity(Self.capacity)
    }
    mutating func invalidate() {
        generation = nil; originHost = nil; samples.removeAll(keepingCapacity: false)
        lastArrivalHost = nil; terminalFault = nil
    }
    // O(32) bounded storage only. No sorting, estimation, logging or I/O here.
    mutating func observe(device: UInt32, generation: UUID, callbackHost: Double, handledHost: Double) {
        guard self.generation == generation, let originHost else { return }
        guard callbackHost.isFinite, handledHost.isFinite, callbackHost >= originHost,
              handledHost >= callbackHost, lastArrivalHost.map({ callbackHost >= $0 }) ?? true else {
            invalidSamples += 1; terminalFault = .invalidHost; samples.removeAll(keepingCapacity: true); return
        }
        lastArrivalHost = callbackHost
        guard terminalFault == nil else { return }
        if let previous = samples.last {
            if device < previous.device {
                regressions += 1; terminalFault = .regression; samples.removeAll(keepingCapacity: true); return
            }
            // Repeated values never renew freshness or count as distinct time.
            if device == previous.device { duplicates += 1; return }
            guard callbackHost > previous.callbackHost else {
                invalidSamples += 1; terminalFault = .invalidHost; samples.removeAll(keepingCapacity: true); return
            }
        }
        distinctTotal += 1
        if samples.count == Self.capacity { samples.removeFirst() }
        samples.append(Sample(device: device, callbackHost: callbackHost, handledHost: handledHost))
    }
    // Pure bounded observation-order fence. Does not fit, renew, clear, or
    // authorize a clock. A saved planning coordinate cannot consume future
    // retained samples, even if a caller changes its executor later.
    func retainedObservationsNotAfter(_ host: Double) -> Bool {
        guard host.isFinite, let originHost, host >= originHost, generation != nil,
              let lastArrivalHost, lastArrivalHost <= host, !samples.isEmpty else { return false }
        return samples.allSatisfy { $0.callbackHost <= host && $0.handledHost <= host }
    }
    // Run on the bounded utility recorder, using an immutable send-time copy.
    // The unit-rate projection includes unknown one-way BLE/OS delivery delay.
    // Low residual spread is not a bound on true device or exposure clock error.
    func snapshot(at host: Double) -> Snapshot {
        var values: [String: Double] = ["a2ClockWindowCount": Double(samples.count),
            "a2ClockDistinctTotal": Double(distinctTotal), "a2ClockDuplicates": Double(duplicates),
            "a2ClockRegressions": Double(regressions), "a2ClockInvalidSamples": Double(invalidSamples),
            "a2ClockNominalUnitsPerSecond": 1000]
        if host.isFinite { values["a2ClockQueryHost"] = host }
        if let lastArrivalHost {
            values["a2ClockLastCallbackHost"] = lastArrivalHost
            if host.isFinite { values["a2ClockAnyArrivalAgeMs"] = (host - lastArrivalHost) * 1000 }
        }
        func result(_ status: Status) -> Snapshot {
            Snapshot(status: status, values: values.filter { $0.value.isFinite })
        }
        guard generation != nil, let originHost else { return result(.inactive) }
        if let terminalFault { return result(terminalFault) }
        guard host.isFinite, host >= originHost else { return result(.invalidHost) }
        guard let first = samples.first, let last = samples.last else { return result(.warming) }
        guard host >= last.callbackHost else { return result(.invalidHost) }
        let age = host - last.callbackHost, span = last.callbackHost - first.callbackHost
        // Subtract the connection origin before scaling, avoiding unnecessary
        // large absolute-time subtraction. It cancels from the projection.
        let ordered = samples.map { Double($0.device) - ($0.callbackHost - originHost) * 1000 }
        // R24v2: one-sided late-delivery exclusion (replaces the R21 single-dip rule).
        // A late BLE/OS delivery can only LOWER an offset, and on the A2 link it
        // arrives one or more whole connection intervals (~15 ms) late while
        // on-time samples agree within ~2 ms. A sample more than the unchanged
        // 10 ms residual budget BELOW the window median is a late-delivery
        // candidate. Candidates are excluded only when ALL hold:
        //   - the NEWEST sample is not a candidate (one low newest sample cannot
        //     be told apart from the first sample after a real clock step or
        //     counter pause; as in R21 it is never excluded — the next on-time
        //     sample, ~30 ms later, makes it an interior candidate);
        //   - every candidate is at most maximumLateDeliveryMilliseconds (50 ms,
        //     ~3 connection intervals; recorded maximum 44.9 ms) below the median;
        //   - no two candidates are adjacent in arrival order (a run of low
        //     samples could be a real clock step, so it stays in the spread);
        //   - candidates <= window count / 4 (the median stays on-time).
        // Otherwise nothing is excluded and the full spread is judged, as before.
        // Upward excursions are never excluded. The oldest sample may be excluded.
        // The 10 ms spread limit, age, span, handler lag and distinct-count gates
        // are unchanged; as in R21 the distinct-count gate counts the remaining
        // samples (a 10-sample window with one exclusion reports warming), and
        // handler lag, age and span use every sample (the newest is always kept).
        // a2ClockDelayedDeliveryExcluded is now the number of excluded samples;
        // a2ClockDelayedDeliveryCallbackHost is the first excluded sample, and
        // a2ClockDelayedDeliveryFirstCandidateHost the first candidate when none
        // was excluded. a2ClockRawResidualSpanMs is the unfiltered spread.
        let budget = Self.maximumResidualSpanMilliseconds
        let rawSorted = ordered.sorted()
        let rawMiddle = rawSorted.count / 2
        let rawMedian = rawSorted.count.isMultiple(of: 2) ? (rawSorted[rawMiddle - 1] + rawSorted[rawMiddle]) / 2 : rawSorted[rawMiddle]
        let lateCandidates = ordered.indices.filter { rawMedian - ordered[$0] > budget }
        let adjacentCandidates = zip(lateCandidates, lateCandidates.dropFirst()).contains { $1 - $0 == 1 }
        let newestCandidate = lateCandidates.last == ordered.count - 1
        let tooDeepCandidate = lateCandidates.contains { rawMedian - ordered[$0] > Self.maximumLateDeliveryMilliseconds }
        let excludeLate = !lateCandidates.isEmpty && !newestCandidate && !tooDeepCandidate && !adjacentCandidates
            && lateCandidates.count <= ordered.count / 4
        let excluded: Set<Int> = excludeLate ? Set(lateCandidates) : []
        values["a2ClockDelayedDeliveryCandidates"] = Double(lateCandidates.count)
        values["a2ClockDelayedDeliveryExcluded"] = Double(excluded.count)
        values["a2ClockDelayedDeliveryAdjacentCandidates"] = adjacentCandidates ? 1 : 0
        values["a2ClockDelayedDeliveryNewestCandidate"] = newestCandidate ? 1 : 0
        values["a2ClockDelayedDeliveryTooDeepCandidate"] = tooDeepCandidate ? 1 : 0
        values["a2ClockRawResidualSpanMs"] = rawSorted.last! - rawSorted.first!
        if let first = lateCandidates.first {
            if excludeLate {
                values["a2ClockDelayedDeliveryCallbackHost"] = samples[first].callbackHost
                values["a2ClockDelayedDeliveryDownMs"] = lateCandidates.map { rawMedian - ordered[$0] }.min()!
            } else {
                values["a2ClockDelayedDeliveryFirstCandidateHost"] = samples[first].callbackHost
            }
        }
        let offsets = ordered.indices.filter { !excluded.contains($0) }.map { ordered[$0] }.sorted()
        let middle = offsets.count / 2
        let center = offsets.count.isMultiple(of: 2) ? (offsets[middle - 1] + offsets[middle]) / 2 : offsets[middle]
        let residuals = offsets.map { abs($0 - center) }.sorted()
        let spread = offsets.last! - offsets.first!
        let lag = samples.map { $0.handledHost - $0.callbackHost }.max() ?? 0
        let phone = ((host - originHost) * 1000).rounded(.down)
        let projected = (host - originHost) * 1000 + center
        values.merge(["a2ClockWindowSpanMs": span * 1000, "a2ClockDistinctAgeMs": age * 1000,
            "a2ClockLastDistinctHost": last.callbackHost, "a2ClockLastHandledHost": last.handledHost,
            "a2ClockOffsetMs": center, "a2ClockResidualSpanMs": spread,
            "a2ClockResidualP95Ms": residuals[min(residuals.count - 1, Int(ceil(Double(residuals.count) * 0.95)) - 1)],
            "a2ClockHandlerLagMaxMs": lag * 1000, "a2ClockPhoneAtQueryMs": phone,
            "a2ClockDeviceAtQueryMs": projected, "a2ClockObservedPhaseMs": phone - projected]) { _, new in new }
        if span > 0 {
            // Diagnostic only. Short-window delivery jitter is not drift calibration.
            values["a2ClockEndpointRatePPM"] = (Double(last.device - first.device) / (span * 1000) - 1) * 1_000_000
        }
        guard projected.isFinite, projected >= 0, projected <= Double(UInt32.max) else { return result(.outOfRange) }
        guard age <= Self.maximumAge else { return result(.stale) }
        guard offsets.count >= Self.minimumDistinct, span >= Self.minimumSpan else { return result(.warming) }
        guard lag <= Self.maximumHandlerLag else { return result(.delayedHandler) }
        guard spread <= Self.maximumResidualSpanMilliseconds else { return result(.unstableResidual) }
        return result(.usable)
    }

    // Non-wire qualification. This type cannot be supplied to targetTag or
    // takeOnceDecision and contains no target or generated protocol tag.
    struct PreparationQuality: Sendable {
        let ready: Bool
        let experimental: Bool
        let rawStatus: Status
        let values: [String: Double]
        var reason: String { ready ? (experimental ? "experimentalPreparation" : "ready") : "projection_" + rawStatus.rawValue }
    }
    // Select ONCE by count/span, never by quality. This is the same bounded
    // shortest contiguous suffix used by actual-target exact consensus below.
    private func shortestRecentSnapshot(at host: Double) -> (Int, Snapshot) {
        var count = Self.minimumDistinct
        while count < samples.count && samples.last!.callbackHost - samples[samples.count-count].callbackHost < Self.minimumSpan { count += 1 }
        var recentClock = self
        recentClock.samples = Array(samples.suffix(count))
        return (count, recentClock.snapshot(at: host))
    }
    func preparationQuality(at host: Double) -> PreparationQuality {
        let full = snapshot(at: host)
        var values = full.values
        var experimental = false
        if full.status == .unstableResidual, samples.count >= Self.minimumDistinct {
            let (count, recent) = shortestRecentSnapshot(at: host)
            values["a2ClockRecentCount"] = Double(count)
            for (key, value) in recent.values { values["recent_" + key] = value }
            experimental = recent.status == .usable
        }
        let ready = full.status == .usable || experimental
        values["a2PreparationQualityReady"] = ready ? 1 : 0
        values["a2PreparationExperimental"] = experimental ? 1 : 0
        values["a2PreparationRawFullUsable"] = full.status == .usable ? 1 : 0
        values["a2ClockRawUnstableResidual"] = full.status == .unstableResidual ? 1 : 0
        values["a2ClockPhysicalAccuracyVerified"] = 0
        return .init(ready: ready, experimental: experimental, rawStatus: full.status,
            values: values.filter { $0.value.isFinite })
    }

    // Post-commit liveness is deliberately not a projection/Take permit. A
    // residual-only quality change cannot undo a recorded write. It can still
    // invalidate physical synchronization, which this result never certifies.
    // Every other raw fault/budget remains fresh and fail-closed.
    struct PostCommitHealth: Sendable {
        let live: Bool, qualityReady: Bool
        let rawStatus: Status
        let values: [String: Double]
        var reason: String {
            live ? (qualityReady ? "postCommitHealthy" : "postCommitQualityUncertain")
                : "postCommit_" + rawStatus.rawValue
        }
    }
    func postCommitHealth(at host: Double) -> PostCommitHealth {
        let quality = preparationQuality(at: host)
        let live = quality.rawStatus == .usable || quality.rawStatus == .unstableResidual
        var values = quality.values
        values["a2PostCommitLive"] = live ? 1 : 0
        values["a2PostCommitQualityReady"] = quality.ready ? 1 : 0
        values["a2PostCommitPhysicalSynchronizationVerified"] = 0
        return .init(live: live, qualityReady: quality.ready, rawStatus: quality.rawStatus, values: values)
    }

    // Opt-in ordinary-dual experiment. The raw full window is never changed.
    // A nil target is provisional preparation only; each sender supplies its
    // actual common target and repeats this comparison before any live permit.
    func exactTagConsensusSnapshot(at host: Double, targetHost: Double?, deadlineHost: Double) -> Snapshot {
        let full = snapshot(at: host)
        guard full.status == .unstableResidual, samples.count >= Self.minimumDistinct else { return full }
        let (count, recent) = shortestRecentSnapshot(at: host)
        let target = targetHost ?? host + 0.078
        var values = full.values
        values["a2ClockRawUnstableResidual"] = 1
        values["a2ClockRecentCount"] = Double(count)
        values["a2ClockConsensusTargetHost"] = target
        values["a2ClockConsensusProvisional"] = targetHost == nil ? 1 : 0
        for (key, value) in recent.values { values["recent_" + key] = value }
        // Same arithmetic/order and UInt32 rounding as the original shared-tag
        // policy. Only the existing full-window median generates the payload
        // (R24v2: the median of the full window after late-delivery exclusion).
        func tag(_ snapshot: Snapshot) -> UInt32? {
            guard host.isFinite, target.isFinite, deadlineHost.isFinite,
                  target > host, target < deadlineHost - 1,
                  target - host <= 0.078 + max(target.ulp, host.ulp),
                  snapshot.values["a2ClockQueryHost"] == host,
                  let device = snapshot.values["a2ClockDeviceAtQueryMs"], device.isFinite else { return nil }
            let projectedTarget = device + (target - host) * 1000
            guard projectedTarget.isFinite, projectedTarget >= 0,
                  projectedTarget <= Double(UInt32.max) else { return nil }
            return UInt32(projectedTarget.rounded(.down))
        }
        let fullTag = tag(full), recentTag = recent.usable ? tag(recent) : nil
        if let fullTag { values["a2ClockConsensusFullTagMs"] = Double(fullTag) }
        if let recentTag { values["a2ClockConsensusRecentTagMs"] = Double(recentTag) }
        // Preserve the original live-query payload arithmetic. A fixed target
        // can still cross an integer under Double rounding as the query moves.
        // Bound its error for EVERY h in [origin,target), independently of h:
        // f = fl(fl(fl(h-origin)*1000)+center + fl((target-h)*1000)).
        // Each operation contributes at most one ULP of a magnitude bound;
        // subtraction errors are scaled by 1000. All bound arithmetic rounds
        // outward. A singleton floor is required; ambiguity only rejects.
        func invariantTag(_ snapshot: Snapshot, prefix: String) -> UInt32? {
            guard let origin = originHost, origin.isFinite, host >= origin,
                  target.isFinite, target > host,
                  let center = snapshot.values["a2ClockOffsetMs"], center.isFinite else { return nil }
            let difference = target - origin
            let d = difference.nextUp
            let m = (d * 1000).nextUp
            let s = (m + abs(center)).nextUp
            let f = (s + m).nextUp
            guard [difference, d, m, s, f].allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
            let scaledSubtractionError = (d.ulp * 1000).nextUp
            let pairedErrors = ((scaledSubtractionError + m.ulp).nextUp * 2).nextUp
            let error = ((pairedErrors + s.ulp).nextUp + f.ulp).nextUp
            let lowerCenter = ((difference.nextDown * 1000).nextDown + center).nextDown
            let upperCenter = ((difference.nextUp * 1000).nextUp + center).nextUp
            let lower = (lowerCenter - error).nextDown
            let upper = (upperCenter + error).nextUp
            guard [error, lowerCenter, upperCenter, lower, upper].allSatisfy({ $0.isFinite }) else { return nil }
            values[prefix + "LowerMs"] = lower; values[prefix + "UpperMs"] = upper
            guard lower >= 0, upper <= Double(UInt32.max), lower <= upper,
                  lower.rounded(.down) == upper.rounded(.down) else { return nil }
            return UInt32(lower.rounded(.down))
        }
        let fullInvariant = invariantTag(full, prefix: "a2ClockConsensusFull")
        let recentInvariant = invariantTag(recent, prefix: "a2ClockConsensusRecent")
        let agrees = fullTag != nil && fullTag == recentTag
        let invariant = agrees && fullInvariant == fullTag && recentInvariant == fullTag
        values["a2ClockExactTagAgreement"] = agrees ? 1 : 0
        values["a2ClockConsensusQueryInvariant"] = invariant ? 1 : 0
        return Snapshot(status: invariant ? .experimentalConsensus : full.status,
            values: values.filter { $0.value.isFinite })
    }

    // Export only an immutable copy already captured by the preparation observer.
    // The original sample coordinates/order are retained (including any R24
    // excluded late-delivery samples); status/values reflect the R24v2 one-sided
    // late-delivery exclusion rule in snapshot(at:). This export adds no
    // interpolation and drops no sample. Called during final report serialization.
    func observationEvidence(at host: Double) -> ObservationEvidence {
        let observed = snapshot(at: host)
        let offsets: [OffsetWitness] = originHost.map { origin in
            samples.enumerated().map { index, sample in
                .init(sampleIndex: index, sample: sample,
                    offsetMilliseconds: Double(sample.device) - (sample.callbackHost - origin) * 1000)
            }
        } ?? []
        return .init(generation: generation, originHost: originHost,
            queryHost: host.isFinite ? host : nil, lastArrivalHost: lastArrivalHost,
            firstDistinctIndex: samples.isEmpty ? nil : distinctTotal - samples.count + 1,
            distinctTotal: distinctTotal, duplicates: duplicates, regressions: regressions,
            invalidSamples: invalidSamples, samples: samples,
            minimumOffsetWitness: offsets.min { $0.offsetMilliseconds < $1.offsetMilliseconds },
            maximumOffsetWitness: offsets.max { $0.offsetMilliseconds < $1.offsetMilliseconds },
            status: observed.status.rawValue, values: observed.values)
    }
}

// These copies never grant capture authority. At most four observations retain
// two 32-sample clocks each; no serialization or additional clock estimation is
// performed by observe/finish on the preparation polling path.
struct A2ClockWriteHistory: Sendable {
    static let capacity = 64
    struct Entry: Encodable, Sendable {
        let ordinal: Int
        let numericNotificationsAtWrite: Int
        let write: A2ClockProjectionRecorder.Write
    }
    struct Evidence: Encodable, Sendable {
        let schema = "coscam-a2-clock-write-window-v1"
        let totalObservedWrites: Int
        let discardedOldestWrites: Int
        let maximumRecentWrites = A2ClockWriteHistory.capacity
        let firstSync: Entry?
        let initialTime: Entry?
        let recent: [Entry]
        let order = "actual Sync/Time write requests; oldest to newest; payload is exact base64-encoded bytes"
        let causality = "notification count and host coordinates are observations, not proof of a causal response or device/HCI receipt"
    }
    private var totalObservedWrites = 0, discardedOldestWrites = 0
    private var firstSync: Entry?, initialTime: Entry?
    private var recent: [Entry] = []
    mutating func append(_ write: A2ClockProjectionRecorder.Write, isInitialTime: Bool, numericNotifications: Int) {
        guard write.command == .sync || write.command == .time else { return }
        totalObservedWrites += 1
        let entry = Entry(ordinal: totalObservedWrites, numericNotificationsAtWrite: numericNotifications, write: write)
        if write.command == .sync, firstSync == nil { firstSync = entry }
        if isInitialTime, initialTime == nil { initialTime = entry }
        if recent.count == Self.capacity { recent.removeFirst(); discardedOldestWrites += 1 }
        recent.append(entry)
    }
    var evidence: Evidence {
        .init(totalObservedWrites: totalObservedWrites, discardedOldestWrites: discardedOldestWrites,
            firstSync: firstSync, initialTime: initialTime, recent: recent)
    }
}
struct A2ProjectionClockCapture: Sendable {
    let deviceID: UUID?
    let connection: UUID
    let clock: A2ClockProjection
    let writes: A2ClockWriteHistory
    init(deviceID: UUID?, connection: UUID, clock: A2ClockProjection, writes: A2ClockWriteHistory = .init()) {
        self.deviceID = deviceID; self.connection = connection; self.clock = clock; self.writes = writes
    }
    struct Evidence: Encodable, Sendable {
        let deviceID: UUID?
        let connection: UUID
        let clock: A2ClockProjection.ObservationEvidence
        let writes: A2ClockWriteHistory.Evidence
    }
    func evidence(at host: Double) -> Evidence {
        .init(deviceID: deviceID, connection: connection, clock: clock.observationEvidence(at: host), writes: writes.evidence)
    }
}
struct A2TakeProjectionObservation: Sendable {
    let queryHost: Double
    let evaluation: A2TakeTagEvaluation
    let clock: A2ProjectionClockCapture
    struct Evidence: Encodable, Sendable {
        let queryHost: Double
        let evaluation: A2TakeTagEvaluation
        let clock: A2ProjectionClockCapture.Evidence
    }
    var evidence: Evidence { .init(queryHost: queryHost, evaluation: evaluation, clock: clock.evidence(at: queryHost)) }
}
struct A2TakeProjectionEvidence: Sendable {
    let runID: UUID
    let primary: A2TakeProjectionObservation
    let secondary: A2TakeProjectionObservation?
    struct Report: Encodable, Sendable {
        let schema = "coscam-a2-take-projection-windows-v1"
        let runID: UUID
        let primary: A2TakeProjectionObservation.Evidence
        let secondary: A2TakeProjectionObservation.Evidence?
        let maximumEncodedBytes = 131_072
        let observationOnly = true
    }
    func encodedReport() -> Data? {
        let report = Report(runID: runID, primary: primary.evidence, secondary: secondary?.evidence)
        guard let data = try? JSONEncoder().encode(report), data.count <= report.maximumEncodedBytes else { return nil }
        return data
    }
}
// Dedicated comparison evidence: a prepared clock is not an actual Take.
// B remains B and OFF has no actual observations or fabricated request time.
struct A2EmissionProjectionEvidence: Sendable {
    struct Peer: Sendable {
        let role: String
        let expectedEmit: Bool
        let preflightHost: Double
        let preflightEvaluation: A2TakeTagEvaluation
        let preparationClock: A2ProjectionClockCapture
        let actual: A2TakeProjectionObservation?
        struct Evidence: Encodable, Sendable {
            let role: String
            let expectedEmit: Bool
            let preflightHost: Double
            let preflightEvaluation: A2TakeTagEvaluation
            let preparationClock: A2ProjectionClockCapture.Evidence
            let actual: A2TakeProjectionObservation.Evidence?
        }
        var evidence: Evidence {
            .init(role: role, expectedEmit: expectedEmit, preflightHost: preflightHost,
                preflightEvaluation: preflightEvaluation, preparationClock: preparationClock.evidence(at: preflightHost),
                actual: actual?.evidence)
        }
    }
    let runID: UUID
    let mask: String
    let originHost: Double, targetHost: Double
    let peers: [Peer]
    struct Report: Encodable, Sendable {
        let schema = "coscam-shared-early-emission-projections-v1"
        let runID: UUID
        let mask: String
        let originHost: Double, targetHost: Double
        let peers: [Peer.Evidence]
        let observationOnly = true
        let maximumEncodedBytes = 262_144
    }
    func encodedReport() -> Data? {
        let report = Report(runID: runID, mask: mask, originHost: originHost, targetHost: targetHost,
            peers: peers.map(\.evidence))
        guard let data = try? JSONEncoder().encode(report), data.count <= report.maximumEncodedBytes else { return nil }
        return data
    }
}
struct A2ProjectionPreparationEvidence: Sendable {
    static let maximumReasons = 16
    static let maximumEncodedBytes = 262_144
    struct Observation: Sendable {
        let host: Double
        let evaluation: A2TakeTagEvaluation
        let primary: A2ProjectionClockCapture
        let secondary: A2ProjectionClockCapture?
        struct Evidence: Encodable, Sendable {
            let host: Double
            let evaluation: A2TakeTagEvaluation
            let primary: A2ProjectionClockCapture.Evidence
            let secondary: A2ProjectionClockCapture.Evidence?
        }
        var evidence: Evidence {
            .init(host: host, evaluation: evaluation,
                primary: primary.evidence(at: host), secondary: secondary?.evidence(at: host))
        }
    }
    struct Report: Encodable, Sendable {
        let schema = "coscam-a2-projection-preparation-v1"
        let runID: UUID, expectedConnection: UUID
        let startedHost: Double?, limitHost: Double?, terminalHost: Double?
        let terminalReason: String?
        let observationCount: Int, reasonCounts: [String: Int], uncountedReasons: Int
        let firstObservation: Observation.Evidence?
        let firstFailure: Observation.Evidence?
        let lastFailure: Observation.Evidence?
        let lastObservation: Observation.Evidence?
        let maximumRetainedObservations = 4
        let maximumSamplesPerPeer = A2ClockProjection.capacity
        let maximumEncodedBytes = A2ProjectionPreparationEvidence.maximumEncodedBytes
        let observationOnly = true
    }
    let runID: UUID, expectedConnection: UUID
    let startedHost: Double, limitHost: Double
    private(set) var firstObservation: Observation?
    private(set) var firstFailure: Observation?
    private(set) var lastFailure: Observation?
    private(set) var lastObservation: Observation?
    private var observationCount = 0, reasonCounts: [String: Int] = [:], uncountedReasons = 0
    private var terminalReason: String?, terminalHost: Double?
    init(runID: UUID, expectedConnection: UUID, startedHost: Double, limitHost: Double) {
        self.runID = runID; self.expectedConnection = expectedConnection
        self.startedHost = startedHost; self.limitHost = limitHost
    }
    mutating func observe(_ evaluation: A2TakeTagEvaluation, at host: Double,
                         primary: A2ProjectionClockCapture, secondary: A2ProjectionClockCapture?) {
        let observation = Observation(host: host, evaluation: evaluation, primary: primary, secondary: secondary)
        observationCount += 1
        if reasonCounts[evaluation.reason] != nil || reasonCounts.count < Self.maximumReasons {
            reasonCounts[evaluation.reason, default: 0] += 1
        } else { uncountedReasons += 1 }
        if firstObservation == nil { firstObservation = observation }
        if evaluation.reason != "usable" && evaluation.reason != "experimentalConsensus" && evaluation.reason != "experimentalPreparation" {
            if firstFailure == nil { firstFailure = observation }
            lastFailure = observation
        }
        lastObservation = observation
    }
    mutating func finish(_ reason: String, at host: Double) {
        terminalReason = reason; terminalHost = host.isFinite ? host : nil
    }
    var report: Report {
        .init(runID: runID, expectedConnection: expectedConnection,
            startedHost: startedHost.isFinite ? startedHost : nil,
            limitHost: limitHost.isFinite ? limitHost : nil,
            terminalHost: terminalHost, terminalReason: terminalReason,
            observationCount: observationCount, reasonCounts: reasonCounts, uncountedReasons: uncountedReasons,
            firstObservation: firstObservation?.evidence, firstFailure: firstFailure?.evidence,
            lastFailure: lastFailure?.evidence, lastObservation: lastObservation?.evidence)
    }
    // Called once with the run's final result, outside the polling/write turns.
    func encodedReport() -> Data? {
        guard let data = try? JSONEncoder().encode(report), data.count <= Self.maximumEncodedBytes else { return nil }
        return data
    }
}

// A slow diagnostic consumer cannot grow a backlog or block capture/BLE.
// It owns value copies only and never touches camera/transport state.
final class A2ClockProjectionRecorder: @unchecked Sendable {
    enum Command: String, Encodable, Sendable { case sync = "Sync", time = "Time", take = "Take" }
    struct Write: Encodable, Sendable {
        let command: Command
        let payload: Data
        let tagHost: Double
        let requestedHost: Double
        let returnedHost: Double
    }
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending = 0, dropped = 0
    static let maximumPending = 16
    init(queue: DispatchQueue = DispatchQueue(label: "a2.clock-shadow", qos: .utility)) { self.queue = queue }
    var droppedCount: Int { lock.lock(); defer { lock.unlock() }; return dropped }
    @discardableResult func submit(_ projection: A2ClockProjection, write: Write,
                                   emit: @escaping @Sendable (A2ClockProjection.Snapshot) -> Void) -> Bool {
        lock.lock()
        guard pending < Self.maximumPending else { dropped += 1; lock.unlock(); return false }
        pending += 1; let droppedBefore = dropped; lock.unlock()
        queue.async { [self] in
            let snapshot = projection.snapshot(at: write.requestedHost)
            var values = snapshot.values
            values["a2ClockTagHost"] = write.tagHost
            values["a2ClockWriteRequestedHost"] = write.requestedHost
            values["a2ClockWriteReturnedHost"] = write.returnedHost
            values["a2ClockShadowDropped"] = Double(droppedBefore)
            let suffix = "," + write.command.rawValue
            if let text = String(data: write.payload, encoding: .ascii), text.hasSuffix(suffix),
               let tag = A2OfficialNotification.clockMilliseconds(Data(text.dropLast(suffix.count).utf8)) {
                values["a2ClockSentTagMs"] = Double(tag)
                if let device = values["a2ClockDeviceAtQueryMs"] { values["a2ClockSentTagMinusDeviceMs"] = Double(tag) - device }
                if let phone = values["a2ClockPhoneAtQueryMs"] { values["a2ClockSentTagMinusPhoneMs"] = Double(tag) - phone }
            }
            emit(.init(status: snapshot.status, values: values.filter { $0.value.isFinite }))
            lock.lock(); pending -= 1; lock.unlock()
        }
        return true
    }
}
