import Foundation
// R23v2 host tests. Compiled with the verbatim v2 files/slices and the renamed verbatim v7 reference slice.
// usage: r23-tests power-code-evidence.json OUT.json latency-calibration-r1.json
var checks: [[String: Any]] = []; var ok = true
func chk(_ n: String, _ c: Bool, _ d: Any? = nil) { ok = ok && c; checks.append(["check": n, "passed": c, "detail": d ?? NSNull()]) }
func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
func bytes(_ h: String) -> [UInt8] { stride(from: 0, to: h.count, by: 2).map { i in
    let a = h.index(h.startIndex, offsetBy: i); return UInt8(h[a..<h.index(a, offsetBy: 2)], radix: 16)! } }
var seed: UInt64 = 0x23a2
func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }

// MARK: (1) power codes
let evidence = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [String: Any]
chk("P1 1/128 frame == v7 constant A0 01 46 A9 (byte-identical)",
    A2GroupPowerLevel.oneOver128.command == Data([0xA0, 0x01, 0x46, 0xA9]) && A2GroupPowerLevel.oneOver128.command == V7LowPowerPreparation.powerCommand)
chk("P2 default level is 1/128 and its evidence name is the v7 literal M1/128",
    A2GroupPowerLevel.default == .oneOver128 && A2GroupPowerLevel.default.evidenceName == "M1/128")
var multi = 0, fit = 0, bad: [String] = []
for key in ["FEC7DistinctPayloads", "FEC8DistinctPayloads"] {
    for h in (evidence[key] as! [String: Any]).keys where h.count >= 4 {
        let b = bytes(h); multi += 1
        if A2GroupPowerLevel.crc8Maxim(b.dropLast()) == b.last! { fit += 1 } else { bad.append(h) }
    }
}
chk("P3 CRC-8/MAXIM reproduces every multi-byte frame observed in the 118 traces", multi >= 30 && fit == multi, ["frames": multi, "fit": fit, "bad": bad])
chk("P4 observed official-app frame 1/64+0.7 = A0 01 35 B3 reproduced", A2GroupPowerLevel.frame([0xA0, 0x01, 0x35]) == Data([0xA0, 0x01, 0x35, 0xB3]))
chk("P5 mode M frame A0 04 01 93 reproduced by the same CRC", A2GroupPowerLevel.frame([0xA0, 0x04, 0x01]) == V7LowPowerPreparation.manualCommand)
let table = evidence["powerTable"] as! [[String: Any]]
var tableMatch = true, tableRows = 0
for p in A2GroupPowerLevel.allCases {
    guard let row = table.first(where: { ($0["value"] as? Int) == p.stops * 10 }) else { tableMatch = false; continue }
    tableRows += 1
    if (row["payloadHex"] as! String).lowercased() != hex(p.command) { tableMatch = false }
}
chk("P6 every offered level equals the evidence report's payload table", tableMatch && tableRows == 8, tableRows)
chk("P7 wire value = stops x 10, 8 distinct frames, all 4 bytes, all A0 01 prefix",
    A2GroupPowerLevel.allCases.allSatisfy { $0.wireValue == UInt8($0.stops * 10) && $0.command.count == 4 && $0.command.prefix(2) == Data([0xA0, 0x01]) } &&
        Set(A2GroupPowerLevel.allCases.map(\.command)).count == 8)
chk("P8 only 1/128 is OBSERVED; all others DERIVED", A2GroupPowerLevel.allCases.filter { $0.confidence == .observedOfficialApp } == [.oneOver128])
chk("P9 no 1/256 or out-of-range level can be produced", A2GroupPowerLevel.from(stops: 8) == nil && A2GroupPowerLevel.from(stops: -1) == nil && A2GroupPowerLevel.allCases.count == 8)

// MARK: settings store
let suite = "coscam.r23.hosttest.\(UUID().uuidString)"
let d = UserDefaults(suiteName: suite)!
var loaded = A2GroupR23Selections.load(d)
chk("S1 empty store -> 1/128 + adaptive, valid", loaded.0 == .init(power: .oneOver128, waitMode: .adaptive) && loaded.storedValueValid)
A2GroupR23Selections.store(power: .oneOver8, d); A2GroupR23Selections.store(waitMode: .recordOnly, d)
loaded = A2GroupR23Selections.load(d)
chk("S2 stored 1/8 + recordOnly round-trips", loaded.0 == .init(power: .oneOver8, waitMode: .recordOnly) && loaded.storedValueValid)
d.set(8, forKey: A2GroupR23Selections.powerKey); loaded = A2GroupR23Selections.load(d)
chk("S3 out-of-range stored power is reported invalid (not silently used)", !loaded.storedValueValid)
d.set("x", forKey: A2GroupR23Selections.powerKey); d.set("bogus", forKey: A2GroupR23Selections.waitModeKey); loaded = A2GroupR23Selections.load(d)
chk("S4 malformed stored values are reported invalid", !loaded.storedValueValid)
d.removePersistentDomain(forName: suite)

// MARK: (2) FEC8 diagnostic log
var log = A2GroupFEC8DiagnosticLog()
for i in 1...10 { log.record(sequence: UInt64(i), data: i % 2 == 0 ? Data([0xA4]) : Data([0xA1]), callbackHost: Double(i), handledHost: Double(i) + 0.001,
                             wallClockUnix: 1_800_000_000 + Double(i), observerPresent: true, lanePhase: "ready") }
log.record(sequence: 11, data: Data([0xB0, 0x07, 0x02]), callbackHost: 11, handledHost: 11.001, wallClockUnix: 1_800_000_011, observerPresent: false, lanePhase: "ready")
log.record(sequence: 12, data: Data(repeating: 0xEE, count: 100), callbackHost: 12, handledHost: 12, wallClockUnix: 1_800_000_012, observerPresent: false, lanePhase: "ready")
let s0 = log.since(0), s5 = log.since(5), s12 = log.since(12)
chk("L1 records every notification with host + wall-clock timestamps", s0.entries.count == 12 && s0.complete && s0.entries.allSatisfy { $0.wallClockUnix > 1_700_000_000 && $0.handledHost >= $0.callbackHost })
chk("L2 classification A4/A1/other", s0.entries[0].classification == "ackPowerA1" && s0.entries[1].classification == "ackModeA4" && s0.entries[10].classification == "other" && s0.entries[10].dataHex == "b00702")
chk("L3 payload >64 bytes truncated to 64 and flagged", s0.entries[11].byteCount == 100 && s0.entries[11].truncated && s0.entries[11].dataHex.count == 128)
chk("L4 since(cursor) returns exactly the later entries", s5.entries.map(\.sequence) == Array(6...12).map(UInt64.init) && s5.complete && s12.entries.isEmpty && s12.complete)
var big = A2GroupFEC8DiagnosticLog()
for i in 1...(A2GroupFEC8DiagnosticLog.capacity + 10) { big.record(sequence: UInt64(i), data: Data([0xA1]), callbackHost: Double(i), handledHost: Double(i), wallClockUnix: Double(i), observerPresent: true, lanePhase: "x") }
chk("L5 ring keeps newest capacity entries and counts drops", big.entries.count == A2GroupFEC8DiagnosticLog.capacity && big.droppedOldest == 10 && big.recorded == UInt64(A2GroupFEC8DiagnosticLog.capacity + 10))
chk("L6 export is marked incomplete when unexported entries were dropped; complete otherwise", !big.since(0).complete && !big.since(9).complete && big.since(10).complete && big.since(4000).complete)

// MARK: (3) adaptive recharge wait
let devs = [UUID(), UUID(), UUID()]; let dd0 = UUID()
var w = A2GroupAdaptiveRechargeWait()
chk("W1 no history -> hold 0 -> proceed (v7 behaviour)", w.decide(mode: .adaptive, devices: devs, now: 100, idleDeadlineHost: 105).0 == .proceed && w.hold(devices: devs, now: 100).seconds == 0)
// Property: with probes that never deviate from baseline (latency jitter < margin) and FFE1 always reported, the hold stays 0 forever.
var quiet = A2GroupAdaptiveRechargeWait(); var t = 10.0, everHeld = false
for _ in 0..<300 {
    for d in devs { quiet.observeProbe(device: d, writeReturnedHost: t, ackCallbackHost: t + 0.030 + rnd() * 0.010) }
    for d in devs { quiet.observeFire(device: d, power: [.full, .oneOver8, .oneOver128][Int(rnd() * 3)], fireHost: t + 0.2, reported: true) }
    t += 1.0 + rnd() * 5
    if quiet.hold(devices: devs, now: t).seconds > 0 { everHeld = true }
}
chk("W2 property: normal probes + reported fires never produce a hold (300 Takes, 3 flashes)", !everHeld)
// Slow probe after a fire raises that power's estimate.
var a = A2GroupAdaptiveRechargeWait()
for d in devs { a.observeProbe(device: d, writeReturnedHost: 0, ackCallbackHost: 0.030) }       // rested baseline 30 ms
for d in devs { a.observeFire(device: d, power: .full, fireHost: 1.0, reported: true) }
let jitter = a.observeProbe(device: devs[2], writeReturnedHost: 1.5, ackCallbackHost: 1.5 + 0.030 + 0.074)   // +74 ms: below the 75 ms margin
chk("W3a BLE-jitter probe (+74 ms, below calibrated 75 ms margin) is normal", jitter == .normal && a.state(devs[2])!.estimate[0] == 0)
let v = a.observeProbe(device: devs[2], writeReturnedHost: 2.0, ackCallbackHost: 2.130)          // 130 ms at 1.13 s after fire
let e1 = a.state(devs[2])!.estimate[0]!
chk("W3 slow probe (130 ms vs 30 ms baseline) at D=1.13 s -> estimate = D + max(0.25, 0.5 D)", v == .slow && abs(e1 - (1.13 + 0.565)) < 1e-9, e1)
chk("W4 other flashes unaffected", a.state(devs[0])!.estimate[0] == nil && a.state(devs[1])!.estimate[0] == nil)
a.observeFire(device: devs[2], power: .full, fireHost: 3.0, reported: true)
let h1 = a.hold(devices: devs, now: 3.5)
chk("W5 next hold = lastFire + estimate - now, limited by the slow flash", abs(h1.seconds - (3.0 + e1 - 3.5)) < 1e-9 && h1.limitingDeviceID == devs[2], h1.seconds)
let dec = a.decide(mode: .adaptive, devices: devs, now: 3.5, idleDeadlineHost: 20)
chk("W6 adaptive mode waits until that host", dec.0 == .wait(untilHost: 3.0 + e1))
chk("W7 recordOnly never waits (same estimate)", a.decide(mode: .recordOnly, devices: devs, now: 3.5, idleDeadlineHost: 20).0 == .proceed && a.decide(mode: .recordOnly, devices: devs, now: 3.5, idleDeadlineHost: 20).1.seconds > 0)
chk("W8 hold ending inside idleReserve before the idle deadline is refused (no radio work)",
    a.decide(mode: .adaptive, devices: devs, now: 3.5, idleDeadlineHost: 3.0 + e1 + 2.4).0 == .refuse(reason: "rechargeHoldBeyondIdleDeadline") &&
    a.decide(mode: .adaptive, devices: devs, now: 3.5, idleDeadlineHost: 3.0 + e1 + 2.6).0 == .wait(untilHost: 3.0 + e1))
// Normal probe at D below the estimate lowers it halfway.
_ = a.observeProbe(device: devs[2], writeReturnedHost: 3.6, ackCallbackHost: 3.631)                // 0.631 s after fire, normal
let e2 = a.state(devs[2])!.estimate[0]!
chk("W9 normal probe at D < estimate lowers it halfway toward D", abs(e2 - (e1 - 0.5 * (e1 - 0.631))) < 1e-9, e2)
var win = A2GroupAdaptiveRechargeWait()
_ = win.observeProbe(device: dd0, writeReturnedHost: 0, ackCallbackHost: 0.025)
win.observeFire(device: dd0, power: .oneOver2, fireHost: 1, reported: true)
let far = win.observeProbe(device: dd0, writeReturnedHost: 56, ackCallbackHost: 56.2)            // slow but 55 s after the fire
win.observeFire(device: dd0, power: .oneOver2, fireHost: 70, reported: false)                     // missing FFE1 69 s after the fire
win.observeProbeFailure(device: dd0, host: 90)
chk("W21 not-ready evidence outside the 10 s recharge window is logged only (no estimate, no hold)",
    far == .outsideRechargeWindow && (win.state(dd0)!.estimate[1] ?? 0) == 0 && win.hold(devices: [dd0], now: 70.5).seconds == 0 &&
    win.observations(after: 0).filter { $0.verdict == .outsideRechargeWindow }.count == 3)
// Power-specific: a fire at 1/128 uses the 1/128 estimate (none) -> no hold.
a.observeFire(device: devs[2], power: .oneOver128, fireHost: 4.0, reported: true)
chk("W10 estimate is per power of the previous fire (1/128 fire -> no hold)", a.hold(devices: devs, now: 4.1).seconds == 0)
// Bounded: repeated slow probes never exceed maximumHold.
var b2 = A2GroupAdaptiveRechargeWait(); let dd = devs[0]
b2.observeProbe(device: dd, writeReturnedHost: 0, ackCallbackHost: 0.02)
var tt = 1.0
for _ in 0..<50 { b2.observeFire(device: dd, power: .full, fireHost: tt, reported: true); b2.observeProbe(device: dd, writeReturnedHost: tt + 4.5, ackCallbackHost: tt + 4.9); tt += 6 }
chk("W11 estimate bounded by maximumHold (5 s) and hold <= 5 s", b2.state(dd)!.estimate[0]! <= 5.0 && b2.hold(devices: [dd], now: tt - 6).seconds <= 5.0, b2.state(dd)!.estimate[0]!)
// Missing FFE1 and probe failure.
var c = A2GroupAdaptiveRechargeWait()
c.observeFire(device: dd, power: .oneOver2, fireHost: 10, reported: false)
chk("W12 missing FFE1 on the first fire (no prior fire) does not create a hold", c.hold(devices: [dd], now: 10.1).seconds == 0)
c.observeFire(device: dd, power: .oneOver2, fireHost: 11.5, reported: false)
let e3 = c.state(dd)!.estimate[1]!
chk("W13 missing FFE1 1.5 s after the previous fire raises that power's estimate", abs(e3 - (1.5 + 0.75)) < 1e-9 && c.hold(devices: [dd], now: 11.6).seconds > 0, e3)
c.observeProbeFailure(device: dd, host: 12.0)
chk("W14 probe without ACK in 1 s after a fire raises the estimate", c.state(dd)!.estimate[1]! >= e3 && c.state(dd)!.failedProbes == 1)
// Invalid inputs.
var x = A2GroupAdaptiveRechargeWait()
chk("W15 NaN/negative/>=1 s latencies are invalid and change nothing",
    x.observeProbe(device: dd, writeReturnedHost: .nan, ackCallbackHost: 1) == .invalid &&
    x.observeProbe(device: dd, writeReturnedHost: 2, ackCallbackHost: 1) == .invalid &&
    x.observeProbe(device: dd, writeReturnedHost: 0, ackCallbackHost: 1.5) == .invalid && x.state(dd) == nil)
x.observeFire(device: dd, power: .full, fireHost: 5, reported: true); x.observeFire(device: dd, power: .full, fireHost: 4, reported: true)
chk("W16 fire host never moves backwards", x.state(dd)!.lastFireHost == 5 && x.state(dd)!.fires == 1)
chk("W17 NaN now -> no hold", a.hold(devices: devs, now: .nan).seconds == 0)
chk("W18 invalid configuration falls back to defaults", A2GroupAdaptiveRechargeWait(configuration: .init(maximumHold: 9)).configuration == .init() &&
    A2GroupAdaptiveRechargeWait(configuration: .init(rechargeWindow: 4)).configuration == .init() && A2GroupAdaptiveRechargeWait().configuration.absoluteMargin == 0.075)
chk("W19 slow probe without prior fire is logged, no estimate, not added to baseline",
    { var y = A2GroupAdaptiveRechargeWait(); _ = y.observeProbe(device: dd, writeReturnedHost: 0, ackCallbackHost: 0.02)
      let r = y.observeProbe(device: dd, writeReturnedHost: 1, ackCallbackHost: 1.2)
      return r == .slowWithoutPriorFire && y.state(dd)!.estimate.isEmpty && y.state(dd)!.baseline == [0.02] }())
chk("W20 observation log indices increase and observations(after:) is exact",
    { let all = a.observations(after: 0); return all.map(\.index) == Array(1...UInt64(all.count)) && a.observations(after: a.observationCount).isEmpty }())

var lp = A2GroupAdaptiveRechargeWait()
_ = lp.observeProbe(device: dd0, writeReturnedHost: 0, ackCallbackHost: 0.02)
lp.observeFire(device: dd0, power: .oneOver128, fireHost: 1, reported: true)
let lpv = lp.observeProbe(device: dd0, writeReturnedHost: 2, ackCallbackHost: 2.4)                // very slow, 1.4 s after a 1/128 fire
lp.observeFire(device: dd0, power: .oneOver128, fireHost: 3, reported: false)
lp.observeProbeFailure(device: dd0, host: 3.5)
chk("W23 (review-1 SF-1) evidence after a 1/128 fire is logged but never learned: no estimate, no hold",
    lpv == .defaultPowerNotLearned && lp.state(dd0)!.estimate.isEmpty && lp.hold(devices: [dd0], now: 3.6).seconds == 0 &&
    lp.observations(after: 0).filter { $0.verdict == .defaultPowerNotLearned }.count == 3)
// review-2 #2: decay after a hold (normal probe at D >= estimate), never stuck at the cap.
var dk = A2GroupAdaptiveRechargeWait(); let k0 = UUID()
_ = dk.observeProbe(device: k0, writeReturnedHost: 0, ackCallbackHost: 0.02)
dk.observeFire(device: k0, power: .full, fireHost: 1, reported: true)
_ = dk.observeProbe(device: k0, writeReturnedHost: 2, ackCallbackHost: 2.2)                       // slow at D=1.2 -> 1.8 s
let ek0 = dk.state(k0)!.estimate[0]!
var tk = 3.0, decays: [Double] = []
for _ in 0..<12 { dk.observeFire(device: k0, power: .full, fireHost: tk, reported: true)
    _ = dk.observeProbe(device: k0, writeReturnedHost: tk + ek0 + 0.5, ackCallbackHost: tk + ek0 + 0.52); decays.append(dk.state(k0)!.estimate[0]!); tk += 10 }
chk("W24 clean probes after holds decay the estimate geometrically to 0 (no ratchet)",
    abs(ek0 - 1.8) < 1e-9 && abs(decays[0] - 0.9) < 1e-9 && decays.last! == 0 && zip(decays, decays.dropFirst()).allSatisfy { $1 <= $0 }, decays)
// review-2 #3: baseline resets per connection generation.
var gb = A2GroupAdaptiveRechargeWait(); let g1 = UUID(), g2 = UUID()
_ = gb.observeProbe(device: k0, generation: g1, writeReturnedHost: 0, ackCallbackHost: 0.020)
gb.observeFire(device: k0, power: .full, fireHost: 1, reported: true)
let afterReconnect = gb.observeProbe(device: k0, generation: g2, writeReturnedHost: 2, ackCallbackHost: 2.130)   // +110 ms on a new connection
let sameGenSlow = gb.observeProbe(device: k0, generation: g2, writeReturnedHost: 3, ackCallbackHost: 3.300)      // +170 ms vs new baseline 130
chk("W25 a new generation re-baselines (a slower connection is not 'slow'); slowness is judged within a generation",
    afterReconnect == .normal && gb.state(k0)!.baselineGeneration == g2 && sameGenSlow == .slow)
// Real-data replay: every recorded R13-R22v7 N Take (LatencyCalibration-v1), in host order per Take.
let cal = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3]))) as! [String: Any]
let calRows = cal["rows"] as! [[String: Any]], calTakes = cal["takes"] as! [[String: Any]]
var byRun: [String: [[String: Any]]] = [:]
for r in calRows { byRun[r["runID"] as! String, default: []].append(r) }
let ffe1 = Dictionary(uniqueKeysWithValues: calTakes.map { ($0["runID"] as! String, Set($0["ffe1Roles"] as! [Int])) })
let orderedRuns = byRun.keys.sorted { (byRun[$0]!.map { $0["returnedHost"] as! Double }.min()!) < (byRun[$1]!.map { $0["returnedHost"] as! Double }.min()!) }
var real = A2GroupAdaptiveRechargeWait(), realHolds = 0, realTakes = 0, realSlow = 0
for run in orderedRuns {
    let rs = byRun[run]!.sorted { ($0["role"] as! Int) < ($1["role"] as! Int) }
    let ids = rs.map { UUID(uuidString: $0["deviceID"] as! String)! }
    let start = rs.map { $0["returnedHost"] as! Double }.min()! - 0.5
    realTakes += 1
    if real.decide(mode: .adaptive, devices: ids, now: start, idleDeadlineHost: nil).0 != .proceed { realHolds += 1 }
    for r in rs { if real.observeProbe(device: UUID(uuidString: r["deviceID"] as! String)!, writeReturnedHost: r["returnedHost"] as! Double, ackCallbackHost: r["a1Host"] as! Double) == .slow { realSlow += 1 } }
    for r in rs { if let f = r["fireHost"] as? Double {
        real.observeFire(device: UUID(uuidString: r["deviceID"] as! String)!, power: .oneOver128, fireHost: f, reported: ffe1[run]?.contains(r["role"] as! Int) ?? false) } }
}
chk("W22 replay of all recorded v7-era N Takes (255 probes, 3 flashes): zero slow verdicts and zero holds (v7 behaviour preserved)",
    calRows.count == 255 && realTakes == 85 && realHolds == 0 && realSlow == 0, ["takes": realTakes, "probes": calRows.count, "holds": realHolds, "slow": realSlow])

// MARK: v7-differential settings preparation
MainActor.assumeIsolated {
    // Random event sequences; default power must behave exactly as v7 (payloads, accept/reject, ready, phase).
    var same = true, runs = 0, reachedReady = 0, accepted = 0, claims = 0
    for _ in 0..<400 {
        let g = UUID(), dev = UUID(), ep = UUID(), run = UUID(), h0 = 100 + rnd()
        guard let n = A2GroupSettingsPreparation(role: 0, deviceID: dev, generation: g, clockEpoch: ep, runID: run, candidate: "c", at: h0, power: .oneOver128),
              let o = V7GroupSettingsPreparation(role: 0, deviceID: dev, generation: g, clockEpoch: ep, runID: run, candidate: "c", at: h0) else { same = false; break }
        runs += 1; var h = h0
        let script = [1, 2, 3, 1, 2, 3, 4]
        for step in 0..<14 {
            h += rnd() * 0.12
            let k = rnd() < 0.75 ? script[step % script.count] : Int(rnd() * 6)
            let ph = n.snapshot(at: h).phase
            let wantPower = ph == "needsPower" || ph == "awaitingPower" || ph == "prepared"
            switch k {
            case 0: if n.nextCommand(at: h) != (o.nextCommand(at: h).map { A2GroupSettingsPreparation.Command(rawValue: $0.rawValue)! }) { same = false }
            case 1: let c1: A2GroupSettingsPreparation.Command = rnd() < 0.8 ? (wantPower ? .powerOne128 : .manualMode) : (rnd() < 0.5 ? .manualMode : .powerOne128)
                    let cn = n.claim(c1, at: h); if cn != nil { claims += 1 }
                    if cn != o.claim(V7GroupSettingsPreparation.Command(rawValue: c1.rawValue)!, at: h) { same = false }
            case 2: let c1: A2GroupSettingsPreparation.Command = rnd() < 0.8 ? (wantPower ? .powerOne128 : .manualMode) : (rnd() < 0.5 ? .manualMode : .powerOne128)
                    if n.returned(c1, at: h) != o.returned(V7GroupSettingsPreparation.Command(rawValue: c1.rawValue)!, at: h) { same = false }
            case 3: let data = rnd() < 0.8 ? (wantPower ? Data([0xA1]) : Data([0xA4])) : [Data([0xA4]), Data([0xA1]), Data([0xA3]), Data()][Int(rnd() * 4)]
                    let ch = rnd() < 0.9 ? "FEC8" : "FFE1"
                    let rn = n.receive(data, characteristicUUID: ch, deviceID: dev, generation: g, clockEpoch: ep, callbackHost: h, handledHost: h + 0.001)
                    if rn { accepted += 1 }
                    if rn != o.receive(data, characteristicUUID: ch, deviceID: dev, generation: g, clockEpoch: ep, callbackHost: h, handledHost: h + 0.001) { same = false }
            case 4: let rr = n.ready(at: h); if rr { reachedReady += 1 }; if rr != o.ready(at: h) { same = false }
            default: if rnd() < 0.05 { n.markUncertain(); o.markUncertain() }
            }
            let sn = n.snapshot(at: h), so = o.snapshot(at: h)
            if sn.phase != so.phase || sn.ready != so.ready || sn.failure?.rawValue != so.failure?.rawValue || sn.uncertain != so.uncertain ||
               sn.manualMode.claimedHost != so.manualMode.claimedHost || sn.powerOne128.acknowledgedCallbackHost != so.powerOne128.acknowledgedCallbackHost { same = false }
        }
    }
    chk("D1 default-power group preparation is behaviour-identical to v7 over 400 random event sequences (coverage: claims, accepted ACKs, ready reached)",
        same && runs == 400 && claims > 100 && accepted > 20 && reachedReady > 0, ["runs": runs, "claims": claims, "acceptedACKs": accepted, "readyObservations": reachedReady])
    // Happy path per level: exact payloads, A4 then A1, ready; ACK rule and 1 s deadline unchanged.
    var levelsOK = true, detail: [String] = []
    for p in A2GroupPowerLevel.allCases {
        let g = UUID(), dev = UUID(), ep = UUID()
        let s = A2GroupSettingsPreparation(role: 1, deviceID: dev, generation: g, clockEpoch: ep, runID: UUID(), candidate: "c", at: 10, power: p)!
        let m = s.claim(.manualMode, at: 10.01); s.returned(.manualMode, at: 10.02)
        let wrongFirst = s.receive(Data([0xA1]), characteristicUUID: "FEC8", deviceID: dev, generation: g, clockEpoch: ep, callbackHost: 10.03, handledHost: 10.03)
        let a4 = s.receive(Data([0xA4]), characteristicUUID: "FEC8", deviceID: dev, generation: g, clockEpoch: ep, callbackHost: 10.05, handledHost: 10.05)
        let pw = s.claim(.powerOne128, at: 10.06); s.returned(.powerOne128, at: 10.07)
        let a1 = s.receive(Data([0xA1]), characteristicUUID: "FEC8", deviceID: dev, generation: g, clockEpoch: ep, callbackHost: 10.10, handledHost: 10.10)
        let ev = s.snapshot(at: 10.2)
        let good = m == V7LowPowerPreparation.manualCommand && pw == p.command && !wrongFirst && a4 && a1 && s.ready(at: 10.2) && !s.ready(at: 11.0) &&
            ev.requestedPower == p.evidenceName && ev.requestedPowerStops == p.stops && ev.powerPayloadHex == hex(p.command) && s.deadlineHost == 11
        if !good { levelsOK = false; detail.append(p.label) }
    }
    chk("D2 every level: M frame unchanged, its own power frame, A4->A1 order, ready, 1 s deadline, evidence names the level", levelsOK, detail)
    // A late A1 (>= deadline) is refused for a derived level exactly like v7.
    let g = UUID(), dev = UUID(), ep = UUID()
    let s = A2GroupSettingsPreparation(role: 0, deviceID: dev, generation: g, clockEpoch: ep, runID: UUID(), candidate: "c", at: 0, power: .oneOver4)!
    _ = s.claim(.manualMode, at: 0.1); s.returned(.manualMode, at: 0.1)
    _ = s.receive(Data([0xA4]), characteristicUUID: "FEC8", deviceID: dev, generation: g, clockEpoch: ep, callbackHost: 0.2, handledHost: 0.2)
    _ = s.claim(.powerOne128, at: 0.3); s.returned(.powerOne128, at: 0.3)
    chk("D3 derived level: no A1 before the 1 s deadline -> never ready (Take refused before any Take write)",
        !s.receive(Data([0xA1]), characteristicUUID: "FEC8", deviceID: dev, generation: g, clockEpoch: ep, callbackHost: 1.0, handledHost: 1.0) && !s.ready(at: 1.0) && s.snapshot(at: 1.0).failure == .expired)
    chk("D4 a second power claim is never issued (no retry)", s.claim(.powerOne128, at: 0.4) == nil)
    // review-1 SF-6: stageEvidence never latches expiry, snapshot(at: >= deadline) does (v7 semantics).
    let g5 = UUID(), d5 = UUID(), e5 = UUID()
    let p5 = A2GroupSettingsPreparation(role: 0, deviceID: d5, generation: g5, clockEpoch: e5, runID: UUID(), candidate: "c", at: 10, power: .oneOver2)!
    _ = p5.claim(.manualMode, at: 10.01); p5.returned(.manualMode, at: 10.02)
    _ = p5.receive(Data([0xA4]), characteristicUUID: "FEC8", deviceID: d5, generation: g5, clockEpoch: e5, callbackHost: 10.05, handledHost: 10.05)
    _ = p5.claim(.powerOne128, at: 10.06); p5.returned(.powerOne128, at: 10.07)
    _ = p5.receive(Data([0xA1]), characteristicUUID: "FEC8", deviceID: d5, generation: g5, clockEpoch: e5, callbackHost: 10.10, handledHost: 10.10)
    let st = p5.stageEvidence
    let stillReady = p5.ready(at: 10.2)
    _ = p5.snapshot(at: 11.5)
    chk("D5 stageEvidence reports the probe without latching; snapshot(at: >= deadline) latches expiry exactly as in v7",
        st.power.returnedHost == 10.07 && st.power.acknowledgedCallbackHost == 10.10 && st.manualMode.acknowledgedCallbackHost == 10.05 &&
        stillReady && !p5.ready(at: 10.2) && p5.failure == .expired)
}
// Capture command evidence text identical to v7 for the v7 values.
chk("C1 capture-command description identical to v7 String(describing:) for manualMode, 1/128 and take(tag)",
    String(describing: A2GroupCaptureCommand.manualMode) == String(describing: V7CaptureCommand.manualMode) &&
    String(describing: A2GroupCaptureCommand.powerOne128) == String(describing: V7CaptureCommand.powerOne128) &&
    String(describing: A2GroupCaptureCommand.take(4242)) == String(describing: V7CaptureCommand.take(4242)),
    [String(describing: A2GroupCaptureCommand.powerOne128), String(describing: V7CaptureCommand.powerOne128)])
chk("C2 capture-command payload/endpoint identical to v7 for v7 values; other levels carry their frame on FEC7",
    A2GroupCaptureCommand.powerOne128.payload == V7CaptureCommand.powerOne128.payload && A2GroupCaptureCommand.manualMode.payload == V7CaptureCommand.manualMode.payload &&
    A2GroupCaptureCommand.take(7).payload == V7CaptureCommand.take(7).payload && A2GroupCaptureCommand.power(.oneOver8).payload == A2GroupPowerLevel.oneOver8.command &&
    A2GroupCaptureCommand.power(.oneOver8).endpoint == "FEC7" && A2GroupCaptureCommand.power(.oneOver8).isSettings && A2GroupCaptureCommand.power(.oneOver8) != .powerOne128)

let out: [String: Any] = ["schema": "r23v2-host-test-v1", "passed": ok, "checks": checks]
try! JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
print(ok ? "R23 TESTS PASSED \(checks.count) / \(checks.count)" : "R23 TESTS FAILED \(checks.filter { !($0["passed"] as! Bool) }.map { $0["check"] as! String })"); exit(ok ? 0 : 1)
