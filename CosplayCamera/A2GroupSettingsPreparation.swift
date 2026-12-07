import Foundation

// N-only, per-peer wrapper around the genuine existing M / 1/128 preparation.
// This type performs no Bluetooth I/O and grants no Take/camera authority.
// claim must be joined to the real, once-only transport willRequest boundary;
// returned records host enqueue return, never peripheral setting readback.
@MainActor final class A2GroupSettingsPreparation {
    enum Command: String, Codable, Sendable { case manualMode, powerOne128 }
    enum Failure: String, Codable, Sendable { case expired, uncertain }

    struct CommandEvidence: Equatable, Codable, Sendable {
        let claimedHost: Double?
        let returnedHost: Double?
        let acknowledgedCallbackHost: Double?
        let acknowledgedHandledHost: Double?
    }
    struct Evidence: Equatable, Encodable, Sendable {
        let schema = "coscam-a2-group-settings-preparation-v1"
        let evidenceID: UUID
        let role: Int
        let deviceID: UUID, generation: UUID, clockEpoch: UUID, runID: UUID
        let candidate: String
        let requestedHost: Double, deadlineHost: Double
        let observedHost: Double?
        let phase: String
        let failure: Failure?
        let uncertain: Bool
        let manualMode: CommandEvidence, powerOne128: CommandEvidence
        let ready: Bool
        // R23v2: the power stage's actual frame. The key name powerOne128 above is the
        // v7 stage name and is kept for log compatibility; these fields say what was sent.
        let requestedPower: String, requestedPowerStops: Int, powerPayloadHex: String, powerCodeConfidence: String
        let orderedAcknowledgmentsOnly = true
        let settingValueReadbackVerified = false
        let rechargeVerified = false
        let opticalSynchronizationVerified = false
    }
    private struct Stage {
        var claimedHost: Double?
        var returnedHost: Double?
        var acknowledgedCallbackHost: Double?
        var acknowledgedHandledHost: Double?
        var evidence: CommandEvidence {
            .init(claimedHost: claimedHost, returnedHost: returnedHost,
                  acknowledgedCallbackHost: acknowledgedCallbackHost,
                  acknowledgedHandledHost: acknowledgedHandledHost)
        }
    }

    static let controlCharacteristicUUID = "FEC7"
    static let acknowledgmentCharacteristicUUID = "FEC8"
    // References, not a second definition of the observed wire constants.
    static let manualCommand = A2LowPowerPreparation.manualCommand
    static let powerCommand = A2LowPowerPreparation.powerCommand
    let power: A2GroupPowerLevel

    let evidenceID = UUID()
    let role: Int
    let deviceID: UUID, generation: UUID, clockEpoch: UUID, runID: UUID
    let candidate: String
    let requestedHost: Double, deadlineHost: Double
    private var preparation = A2LowPowerPreparation()
    private var manual = Stage(), powerStage = Stage()
    private var lastAcceptedHost: Double
    private(set) var failure: Failure?
    private(set) var uncertain = false
    // Observation only: never expires or advances the preparation.
    var diagnosticPhase:String {preparation.phase.rawValue}

    init?(role: Int, deviceID: UUID, generation: UUID, clockEpoch: UUID,
          runID: UUID, candidate: String, at host: Double, power: A2GroupPowerLevel) {
        let deadline = host + 1
        var initial = A2LowPowerPreparation(powerCommand: power.command)
        guard role >= 0, host.isFinite, host >= 0, deadline.isFinite, deadline > host,
              !candidate.isEmpty, candidate.utf8.count <= 128,
              initial.request(connection: generation, now: host) else { return nil }
        self.role = role; self.deviceID = deviceID; self.generation = generation
        self.clockEpoch = clockEpoch; self.runID = runID; self.candidate = candidate
        requestedHost = host; deadlineHost = deadline; lastAcceptedHost = host
        preparation = initial; self.power = power
    }

    private func stage(for command: Command) -> Stage {
        command == .manualMode ? manual : powerStage
    }
    private func setStage(_ stage: Stage, for command: Command) {
        if command == .manualMode { manual = stage } else { powerStage = stage }
    }
    private var expectedCommand: Command? {
        switch preparation.phase {
        case .needsMode: return .manualMode
        case .needsPower: return .powerOne128
        default: return nil
        }
    }
    private var awaitingCommand: Command? {
        switch preparation.phase {
        case .awaitingMode: return .manualMode
        case .awaitingPower: return .powerOne128
        default: return nil
        }
    }
    private func expireIfNeeded(at host: Double) {
        guard host.isFinite, host >= deadlineHost, failure == nil else { return }
        failure = .expired; preparation.cancel()
    }
    private func active(at host: Double) -> Bool {
        expireIfNeeded(at: host)
        return failure == nil && !uncertain && host.isFinite &&
            host >= requestedHost && host >= lastAcceptedHost && host < deadlineHost
    }

    func nextCommand(at host: Double) -> Command? {
        guard active(at: host) else { return nil }
        return expectedCommand
    }

    // No retry after a successful claim, even if the request is later unknown.
    // A refused/wrong command never calls the genuine preparation mutator.
    func claim(_ command: Command, at host: Double) -> Data? {
        guard active(at: host), expectedCommand == command,
              stage(for: command).claimedHost == nil else { return nil }
        let payload: Data?
        switch command {
        case .manualMode: payload = preparation.requestMode(connection: generation, now: host)
        case .powerOne128: payload = preparation.requestPower(connection: generation, now: host)
        }
        guard let payload else { return nil }
        var state = stage(for: command); state.claimedHost = host
        setStage(state, for: command); lastAcceptedHost = host
        return payload
    }

    // Late positive host-return evidence may still be retained after expiry or
    // uncertainty. It cannot clear either latch, re-arm a command, or grant ready.
    @discardableResult func returned(_ command: Command, at host: Double) -> Bool {
        var state = stage(for: command)
        guard let claimed = state.claimedHost, state.returnedHost == nil,
              host.isFinite, host >= claimed, host >= lastAcceptedHost else { return false }
        state.returnedHost = host; setStage(state, for: command); lastAcceptedHost = host
        expireIfNeeded(at: host)
        return true
    }

    // The caller must pass the actual source characteristic. An FFF4/FFE1
    // notification with superficially similar bytes cannot enter this ACK port.
    @discardableResult func receive(_ data: Data, characteristicUUID: String,
        deviceID: UUID, generation: UUID, clockEpoch: UUID,
        callbackHost: Double, handledHost: Double) -> Bool {
        // Foreign context cannot advance this preparation's time or expire it.
        guard characteristicUUID == Self.acknowledgmentCharacteristicUUID,
              deviceID == self.deviceID, generation == self.generation,
              clockEpoch == self.clockEpoch else { return false }
        guard active(at: handledHost), let command = awaitingCommand else { return false }
        var state = stage(for: command)
        guard let claimed = state.claimedHost, let returned = state.returnedHost,
              state.acknowledgedCallbackHost == nil,
              callbackHost.isFinite, handledHost.isFinite,
              callbackHost >= claimed, callbackHost >= returned,
              handledHost >= callbackHost, callbackHost < deadlineHost,
              preparation.receive(data, connection: self.generation,
                                  host: callbackHost, processedHost: handledHost) else { return false }
        state.acknowledgedCallbackHost = callbackHost
        state.acknowledgedHandledHost = handledHost
        setStage(state, for: command); lastAcceptedHost = handledHost
        return true
    }

    func ready(at host: Double) -> Bool {
        active(at: host) && preparation.ready(connection: generation) &&
            manual.returnedHost != nil && powerStage.returnedHost != nil &&
            manual.acknowledgedCallbackHost != nil && powerStage.acknowledgedCallbackHost != nil
    }

    // R23v2 review-1 SF-6: observation only. Unlike snapshot(at:), this never evaluates
    // ready()/expiry, so reading it cannot latch any state.
    var stageEvidence: (manualMode: CommandEvidence, power: CommandEvidence) { (manual.evidence, powerStage.evidence) }

    func markUncertain() {
        uncertain = true; failure = .uncertain; preparation.cancel()
    }

    func snapshot(at host: Double) -> Evidence {
        let isReady = ready(at: host)
        return .init(evidenceID: evidenceID, role: role, deviceID: deviceID, generation: generation,
            clockEpoch: clockEpoch, runID: runID, candidate: candidate,
            requestedHost: requestedHost, deadlineHost: deadlineHost,
            observedHost: host.isFinite ? host : nil, phase: preparation.phase.rawValue,
            failure: failure, uncertain: uncertain, manualMode: manual.evidence,
            powerOne128: powerStage.evidence, ready: isReady,
            requestedPower: self.power.evidenceName, requestedPowerStops: self.power.stops,
            powerPayloadHex: self.power.command.map { String(format: "%02x", $0) }.joined(),
            powerCodeConfidence: self.power.confidence.rawValue)
    }
}
