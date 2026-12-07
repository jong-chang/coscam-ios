import Foundation
// Host stand-in for AVCapturePhotoOutput.isBayerRAWPixelFormat: the four 14-bit Bayer CFA phases
// (bgg4/rgg4/grb4/gbr4). ProRAW (l64r) and the 12/16-bit families are not Bayer for this test.
enum HostRAW {
    static let bayer = Set(["bgg4","rgg4","grb4","gbr4"].map(cc))
    static func isBayer(_ v: OSType) -> Bool { bayer.contains(v) }
}
func cc(_ s: String) -> OSType { s.utf8.reduce(0) { ($0 << 8) | OSType($1) } }
var checks: [[String: Any]] = []; var ok = true
func chk(_ n: String, _ c: Bool) { ok = ok && c; checks.append(["check": n, "passed": c]) }
let bgg4 = cc("bgg4"), rgg4 = cc("rgg4"), grb4 = cc("grb4"), l64r = cc("l64r")
chk("bgg4 fourcc == 1650943796", bgg4 == 1650943796)
chk("main [bgg4,l64r] -> bgg4", a2OrdinaryBayerRAWFormat(lens: .main, available: [bgg4, l64r]) == bgg4)
chk("main [l64r,rgg4,bgg4] -> bgg4 (exact identity, not first Bayer)", a2OrdinaryBayerRAWFormat(lens: .main, available: [l64r, rgg4, bgg4]) == bgg4)
chk("main [rgg4] -> nil (main identity unchanged from v5)", a2OrdinaryBayerRAWFormat(lens: .main, available: [rgg4, l64r]) == nil)
chk("main [] -> nil", a2OrdinaryBayerRAWFormat(lens: .main, available: []) == nil)
chk("ultraWide [l64r,grb4] -> grb4", a2OrdinaryBayerRAWFormat(lens: .ultraWide, available: [l64r, grb4]) == grb4)
chk("telephoto [l64r,rgg4] -> rgg4", a2OrdinaryBayerRAWFormat(lens: .telephoto, available: [l64r, rgg4]) == rgg4)
chk("ultraWide [bgg4] -> bgg4", a2OrdinaryBayerRAWFormat(lens: .ultraWide, available: [bgg4]) == bgg4)
chk("telephoto ProRAW only -> nil (refused, as v5)", a2OrdinaryBayerRAWFormat(lens: .telephoto, available: [l64r]) == nil)
chk("ultraWide [] -> nil", a2OrdinaryBayerRAWFormat(lens: .ultraWide, available: []) == nil)
// Property: for non-main lenses the identity equals makePhotoSettings(selectedRAW:"bayer")'s choice
// (availableRawPhotoPixelFormatTypes.first(where:isBayerRAWPixelFormat)), so the prepared-settings and
// capture-time checks accept exactly the format that will be requested; for main it is bgg4 or nil.
var rng = SystemRandomNumberGenerator(); var prop = true; let pool = [bgg4, rgg4, grb4, cc("gbr4"), l64r, cc("bgr2")]
for _ in 0..<5000 {
    let list = (0..<Int.random(in: 0...5, using: &rng)).map { _ in pool.randomElement(using: &rng)! }
    let pick = list.first(where: HostRAW.isBayer)
    for lens in [CameraLens.ultraWide, .telephoto] { if a2OrdinaryBayerRAWFormat(lens: lens, available: list) != pick { prop = false } }
    let m = a2OrdinaryBayerRAWFormat(lens: .main, available: list)
    if m != (list.contains(bgg4) ? bgg4 : nil) { prop = false }
}
chk("property-5000: non-main == first Bayer (makePhotoSettings choice); main == exact bgg4 or nil", prop)
chk("fourcc label bgg4", a2FourCC(bgg4) == "bgg4")
chk("fourcc label l64r", a2FourCC(l64r) == "l64r")
chk("fourcc non-printable -> decimal", a2FourCC(1) == "1")
let out: [String: Any] = ["schema": "r22v6-bayer-host-test-v1", "passed": ok, "checks": checks]
try! JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print(ok ? "V6 BAYER TESTS PASSED \(checks.filter { $0["passed"] as! Bool }.count) / \(checks.count)" : "V6 BAYER TESTS FAILED")
exit(ok ? 0 : 1)
