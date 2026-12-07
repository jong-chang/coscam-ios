import Foundation
var results: [[String: Any]] = []
func chk(_ name: String, _ ok: Bool, _ detail: String = "") { results.append(["check": name, "passed": ok, "detail": detail]) }
let C = CameraReadoutPublication.changed
// 1. change predicate
chk("changed(1,1)==false", !C(1, 1)); chk("changed(1,2)==true", C(1, 2))
chk("changed(nan,nan)==false", !C(.nan, .nan)); chk("changed(nan,1)==true", C(.nan, 1)); chk("changed(1,nan)==true", C(1, .nan))
chk("changed(0,-0)==false", !C(0, -0.0)); chk("changed(inf,inf)==false", !C(.infinity, .infinity))
chk("changed(1/30, 1/30+ulp)==true (exact; no tolerance)", C(1.0/30, (1.0/30).nextUp))
// 2. (review-1 SF-1) the exposure monitor is UNCHANGED from v4 (5 Hz heartbeat kept); the predicate is used only by the menu model.
// 3. model equality
typealias Ch = CameraDirectSelectMenuModel.Choice
func m(t: String = "ISO", ct: String = "ISO", cv: String = "100", v: Double = 100, cl: String = "100",
       q: [Ch] = [Ch(value: 100, label: "100"), Ch(value: 400, label: "400")],
       s: [Ch] = [Ch(value: 100, label: "100"), Ch(value: 200, label: "200"), Ch(value: 400, label: "400"), Ch(value: 800, label: "800")],
       l: Bool = false) -> CameraDirectSelectMenuModel {
  CameraDirectSelectMenuModel(title: t, captionTitle: ct, captionValue: cv, currentValue: v, currentLabel: cl, quick: q, steps: s, locked: l) }
chk("identical models equal (re-render skipped)", m() == m())
chk("title differs", m() != m(t: "速度")); chk("captionTitle differs (・A)", m() != m(ct: "ISO・A"))
chk("captionValue differs (drag)", m() != m(cv: "200")); chk("currentValue differs (checkmark)", m() != m(v: 400))
chk("currentLabel differs", m() != m(cl: "400")); chk("quick differs", m() != m(q: [Ch(value: 100, label: "100")]))
chk("steps differ (bounds/lens change)", m() != m(s: [Ch(value: 100, label: "100")]))
chk("step label differs", m() != m(s: [Ch(value: 100, label: "100"), Ch(value: 200, label: "200"), Ch(value: 400, label: "400"), Ch(value: 800, label: "800 ")]))
chk("locked differs (fresh commit closure on lock change)", m() != m(l: true))
chk("NaN currentValue on both sides equal", m(v: .nan) == m(v: .nan)); chk("NaN vs value differs", m(v: .nan) != m())
// 4. 5 Hz parent re-render with steady content: zero menu rebuilds over 10 s
var rebuilds = 0; var prev = m(); for _ in 0..<50 { let next = m(); if !(next == prev) { rebuilds += 1 }; prev = next }
chk("50 steady parent re-renders => 0 menu rebuilds", rebuilds == 0, "\(rebuilds)")
let passed = results.allSatisfy { ($0["passed"] as? Bool) == true }
let n = results.filter { ($0["passed"] as? Bool) == true }.count
print("V5 MENU TESTS \(passed ? "PASSED" : "FAILED") \(n) / \(results.count)")
for x in results where (x["passed"] as? Bool) != true { print(" FAIL", x) }
let data = try! JSONSerialization.data(withJSONObject: ["schema": "r22v5-menu-host-test-v1", "passed": passed, "count": results.count, "results": results], options: [.prettyPrinted, .sortedKeys])
try! data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
