// R30 host tests: per-unit lateness math, storage, R29 identity and the no-earlier-tag property.
import Foundation
var pass = 0, fail = 0, notes: [String] = []
func check(_ ok: Bool, _ name: String) { if ok { pass += 1 } else { fail += 1; notes.append("FAIL " + name) } }
typealias U = A2GroupR30UnitTiming
// 1. calibrated automatic delay = round(16 − E/2), clamped 0…16
let table: [(Double, UInt32?)] = [(1.0/30, 0), (1.0/60, 8), (1.0/100, 11), (1.0/125, 12), (1.0/250, 14), (1.0/500, 15), (1.0/8000, 16), (0.5, 0), (.nan, nil), (0, nil), (-1, nil), (.infinity, nil)]
for (e, want) in table { check(U.calibratedAutomaticDelay(exposureSeconds: e) == want, "calibrated(\(e))=\(String(describing: U.calibratedAutomaticDelay(exposureSeconds: e)))") }
// 2. R29 identity: all-zero lateness ⇒ every role gets the base, effective = base
for base in UInt32(0)...32 {
    for n in 1...5 {
        let r = U.wireDelays(base: base, lateness: Array(repeating: 0, count: n))
        check(r?.effective == base && r?.perRole == Array(repeating: base, count: n), "identity base \(base) n \(n)")
    }
}
// also every value the R26 table and fixed choices can yield
for ms in stride(from: 1.0, through: 40.0, by: 0.25) {
    if let b = A2GroupR26FireTiming.automaticDelay(exposureSeconds: ms / 1000) {
        check(U.wireDelays(base: b, lateness: [0, 0, 0])!.perRole == [b, b, b], "identity r26 \(ms)")
    }
}
// 3. worked examples
func wd(_ b: UInt32, _ l: [UInt32]) -> String { U.wireDelays(base: b, lateness: l).map { "\($0.effective)|\($0.perRole)" } ?? "nil" }
check(wd(12, [0, 3, 10]) == "12|[12, 9, 2]", "ex1 " + wd(12, [0, 3, 10]))
check(wd(10, [0, 0, 10]) == "10|[10, 10, 0]", "ex2 " + wd(10, [0, 0, 10]))
check(wd(0, [0, 0, 10]) == "10|[10, 10, 0]", "ex3 " + wd(0, [0, 0, 10]))
check(wd(0, [10, 0, 0]) == "10|[0, 10, 10]", "ex4 " + wd(0, [10, 0, 0]))
check(wd(16, [16, 16, 16]) == "16|[0, 0, 0]", "ex5")
check(wd(32, [16, 0, 0]) == "32|[16, 32, 32]", "ex6 " + wd(32, [16, 0, 0]))
// 4. invalid inputs ⇒ nil
check(U.wireDelays(base: 0, lateness: []) == nil, "empty")
check(U.wireDelays(base: 0, lateness: [17, 0, 0]) == nil, "lateness 17")
check(U.wireDelays(base: 33, lateness: [0, 0, 0]) == nil, "base 33")
// 5. property over every base 0…16 and every lateness triple 0…16: tag never earlier than the base, all aligned
var cases = 0
for base in UInt32(0)...16 { for a in UInt32(0)...16 { for b in UInt32(0)...16 { for c in UInt32(0)...16 {
    cases += 1
    guard let r = U.wireDelays(base: base, lateness: [a, b, c]) else { check(false, "property nil \(base) \(a) \(b) \(c)"); continue }
    let l = [a, b, c]
    let ok = r.effective >= base && r.effective == max(base, l.max()!) &&
        zip(r.perRole, l).allSatisfy { $0 + $1 == r.effective } && r.perRole.allSatisfy { A2GroupR25FireDelay.valid($0) && $0 <= r.effective } &&
        r.perRole.allSatisfy { A2GroupR25FireDelay.wireTag(4_000_000_000, delay: $0) != nil }
    if !ok { check(false, "property \(base) \(a) \(b) \(c)") }
} } } }
check(cases == 17 * 17 * 17 * 17, "property cases \(cases)"); pass += 1
// 6. storage
let suite = "r30-host-test-" + UUID().uuidString
let d = UserDefaults(suiteName: suite)!
check(U.loadAll(d).storedValueValid && U.loadAll(d).values.isEmpty, "missing")
U.store(name: "Godox-A2-5D40", milliseconds: 10, d)
check(U.loadAll(d).values == ["Godox-A2-5D40": 10], "store 10")
U.store(name: "Godox-A2-294F", milliseconds: 3, d)
check(U.loadAll(d).values == ["Godox-A2-5D40": 10, "Godox-A2-294F": 3], "store 3")
check(U.lateness(names: ["Godox-A2-47B7", "Godox-A2-294F", "Godox-A2-5D40"], values: U.loadAll(d).values) == [0, 3, 10], "lateness by name")
U.store(name: "Godox-A2-5D40", milliseconds: 0, d)
check(U.loadAll(d).values == ["Godox-A2-294F": 3], "store 0 removes")
U.store(name: "Godox-A2-294F", milliseconds: 0, d)
check(d.object(forKey: U.key) == nil, "last removal deletes key")
U.store(name: "X", milliseconds: 17, d); check(d.object(forKey: U.key) == nil, "store 17 ignored")
U.store(name: "", milliseconds: 5, d); check(d.object(forKey: U.key) == nil, "empty name ignored")
d.set("bad", forKey: U.key); check(!U.loadAll(d).storedValueValid, "string invalid")
d.set(["A": "5"], forKey: U.key); check(!U.loadAll(d).storedValueValid, "string value invalid")
d.set(["A": 17], forKey: U.key); check(!U.loadAll(d).storedValueValid, "17 invalid")
d.set(["A": -1], forKey: U.key); check(!U.loadAll(d).storedValueValid, "-1 invalid")
d.set(["A": true], forKey: U.key); check(!U.loadAll(d).storedValueValid, "bool invalid")
d.set(["A": 3.5], forKey: U.key); check(!U.loadAll(d).storedValueValid, "3.5 invalid")
d.set(["A": 4, "": 2], forKey: U.key); check(!U.loadAll(d).storedValueValid, "empty name invalid")
d.set(["A": 0, "B": 4], forKey: U.key); check(U.loadAll(d).storedValueValid && U.loadAll(d).values == ["B": 4], "zero entry tolerated")
d.set(["A": "bad"], forKey: U.key); U.store(name: "C", milliseconds: 6, d)
check(U.loadAll(d).storedValueValid && U.loadAll(d).values == ["C": 6], "store replaces unreadable map")
// 7. labels
check(U.shortLabel(9) == "遅れ補正 9 ms" && U.menuLabel(0) == "0 ms（補正なし）", "labels")
// 8. R26 table unchanged
check(A2GroupR26FireTiming.automaticDelay(exposureSeconds: 1.0 / 125) == 10 && A2GroupR26FireTiming.automaticDelay(exposureSeconds: 1.0 / 60) == 2 &&
      A2GroupR26FireTiming.automaticDelay(exposureSeconds: 1.0 / 30) == 0, "r26 table")
UserDefaults().removePersistentDomain(forName: suite)
let out = ["pass": pass, "fail": fail, "notes": notes] as [String: Any]
try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .prettyPrinted]).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print("pass", pass, "fail", fail); notes.prefix(20).forEach { print($0) }
exit(fail == 0 ? 0 : 1)
