import Foundation

// The official A2 trace uses decimal FFF4 notifications and FFF1 ",Time"
// writes. This syntax does not establish a radio RTT, an exposure clock, or
// authorization to use the existing trigger's Test/settings commands.
enum A2OfficialNotification {
    static func clockMilliseconds(_ data: Data) -> UInt32? {
        guard (1...10).contains(data.count) else { return nil }
        var value: UInt32 = 0
        for byte in data {
            guard (48...57).contains(byte) else { return nil }
            let (product, overflow1) = value.multipliedReportingOverflow(by: 10)
            let (sum, overflow2) = product.addingReportingOverflow(UInt32(byte - 48))
            guard !overflow1, !overflow2 else { return nil }
            value = sum
        }
        return value
    }

    enum ControlShape: String { case opaqueE1, singleByteBD, singleByteA3, b0, other }
    static func controlShape(_ data: Data) -> ControlShape {
        guard !data.isEmpty, data.count <= 512 else { return .other }
        if data.count == 1, data.first == 0xBD { return .singleByteBD }
        if data.count == 1, data.first == 0xA3 { return .singleByteA3 }
        if data.first == 0xE1 { return .opaqueE1 }
        if data.first == 0xB0 { return .b0 }
        return .other
    }
}

// One local epoch per connection generation. Its arbitrary zero is intentional:
// the bounded experiment tests whether Sync seeds the A2 clock. It does not
// assume that this epoch reproduces Godox Camera's unobserved clock origin.
struct A2ConnectionClock: Sendable {
    let generation: UUID
    let originHost: Double
    let expiryHost: Double

    init?(generation: UUID, originHost: Double, expiryHost: Double) {
        guard originHost.isFinite, expiryHost.isFinite, originHost >= 0,
              expiryHost > originHost else { return nil }
        self.generation = generation; self.originHost = originHost; self.expiryHost = expiryHost
    }

    func milliseconds(at host: Double, generation: UUID) -> UInt32? {
        guard self.generation == generation, host.isFinite,
              host >= originHost, host < expiryHost else { return nil }
        let elapsed = ((host - originHost) * 1000).rounded(.down)
        guard elapsed >= 0, elapsed <= Double(UInt32.max) else { return nil }
        return UInt32(elapsed)
    }
}

// Diagnostic-only callback handling times, scoped by the owning connection.
// No capacity read or transport action occurs when recording one sample.
struct A2CapacityReadyHistory: Encodable, Equatable, Sendable {
    private(set) var handledHosts: [Double] = []
    private(set) var totalCount = 0
    let maximumRetained = 64
    mutating func record(at host: Double) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard host.isFinite else { return }
        totalCount += 1; handledHosts.append(host)
        if handledHosts.count > maximumRetained { handledHosts.removeFirst(handledHosts.count - maximumRetained) }
    }
}
// Foundation-only state used by the real CoreBluetooth adapter and by tests.
// No timer loops, replayed challenges, persistent state, or normal capture grant.
struct A2OfficialTransportSession: Sendable {
    enum Phase: String, Sendable { case disabled, idle, awaitingSync, responding, stopped }
    enum Stop: String, Sendable {
        case deadline, background, disconnected, replaced, subscriptionsLost
        case invalidClock, initialWriteExpired, initialTimeExpired, writeBudget, payloadTooLarge, cancelled
    }
    enum Command: String, Sendable { case sync = "Sync", time = "Time" }
    struct Write: Sendable {
        let command: Command
        let payload: Data
        let generatedHost: Double
        let isInitialTime: Bool
    }
    struct Statistics: Encodable, Sendable {
        var numericNotifications = 0
        var rejectedNotifications = 0
        var regressingDeviceValues = 0
        var replacedPendingResponses = 0
        var expiredResponses = 0
        var syncWrites = 0
        var timeWrites = 0
        var initialTimeWrites = 0
        var notificationsCoalescedIntoInitialTime = 0
        var backpressureObservations = 0
        var takeWrites = 0
    }
    private struct Pending: Sendable {
        let command: Command
        let receivedHost: Double
        let expiryHost: Double
        var isInitialTime = false
    }
    struct ExpiredClockCallback: Codable, Equatable, Sendable {
        let generation: UUID
        let callbackHost: Double, handledHost: Double
        let transportPhase: String
    }
    // Last actual callback rejected by the existing reply lifetime. Bounded
    // memory-only observation; it does not create/extend a protocol response.
    private(set) var lastExpiredClockCallback: ExpiredClockCallback?
    static let duration: Double = 15
    // These are conservative local diagnostic budgets, not measured A2 tolerances.
    static let responseLifetime: Double = 0.050
    static let initialWriteLifetime: Double = 0.250
    // Official trace: the first unsolicited Time follows Sync by about 537 ms,
    // with B0/E1 initialization between. 550 ms is one explicit trial condition,
    // not a vendor requirement or a camera/flash synchronization offset.
    static let initialTimeDelay: Double = 0.550
    static let maximumWrites = 512
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    private(set) var continuousScope:A2ContinuousResearchScope?
    private(set) var continuousOwnerGoverned=false
    private var continuousProjection:A2ContinuousRoleProjection?
    mutating func installContinuousProjection(_ proof:A2ContinuousRoleProjection)->Bool {
        guard continuousOwnerGoverned,proof.permit.sessionID==continuousScope?.sessionID,
              proof.permit.peer.generation==generation,ordinaryShot==nil else {return false}
        continuousProjection=proof;return true
    }
    private func ordinalAdmitted(_ permit:A2OrdinarySession.RolePermit)->Bool {
        if continuousOwnerGoverned {return continuousProjection?.permit==permit && permit.ordinal<=maximumOrdinaryOrdinal}
        return permit.ordinal==ordinaryLastOrdinal+1
    }
    mutating func continuousObserveActualTakeRequest(_ permit:A2OrdinarySession.RolePermit,at host:Double) {
        // Non-authorizing derived telemetry. The one owner already preclaimed
        // this irreversible sink; this method cannot refuse or mint a write.
        ordinaryTakeRequestCount+=1;ordinaryShot?.requestedHost=host;lastHost=host
    }
    private var lastNumericHandledHost:Double?
    struct NumericAdoptionSnapshot:Sendable {
        let generation:UUID,originHost:Double,deadlineHost:Double
        let sequence:UInt64,value:UInt32,callbackHost:Double,handledHost:Double
        let syncWrites:Int,initialTimeWrites:Int,timeWrites:Int,takeWrites:Int
        let pending:Bool
    }
    mutating func configureContinuousScope(_ scope:A2ContinuousResearchScope)->Bool {
        guard phase == .idle,continuousScope == nil || continuousScope == scope else {return false}
        continuousScope=scope;return true
    }
    mutating func markContinuousOwnerGoverned(sessionID:UUID,generation:UUID)->Bool {
        guard continuousScope?.sessionID == sessionID,self.generation == generation,active else {return false}
        continuousOwnerGoverned=true;return true
    }
    var numericAdoptionSnapshot:NumericAdoptionSnapshot? {
        guard active,let generation,let clock,let deadlineHost,statistics.numericNotifications>0,
              let value=lastDeviceValue,let callback=lastNotificationHost,let handled=lastNumericHandledHost,
              let sequence=UInt64(exactly:statistics.numericNotifications) else {return nil}
        return .init(generation:generation,originHost:clock.originHost,deadlineHost:deadlineHost,
            sequence:sequence,value:value,callbackHost:callback,handledHost:handled,
            syncWrites:statistics.syncWrites,initialTimeWrites:statistics.initialTimeWrites,
            timeWrites:statistics.timeWrites,takeWrites:statistics.takeWrites,pending:pending != nil)
    }
#endif
    var maximumWriteBudget:Int {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let scope=continuousScope {return scope.physicalDeadlineHost>scope.originalColdStartedHost ? A2ContinuousResearchScope.maximumWritesPerRole : 0}
#endif
        return Self.maximumWrites
    }
    private func ordinaryOrdinalCurrent(_ permit:A2OrdinarySession.RolePermit)->Bool {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        return ordinalAdmitted(permit)
#else
        return permit.ordinal==ordinaryLastOrdinal+1
#endif
    }
    var maximumOrdinaryOrdinal:Int {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if continuousScope != nil {return A2ContinuousResearchScope.maximumIntents}
#endif
        return A2OrdinarySession.maximumShots
    }
    private var protocolWriteCapacity:Bool {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if continuousOwnerGoverned {return true} // telemetry only; owner grants each actual capability
#endif
        return statistics.syncWrites+statistics.timeWrites+statistics.takeWrites < maximumWriteBudget
    }
    private func connectionExpiry(startedAt host:Double)->Double {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let scope=continuousScope {return scope.physicalDeadlineHost}
#endif
        return host+Self.duration
    }

    private(set) var phase: Phase
    private(set) var stop: Stop?
    private(set) var statistics = Statistics()
    private(set) var generation: UUID?
    private(set) var deadlineHost: Double?
    private(set) var initialTimeDueHost: Double?
    private(set) var ordinaryDualExactTagConsensus = false
    private var initialTimeEnabled = false
    private var initialTimeQueued = false
    private var takeAttempted = false
    struct OrdinaryShotSnapshot: Encodable, Sendable {
        let permit: A2OrdinarySession.RolePermit
        let attempted: Bool
        let generatedPermits: Int
        let actualRequests: Int
        let cumulativePermits: Int
        let cumulativeRequests: Int
        let generatedHost: Double?
        let requestedHost: Double?
    }
    private struct OrdinaryShotState: Sendable {
        let permit: A2OrdinarySession.RolePermit
        var attempted = false
        var generatedHost: Double?
        var targetHost: Double?
        var requestedHost: Double?
    }
    private(set) var ordinarySessionID: UUID?
    private(set) var ordinaryTakeRequestCount = 0
    private var ordinaryShot: OrdinaryShotState?
    private var ordinaryLastOrdinal = 0
    private var ordinaryPeer: A2OrdinarySession.PeerBinding?
    private var ordinaryRole: A2OrdinarySession.Role?
    var activeOrdinaryPermit: A2OrdinarySession.RolePermit? { active ? ordinaryShot?.permit : nil }
    var ordinaryShotSnapshot: OrdinaryShotSnapshot? {
        guard let shot = ordinaryShot else { return nil }
        return .init(permit: shot.permit, attempted: shot.attempted,
            generatedPermits: statistics.takeWrites - shot.permit.baselinePermits,
            actualRequests: ordinaryTakeRequestCount - shot.permit.baselineRequests,
            cumulativePermits: statistics.takeWrites, cumulativeRequests: ordinaryTakeRequestCount,
            generatedHost: shot.generatedHost, requestedHost: shot.requestedHost)
    }
    @discardableResult mutating func beginOrdinaryShot(_ permit: A2OrdinarySession.RolePermit, at host: Double) -> Bool {
        guard active, phase == .responding, ordinaryDualExactTagConsensus,
              ordinarySessionID == permit.sessionID, generation == permit.peer.generation,
              ordinaryShot == nil, !takeAttempted,
               ordinaryOrdinalCurrent(permit),
              permit.ordinal <= maximumOrdinaryOrdinal,
              ordinaryPeer.map({ $0 == permit.peer }) ?? true,
              ordinaryRole.map({ $0 == permit.role }) ?? true,
              permit.baselinePermits == statistics.takeWrites,
              permit.baselineRequests == ordinaryTakeRequestCount,
              statistics.takeWrites == ordinaryTakeRequestCount,
              statistics.initialTimeWrites == 1, statistics.numericNotifications >= 10,
              host.isFinite, let lastHost, host >= lastHost, host >= permit.issuedHost,
              let deadlineHost, permit.deadlineHost <= deadlineHost,
              permit.deadlineHost - host > 3,
              protocolWriteCapacity else { return false }
        ordinaryShot = .init(permit: permit); ordinaryLastOrdinal = permit.ordinal
        ordinaryPeer = permit.peer; ordinaryRole = permit.role; self.lastHost = host
        return true
    }
    // Bookkeeping immediately before the adapter's irreversible request; all
    // existing identity/foreground/capacity/MTU guards remain the adapter's duty.
    @discardableResult mutating func recordOrdinaryTakeRequest(_ permit: A2OrdinarySession.RolePermit, at host: Double) -> Bool {
        guard active, phase == .responding, ordinarySessionID == permit.sessionID,
              generation == permit.peer.generation, let shot = ordinaryShot, shot.permit == permit,
              shot.attempted, let generated = shot.generatedHost, let target = shot.targetHost,
              shot.requestedHost == nil, host.isFinite, host >= generated, host >= (lastHost ?? .infinity),
              host < target, host < permit.deadlineHost - 1,
              let deadlineHost, host < deadlineHost - 1,
              statistics.takeWrites - permit.baselinePermits == 1,
              ordinaryTakeRequestCount == permit.baselineRequests else { return false }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if continuousOwnerGoverned {return true} // owner request owns permission; sink records telemetry
#endif
        ordinaryTakeRequestCount += 1; ordinaryShot?.requestedHost = host; lastHost = host
        return true
    }
    @discardableResult mutating func finishOrdinaryShot(_ permit: A2OrdinarySession.RolePermit, success: Bool) -> Bool {
        guard ordinarySessionID == permit.sessionID, ordinaryShot?.permit == permit else { return false }
        guard success, active, let shot = ordinaryShotSnapshot, shot.attempted,
              shot.generatedPermits == 1, shot.actualRequests == 1 else {
            invalidate(.cancelled); return false
        }
        ordinaryShot = nil // Only the spent shot leaves; cumulative state remains.
        return true
    }
    private func ordinaryAttemptAvailable(_ permit: A2OrdinarySession.RolePermit?, at host: Double) -> Bool {
        guard let session = ordinarySessionID, let permit, permit.sessionID == session,
              let shot = ordinaryShot, shot.permit == permit, generation == permit.peer.generation,
              !shot.attempted, statistics.takeWrites == permit.baselinePermits,
              ordinaryTakeRequestCount == permit.baselineRequests,
              host.isFinite, host >= permit.issuedHost, host < permit.deadlineHost - 1 else { return false }
        return true
    }
    private var clock: A2ConnectionClock?
    private var pending: Pending?
    private var lastHost: Double?
    private var lastNotificationHost: Double?
    private var lastDeviceValue: UInt32?
    private(set) var shadowClock = A2ClockProjection()

    init(enabled: Bool = false) { phase = enabled ? .idle : .disabled }
    var active: Bool { phase == .awaitingSync || phase == .responding }
    var hasPendingWrite: Bool { pending != nil }

    mutating func start(generation: UUID, connectedHost: Double, now: Double,
                        sendInitialTimeOnce: Bool = false, ordinaryDualExactTagConsensus: Bool = false,
                        ordinarySessionID: UUID? = nil) -> Bool {
        guard phase == .idle, ordinarySessionID == nil || (ordinaryDualExactTagConsensus && sendInitialTimeOnce),
              now.isFinite, connectedHost.isFinite,
              connectedHost >= 0, now >= connectedHost, now - connectedHost < 15,
              let clock = A2ConnectionClock(generation: generation, originHost: connectedHost,
                                            expiryHost: connectionExpiry(startedAt:now)) else { return false }
        self.ordinarySessionID = ordinarySessionID
        self.ordinaryDualExactTagConsensus = ordinaryDualExactTagConsensus
        self.generation = generation; self.clock = clock; deadlineHost = clock.expiryHost
        shadowClock.start(generation: generation, originHost: connectedHost)
        lastHost = now; phase = .awaitingSync
        initialTimeEnabled = sendInitialTimeOnce
        pending = Pending(command: .sync, receivedHost: now, expiryHost: now + Self.initialWriteLifetime)
        return true
    }

    func readinessSnapshot(at host: Double, targetHost: Double? = nil) -> A2ClockProjection.Snapshot {
        guard ordinaryDualExactTagConsensus, let deadlineHost else { return shadowClock.snapshot(at: host) }
        return shadowClock.exactTagConsensusSnapshot(at: host, targetHost: targetHost, deadlineHost: deadlineHost)
    }

    // Stale-generation callbacks never mutate the current connection's state.
    private mutating func validate(generation: UUID, now: Double, foreground: Bool) -> Bool {
        guard active, self.generation == generation else { return false }
        guard foreground else { invalidate(.background); return false }
        guard now.isFinite, let lastHost, now >= lastHost else { invalidate(.invalidClock); return false }
        guard let deadlineHost, now < deadlineHost else { invalidate(.deadline); return false }
        self.lastHost = now
        return true
    }

    @discardableResult
    mutating func receiveClock(_ data: Data, generation: UUID, receivedHost: Double,
                               now: Double, foreground: Bool) -> Bool {
        guard validate(generation: generation, now: now, foreground: foreground), phase == .responding else { return false }
        guard receivedHost.isFinite, let clock, receivedHost >= clock.originHost, receivedHost <= now,
              lastNotificationHost.map({ receivedHost >= $0 }) ?? true,
              let value = A2OfficialNotification.clockMilliseconds(data) else {
            statistics.rejectedNotifications += 1; return false
        }
        shadowClock.observe(device: value, generation: generation, callbackHost: receivedHost, handledHost: now)
        statistics.numericNotifications += 1
        if let lastDeviceValue, value < lastDeviceValue { statistics.regressingDeviceValues += 1 }
        lastDeviceValue = value; lastNotificationHost = receivedHost
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        lastNumericHandledHost=now
#endif
        // An initial Time already awaiting capacity satisfies the latest clock
        // notification as well. Never queue a second payload behind it.
        if pending?.isInitialTime == true {
            statistics.notificationsCoalescedIntoInitialTime += 1
            return true
        }
        // The device value is evidence only. Replies use our own live clock;
        // no fixed offset, echo, fitted clock, or captured value is transmitted.
        if let pending, pending.expiryHost <= now { statistics.expiredResponses += 1 }
        else if pending != nil { statistics.replacedPendingResponses += 1 }
        pending = nil
        guard now - receivedHost < Self.responseLifetime else {
            statistics.expiredResponses += 1
            lastExpiredClockCallback = .init(generation: generation, callbackHost: receivedHost,
                handledHost: now, transportPhase: phase.rawValue)
            return false
        }
        pending = Pending(command: .time, receivedHost: receivedHost,
                          expiryHost: receivedHost + Self.responseLifetime)
        return true
    }

    @discardableResult
    mutating func queueInitialTime(generation: UUID, now: Double, foreground: Bool) -> Bool {
        guard initialTimeEnabled, !initialTimeQueued,
              validate(generation: generation, now: now, foreground: foreground),
              phase == .responding, let due = initialTimeDueHost, now >= due else { return false }
        guard now < due + Self.responseLifetime else { invalidate(.initialTimeExpired); return false }
        initialTimeQueued = true
        if let pending, pending.expiryHost <= now { statistics.expiredResponses += 1 }
        else if pending != nil { statistics.replacedPendingResponses += 1 }
        pending = Pending(command: .time, receivedHost: now, expiryHost: due + Self.responseLifetime,
                          isInitialTime: true)
        return true
    }

    enum GenerationAdmission {
        case allow,rejected
        case expiredOrdinaryTime(sequence:UInt64,callbackHost:Double,expiryHost:Double,checkedHost:Double)
    }
    mutating func takeWrite(generation: UUID, now: Double, foreground: Bool,
                            canSend: Bool, maximumPayloadLength: Int,
                            beforeGenerate: ((Command,Bool,Double)->Bool)? = nil,
                            generationAdmission: ((Command,Bool,Double)->GenerationAdmission)? = nil) -> Write? {
        guard validate(generation: generation, now: now, foreground: foreground), let pending else { return nil }
        guard now < pending.expiryHost else {
            self.pending = nil
            if pending.command == .sync { invalidate(.initialWriteExpired) }
            else if pending.isInitialTime { invalidate(.initialTimeExpired) }
            else { statistics.expiredResponses += 1 }
            return nil
        }
        guard canSend else { statistics.backpressureObservations += 1; return nil }
        guard protocolWriteCapacity else { invalidate(.writeBudget); return nil }
        // Pure candidate bytes/size are checked before any external reservation.
        // They are not returned, counted or sent until both admissions succeed.
        guard let milliseconds = clock?.milliseconds(at: now, generation: generation) else { invalidate(.invalidClock); return nil }
        let payload = Data("\(milliseconds),\(pending.command.rawValue)".utf8)
        guard payload.count <= maximumPayloadLength else { invalidate(.payloadTooLarge); return nil }
        guard beforeGenerate?(pending.command,pending.isInitialTime,now) ?? true else {invalidate(.cancelled);return nil}
        let admission=generationAdmission?(pending.command,pending.isInitialTime,now) ?? .allow
        switch admission {
        case .allow:break
        case .rejected:invalidate(.cancelled);return nil
        case .expiredOrdinaryTime(let sequence,let callback,let expiry,let checked):
            guard pending.command == .time,!pending.isInitialTime,
                  sequence==statistics.numericNotifications,callback==pending.receivedHost,expiry==pending.expiryHost,
                  checked.isFinite,checked>=now,checked>=expiry else {invalidate(.cancelled);return nil}
            self.pending=nil;statistics.expiredResponses+=1;return nil
        }
        self.pending = nil
        if pending.command == .sync {
            statistics.syncWrites += 1; phase = .responding
            if initialTimeEnabled { initialTimeDueHost = now + Self.initialTimeDelay }
        } else {
            statistics.timeWrites += 1
            if pending.isInitialTime { statistics.initialTimeWrites += 1; initialTimeDueHost = nil }
        }
        return Write(command: pending.command, payload: payload, generatedHost: now,
                     isInitialTime: pending.isInitialTime)
    }

    // The only caller is the separately gated optical-once adapter. The value
    // comes from the same clock as Sync/Time at willCapture's observed host time.
    // The legacy wrapper retains that arithmetic. The explicit comparison below
    // adds its separately selected experimental policy, never an optical guarantee.
    struct TakeDecision: Sendable {
        let payload: Data?
        let evaluation: A2TakeTagEvaluation
    }
    mutating func takeOnce(generation: UUID, callbackHost: Double, now: Double,
                           foreground: Bool, canSend: Bool, maximumPayloadLength: Int) -> Data? {
        takeOnceDecision(generation: generation, callbackHost: callbackHost, now: now,
            foreground: foreground, canSend: canSend, maximumPayloadLength: maximumPayloadLength,
            mode: .connectionClock).payload
    }
    // Call at the actual main-queue send turn. No future payload or projection is
    // retained: an expired/rejected attempt is consumed, never retried later.
    mutating func takeOnceDecision(generation: UUID, callbackHost: Double, now: Double,
                                   foreground: Bool, canSend: Bool, maximumPayloadLength: Int,
                                   mode: A2TakeTagMode, targetHost: Double? = nil,
                                   ordinaryPermit: A2OrdinarySession.RolePermit? = nil,
                                    beforeGenerate: ((Double)->Bool)? = nil) -> TakeDecision {
        var values = ["queryHost": now, "generatedHost": now, "callbackHost": callbackHost,
                      "experimentalLeadMs": mode.experimentalLeadMilliseconds]
        func result(_ reason: String, _ payload: Data? = nil) -> TakeDecision {
            TakeDecision(payload: payload, evaluation: A2TakeTagEvaluation(mode: mode, reason: reason,
                values: values.filter { $0.value.isFinite }))
        }
        guard self.generation == generation else { return result("staleGeneration") }
        if ordinarySessionID != nil {
            guard ordinaryAttemptAvailable(ordinaryPermit, at: now) else { return result("ordinaryPermitRejected") }
            ordinaryShot?.attempted = true
            guard mode == .projectedDevicePlus78, targetHost != nil else { return result("ordinaryProfileRejected") }
        } else {
            guard ordinaryPermit == nil else { return result("unexpectedOrdinaryPermit") }
            guard !takeAttempted else { return result("alreadyAttempted") }
            takeAttempted = true
        }
        guard validate(generation: generation, now: now, foreground: foreground) else { return result("transport_" + (stop?.rawValue ?? "inactive")) }
        guard phase == .responding, statistics.initialTimeWrites == 1, statistics.numericNotifications >= 10 else { return result("clockNotPrepared") }
        guard callbackHost.isFinite, callbackHost <= now, now - callbackHost < 0.050 else { return result("callbackExpired") }
        guard canSend else { return result("backpressure") }
        guard protocolWriteCapacity else { return result("writeBudget") }
        let value: UInt32
        var acceptedReason = "accepted"
        switch mode {
        case .connectionClock:
            guard targetHost == nil else { return result("groupRequiresProjection") }
            guard let tag = clock?.milliseconds(at: callbackHost, generation: generation) else { return result("invalidConnectionClock") }
            value = tag
        case .projectedDevicePlus78:
            guard shadowClock.generation == generation else { return result("projectionGeneration") }
            let snapshot = targetHost == nil ? shadowClock.snapshot(at: now) : readinessSnapshot(at: now, targetHost: targetHost)
            values.merge(snapshot.values) { _, new in new }
            guard snapshot.usable else { return result("projection_" + snapshot.status.rawValue) }
            if snapshot.status == .experimentalConsensus { acceptedReason = "acceptedExperimentalConsensus" }
            guard let projected = snapshot.values["a2ClockDeviceAtQueryMs"], projected.isFinite else { return result("projectionMissingValue") }
            let target: Double
            if let targetHost {
                // Two independent device clocks share one host target. Quality
                // remains evaluated at the actual send turn, never in the future.
                guard targetHost.isFinite, targetHost > now,
                      targetHost - now <= mode.experimentalLeadMilliseconds / 1000 + max(targetHost.ulp, now.ulp),
                      let deadlineHost, targetHost < deadlineHost - 1,
                      ordinaryPermit.map({ targetHost < $0.deadlineHost - 1 }) ?? true else { return result("groupTargetExpired") }
                values["groupTargetHost"] = targetHost
                values["groupRemainingLeadMs"] = (targetHost - now) * 1000
                target = projected + (targetHost - now) * 1000
            } else { target = projected + mode.experimentalLeadMilliseconds }
            guard target.isFinite, target >= 0, target <= Double(UInt32.max) else { return result("targetOutOfRange") }
            value = UInt32(target.rounded(.down))
        }
        values["targetTagMs"] = Double(value)
        // Validate the pure candidate before reserving owner authority. Refusal
        // cannot strand a reserved ticket behind a nil payload.
        let payload = Data("\(value),Take".utf8)
        guard payload.count <= maximumPayloadLength else { return result("payloadTooLarge") }
        guard beforeGenerate?(now) ?? true else {return result("continuousAuthorityGenerationRejected")}
        statistics.takeWrites += 1
        if ordinarySessionID != nil { ordinaryShot?.generatedHost = now; ordinaryShot?.targetHost = targetHost }
        return result(acceptedReason, payload)
    }


    // Non-wire, value-only probe for the shared-emission pre-entry stage.
    // Session and all its stored members are values: probing never consumes a
    // live permit, queues a reply, retains Data or touches a peripheral.
    struct PreEntryTakeProbe: Codable, Equatable, Sendable {
        enum Outcome: String, Codable, Sendable { case ready, exactTagDisagreement, rejected }
        let outcome: Outcome
        let evaluation: A2TakeTagEvaluation
        static func rejected(_ reason: String) -> Self {
            .init(outcome: .rejected, evaluation: .init(mode: .projectedDevicePlus78, reason: reason, values: [:]))
        }
    }
    // Classification only: capacity is observed separately from the unchanged
    // value-copy clock decision. The counterfactual canSend=true below grants
    // no live permit, retains no payload and is never an actual-write decision.
    struct PreEntryCapacityProbe: Codable, Equatable, Sendable {
        let capacity: Bool
        let clock: PreEntryTakeProbe
        var capacityOnly: Bool { !capacity && clock.outcome == .ready }
        static func rejected(_ reason: String, capacity: Bool) -> Self {
            .init(capacity: capacity, clock: .rejected(reason))
        }
    }
    func preEntryCapacityProbe(generation: UUID, callbackHost: Double, now: Double,
        foreground: Bool, canSend: Bool, maximumPayloadLength: Int, targetHost: Double,
        ordinaryPermit: A2OrdinarySession.RolePermit? = nil) -> PreEntryCapacityProbe {
        .init(capacity: canSend, clock: preEntryTakeProbe(generation: generation,
            callbackHost: callbackHost, now: now, foreground: foreground, canSend: true,
            maximumPayloadLength: maximumPayloadLength, targetHost: targetHost, ordinaryPermit: ordinaryPermit))
    }
    // Pure safety classification without any projection, sorting or payload.
    // The actual typed probe owns the single origin-bound clock calculation.
    func preEntryNonProjectionFailure(generation: UUID, callbackHost: Double, now: Double,
        foreground: Bool, canSend: Bool, maximumPayloadLength: Int, targetHost: Double,
        ordinaryPermit: A2OrdinarySession.RolePermit? = nil) -> String? {
        var probe = self
        func rejected(_ reason: String) -> String? { reason }
        // Test non-projection failures first, including conditions that the
        // production decision visits only AFTER a projection succeeded (MTU).
        guard ordinaryDualExactTagConsensus, self.generation == generation,
              shadowClock.generation == generation else { return rejected("preEntryGenerationOrScope") }
        if ordinarySessionID != nil {
            guard ordinaryAttemptAvailable(ordinaryPermit, at: now) else { return rejected("preEntryOrdinaryPermit") }
        } else {
            guard ordinaryPermit == nil, !takeAttempted, statistics.takeWrites == 0 else { return rejected("preEntryAlreadyAttempted") }
        }
        guard probe.validate(generation: generation, now: now, foreground: foreground),
              phase == .responding, statistics.initialTimeWrites == 1,
              statistics.numericNotifications >= 10 else { return rejected("preEntryTransport") }
        guard callbackHost.isFinite, callbackHost <= now, now - callbackHost < 0.040 else { return rejected("preEntryReadback") }
        guard canSend else { return rejected("preEntryBackpressure") }
        guard maximumPayloadLength >= 15 else { return rejected("preEntryPayloadCapacity") }
        guard protocolWriteCapacity else { return rejected("preEntryWriteBudget") }
        guard targetHost.isFinite, targetHost > now,
              targetHost - now <= 0.078 + max(targetHost.ulp, now.ulp),
              let deadlineHost, deadlineHost.isFinite, targetHost < deadlineHost - 1,
              ordinaryPermit.map({ targetHost < $0.deadlineHost - 1 }) ?? true else { return rejected("preEntryTarget") }
        return nil
    }
    func preEntryTakeProbe(generation: UUID, callbackHost: Double, now: Double,
                           foreground: Bool, canSend: Bool, maximumPayloadLength: Int,
                           targetHost: Double, ordinaryPermit: A2OrdinarySession.RolePermit? = nil) -> PreEntryTakeProbe {
        if let failure = preEntryNonProjectionFailure(generation: generation, callbackHost: callbackHost,
            now: now, foreground: foreground, canSend: canSend, maximumPayloadLength: maximumPayloadLength,
            targetHost: targetHost, ordinaryPermit: ordinaryPermit) { return .rejected(failure) }
        guard shadowClock.preparationQuality(at: now).ready else { return .rejected("preEntryClockQuality") }

        var probe = self
        let decision = probe.takeOnceDecision(generation: generation, callbackHost: callbackHost, now: now,
            foreground: foreground, canSend: canSend, maximumPayloadLength: maximumPayloadLength,
            mode: .projectedDevicePlus78, targetHost: targetHost, ordinaryPermit: ordinaryPermit)
        if decision.payload != nil { return .init(outcome: .ready, evaluation: decision.evaluation) }
        let snapshot = readinessSnapshot(at: now, targetHost: targetHost), v = snapshot.values
        // Only different, individually unambiguous integer tags qualify.
        // Same-tag IEEE ambiguity, stale/invalid clocks, invalid ranges and all
        // unrelated nil decisions remain terminal. No tolerance is increased.
        func singleton(_ prefix: String, tag: Double) -> Bool {
            guard tag.isFinite, tag >= 0, tag <= Double(UInt32.max), tag.rounded(.down) == tag,
                  let lower = v[prefix + "LowerMs"], let upper = v[prefix + "UpperMs"],
                  lower.isFinite, upper.isFinite, lower >= 0, lower <= upper,
                  upper <= Double(UInt32.max) else { return false }
            return lower.rounded(.down) == tag && upper.rounded(.down) == tag
        }
        guard decision.evaluation.reason == "projection_unstableResidual", snapshot.status == .unstableResidual,
              let full = v["a2ClockConsensusFullTagMs"], let recent = v["a2ClockConsensusRecentTagMs"],
              full != recent, singleton("a2ClockConsensusFull", tag: full),
              singleton("a2ClockConsensusRecent", tag: recent) else {
            return .init(outcome: .rejected, evaluation: decision.evaluation)
        }
        return .init(outcome: .exactTagDisagreement, evaluation: decision.evaluation)
    }
    mutating func invalidate(_ reason: Stop) {
        guard phase != .disabled, phase != .stopped else { return }
        phase = .stopped; stop = reason; pending = nil; clock = nil; initialTimeDueHost = nil
        shadowClock.invalidate()
    }
}
