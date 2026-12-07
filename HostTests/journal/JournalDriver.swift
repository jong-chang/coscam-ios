// R29 host test (from R28v2): CaptureAttemptJournal rotation + A2GroupR25FireDelay (1 ms steps) + A2GroupR26FireTiming (sliced). Copied to main.swift at test time.
import Foundation
var failures: [String] = [], passes = 0
func check(_ c: Bool, _ name: String) { if c { passes += 1 } else { failures.append(name); print("FAIL", name) } }
let fm = FileManager.default
let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? fm.removeItem(at: base); try! fm.createDirectory(at: base, withIntermediateDirectories: true)
func dir(_ n: String) -> URL { let u = base.appendingPathComponent(n, isDirectory: true); try! fm.createDirectory(at: u, withIntermediateDirectories: true); return u }
func put(_ d: URL, _ name: String, _ bytes: Int, ageSeconds: Double) {
    let u = d.appendingPathComponent(name); fm.createFile(atPath: u.path, contents: Data(repeating: 0x41, count: bytes))
    try! fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -ageSeconds)], ofItemAtPath: u.path)
}
func names(_ d: URL) -> Set<String> { Set(try! fm.contentsOfDirectory(atPath: d.path)) }
func total(_ d: URL) -> Int { try! fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.fileSizeKey]).map { try! $0.resourceValues(forKeys: [.fileSizeKey]).fileSize! }.reduce(0, +) }
func sid(_ i: Int) -> String { String(format: "00000000-0000-0000-0000-%012d", i) }
func sess(_ i: Int) -> String { "capture-attempt-session-\(sid(i)).jsonl" }
func hlth(_ i: Int) -> String { "capture-attempt-health-\(sid(i)).json" }
var t = 1000.0
let clock: () -> Double = { t += 0.001; return t }
func fill(_ j: CaptureAttemptJournal, _ n: Int) { for i in 0..<n { j.record(.request, values: ["ordinal": Double(i)], labels: ["reason": "host-test"]) ; if i % 50 == 49 { j.flushForTesting() } }; j.flushForTesting() }

// 1. empty store: journals, nothing rotated.
do {
    let d = dir("empty"); let j = CaptureAttemptJournal(root: d, maxBytes: 1 << 20, clock: clock)
    fill(j, 10); let h = j.healthSnapshot()
    check(h.persisted == 10 && h.dropped == 0 && !h.disabled && h.rotatedSessions == 0 && h.rotatedFiles == 0, "empty.basic")
    check(h.bytes == total(d), "empty.bytesMatchDisk")
}
// 2. startup rotation to <= max/2, oldest first, whole sessions, keep shared receipt + foreign files.
do {
    let d = dir("startup"); let cap = 100_000
    for i in 1...6 { put(d, sess(i), 12_000, ageSeconds: Double(1000 - i * 100)); put(d, hlth(i), 300, ageSeconds: Double(1000 - i * 100)) }
    put(d, "capture-attempt-health.json", 300, ageSeconds: 50); put(d, "notes.txt", 5000, ageSeconds: 5000)
    put(d, "capture-attempt-session-not-a-uuid.jsonl", 1000, ageSeconds: 9000)
    let before = total(d)
    let j = CaptureAttemptJournal(root: d, maxBytes: cap, clock: clock); fill(j, 5); let h = j.healthSnapshot()
    let n = names(d)
    // owned before = 6*12300 + 300 + 1000 = 75100 > 50000 -> remove sessions 1,2 (24600) -> 50500 > 50000 -> 3 -> 38200
    check(!n.contains(sess(1)) && !n.contains(hlth(1)) && !n.contains(sess(2)) && !n.contains(sess(3)) && !n.contains(hlth(3)), "startup.oldestRemoved")
    check(n.contains(sess(4)) && n.contains(sess(5)) && n.contains(sess(6)) && n.contains(hlth(6)), "startup.newestKept")
    check(n.contains("capture-attempt-health.json") && n.contains("notes.txt") && n.contains("capture-attempt-session-not-a-uuid.jsonl"), "startup.nonCandidatesKept")
    check(h.rotatedSessions == 3 && h.rotatedFiles == 6 && h.rotatedBytes == 3 * 12_300 && h.rotationFailures == 0, "startup.counters")
    check(h.persisted == 5 && !h.disabled && h.dropped == 0, "startup.journaling")
    check(h.bytes == total(d) - 5000, "startup.bytesMatchOwnedDisk")
    check(before - total(d) < 3 * 12_300, "startup.onlyRotatedRemoved")
}
// 3. no rotation needed at startup when old sessions <= max/2.
do {
    let d = dir("small"); put(d, sess(1), 1000, ageSeconds: 100); put(d, hlth(1), 200, ageSeconds: 100)
    let j = CaptureAttemptJournal(root: d, maxBytes: 100_000, clock: clock); fill(j, 3); let h = j.healthSnapshot()
    check(names(d).contains(sess(1)) && h.rotatedSessions == 0 && h.rotatedFiles == 0, "small.untouched")
}
// 4. mid-session: hitting the cap rotates instead of disabling; total stays <= cap.
do {
    let d = dir("mid"); let cap = 60_000
    for i in 1...2 { put(d, sess(i), 13_000, ageSeconds: Double(500 - i)); put(d, hlth(i), 300, ageSeconds: Double(500 - i)) }
    let j = CaptureAttemptJournal(root: d, maxBytes: cap, clock: clock)
    fill(j, 1); check(j.healthSnapshot().rotatedSessions == 0, "mid.noStartupRotation")
    fill(j, 150); let h = j.healthSnapshot()  // Run-r1 used 80 events: too few to reach the cap (test-side)
    print("mid: persisted", h.persisted, "bytes", h.bytes, "rotated", h.rotatedSessions)
    check(!h.disabled && h.dropped == 0 && h.persisted == 151, "mid.keptJournaling")
    check(h.rotatedSessions >= 1 && !names(d).contains(sess(1)), "mid.rotatedOldest")
    check(total(d) <= cap && h.bytes == total(d), "mid.underCap")
}
// 5. this session alone exceeds the cap -> disabled(capacity) after all earlier sessions are gone.
do {
    let d = dir("own"); let cap = 20_000; put(d, sess(1), 3000, ageSeconds: 100); put(d, hlth(1), 200, ageSeconds: 100)
    let j = CaptureAttemptJournal(root: d, maxBytes: cap, clock: clock); fill(j, 200); let h = j.healthSnapshot()
    check(h.disabled && h.lastFailure == "capacity" && h.dropped > 0 && h.persisted > 0, "own.disabledCapacity")
    check(!names(d).contains(sess(1)) && h.rotatedSessions == 1, "own.earlierRemovedFirst")
    check(total(d) <= cap, "own.underCap")
    check(h.submitted == h.persisted + h.dropped, "own.accounting")
}
// 6. tie on modification date -> UUID order; session with only a health receipt rotates too.
do {
    let d = dir("tie"); let cap = 20_000
    put(d, sess(7), 6000, ageSeconds: 200); put(d, sess(3), 6000, ageSeconds: 200); put(d, hlth(9), 500, ageSeconds: 300)
    try! fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: d.appendingPathComponent(sess(7)).path)
    try! fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: d.appendingPathComponent(sess(3)).path)
    try! fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: d.appendingPathComponent(hlth(9)).path)
    let j = CaptureAttemptJournal(root: d, maxBytes: cap, clock: clock); fill(j, 1)
    let n = names(d)  // owned 12500 > 10000: remove 9 (500) -> 12000, then 3 (UUID ...03 < ...07) -> 6000
    check(!n.contains(hlth(9)) && !n.contains(sess(3)) && n.contains(sess(7)), "tie.order")
}
// 7. the current session's own files are never candidates.
do {
    check(CaptureAttemptJournal.sessionID(inFileName: sess(5)) == UUID(uuidString: sid(5)), "name.session")
    check(CaptureAttemptJournal.sessionID(inFileName: hlth(5)) == UUID(uuidString: sid(5)), "name.health")
    check(CaptureAttemptJournal.sessionID(inFileName: "capture-attempt-health.json") == nil, "name.shared")
    check(CaptureAttemptJournal.sessionID(inFileName: "capture-attempt-session-.jsonl") == nil, "name.empty")
    check(CaptureAttemptJournal.sessionID(inFileName: "capture-attempt-session-\(sid(5)).json") == nil, "name.wrongExt")
    let d = dir("self"); let j = CaptureAttemptJournal(root: d, maxBytes: 9_000, clock: clock); fill(j, 40)
    let mine = j.healthSnapshot().sessionID
    check(names(d).contains("capture-attempt-session-\(mine.uuidString).jsonl") && j.healthSnapshot().rotatedSessions == 0, "self.notRotated")
}
// 8. fire delay (sliced enum).
do {
    let suite = "r25-host-test-\(UUID().uuidString)"; let ud = UserDefaults(suiteName: suite)!
    check(A2GroupR25FireDelay.load(ud) == (0, true), "delay.missing")
    for v in [0, 2, 10, 32] { ud.set(v, forKey: A2GroupR25FireDelay.key); check(A2GroupR25FireDelay.load(ud) == (UInt32(v), true), "delay.valid\(v)") }
    for v: Any in [33, 34, -2, "10", 10.5] { ud.set(v, forKey: A2GroupR25FireDelay.key); check(A2GroupR25FireDelay.load(ud) == (0, false), "delay.invalid\(v)") }
    ud.removeObject(forKey: A2GroupR25FireDelay.key); A2GroupR25FireDelay.store(33, ud); check(ud.object(forKey: A2GroupR25FireDelay.key) == nil, "delay.storeRejects")
    A2GroupR25FireDelay.store(12, ud); check(A2GroupR25FireDelay.load(ud) == (12, true), "delay.storeRoundTrip")
    check(A2GroupR25FireDelay.choices == Array(0...32), "delay.choices1ms")
    check(A2GroupR25FireDelay.wireTag(3123, delay: 0) == 3123 && A2GroupR25FireDelay.wireTag(3123, delay: 12) == 3135, "delay.wireTag")
    check(A2GroupR25FireDelay.wireTag(UInt32.max - 1, delay: 2) == nil && A2GroupR25FireDelay.wireTag(UInt32.max - 2, delay: 2) == UInt32.max, "delay.overflow")
    check(A2GroupR25FireDelay.wireTag(100, delay: 3) == 103 && A2GroupR25FireDelay.wireTag(100, delay: 33) == nil, "delay.oneMsAndMax")
    ud.removePersistentDomain(forName: suite)
}
// 9. R26 automatic timing table and mode handling.
do {
    func a(_ s: Double) -> UInt32? { A2GroupR26FireTiming.automaticDelay(exposureSeconds: s) }
    check(a(1.0/30) == 0 && a(1.0/45) == 0 && a(0.022) == 0 && a(0.5) == 0, "auto.slowIsR24")
    check(a(1.0/50) == 1, "auto.1_50")
    check(a(1.0/60) == 2 && a(0.0167) == 2, "auto.1_60")
    check(a(1.0/80) == 5, "auto.1_80")
    check(a(1.0/100) == 8, "auto.1_100")
    check(a(1.0/125) == 10 && a(1.0/250) == 10 && a(1.0/8000) == 10, "auto.fast")
    check(a(.nan) == nil && a(0) == nil && a(-1) == nil && a(.infinity) == nil, "auto.invalidExposure")
    var last: UInt32 = 99; var monotone = true
    for us in stride(from: 100, through: 40000, by: 50) { let v = a(Double(us) / 1e6)!; if v > last { monotone = false }; last = v; if !A2GroupR25FireDelay.valid(v) || v > 16 { monotone = false } }
    check(monotone, "auto.monotoneValidBounded")
    check(A2GroupR26FireTiming.validMode(-1) && A2GroupR26FireTiming.validMode(0) && A2GroupR26FireTiming.validMode(16), "mode.valid")
    check(!A2GroupR26FireTiming.validMode(-2) && !A2GroupR26FireTiming.validMode(1) && !A2GroupR26FireTiming.validMode(18), "mode.invalid")
    let suite = "r26-host-test-\(UUID().uuidString)"; let ud = UserDefaults(suiteName: suite)!
    check(A2GroupR26FireTiming.load(ud) == (-1, true), "mode.missingIsAuto")
    ud.set(8, forKey: A2GroupR26FireTiming.modeKey); check(A2GroupR26FireTiming.load(ud) == (8, true), "mode.fixed8")
    ud.set(-1, forKey: A2GroupR26FireTiming.modeKey); check(A2GroupR26FireTiming.load(ud) == (-1, true), "mode.auto")
    ud.set(3, forKey: A2GroupR26FireTiming.modeKey); check(A2GroupR26FireTiming.load(ud) == (-1, false), "mode.oddInvalid")
    ud.set("x", forKey: A2GroupR26FireTiming.modeKey); check(A2GroupR26FireTiming.load(ud) == (-1, false), "mode.typeInvalid")
    ud.removePersistentDomain(forName: suite)
    check(A2GroupR26FireTiming.resolve(mode: -1, exposureSeconds: 1.0/125) == 10 && A2GroupR26FireTiming.resolve(mode: 6, exposureSeconds: .nan) == 6, "resolve.modes")
    check(A2GroupR26FireTiming.resolve(mode: -1, exposureSeconds: .nan) == nil && A2GroupR26FireTiming.resolve(mode: 5, exposureSeconds: 0.01) == nil, "resolve.nil")
    check(A2GroupR26FireTiming.label(-1) == "自動" && A2GroupR26FireTiming.label(0) == "固定 0 ms" && A2GroupR26FireTiming.label(12) == "固定 +12 ms", "labels")
    check(A2GroupR26FireTiming.apiLagSeconds == 0.006, "apiLag6ms")
    check(!A2GroupR26FireTiming.validMode(Int.max) && !A2GroupR26FireTiming.validMode(Int(UInt32.max) + 1) && !A2GroupR26FireTiming.validMode(Int.min), "mode.hugeRejectedNoCrash")
    let suite2 = "r27-host-test-\(UUID().uuidString)"; let ud2 = UserDefaults(suiteName: suite2)!
    ud2.set(Int.max, forKey: A2GroupR26FireTiming.modeKey); check(A2GroupR26FireTiming.load(ud2) == (-1, false), "mode.hugeStoredInvalid")
    ud2.set(true, forKey: A2GroupR26FireTiming.modeKey); check(A2GroupR26FireTiming.load(ud2).storedValueValid == false || A2GroupR26FireTiming.load(ud2).mode == 1, "mode.boolStored")
    ud2.removePersistentDomain(forName: suite2)
}
// 10. R28v2 keep-warm bounds (constants only; the CameraModel path needs a device).
check(A2GroupR28KeepWarm.maximumPerPhysicalSession == 2 && A2GroupR28KeepWarm.minimumRemainingSlots == 1 && A2GroupR28KeepWarm.minimumIdleMarginSeconds == 2.5, "r28.bounds")
check(A2GroupR29AutoRetry.maximumWaitSeconds == 3.0 && A2GroupR29AutoRetry.pollMilliseconds == 50 && A2GroupR29AutoRetry.statusText != A2GroupR29AutoRetry.abandonedText, "r29.constants")
print("PASSED \(passes)/\(passes + failures.count)")
let report: [String: Any] = ["passed": passes, "failed": failures]
try! JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
exit(failures.isEmpty ? 0 : 1)
