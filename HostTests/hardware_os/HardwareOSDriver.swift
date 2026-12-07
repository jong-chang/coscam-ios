import Foundation

// R31 host test for A2OrdinaryHardwareEnvelope (compiled together with the product file, unchanged).
// usage: driver RESULT_JSON
var pass = 0, fail = 0
var notes: [String] = []
func check(_ ok: Bool, _ name: String) {
    if ok { pass += 1 } else { fail += 1; notes.append("FAIL " + name) }
}
typealias E = A2OrdinaryHardwareEnvelope
let phone = "iPhone19,7"

// 1. the observed condition is still accepted
check(E.accepts(machine: phone, major: 27, minor: 0, patch: 1), "observed 27.0.1 accepted")
// 2. later iOS is accepted (the reason for R31)
for (a, b, c) in [(27, 0, 2), (27, 0, 9), (27, 1, 0), (27, 2, 1), (27, 10, 0), (28, 0, 0), (28, 3, 2), (30, 0, 0)] {
    check(E.accepts(machine: phone, major: a, minor: b, patch: c), "later \(a).\(b).\(c) accepted")
}
// 3. earlier iOS is refused
for (a, b, c) in [(27, 0, 0), (26, 9, 9), (26, 0, 1), (26, 4, 0), (18, 0, 0), (0, 0, 0), (-1, 0, 1), (27, -1, 5), (27, 0, -1)] {
    check(!E.accepts(machine: phone, major: a, minor: b, patch: c), "earlier \(a).\(b).\(c) refused")
}
// 4. any other machine is refused at every version, including the observed one
for m in ["iPhone19,6", "iPhone19,8", "iPhone18,2", "iPhone19,70", "iPhone19,", "iphone19,7", " iPhone19,7", "iPhone19,7 ", "", "arm64", "iPad16,3"] {
    for (a, b, c) in [(27, 0, 1), (27, 0, 2), (27, 1, 0), (28, 0, 0)] {
        check(!E.accepts(machine: m, major: a, minor: b, patch: c), "machine '\(m)' \(a).\(b).\(c) refused")
    }
}
// 5. whole grid against an independent formulation (one number per version)
var gridBad = 0, gridAccepted = 0
for a in 20...35 { for b in 0...30 { for c in 0...30 {
    let expected = a * 10_000 + b * 100 + c >= 27 * 10_000 + 0 * 100 + 1
    let got = E.accepts(machine: phone, major: a, minor: b, patch: c)
    if got { gridAccepted += 1 }
    if got != expected { gridBad += 1 }
} } }
check(gridBad == 0, "grid mismatches \(gridBad)")
check(gridAccepted == 30 + 30 * 31 + 8 * 31 * 31, "grid accepted count \(gridAccepted)")
// 6. constants: the floor is the observed condition, nothing lower
check(E.machine == "iPhone19,7", "machine constant")
check(E.minimumOS.major == 27 && E.minimumOS.minor == 0 && E.minimumOS.patch == 1, "floor is 27.0.1")
check(E.observedBuild == "24A446", "observed build constant")
// 7. evidence text
let same = E.evidence(machine: phone, major: 27, minor: 0, patch: 1, build: "24A446")
check(same["schema"] as? String == "coscam-r31-hardware-os-v1", "evidence schema")
check(same["machine"] as? String == phone && same["os"] as? String == "27.0.1" && same["build"] as? String == "24A446", "evidence observed values")
check(same["minimumOS"] as? String == "27.0.1" && same["observedBuild"] as? String == "24A446", "evidence floor values")
check(same["sameAsObserved"] as? Bool == true && same["accepted"] as? Bool == true, "evidence observed flags")
let later = E.evidence(machine: phone, major: 27, minor: 1, patch: 0, build: "24B100")
check(later["os"] as? String == "27.1.0" && later["build"] as? String == "24B100", "evidence later values")
check(later["sameAsObserved"] as? Bool == false && later["accepted"] as? Bool == true, "evidence later flags")
let sameVersionOtherBuild = E.evidence(machine: phone, major: 27, minor: 0, patch: 1, build: "24A447")
check(sameVersionOtherBuild["sameAsObserved"] as? Bool == false && sameVersionOtherBuild["accepted"] as? Bool == true, "evidence other build flags")
let older = E.evidence(machine: phone, major: 27, minor: 0, patch: 0, build: "24A400")
check(older["accepted"] as? Bool == false && older["sameAsObserved"] as? Bool == false, "evidence older flags")
check(same["buildReadable"] as? Bool == true, "evidence build readable")
let noBuild = E.evidence(machine: phone, major: 27, minor: 0, patch: 1, build: "")
check(noBuild["build"] as? String == "" && noBuild["buildReadable"] as? Bool == false, "evidence unreadable build values")
check(noBuild["accepted"] as? Bool == true && noBuild["sameAsObserved"] as? Bool == false, "evidence unreadable build flags")
check(JSONSerialization.isValidJSONObject(same) && JSONSerialization.isValidJSONObject(noBuild) && same.count == 9, "evidence is JSON with 9 keys")

let out = ["pass": pass, "fail": fail, "notes": notes] as [String: Any]
try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .prettyPrinted]).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print("pass", pass, "fail", fail); notes.prefix(20).forEach { print($0) }
exit(fail == 0 ? 0 : 1)
