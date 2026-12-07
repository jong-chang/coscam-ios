// R24v2 host clock driver. Compiled once against the R23 slice (base) and once against the R24 slice
// (candidate) of A2ClockProjection.swift. Output: JSON {replay:[...], synthetic:[...], property:{...}}.
// usage: clock-driver windows.json out.json
import Foundation

struct W: Decodable { let label: String; let originHost: Double; let queryHost: Double; let samples: [A2ClockProjection.Sample] }
func run(_ origin: Double, _ s: [(UInt32, Double, Double)], _ q: Double) -> A2ClockProjection.Snapshot {
    var c = A2ClockProjection(); let g = UUID(); c.start(generation: g, originHost: origin)
    for x in s { c.observe(device: x.0, generation: g, callbackHost: x.1, handledHost: x.2) }
    return c.snapshot(at: q)
}
let args = CommandLine.arguments
let windows = try! JSONDecoder().decode([W].self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
var replay: [[String: Any]] = []
for w in windows {
    let s = run(w.originHost, w.samples.map { ($0.device, $0.callbackHost, $0.handledHost) }, w.queryHost)
    replay.append(["label": w.label, "status": s.status.rawValue, "values": s.values])
}
// Synthetic windows: 30 ms cadence, offset 0, LCG jitter; delays make samples late (lower offset),
// `up` makes them early (higher offset), `step` lowers a contiguous tail (a real clock step).
var seed: UInt64 = 0x5eed
func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
func synth(n: Int, jitter: Double, delays: [Int: Double] = [:], up: [Int: Double] = [:], lag: [Int: Double] = [:], cadence: Double = 0.030) -> [(UInt32, Double, Double)] {
    (0..<n).map { i in
        let dev = UInt32(1000 + Double(i) * cadence * 1000)
        let cb = 1.0 + Double(i) * cadence + (rnd() - 0.5) * 2 * jitter / 1000 + (delays[i] ?? 0) / 1000 - (up[i] ?? 0) / 1000
        return (dev, cb, cb + (lag[i] ?? 0.0005))
    }
}
var synthetic: [[String: Any]] = []
func case_(_ name: String, _ s: [(UInt32, Double, Double)]) {
    let r = run(0, s, s.last!.1 + 0.010)
    synthetic.append(["case": name, "status": r.status.rawValue, "values": r.values])
}
case_("clean", synth(n: 32, jitter: 1.0))
case_("one-interior-delay", synth(n: 32, jitter: 1.0, delays: [12: 15]))
case_("two-delays", synth(n: 32, jitter: 1.0, delays: [8: 15, 20: 15]))
case_("delay-last-sample", synth(n: 32, jitter: 1.0, delays: [31: 15]))
case_("delay-first-sample", synth(n: 32, jitter: 1.0, delays: [0: 15]))
case_("delay-30ms", synth(n: 32, jitter: 1.0, delays: [14: 30]))
case_("eight-isolated-delays", synth(n: 32, jitter: 1.0, delays: [1: 15, 5: 15, 9: 15, 13: 15, 17: 15, 21: 15, 25: 15, 29: 15]))
case_("nine-isolated-delays", synth(n: 32, jitter: 1.0, delays: [1: 15, 4: 15, 7: 15, 10: 15, 13: 15, 16: 15, 19: 15, 22: 15, 25: 15]))
case_("two-adjacent-delays", synth(n: 32, jitter: 1.0, delays: [10: 15, 11: 15]))
case_("step-tail-6", synth(n: 32, jitter: 1.0, delays: [26: 16, 27: 16, 28: 16, 29: 16, 30: 16, 31: 16]))
case_("upward-15", synth(n: 32, jitter: 1.0, up: [12: 15]))
case_("delay-9ms-not-candidate", synth(n: 32, jitter: 0.2, delays: [10: 9]))
case_("lag60ms-delayedHandler", synth(n: 32, jitter: 1.0, delays: [10: 15], lag: [5: 0.060]))
case_("ten-samples-one-delay", synth(n: 10, jitter: 0.5, delays: [5: 15]))
case_("delays-plus-wide-jitter", synth(n: 32, jitter: 6.0, delays: [8: 15, 20: 15]))
case_("second-newest-late", synth(n: 32, jitter: 1.0, delays: [30: 15]))
case_("pause-500-newest", synth(n: 32, jitter: 1.0, delays: [31: 500]))
case_("interior-45ms-cadence100", synth(n: 32, jitter: 1.0, delays: [12: 45], cadence: 0.100))
case_("interior-60ms-cadence100-too-deep", synth(n: 32, jitter: 1.0, delays: [12: 60], cadence: 0.100))
case_("newest-late-plus-interior", synth(n: 32, jitter: 1.0, delays: [10: 15, 31: 15]))
var prop: [String: Int] = [:]
for _ in 0..<500 {
    // k isolated late samples (k=1..8) at distinct non-adjacent positions, 13-18 ms late (one BLE
    // connection interval; BLE delivery is FIFO, so a sample is never later than the next one).
    let k = 1 + Int(rnd() * 8)
    var pos = Set<Int>()
    while pos.count < k { let p = Int(rnd() * 31); if !pos.contains(p - 1) && !pos.contains(p + 1) { pos.insert(p) } }  // never the newest (31)
    var d: [Int: Double] = [:]; for p in pos.sorted() { d[p] = 13 + rnd() * 5 }
    let s = synth(n: 32, jitter: 1.5, delays: d)
    prop["isolated-\(run(0, s, s.last!.1 + 0.010).status.rawValue)", default: 0] += 1
    // a run of 2..6 consecutive low samples (possible real clock step)
    let len = 2 + Int(rnd() * 5), start = Int(rnd() * Double(32 - len))
    var r: [Int: Double] = [:]; for i in start..<(start + len) { r[i] = 15 }
    let s2 = synth(n: 32, jitter: 1.5, delays: r)
    prop["run-\(run(0, s2, s2.last!.1 + 0.010).status.rawValue)", default: 0] += 1
    // one upward excursion
    let u = synth(n: 32, jitter: 1.5, up: [Int(rnd() * 32): 15])
    prop["up-\(run(0, u, u.last!.1 + 0.010).status.rawValue)", default: 0] += 1
    let nl = synth(n: 32, jitter: 1.5, delays: [31: 13 + rnd() * 5])
    prop["newest-\(run(0, nl, nl.last!.1 + 0.010).status.rawValue)", default: 0] += 1
    let c = synth(n: 32, jitter: 1.5)
    prop["clean-\(run(0, c, c.last!.1 + 0.010).status.rawValue)", default: 0] += 1
}
let report: [String: Any] = ["replay": replay, "synthetic": synthetic, "property": prop]
try! JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]).write(to: URL(fileURLWithPath: args[2]))
print("windows", replay.count, "synthetic", synthetic.count, prop)
