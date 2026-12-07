import Foundation

// R23v2 (host-built candidate). Three additions, Foundation-only so that the
// host tests compile this file verbatim:
//  (1) A2GroupPowerLevel: user-selectable A2 group output power (M mode).
//  (2) A2GroupFEC8DiagnosticLog: per-flash log of every FEC8 notification.
//  (3) A2GroupAdaptiveRechargeWait: adaptive pre-shot hold learned from the
//      per-flash command-response probe that precedes every Take.
// None of these types performs Bluetooth I/O or grants Take/camera authority.

// MARK: - (1) Power

// Wire format, from Analysis/R23Candidate-AdaptiveReady-v2/PowerCodeEvidence-v1:
//   FEC7 write  A0 01 <v> <crc>,  v = (stops below full power) x 10,
//   crc = CRC-8/MAXIM (poly 0x31 reflected = 0x8C, init 0x00, no xorout) of the first 3 bytes.
// Evidence: the CRC rule reproduces all 34 distinct frames observed in 118 PKLG traces
// (A0/B0/C0/E1 families). Power values observed in the official app: 0x46 (UI 1/128)
// and 0x35 (UI "1/64 +0.7" = 5.3 stops). Every other level is DERIVED from that rule.
// The ACK for any A0 01 frame is 0xA1 (ACK = 0xA0 | command byte), observed for both.
// An A2 that rejects or ignores a derived code fails the existing 1-second A1 deadline,
// which refuses the Take before any Take write (no fire, no count).
enum A2GroupPowerLevel: Int, CaseIterable, Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
    // rawValue = whole stops below full power.
    case full = 0, oneOver2 = 1, oneOver4 = 2, oneOver8 = 3, oneOver16 = 4, oneOver32 = 5, oneOver64 = 6, oneOver128 = 7

    enum Confidence: String, Codable, Sendable {
        case observedOfficialApp   // exact frame seen in an official-app trace with a known UI value
        case derivedFromRule       // computed from the scale + CRC rule; not yet seen on the wire
    }
    static let `default`: A2GroupPowerLevel = .oneOver128
    var stops: Int { rawValue }
    var wireValue: UInt8 { UInt8(rawValue * 10) }
    var label: String { rawValue == 0 ? "M 1/1" : "M 1/\(1 << rawValue)" }
    var description: String { label }
    // Identity string used in evidence; equals the v7 literal "M1/128" for the default.
    var evidenceName: String { rawValue == 0 ? "M1/1" : "M1/\(1 << rawValue)" }
    var confidence: Confidence { self == .oneOver128 ? .observedOfficialApp : .derivedFromRule }
    var command: Data { Self.frame([0xA0, 0x01, wireValue]) }

    static func crc8Maxim<S: Sequence>(_ bytes: S) -> UInt8 where S.Element == UInt8 {
        var c: UInt8 = 0
        for b in bytes {
            c ^= b
            for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0x8C : c >> 1 }
        }
        return c
    }
    static func frame(_ body: [UInt8]) -> Data { Data(body + [crc8Maxim(body)]) }
    // Only whole-stop codes of this enum can be produced; arbitrary bytes are never sent.
    static func from(stops: Int) -> A2GroupPowerLevel? { A2GroupPowerLevel(rawValue: stops) }
}

// MARK: - Settings (user selections; read once per Take and frozen into its evidence)

enum A2GroupRechargeWaitMode: String, CaseIterable, Codable, Sendable {
    case adaptive    // hold the next Take while the learned per-flash estimate says so
    case recordOnly  // compute and log the estimate, never hold
    var label: String { self == .adaptive ? "適応待機" : "記録のみ" }
}

struct A2GroupR23Selections: Equatable, Sendable {
    static let powerKey = "coscam.r23.a2GroupPowerStops.v1"
    static let waitModeKey = "coscam.r23.a2GroupRechargeWaitMode.v1"
    var power: A2GroupPowerLevel
    var waitMode: A2GroupRechargeWaitMode
    // Missing or malformed values fall back to the v7 behaviour (1/128, adaptive wait
    // that holds only after per-flash evidence). Nothing is coerced silently: an invalid
    // stored value is reported by `storedValueValid`.
    static func load(_ defaults: UserDefaults = .standard) -> (A2GroupR23Selections, storedValueValid: Bool) {
        var valid = true
        let power: A2GroupPowerLevel
        if let raw = defaults.object(forKey: powerKey) {
            if let n = raw as? Int, let p = A2GroupPowerLevel(rawValue: n) { power = p } else { power = .default; valid = false }
        } else { power = .default }
        let mode: A2GroupRechargeWaitMode
        if let raw = defaults.object(forKey: waitModeKey) {
            if let s = raw as? String, let m = A2GroupRechargeWaitMode(rawValue: s) { mode = m } else { mode = .adaptive; valid = false }
        } else { mode = .adaptive }
        return (.init(power: power, waitMode: mode), valid)
    }
    static func store(power: A2GroupPowerLevel, _ defaults: UserDefaults = .standard) { defaults.set(power.rawValue, forKey: powerKey) }
    static func store(waitMode: A2GroupRechargeWaitMode, _ defaults: UserDefaults = .standard) { defaults.set(waitMode.rawValue, forKey: waitModeKey) }
}

// MARK: - R25 research fire delay

// R25: research-only delay of the N group fire. Each Take reads it once at its start
// (like the power level). The planned target host, its boundary geometry, the tag
// proofs and every pre-send check are unchanged; only the Take payload on the wire is
// `targetTag + delay` device-ms, and the FFE1 fire report is attributed with the same
// sum. 0 ms (also the missing-value default) is byte-identical to R24.
// Not an optical or synchronization proof: it exists to measure the rolling-shutter
// window by sweeping the fire time across the photo exposure.
enum A2GroupR25FireDelay {
    static let key = "coscam.r25.a2GroupFireDelayMs.v1"
    static let maximumMilliseconds: UInt32 = 32
    // R26: 1 ms steps (the automatic table yields any integer 0...16).
    static let choices: [UInt32] = Array(UInt32(0)...maximumMilliseconds)
    static func valid(_ value: UInt32) -> Bool { choices.contains(value) }
    static func load(_ defaults: UserDefaults = .standard) -> (milliseconds: UInt32, storedValueValid: Bool) {
        guard let raw = defaults.object(forKey: key) else { return (0, true) }
        guard let n = raw as? Int, n >= 0, n <= Int(maximumMilliseconds), valid(UInt32(n)) else { return (0, false) }
        return (UInt32(n), true)
    }
    static func store(_ value: UInt32, _ defaults: UserDefaults = .standard) {
        guard valid(value) else { return }
        defaults.set(Int(value), forKey: key)
    }
    // nil when the delay is not an allowed choice or the sum would not fit the tag.
    static func wireTag(_ targetTag: UInt32, delay: UInt32) -> UInt32? {
        guard valid(delay) else { return nil }
        let (sum, overflow) = targetTag.addingReportingOverflow(delay)
        return overflow ? nil : sum
    }
    static func label(_ value: UInt32) -> String { value == 0 ? "0 ms（R24と同じ）" : "+\(value) ms" }
}

// MARK: - R26 automatic fire timing

// R26: per-Take fire delay chosen from the exposure in effect when the Take is prepared.
// Provisional table from the R25 sweep/validation (photo-PTS-relative model): earliest-flash
// readout start ≈ PTS+12.5 ms, readout ≈ 8 ms, one flash ≈ 4 ms later, delay-0 fire ≈ PTS+3.2 ms
// ⇒ all-flash full-light window [20.5−E, 8.5] ms; 1/60 measured best near 0–4 ms, 1/125 near 10 ms.
// Exposures ≥ 22 ms keep R24 timing (delay 0). Faster than ~1/125 cannot light the whole frame.
// A fixed value (research) replaces the table; the camera API is invoked at boundary + apiLag
// (R25/R26: APIs started ≤ 2.1 ms after the boundary sometimes captured the PREVIOUS frame at
// 1/60 and 1/125; every start ≥ 2.36 ms, up to 20.75 ms, captured the planned frame ⇒ R27 6 ms).
enum A2GroupR26FireTiming {
    static let modeKey = "coscam.r26.a2GroupFireDelayMode.v1"
    static let automatic = -1                                   // also the missing-value default
    static let fixedChoices: [UInt32] = Array(stride(from: UInt32(0), through: 16, by: 2))
    static let apiLagSeconds = 0.006
    static let tableVersion = "r26-provisional-1"
    static let table: [(exposureMs: Double, delayMs: Double)] = [(8, 10), (10, 8), (12.5, 5), (16.7, 2), (22, 0)]
    static func automaticDelay(exposureSeconds: Double) -> UInt32? {
        guard exposureSeconds.isFinite, exposureSeconds > 0 else { return nil }
        let e = exposureSeconds * 1000
        var d = table.last!.delayMs
        if e <= table.first!.exposureMs { d = table.first!.delayMs }
        else if let i = table.indices.dropLast().first(where: { table[$0].exposureMs <= e && e < table[$0 + 1].exposureMs }) {
            let (e0, d0) = table[i], (e1, d1) = table[i + 1]
            d = d0 + (d1 - d0) * (e - e0) / (e1 - e0)
        }
        let rounded = UInt32(max(0, d.rounded()))
        return A2GroupR25FireDelay.valid(rounded) ? rounded : nil
    }
    static func validMode(_ mode: Int) -> Bool {
        mode == automatic || (mode >= 0 && mode <= 16 && fixedChoices.contains(UInt32(mode)))  // R27: bound before UInt32
    }
    static func load(_ defaults: UserDefaults = .standard) -> (mode: Int, storedValueValid: Bool) {
        guard let raw = defaults.object(forKey: modeKey) else { return (automatic, true) }
        guard let n = raw as? Int, validMode(n) else { return (automatic, false) }
        return (n, true)
    }
    // nil only when automatic and the exposure is unavailable.
    static func resolve(mode: Int, exposureSeconds: Double) -> UInt32? {
        guard validMode(mode) else { return nil }
        return mode == automatic ? automaticDelay(exposureSeconds: exposureSeconds) : UInt32(mode)
    }
    static func label(_ mode: Int) -> String {
        mode == automatic ? "自動" : (mode == 0 ? "固定 0 ms" : "固定 +\(mode) ms")
    }
}

// MARK: - R28 keep warm after an unsent planning refusal

// R28: a warm saved logical capture refused at planning (no common target / clocks unavailable) sends
// nothing; instead of retiring the physical session it is sealed like an unlit preparation. Bounded per
// physical session so a persistent clock problem still ends in the original reconnect path.
enum A2GroupR28KeepWarm {
    static let maximumPerPhysicalSession = 2
    // R28v2 (review-1): keep only when the session can still admit a capture and the unrenewed idle
    // deadline leaves room for a prompt next press; otherwise the original reconnect path runs.
    static let minimumRemainingSlots = 1
    static let minimumIdleMarginSeconds = 2.5
}

// MARK: - R29 automatic retry

// R29: after an unsent planning refusal whose physical session R28 kept, the SAME press is retried once
// through the normal shootNormally entry (all its guards) as soon as normalNReadiness passes, within
// maximumWaitSeconds. A user press, settings (startupRecovery.revision) or route change, a preset being applied,
// an inactive app or the session ending cancels it (R29v2). A retry is never retried.
enum A2GroupR29AutoRetry {
    static let maximumWaitSeconds = 3.0
    static let pollMilliseconds = 50
    static let statusText = "フラッシュ未送信のため、自動で撮り直します"
    static let abandonedText = "撮影できませんでした（フラッシュ未送信）。もう一度押してください"
}

// MARK: - R30 per-A2 fire lateness

// R30 (Analysis/FlashOffsetStudy-v1): the three A2 pulses reach the sensor at planned+0, ≈+2.5 and ≈+8.5–10.5 ms,
// stable over R25–R27 sessions, while the phone's clock mapping agrees across units (FFE1 lead 46–50 ms each), so
// the lateness is inside the unit. Each A2 may carry a stored lateness (whole ms, by peripheral name). A late unit
// is aligned by DELAYING the others: wire delay(role) = effective − lateness(role), effective = max(base, max
// lateness), so no Take tag is ever earlier than R29 would send for the same base (lead never shorter).
// All latenesses 0 ⇒ every role gets the base ⇒ R29 wire tags and FFE1 attribution exactly.
enum A2GroupR30UnitTiming {
    static let key = "coscam.r30.a2UnitLatenessMs.v1"   // [peripheral name: Int ms]; 0 removes the entry
    static let maximumMilliseconds: UInt32 = 16
    static let choices: [UInt32] = Array(UInt32(0)...maximumMilliseconds)
    static let calibratedTableVersion = "r30-calibrated-1"
    static func valid(_ value: Int) -> Bool { value >= 0 && value <= Int(maximumMilliseconds) }
    // storedValueValid false ⇒ the stored map is unreadable as a whole; callers then apply no lateness (R29 timing).
    static func loadAll(_ defaults: UserDefaults = .standard) -> (values: [String: UInt32], storedValueValid: Bool) {
        guard let raw = defaults.object(forKey: key) else { return ([:], true) }
        guard let dict = raw as? [String: Any] else { return ([:], false) }
        var out: [String: UInt32] = [:]
        for (name, value) in dict {
            guard !name.isEmpty, let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let n = Int(exactly: number), valid(n) else { return ([:], false) }
            if n > 0 { out[name] = UInt32(n) }
        }
        return (out, true)
    }
    // An unreadable stored map is replaced (the owner re-chooses each value).
    static func store(name: String, milliseconds: UInt32, _ defaults: UserDefaults = .standard) {
        guard !name.isEmpty, valid(Int(milliseconds)) else { return }
        let loaded = loadAll(defaults)
        var current = loaded.storedValueValid ? loaded.values : [:]
        current[name] = milliseconds == 0 ? nil : milliseconds
        if current.isEmpty { defaults.removeObject(forKey: key) }
        else { defaults.set(current.mapValues { Int($0) }, forKey: key) }
    }
    static func lateness(names: [String], values: [String: UInt32]) -> [UInt32] { names.map { values[$0] ?? 0 } }
    // Automatic base used only when a selected unit has a lateness > 0: centre of the all-column window of the
    // R30 fit (readout end ≈ PTS+16.3…20.7 ms, planned fire = PTS + 2.5 ms + delay) ⇒ delay = 16 − E/2 ms, 0…16.
    static func calibratedAutomaticDelay(exposureSeconds: Double) -> UInt32? {
        guard exposureSeconds.isFinite, exposureSeconds > 0 else { return nil }
        return UInt32(min(16, max(0, (16 - exposureSeconds * 1000 / 2).rounded())))
    }
    // nil when the inputs are out of range (callers then keep the uniform base, i.e. R29 timing).
    static func wireDelays(base: UInt32, lateness: [UInt32]) -> (effective: UInt32, perRole: [UInt32])? {
        guard let latest = lateness.max(), lateness.allSatisfy({ $0 <= maximumMilliseconds }),
              A2GroupR25FireDelay.valid(base) else { return nil }
        let effective = max(base, latest)
        guard A2GroupR25FireDelay.valid(effective) else { return nil }
        let perRole = lateness.map { effective - $0 }
        guard perRole.allSatisfy({ A2GroupR25FireDelay.valid($0) && $0 <= effective }) else { return nil }
        return (effective, perRole)
    }
    static func shortLabel(_ ms: UInt32) -> String { "遅れ補正 \(ms) ms" }
    static func menuLabel(_ ms: UInt32) -> String { ms == 0 ? "0 ms（補正なし）" : "\(ms) ms" }
}

// MARK: - (2) FEC8 diagnostic log

// Observation only. No permit, phase, ledger, admission or readiness decision reads it.
// Each lane owns one log; it keeps the newest `capacity` entries of the physical
// connection and counts what it dropped, so a per-Take export can say exactly
// whether it is complete.
struct A2GroupFEC8DiagnosticEntry: Codable, Equatable, Sendable {
    let sequence: UInt64
    let callbackHost: Double, handledHost: Double
    let wallClockUnix: Double          // Date().timeIntervalSince1970 at handling
    let dataHex: String, byteCount: Int, truncated: Bool
    let classification: String         // ackModeA4 | ackPowerA1 | other
    let observerPresent: Bool, lanePhase: String
}
struct A2GroupFEC8DiagnosticLog: Sendable {
    static let capacity = 4096
    static let maximumBytes = 64
    private(set) var entries: [A2GroupFEC8DiagnosticEntry] = []
    private(set) var droppedOldest: UInt64 = 0
    private(set) var recorded: UInt64 = 0
    static func classify(_ data: Data) -> String {
        data == Data([0xA4]) ? "ackModeA4" : data == Data([0xA1]) ? "ackPowerA1" : "other"
    }
    static func hex(_ data: Data) -> String { data.prefix(maximumBytes).map { String(format: "%02x", $0) }.joined() }
    mutating func record(sequence: UInt64, data: Data, callbackHost: Double, handledHost: Double,
                         wallClockUnix: Double, observerPresent: Bool, lanePhase: String) {
        if recorded < UInt64.max { recorded += 1 }
        entries.append(.init(sequence: sequence, callbackHost: callbackHost, handledHost: handledHost, wallClockUnix: wallClockUnix,
            dataHex: Self.hex(data), byteCount: data.count, truncated: data.count > Self.maximumBytes,
            classification: Self.classify(data), observerPresent: observerPresent, lanePhase: lanePhase))
        if entries.count > Self.capacity {
            let excess = entries.count - Self.capacity
            entries.removeFirst(excess); droppedOldest += UInt64(excess)
        }
    }
    // Entries with sequence > cursor. `complete` is false when the ring already
    // dropped an entry the caller had not exported yet.
    func since(_ cursor: UInt64) -> (entries: [A2GroupFEC8DiagnosticEntry], complete: Bool) {
        let tail = entries.filter { $0.sequence > cursor }
        let firstKept = entries.first?.sequence
        let complete = droppedOldest == 0 || firstKept.map { $0 <= cursor + 1 } ?? true
        return (tail, complete)
    }
}

// One flash's slice for one Take, exported next to result.json / failure.json.
struct A2GroupFEC8TakeExport: Encodable, Sendable {
    let role: Int, deviceID: UUID, generation: UUID, name: String
    let cursorBefore: UInt64, cursorAfter: UInt64
    let complete: Bool, droppedOldestInLog: UInt64, recordedInLog: UInt64
    let entries: [A2GroupFEC8DiagnosticEntry]
    let counts: [String: Int]
}

// MARK: - (3) Adaptive recharge wait

// No explicit per-flash ready signal exists (R23v1: FEC8 carries only the
// solicited A4/A1 command ACKs; nothing between Takes or after a fire).
// The fallback learns a per-flash, per-power recharge interval from evidence
// that is already produced for every Take, and holds the NEXT Take only for
// that learned interval. No constant hold exists: with no evidence the hold is 0.
//
// Evidence per flash and Take:
//  P  the settings round before the Take is a command-response probe:
//     power command write-return -> A1 callback latency (and M -> A4).
//  F  the Take's planned fire host and whether that flash reported FFE1.
//  X  a probe that did not ACK inside the existing 1 s deadline.
// A probe is "slow" when its latency exceeds the flash's own baseline
// (min of its last non-slow latencies on the current connection generation) by max(absoluteMargin, relativeMargin x baseline).
// absoluteMargin = 75 ms is calibrated on all 255 recorded R13-R22v7 power probes
// (LatencyCalibration-v1: median 28.6 ms, max 72.9 ms = baseline + 53.1 ms of BLE
// connection-interval jitter), so none of them is "slow".
// Slow / missing-FFE1 / no-ACK at time D after the previous fire, with D inside
// rechargeWindow, raises that power's estimate to D + max(minimumStep, increaseFactor x D)
// (bounded by maximumHold). Outside the window it is logged only: a flash that fired
// more than rechargeWindow ago is not evidence of an unfinished recharge.
// A normal probe at D below the estimate lowers it halfway toward D; a normal probe at D >= estimate
// (the usual case after a hold, review-2 #2) decays it by decreaseFraction, so a single spurious
// input cannot pin a power's hold for the rest of the app run. The baseline resets when the
// connection generation changes (review-2 #3).
// HYPOTHESIS (device-unverified): that ACK latency or FFE1 absence correlates with
// recharge. If neither ever does, the estimate stays 0 and behaviour equals v7.
// R23v2 review-1 SF-1: evidence after a 1/128 fire is logged but never learned, so the
// default (v7-verified) level is behaviour-identical to v7 whatever the evidence says.
// The baseline is the min of the last `baselineWindow` non-slow probes.
struct A2GroupAdaptiveRechargeWait: Sendable {
    struct Configuration: Equatable, Sendable {
        var maximumHold = 5.0              // s; < owner idle lifetime (8 s)
        var idleReserve = 2.5              // s kept before the warm owner's idle deadline
        var absoluteMargin = 0.075         // s (calibrated, see above)
        var rechargeWindow = 10.0          // s after a fire in which not-ready evidence counts
        var relativeMargin = 0.5
        var baselineWindow = 8
        var minimumStep = 0.25             // s
        var increaseFactor = 0.5
        var decreaseFraction = 0.5
        var valid: Bool {
            [maximumHold, idleReserve, absoluteMargin, rechargeWindow, relativeMargin, minimumStep, increaseFactor, decreaseFraction].allSatisfy { $0.isFinite && $0 > 0 } &&
                maximumHold < 8 && rechargeWindow > maximumHold && decreaseFraction <= 1 && baselineWindow >= 1 && baselineWindow <= 64
        }
    }
    enum Verdict: String, Codable, Sendable { case baseline, normal, slow, slowWithoutPriorFire, outsideRechargeWindow, defaultPowerNotLearned, failedProbe, invalid }
    static let unlearnedPowerStops: Set<Int> = [A2GroupPowerLevel.oneOver128.stops]
    struct RoleState: Codable, Equatable, Sendable {
        var lastFireHost: Double?
        var lastFirePower: Int?
        var baseline: [Double] = []
        var baselineGeneration: UUID?
        var estimate: [Int: Double] = [:]     // power stops -> learned recharge interval (s)
        var probes = 0, slowProbes = 0, failedProbes = 0, missingReports = 0, fires = 0
    }
    struct Observation: Codable, Equatable, Sendable {
        var index: UInt64 = 0
        let deviceID: UUID, kind: String, host: Double
        let latency: Double?, sinceFire: Double?, verdict: Verdict?
        let power: Int?, estimateBefore: Double?, estimateAfter: Double?
    }
    struct Hold: Codable, Equatable, Sendable {
        let now: Double, untilHost: Double, seconds: Double
        let limitingDeviceID: UUID?, perDevice: [String: Double]
        var holds: Bool { seconds > 0 }
    }
    let configuration: Configuration
    private(set) var roles: [UUID: RoleState] = [:]
    private(set) var log: [Observation] = []
    private(set) var observationCount: UInt64 = 0
    static let logCapacity = 512
    func observations(after index: UInt64) -> [Observation] { log.filter { $0.index > index } }
    init(configuration: Configuration = .init()) {
        self.configuration = configuration.valid ? configuration : .init()
    }
    func state(_ device: UUID) -> RoleState? { roles[device] }

    private mutating func append(_ value: Observation) {
        var o = value; observationCount += 1; o.index = observationCount
        log.append(o); if log.count > Self.logCapacity { log.removeFirst(log.count - Self.logCapacity) }
    }
    private func raised(_ current: Double, at since: Double) -> Double {
        min(configuration.maximumHold, max(current, since + max(configuration.minimumStep, configuration.increaseFactor * since)))
    }
    private mutating func markNotReady(_ device: UUID, at host: Double, kind: String, verdict: Verdict, latency: Double?) {
        var s = roles[device] ?? RoleState()
        guard let fire = s.lastFireHost, let power = s.lastFirePower, host.isFinite, host >= fire else {
            roles[device] = s
            append(.init(deviceID: device, kind: kind, host: host, latency: latency, sinceFire: nil,
                         verdict: verdict == .slow ? .slowWithoutPriorFire : verdict, power: nil, estimateBefore: nil, estimateAfter: nil))
            return
        }
        let since = host - fire, before = s.estimate[power] ?? 0
        guard !Self.unlearnedPowerStops.contains(power) else {
            roles[device] = s
            append(.init(deviceID: device, kind: kind, host: host, latency: latency, sinceFire: since, verdict: .defaultPowerNotLearned,
                         power: power, estimateBefore: before, estimateAfter: before))
            return
        }
        guard since <= configuration.rechargeWindow else {
            roles[device] = s
            append(.init(deviceID: device, kind: kind, host: host, latency: latency, sinceFire: since, verdict: .outsideRechargeWindow,
                         power: power, estimateBefore: before, estimateAfter: before))
            return
        }
        let after = raised(before, at: since)
        s.estimate[power] = after; roles[device] = s
        append(.init(deviceID: device, kind: kind, host: host, latency: latency, sinceFire: since, verdict: verdict,
                     power: power, estimateBefore: before, estimateAfter: after))
    }

    // P: one probe per flash per Take, observed before that Take's fire is recorded.
    @discardableResult mutating func observeProbe(device: UUID, generation: UUID? = nil, writeReturnedHost: Double, ackCallbackHost: Double) -> Verdict {
        let latency = ackCallbackHost - writeReturnedHost
        guard writeReturnedHost.isFinite, ackCallbackHost.isFinite, latency >= 0, latency < 1 else {
            append(.init(deviceID: device, kind: "probe", host: ackCallbackHost, latency: latency.isFinite ? latency : nil,
                         sinceFire: nil, verdict: .invalid, power: nil, estimateBefore: nil, estimateAfter: nil))
            return .invalid
        }
        var s = roles[device] ?? RoleState()
        if let generation, s.baselineGeneration != generation { s.baseline = []; s.baselineGeneration = generation }
        s.probes += 1
        let base = s.baseline.min()
        let slow = base.map { latency > $0 + max(configuration.absoluteMargin, configuration.relativeMargin * $0) } ?? false
        func addBaseline() {
            s.baseline.append(latency)
            if s.baseline.count > configuration.baselineWindow { s.baseline.removeFirst(s.baseline.count - configuration.baselineWindow) }
        }
        if slow {
            s.slowProbes += 1; roles[device] = s
            markNotReady(device, at: ackCallbackHost, kind: "probe", verdict: .slow, latency: latency)
            return log.last?.verdict ?? .slow
        }
        guard let fire = s.lastFireHost, let power = s.lastFirePower, ackCallbackHost >= fire else {
            addBaseline(); roles[device] = s
            append(.init(deviceID: device, kind: "probe", host: ackCallbackHost, latency: latency, sinceFire: nil,
                         verdict: .baseline, power: nil, estimateBefore: nil, estimateAfter: nil))
            return .baseline
        }
        let since = ackCallbackHost - fire, before = s.estimate[power] ?? 0
        var after = before
        if since < before { after = max(0, before - configuration.decreaseFraction * (before - since)) }
        else if before > 0 { after = before * (1 - configuration.decreaseFraction); if after < 0.05 { after = 0 } }
        s.estimate[power] = after; addBaseline(); roles[device] = s
        append(.init(deviceID: device, kind: "probe", host: ackCallbackHost, latency: latency, sinceFire: since,
                     verdict: .normal, power: power, estimateBefore: before, estimateAfter: after))
        return .normal
    }
    // X: the flash did not ACK inside the existing settings deadline.
    mutating func observeProbeFailure(device: UUID, host: Double) {
        var s = roles[device] ?? RoleState(); s.failedProbes += 1; roles[device] = s
        markNotReady(device, at: host, kind: "probeFailure", verdict: .failedProbe, latency: nil)
    }
    // F: a Take write returned for this flash. `reported` = its FFE1 take report arrived.
    mutating func observeFire(device: UUID, power: A2GroupPowerLevel, fireHost: Double, reported: Bool) {
        guard fireHost.isFinite, fireHost >= 0 else { return }
        if !reported {
            var s = roles[device] ?? RoleState(); s.missingReports += 1; roles[device] = s
            markNotReady(device, at: fireHost, kind: "missingTakeReport", verdict: .slow, latency: nil)
        }
        var s = roles[device] ?? RoleState()
        if let last = s.lastFireHost, fireHost < last { return } // never move backwards
        s.lastFireHost = fireHost; s.lastFirePower = power.stops; s.fires += 1; roles[device] = s
        append(.init(deviceID: device, kind: "fire", host: fireHost, latency: nil, sinceFire: nil, verdict: nil,
                     power: power.stops, estimateBefore: s.estimate[power.stops], estimateAfter: s.estimate[power.stops]))
    }
    // The hold before the next Take. Recharge depends on the power of the
    // previous fire of each flash, not on the next Take's power.
    func hold(devices: [UUID], now: Double) -> Hold {
        var until = now, limiting: UUID?, per: [String: Double] = [:]
        for d in devices {
            guard let s = roles[d], let fire = s.lastFireHost, let power = s.lastFirePower, !Self.unlearnedPowerStops.contains(power),
                  let e = s.estimate[power], e > 0, fire.isFinite else { continue }
            let u = fire + min(e, configuration.maximumHold)
            per[d.uuidString] = max(0, u - now)
            if u > until { until = u; limiting = d }
        }
        let seconds = now.isFinite ? min(configuration.maximumHold, max(0, until - now)) : 0
        return .init(now: now, untilHost: now + seconds, seconds: seconds, limitingDeviceID: limiting, perDevice: per)
    }
    enum HoldDecision: Equatable, Sendable {
        case proceed
        case wait(untilHost: Double)
        case refuse(reason: String)
    }
    // The hold must end with `idleReserve` left before the warm owner's idle deadline,
    // otherwise the Take is refused before any camera/radio work (no fire, no count).
    func decide(mode: A2GroupRechargeWaitMode, devices: [UUID], now: Double, idleDeadlineHost: Double?) -> (HoldDecision, Hold) {
        let h = hold(devices: devices, now: now)
        guard mode == .adaptive, h.holds else { return (.proceed, h) }
        if let idle = idleDeadlineHost, idle.isFinite, h.untilHost > idle - configuration.idleReserve {
            return (.refuse(reason: "rechargeHoldBeyondIdleDeadline"), h)
        }
        return (.wait(untilHost: h.untilHost), h)
    }
}
