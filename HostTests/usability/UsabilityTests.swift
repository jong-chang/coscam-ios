// R22v4 host tests: compiled against GENERATED verbatim slices (v3c + v4). Prints JSON evaluation.
import Foundation
var checks: [[String: Any]] = []
var allOK = true
func chk(_ name: String, _ ok: Bool, _ detail: Any = NSNull()) { allOK = allOK && ok; checks.append(["check": name, "passed": ok, "detail": detail]) }

// v3c a2RequestedExposureProfile semantics (CameraModel, non-research): usable ?? (1/30 ? experimental : nil)
func v3Requested(shutter: Double, iso: Double, temp: Double) -> V3ExposureProfile? {
    guard let s = V3OpticalShutter.fromUIDenominator(shutter) else { return nil }
    if let u = V3ExposureProfile.usableOrdinary(shutter: s, iso: iso, temperature: temp) { return u }
    return s == .thirtieth ? V3ExposureProfile.experimentalOrdinary(iso: iso, temperature: temp) : nil
}
let guardMessages: Set<String> = ["A2は主カメラ1倍で撮影してください", "A2は手動露出にしてください（手動露出以外は未検証です）", "A2はホワイトバランスのオートをOFFにしてください"]
let catalogV3 = "A2のISO/SS/WB組み合わせを確認してください（ISO100/200/400/800・SS15/30/60/125/250・WB3200/5600）"

let lenses = A2UsabilityRelaxation.Lens.allCases
let zooms: [Double] = [1, 2]
let formats: [(String, String)] = [("raw", "bayer"), ("raw", "pro-jpeg"), ("heif", "bayer")]
let modes = [0, 1, 2]
// Includes reciprocal storage values (rails store 1/seconds): v3c and v4 must agree on them too.
let shutters: [Double] = [4, 15, 30, 50, 60, 125, 250] + [15.0, 30, 60, 125, 250].map { 1 / (1 / $0) } + [1 / (1.0/30) + 1e-12, 30.0.nextUp, 60.0.nextDown]
let isos: [Double] = [100, 200, 320, 400, 800, 1600]
let temps: [Double] = [3200, 4000, 5600]
let metered: [(Double, Double, Double)] = [(334.7, 0.02, 3768), (90, 1.0/8, 6500), (1000, 1.0/1000, 4300), (.nan, .nan, .nan)]
var n = 0, regressionN = 0, regressionBad: [String] = [], relaxedAccepted = 0, relaxedBad: [String] = []
var keptGuardBad: [String] = [], v3GuardCovered = 0
for lens in lenses { for zoom in zooms { for (format, raw) in formats { for mode in modes { for sh in shutters { for iso in isos {
for wbAuto in [false, true] { for temp in temps { for tracking in [false, true] { for m in metered {
    n += 1
    let lensAperture = lens == .telephoto ? 2.8 : 2.2
    let input = A2UsabilityInput(lens: lens, zoom: zoom, format: format, rawChoice: raw, mode: mode, shutterDenominator: sh, iso: iso,
        aperture: lens == .main ? 2.2 : lensAperture, whiteBalanceAuto: wbAuto, temperature: temp, tracking: tracking,
        meteredISO: m.0, meteredDuration: m.1, meteredKelvin: m.2, lensAperture: lensAperture)
    let v4 = V4Ordinary.usabilityFirstNGroup(input)
    let v3 = V3Ordinary.settingsRejection(mainLens: lens == .main, zoom: zoom, format: format, rawChoice: raw, mode: mode,
        shutter: sh, iso: iso, aperture: lens == .main ? 2.2 : lensAperture, whiteBalanceAuto: wbAuto, temperature: temp, tracking: tracking)
    let tag = "\(lens.rawValue) z\(zoom) \(format)/\(raw) m\(mode) 1/\(sh) ISO\(iso) wbAuto\(wbAuto) \(temp)K trk\(tracking) met\(m)"
    let relaxed = lens != .main || mode != 2 || wbAuto
    if !relaxed {
        // P1 regression: identical verdict and identical profile; usability must be nil.
        regressionN += 1
        let same = (v4.rejection == nil) == (v3 == nil)
        var profileOK = true
        if v4.rejection == nil, let p = v4.profile {
            let r = v3Requested(shutter: sh, iso: iso, temp: temp)
            profileOK = r != nil && Double(p.shutter.rawValue) == Double(r!.shutter.rawValue) && p.iso == r!.iso &&
                p.whiteBalanceKelvin == r!.whiteBalanceKelvin && p.usability == nil && p.isAdmittedEnvelope
        }
        if !same || !profileOK, regressionBad.count < 10 { regressionBad.append(tag + " v3=\(v3 ?? "nil") v4=\(v4.rejection ?? "nil")") }
    } else {
        let otherwiseValid = zoom == 1 && format == "raw" && raw == "bayer" && !tracking &&
            (mode == 2 ? ([15.0, 30, 60, 125, 250].contains(sh) && [100, 200, 400, 800].contains(iso)) : m.0.isFinite) &&
            (wbAuto ? m.2.isFinite : [3200, 5600].contains(temp))
        if otherwiseValid {
            // P2: v4 accepts; v3 had rejected with a guard (or catalog for metered non-catalog UI values).
            if let v3, guardMessages.contains(v3) || v3 == catalogV3 || v3.hasPrefix("シャッター速度がA2カタログ") { v3GuardCovered += 1 }
            if let p = v4.profile, v4.rejection == nil, let u = p.usability {
                let flagsOK = u.lens == lens && u.meteredExposure == (mode != 2) && u.whiteBalanceAuto == wbAuto && p.isAdmittedEnvelope
                if flagsOK { relaxedAccepted += 1 } else if relaxedBad.count < 10 { relaxedBad.append("flags " + tag) }
            } else if relaxedBad.count < 10 { relaxedBad.append("rejected " + tag + " -> " + (v4.rejection ?? "nil")) }
        }
    }
    // P3 kept guards: zoom≠1 / non-Bayer / tracking always rejected, any lens or mode.
    if (zoom != 1 || format != "raw" || raw != "bayer" || tracking) && v4.rejection == nil, keptGuardBad.count < 10 { keptGuardBad.append(tag) }
}}}}}}}}}}
chk("P1 regression: manual+main+fixed WB identical verdict/profile to v3c, usability nil", regressionBad.isEmpty, ["cases": regressionN, "bad": regressionBad])
chk("P2 relaxed (絞り優先/自動, WBオート, 超広角, 望遠) otherwise-valid inputs accepted with correct flags", relaxedBad.isEmpty && relaxedAccepted > 0, ["accepted": relaxedAccepted, "bad": relaxedBad])
chk("P2b v3c rejected every one of those relaxed inputs", v3GuardCovered == relaxedAccepted, ["v3Rejected": v3GuardCovered, "v4Accepted": relaxedAccepted])
chk("P3 kept guards (zoom 1×, Bayer RAW, tracking OFF) never relaxed", keptGuardBad.isEmpty, keptGuardBad)
chk("grid size", n > 50000, n)

// P4 snapping (log-space ISO/SS, mired-space WB).
func dec(mode: Int = 1, wbAuto: Bool = false, mi: Double, md: Double, mk: Double = 3200, lens: A2UsabilityRelaxation.Lens = .main) -> A2UsabilityDecision? {
    A2UsabilityFirstPolicy.decide(.init(lens: lens, zoom: 1, format: "raw", rawChoice: "bayer", mode: mode, shutterDenominator: 30, iso: 100,
        aperture: 2.2, whiteBalanceAuto: wbAuto, temperature: 3200, tracking: false, meteredISO: mi, meteredDuration: md, meteredKelvin: mk, lensAperture: lens == .telephoto ? 2.8 : 2.2)).decision
}
let snapCases: [(String, A2UsabilityDecision?, Int, Double, Double)] = [
    ("row5 device meter ISO334.7 / 20ms -> ISO400 1/60", dec(mi: 334.7, md: 0.020), 60, 400, 3200),
    ("ISO90 1/8s -> ISO100 1/15", dec(mi: 90, md: 0.125), 15, 100, 3200),
    ("ISO1000 1/1000 -> ISO800 1/250", dec(mi: 1000, md: 0.001), 250, 800, 3200),
    ("ISO283 (√2·200) tie -> lower 200", dec(mi: 200*2.0.squareRoot(), md: 1.0/30), 30, 200, 3200),
    ("row7 WB auto 3768K -> 3200K", dec(mode: 2, wbAuto: true, mi: 100, md: 1.0/30, mk: 3768), 30, 100, 3200),
    ("WB auto 4300K -> 5600K (mired)", dec(mode: 2, wbAuto: true, mi: 100, md: 1.0/30, mk: 4300), 30, 100, 5600),
    ("WB auto 6500K -> 5600K", dec(mode: 2, wbAuto: true, mi: 100, md: 1.0/30, mk: 6500), 30, 100, 5600)]
for (name, d, s, i, k) in snapCases { chk("P4 " + name, d?.shutterDenominator == s && d?.iso == i && d?.kelvin == k, [d?.shutterDenominator as Any, d?.iso as Any, d?.kelvin as Any]) }
chk("P4 metered NaN rejected with meter message", A2UsabilityFirstPolicy.decide(.init(lens: .main, zoom: 1, format: "raw", rawChoice: "bayer", mode: 1, shutterDenominator: 30, iso: 100, aperture: 2.2, whiteBalanceAuto: false, temperature: 3200, tracking: false, meteredISO: .nan, meteredDuration: 0.02, meteredKelvin: 3200, lensAperture: 2.2)).rejection?.hasPrefix("自動露出の測光値") == true)
// Tele ISO400 manual (row 9) accepted with the UI value, lens telephoto.
let row9 = V4Ordinary.usabilityFirstNGroup(.init(lens: .telephoto, zoom: 1, format: "raw", rawChoice: "bayer", mode: 2, shutterDenominator: 30, iso: 400, aperture: 2.8, whiteBalanceAuto: false, temperature: 3200, tracking: false, meteredISO: 100, meteredDuration: 1.0/30, meteredKelvin: 3200, lensAperture: 2.8))
chk("P4 row9 tele ISO400 1/30 3200K accepted at ISO400 (no readback 100)", row9.profile?.iso == 400 && row9.profile?.usability?.lens == .telephoto && row9.rejection == nil)

// P5 identity/Codable: usability is invisible to ==, admission and encoding.
let base = A2ExposureProfile.usableOrdinary(shutter: .sixtieth, iso: 400, temperature: 3200)!
let relaxedP = base.withUsability(.init(lens: .telephoto, meteredExposure: true, whiteBalanceAuto: true, lensAperture: 2.8))
let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
let e1 = try! enc.encode(base), e2 = try! enc.encode(relaxedP)
chk("P5 == ignores usability", relaxedP == base && relaxedP.usability != nil)
chk("P5 isAdmittedEnvelope unchanged", relaxedP.isAdmittedEnvelope && base.isAdmittedEnvelope)
chk("P5 encoding identical (usability never persisted)", e1 == e2, String(data: e2, encoding: .utf8)!)
let decoded = try! JSONDecoder().decode(A2ExposureProfile.self, from: e2)
chk("P5 decode yields usability nil", decoded.usability == nil && decoded == base)
// P6 aperture: tele compares its own aperture; main keeps f/2.2.
chk("P6 tele relaxed apertureMatches(2.8) && !apertureMatches(2.2)", relaxedP.apertureMatches(2.8) && !relaxedP.apertureMatches(2.2))
let mainRelaxed = base.withUsability(.init(lens: .main, meteredExposure: true, whiteBalanceAuto: false, lensAperture: 2.2))
chk("P6 main relaxed keeps f/2.2 check", mainRelaxed.apertureMatches(2.2) && !mainRelaxed.apertureMatches(2.8) && !base.apertureMatches(2.8))
// P7 non-relaxing / research never carry usability.
chk("P7 withUsability(non-relaxing) == nil", base.withUsability(.init(lens: .main, meteredExposure: false, whiteBalanceAuto: false, lensAperture: 2.2)).usability == nil)
let research = A2ExposureProfile.researchOrdinary(iso: 640, temperature: 4100)!
chk("P7 research profile never gets usability", research.withUsability(.init(lens: .telephoto, meteredExposure: true, whiteBalanceAuto: true, lensAperture: 2.8)).usability == nil)
// Catalog sets equal usableOrdinary (enumerate both).
var catalogOK = true
for s in [A2OpticalShutter.quarter, .fifteenth, .thirtieth, .sixtieth, .oneTwentyFive, .twoFifty] { for i in [50.0, 100, 200, 400, 800, 1600] { for k in [3200.0, 4000, 5600] {
    let inCat = A2UsabilityCatalog.shutterDenominators.contains(s.rawValue) && A2UsabilityCatalog.isos.contains(i) && A2UsabilityCatalog.kelvins.contains(k)
    if inCat != (A2ExposureProfile.usableOrdinary(shutter: s, iso: i, temperature: k) != nil) { catalogOK = false }
}}}
chk("catalog: A2UsabilityCatalog == usableOrdinary domain", catalogOK)

let out: [String: Any] = ["schema": "r22v4-usability-host-test-v1", "passed": allOK, "checks": checks]
print(String(data: try! JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
exit(allOK ? 0 : 1)
