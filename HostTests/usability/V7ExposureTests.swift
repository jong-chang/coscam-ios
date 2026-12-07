import Foundation
// R22v7 exposure readback rule, compiled against the verbatim generated usability slice (A2OpticalPolicy.swift).
var checks: [[String: Any]] = []; var ok = true
func chk(_ n: String, _ c: Bool, _ d: Any? = nil) { ok = ok && c; checks.append(["check": n, "passed": c, "detail": d ?? NSNull()]) }
let shutters: [A2OpticalShutter] = [.fifteenth, .thirtieth, .sixtieth, .oneTwentyFive, .twoFifty]
func v6Rule(_ p: A2ExposureProfile, _ a: Double) -> Bool { abs(a-p.shutter.exposureSeconds) <= p.shutter.readbackTolerance }
var mainSame = true, nonRelaxedSame = true, n = 0
for s in shutters { for iso in [100.0, 200, 400, 800] { for k in [3200.0, 5600] {
    guard let base = A2ExposureProfile.usableOrdinary(shutter: s, iso: iso, temperature: k) else { continue }
    let mainU = base.withUsability(.init(lens: .main, meteredExposure: true, whiteBalanceAuto: true, lensAperture: 2.2))
    for f in stride(from: 0.90, through: 1.10, by: 0.0005) {
        let a = s.exposureSeconds * f; n += 1
        if base.exposureMatches(a) != v6Rule(base, a) { nonRelaxedSame = false }
        if mainU.exposureMatches(a) != v6Rule(mainU, a) { mainSame = false }
    }
    for a in [Double.nan, .infinity, -1, 0] { if base.exposureMatches(a) != v6Rule(base, a) || mainU.exposureMatches(a) != v6Rule(mainU, a) { mainSame = false } }
}}}
chk("non-relaxed profile (usability nil): identical to v6 rule on every sampled exposure", nonRelaxedSame, n)
chk("main lens relaxed (metered/WB auto): identical to v6 rule", mainSame, n)
let p30 = A2ExposureProfile.usableOrdinary(shutter: .thirtieth, iso: 100, temperature: 3200)!
let uw = p30.withUsability(.init(lens: .ultraWide, meteredExposure: false, whiteBalanceAuto: false, lensAperture: 2.2))
let tele = A2ExposureProfile.usableOrdinary(shutter: .thirtieth, iso: 400, temperature: 3200)!.withUsability(.init(lens: .telephoto, meteredExposure: false, whiteBalanceAuto: false, lensAperture: 2.8))
chk("device v6 refusal value: ultraWide 1/30 actual 0.032991 accepted", uw.exposureMatches(0.032991))
chk("device v6 refusal value: telephoto 1/30 actual 0.032991 accepted", tele.exposureMatches(0.032991))
chk("main 1/30 actual 0.032991 still refused (v6 behaviour)", !p30.exposureMatches(0.032991))
chk("non-main exact 1/30 accepted", uw.exposureMatches(1.0/30))
chk("non-main 2.1% short refused", !uw.exposureMatches(1.0/30*0.979))
chk("non-main exactly at 2% floor accepted", uw.exposureMatches(1.0/30*0.98))
chk("non-main longer than request+tolerance refused", !uw.exposureMatches(1.0/30+0.00011))
chk("non-main NaN/inf/negative refused", !uw.exposureMatches(.nan) && !uw.exposureMatches(.infinity) && !uw.exposureMatches(-0.03))
var bounded = true
for s in shutters { if let b = A2ExposureProfile.usableOrdinary(shutter: s, iso: 100, temperature: 3200) {
    let u = b.withUsability(.init(lens: .telephoto, meteredExposure: false, whiteBalanceAuto: false, lensAperture: 2.8))
    for f in stride(from: 0.90, through: 1.10, by: 0.0001) { let a = s.exposureSeconds*f
        if u.exposureMatches(a) && !(a >= s.exposureSeconds*0.98 && a <= s.exposureSeconds + s.readbackTolerance) { bounded = false }
        if v6Rule(u, a) && !u.exposureMatches(a) { bounded = false } } } }
chk("non-main: accepted set ⊆ [0.98·req, req+tol] and ⊇ v6 accepted set (pure widening, ≤0.03 EV short)", bounded)
chk("floor ratio constant 0.98", A2ExposureProfile.nonMainExposureFloorRatio == 0.98)
let out: [String: Any] = ["schema": "r22v7-exposure-host-test-v1", "passed": ok, "checks": checks]
try! JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print(ok ? "V7 EXPOSURE TESTS PASSED \(checks.filter { $0["passed"] as! Bool }.count) / \(checks.count)" : "V7 EXPOSURE TESTS FAILED"); exit(ok ? 0 : 1)
