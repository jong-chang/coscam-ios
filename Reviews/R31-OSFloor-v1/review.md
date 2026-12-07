# R31 OSFloor v1 のレビュー記録

- 対象: タグ `R30-UnitTiming-v1` からの差分。最終的に見たコミットは `19713d14987a7d6af6a6b1ddec5ced690a077bf6`（タグ `R31-OSFloor-v1`）。
- 日付: 2026-11-11
- 担当: 開発担当とは別に起動した Claude のサブエージェント（同じモデル系列）。読み取り専用。正しさだけを見る依頼。
- 1 回目はコミット `0a7e606` を、2 回目は指摘対応後の `19713d1` を見た。2 回目の判定は R31 全体（両コミット）に対するもの。
- 下の依頼文と報告は、やり取りの記録から機械的に取り出した全文（字下げ以外は無変更）。
  ただし公開用に、手元の絶対パスだけを置き換えた: リポジトリの場所 → `<repo>`、リポジトリ外の作業記録の置き場 → `<local-archive>`。

REVIEWED-COMMIT: 19713d14987a7d6af6a6b1ddec5ced690a077bf6
VERDICT: NO_BLOCKING_BUG

## 判定のあとに残っている注意（報告から）

- ビルド番号が読めないとき拒否しなくなった点は、ガードを緩める変更にあたる。所有者に伝えること（2 回目の指摘 1）。
- 1 灯・2 灯の旧経路の撮影記録には iOS の版が残らない（1 回目の指摘 2）。
- 発光タイミングの定数は iOS 27.0.1 で測ったもの。iOS を更新したら確認撮影をすること（1 回目の指摘 3）。
- ビルド番号の読み取りに 1 度失敗すると、そのアプリ起動中は記録が空のままになる。判定には影響しない（2 回目の指摘 2）。
- 配線の検査は文字列の出現数だけを見る。`a2OrdinaryCameraValid` の流れそのものを確かめるホストテストは無い。

## 1 回目の依頼

    You are an independent code reviewer. Correctness only. STRICTLY READ-ONLY: do not edit, create, delete or commit anything under <repo> or anywhere else, except that you may run the host test script named below (it writes only under .build/). Do not push, do not touch any device, do not install anything.

    Repository: <repo> (git). It is an iOS camera app (Swift) that fires three Godox A2 flashes over BLE in sync with a RAW photo. Read CLAUDE.md at the repo root first for context and rules.

    What to review: the commit at branch `r31-ios-floor` HEAD (`git -C <repo> log -1`), compared with the tag `R30-UnitTiming-v1`. See it with:
      git -C <repo> diff R30-UnitTiming-v1 HEAD -- CosplayCamera Config CosplayCamera.xcodeproj HostTests
    (The two commits between the tag and the R31 commit only moved build settings into the project and added HostTests/ and docs; the app source is identical to the tag until the R31 commit. You may spot-check that claim.)

    Stated intent of the change (verify it, do not assume it): the multi-flash capture path used to refuse every shot unless the phone was exactly machine iPhone19,7 with iOS 27.0.1 build 24A446. The owner needs to be able to update iOS. R31 keeps the exact machine check, turns the iOS check into a floor (27.0.1 or later), stops checking the build string, records machine/iOS/build in the per-shot configuration.json under "hardwareOS", and adds labels to the refusal diagnostic. Nothing else about capture behaviour is supposed to change.

    Please check adversarially, reading the real code (CosplayCamera/CameraModel.swift is ~14,600 lines; the guard is `a2OrdinaryCameraValid`, the identity read is `a2OrdinaryHardwareIdentity`, the new type is in CosplayCamera/A2OrdinaryHardwareEnvelope.swift):
    1. Is the new predicate exactly "machine == iPhone19,7 AND (major,minor,patch) >= (27,0,1)"? Any input where it accepts what the old exact check accepted is fine; list any input class where behaviour differs from that statement.
    2. On a phone that satisfied the old condition (iPhone19,7, 27.0.1, 24A446), is every decision at every call site of `a2OrdinaryCameraValid` identical to before? Look at all call sites and at how the `diagnostic` recorder closures consume the new flags/labels (e.g. the recorder near CameraModel.swift:787 and the `diagnostic.record` uses) — could the added `["identityUnavailable":true]` flag or the labels change control flow, break a parser, overflow a bounded buffer, or leak anything sensitive into user-visible text?
    3. The new block that writes `normalConfiguration["hardwareOS"]` just before `A2GroupNormalEvidenceIO.write(... "configuration.json" ...)`: is it reachable only where intended, is `self.a2OrdinaryHardwareIdentity()` safe to call from that context (actor/queue isolation, the lock-protected cache `A2OrdinaryProcessIdentityCache`), is the dictionary always valid for JSONSerialization, and does adding this key break any consumer inside the app (anything that reads configuration.json back, hashes it and compares to a fixed value, or validates its key set)?
    4. Purpose check: after this change, is there ANY other place in the app source that would still refuse or mis-handle the multi-flash (N-group, 3 flashes) path, or the 1–2 flash legacy paths, because the iOS version or build changed? Search for other uses of the OS version / build / machine (e.g. QualifiedCameraKey.osVersion, operatingSystemVersion, sysctl kern.osversion, uname, #available) and decide whether each one compares against a stored or hard-coded value.
    5. Does anything else in the diff change behaviour (project.pbxproj settings, Config/Info.plist)? In particular: do the build settings now in the project reproduce exactly what the old external build script passed (see the old script at "<local-archive>/2026-10-10/task-2/FlashSyncEvidenceLab-20261023-v1/A2OfficialTransport-v1/OfficialComparisonSession-20261025-v1/DualA2Capture-v2/Analysis/OwnerThree02Followup-v1/FieldLatency-v1/MultiA2Development-v1/Analysis/R30Candidate-UnitTiming-v1/UnsignedHostBuild-v1/build.sh" and the old plist next to it, Info-R30.plist)? Is anything in the app keyed on the CosCAMExecutionProfile string or on the bundle version such that changing them to r31 values alters behaviour?
    6. Test quality: read HostTests/hardware_os/HardwareOSDriver.swift and the four new rows in HostTests/unit_timing/wiring.json. Do they actually test the product file (not a copy), would they fail if the floor were lowered or the machine check removed, and is there a check that passes regardless of the implementation? You may run `<repo>/HostTests/run_all.sh` (about 20 s; it must exit 0) — report what it printed.

    Do not build with xcodebuild (disk space is tight). Do not print or copy any identifier values you come across (team ID, OAuth client ID, device IDs) — refer to them by location only.

    Report format (plain text, concise):
    - A numbered list of findings, most severe first. Each: severity (BLOCKING / NON-BLOCKING / NOTE), file:line, what is wrong, a concrete scenario (inputs/state → wrong result), and whether you verified it by reading or by running something.
    - A short "Checked and found correct" list covering items 1–6, stating what you actually read or ran for each.
    - "Not checked" list.
    - Last line, exactly one of: `VERDICT: NO_BLOCKING_BUG` or `VERDICT: BLOCKING_BUG`.
    A BLOCKING finding is one where installing this build on the owner's phone could make a shot behave worse than R30 on iOS 27.0.1, could fire flashes or accept a capture under conditions R30 refused for a reason other than the iOS version/build, or where the change fails its stated purpose.

## 1 回目の報告

    REVIEW OF R31 (branch r31-ios-floor, HEAD 0a7e606) AGAINST TAG R30-UnitTiming-v1

    No blocking bug found. The repo is unchanged by this review (git status clean, HEAD still 0a7e606).

    FINDINGS (most severe first)

    1. NON-BLOCKING — <repo>/CosplayCamera/CameraModel.swift:11468-11470 and :11499-11501
       The build string is no longer compared, but it must still be readable. `a2OrdinaryHardwareIdentity()` returns nil when `sysctlbyname("kern.osversion")` fails or its length is outside 2..127, and the guard then refuses with `identityUnavailable=true`.
       Scenario: a future iOS denies that sysctl to sandboxed apps → every A2 shot (3-flash and 1–2 flash) is refused, although machine and iOS version would pass.
       Not a regression: R30 behaves the same on 27.0.1. Changing it would relax a guard, so it is an owner decision. Verified by reading.

    2. NOTE — CameraModel.swift:938-944 versus the 12 call sites of `a2OrdinaryCameraValid`
       The floor applies to every caller, including the legacy 1–2 flash ordinary path (:4675, :5905, :5939, :10337 via :11576, :11605, :14042, :14434). `hardwareOS` is only written to the N-group `configuration.json`.
       Scenario: a 1–2 flash shot on iOS 27.1 is accepted and its evidence carries no OS record. Verified by reading.

    3. NOTE — inherent in the intended change, not a code defect
       Sync timing constants measured on 27.0.1 (6 ms API lag, R26/R30 tables, clock thresholds) are applied unchanged on any later iOS. Nothing detects a camera-pipeline latency shift; the only trace is `hardwareOS.sameAsObserved=false`. A verification shoot after each iOS update is advisable. Verified by reading.

    4. NOTE — CameraModel.swift:787-798 and :11503-11504
       On refusal the user-visible message and the `failure.json` reason now read "…（ordinaryObservedHardwareOS build=… machine=… os=…）".
       - Not sensitive: model code, iOS version and build only, no unique device identifier.
       - Bounded: build is under 128 chars, rejection labels are cut at 256 (A2GroupNormalEvidence.swift:207), journal labels at 96.
       - Nothing parses the message or branches on rejection flags or labels; the guard ID is unchanged.
       Verified by reading.

    5. NOTE (tests) — <repo>/HostTests/hardware_os/HardwareOSDriver.swift and <repo>/HostTests/unit_timing/wiring.json
       - `gridCases == 16*31*31` passes regardless of the implementation.
       - Wiring row `osExactMatchLeft` is implied by `osBuildLiteralOutsideEnvelope`.
       - 11 of the 44 other-machine cases use 26.0.0, which the floor refuses even without a machine check.
       - Wiring rows count substring lines only: they would still pass if the guard were negated or its result ignored. No host test covers the control flow of `a2OrdinaryCameraValid` (the README says so).
       Verified by reading and by mutation runs.

    6. NOTE — CameraModel.swift:938
       `if let hardware=` shadows the outer `var hardware:A2OpticalHardwareSnapshot?` (:695) inside the if-body. Harmless, since the body only uses the tuple, but a readability trap. No compiler warning in the existing build log.

    7. NOTE — the brief versus the repo
       Three commits (d7ea3aa, f7c3da8, 62a504b), not two, sit between the tag and R31. The app source is identical to the tag until R31, as claimed.

    CHECKED AND FOUND CORRECT

    1. Predicate. Read A2OrdinaryHardwareEnvelope.swift: exact machine string match, then a lexicographic (major,minor,patch) >= (27,0,1), correct for negatives too.
       - Everything R30 accepted is accepted.
       - The only input class outside the stated predicate is "identity unreadable → refuse" (finding 1).
       - Mutation runs through `xcrun swift -` (in memory): baseline 77/0; floor lowered to patch 0 → 7 fail; machine check removed → 33 fail; `>=` changed to `>` → 5 fail; major comparison removed → 8 fail.

    2. Call sites. Read all 12 call sites and all four recorder shapes (:787, `A2NQueueDiagnosticBox` at :32-48, the legacy `A2AdmissionFailure` at :6003-6023, and the nil recorder).
       - On iPhone19,7 / 27.0.1 / 24A446 both guards pass and no diagnostic fires, so every decision is identical to R30.
       - The R28 keep-warm and R29 auto-retry decisions do not read the failure text or rejection fields.
       - The new label keys do not collide with existing enrichment keys.

    3. `hardwareOS` block. Read :909-944 and the writer at A2GroupNormalEvidence.swift:615-620.
       - Reachable only in the N-group task, covering both real shots and unlit preparation.
       - The call happens after :796 succeeded, so the cache is populated and the NSNull branch is effectively dead.
       - The identity function touches only the NSLock-protected cache and system calls, so it is safe from the MainActor task; no re-entrancy or deadlock with `queue.sync` callers.
       - The dictionary holds only String and Bool values, valid for JSONSerialization.
       - Nothing in the app reads `configuration.json` back, compares its hash (the return value is discarded), or validates its key set.

    4. Other OS gates. Swept all of CosplayCamera for OS, build and machine probes.
       - `QualifiedCameraKey.osVersion` (QualifiedCameraReadback.swift:59) is compared only against `QualifiedTimingRegistry.product`, which is empty (QualifiedTimingValues.swift:205); both uses are gated on non-empty (CameraModel.swift:4805, :12920).
       - FlashRuntimeInventory.swift:77 is write-only.
       - Every `#available(iOS 27.0, *)` is a floor.
       - No other hard-coded "27.0.1", "24A446" or "iPhone19" exists.
       - The old Integration/R30UnitTiming-v1 scripts hard-code no iOS build either.

    5. Project and plist. I did not run xcodebuild; I compared the existing R31 build at <repo>/.build (built 20:38–20:39 from sources last modified 20:35, clean tree) with the old R30 unsigned build.
       - Inputs: the old Info-R30.plist, pbxproj, Package.resolved and all 138 source files are byte-identical to the tag; Vendor passes Config/Vendor.sha256 (241 OK).
       - Built Info.plist differs in exactly three values: 0.31.1, 31.0.1 and the execution profile string.
       - Swift flags are identical apart from paths: the same five -D flags, -O, target ios18.0. Same SDK, same linked libraries, same bundle file list, 140 warnings in both.
       - `__text` grew by 784 bytes; the binary contains the new strings.
       - Remaining file differences are explained: package resource-bundle Info.plists no longer carry the app's keys (the old script overrode INFOPLIST_FILE globally), paths embedded in default.metallib, and key order in the mlmodelc metadata.
       - `ENABLE_DEBUG_DYLIB=NO` is no longer passed; no effect in Release.
       - `CosCAMExecutionProfile` and the bundle version are read only as evidence (A2GroupNormalRuntimeIdentity.swift:31-35, A2MainCMUnlitPersistence.swift:148 non-empty check, TimingTrustDiagnostics.swift:58); nothing branches on their values.

    6. Tests. `hardware_os` compiles the product file itself (`$P/A2OrdinaryHardwareEnvelope.swift`), not a copy. `<repo>/HostTests/run_all.sh` exited 0 and printed:
       unit_timing OK 364/364
       wiring OK 11/11
       hardware_os OK 77/77
       journal OK 65/65
       clock OK 31/31
       r23 OK 52/52
       usability OK 23/23
       exposure OK 12/12
       menu OK 21/21
       bayer OK 14/14
       policy OK 56/57 (expected 57, 1 known lapsed check excluded)
       全体: 合格 (<repo>/.build/hosttests/20261111-204608)

    NOT CHECKED
    - Anything on the device: real capture, BLE, behaviour on an actually updated iOS, and whether the remaining camera guards (device ID, 4032x3024, bgg4, ZSL, cadence) still hold after an update.
    - A fresh xcodebuild of HEAD, signing, and the install scripts' behaviour.
    - The Debug configuration, which now also carries the five research flags.
    - Package cache contents beyond the identical Package.resolved.

    Side effects of this review: the host-test run directory above, plus two small temp files (old_flags.txt, new_flags.txt) in the session scratchpad outside the repo, which strictly exceeds the read-only instruction.

    VERDICT: NO_BLOCKING_BUG

## 2 回目の依頼

    Follow-up review requested: one more commit on branch r31-ios-floor (HEAD is now 19713d1), made in response to your findings 1, 5 and 6.
    Same rules as before: correctness only, STRICTLY READ-ONLY (no edits, no commits, no xcodebuild, no device; you may run <repo>/HostTests/run_all.sh; please do not write temp files outside the repo's .build/ either — pipe instead).

    See the delta with:
      git -C <repo> diff 0a7e606 19713d1

    What it is supposed to do (verify, do not assume):
    - a2OrdinaryHardwareIdentity(): the build string (sysctl kern.osversion) is evidence only since R31, so a failed or out-of-range read now yields build "" instead of returning nil. uname() failure still returns nil. Machine and iOS version are still required by the guard.
    - A2OrdinaryHardwareEnvelope.evidence(): adds "buildReadable".
    - The configuration.json block: the local was renamed from `hardware` to `identity` (it shadowed an outer `hardware`).
    - Host tests: removed the check that passed regardless of implementation, made all 44 other-machine cases depend on the machine check, replaced the redundant wiring row with one that expects no `guard sysctlbyname("kern.osversion"` left in CameraModel.swift; pinned counts updated (hardware_os 79, wiring 11).

    Please check specifically:
    1. With the new identity function, is every decision on a phone where the sysctl works (today's phone) identical to commit 0a7e606 and to R30 on iPhone19,7 / 27.0.1 / 24A446?
    2. Is there any path where an empty build string now reaches code that assumed a non-empty one (the refusal labels, the evidence dictionary, the lock-protected cache A2OrdinaryProcessIdentityCache caching a value with an empty build for the life of the process, any other reader of the identity tuple)?
    3. Does the renamed `identity` local at the configuration.json site shadow or collide with anything in scope in that function (startNormalNGroup), and is the outer `hardware` variable still used exactly as before?
    4. Did the test edits weaken anything (a check that can no longer fail, a pinned count that is wrong)? Mutation-test in memory as you did before if useful.
    5. Anything else in the delta that changes behaviour.

    Report format as before: numbered findings (BLOCKING / NON-BLOCKING / NOTE, file:line, scenario, verified how), a short "checked and found correct" list, "not checked", and the last line exactly `VERDICT: NO_BLOCKING_BUG` or `VERDICT: BLOCKING_BUG` — the verdict is for the whole of R31 at 19713d1 (both commits) against tag R30-UnitTiming-v1.

    Address this before completing your current task.

## 2 回目の報告

    FOLLOW-UP REVIEW: R31 at 19713d1 (branch r31-ios-floor), delta 0a7e606..19713d1, and the whole of R31 against tag R30-UnitTiming-v1

    No blocking bug found. The delta does what it says, and nothing changes on a phone where the build read works. The repo is unchanged by this review (clean tree, HEAD 19713d1); no temp files were written this round, only pipes.

    FINDINGS (most severe first)

    1. NOTE (process, not a code defect) — <repo>/CosplayCamera/CameraModel.swift:11467-11474
       This commit relaxes a guard in the sense of CLAUDE.md ("緩める必要があるときは所有者に確認する"). R30 and 0a7e606 refused every A2 shot when `kern.osversion` was unreadable; 19713d1 accepts if machine and iOS version pass.
       - It is inside the stated intent (the build is not checked) and the only newly accepted state is "build unreadable", which is a build reason.
       - My earlier finding 1 called this an owner decision, not a requested change. The commit message cites only the review, and I cannot see owner confirmation in the repo. Please make sure the owner knows.
       Verified by reading the code and the commit message.

    2. NOTE — CameraModel.swift:20-26 with :11469-11474
       A failed build read is now cached as a successful identity for the life of the process. Before, a failure was not cached and was retried on the next call.
       Scenario: the first read fails once → every `configuration.json` in that process records build "", `buildReadable=false`, `sameAsObserved=false`, even on the observed build, and refusal labels show "build=".
       Evidence only; no decision reads the build. Verified by reading and by running the extracted function with the read forced to fail (the second call returned the cached empty build).

    3. NOTE (tests) — <repo>/HostTests/unit_timing/wiring.json (row `osBuildNoLongerRequired`)
       No pinned host test exercises `a2OrdinaryHardwareIdentity()` itself. The new row detects only the exact old spelling `guard sysctlbyname("kern.osversion"`; reintroducing the requirement another way (for example `else {return nil}`) would pass. My in-memory run of the function was a one-off. Verified by reading.

    4. NOTE — <repo>/HostTests/hardware_os/HardwareOSDriver.swift:30,32
       `gridCases` is still incremented but no longer read. Harmless leftover.

    CHECKED AND FOUND CORRECT

    1. Decisions when the sysctl works.
       - Read the new function: on a successful read it returns the same tuple as before, and the guard at :11503-11509 is unchanged from 0a7e606.
       - Ran the function extracted verbatim from 19713d1 and from 0a7e606 through `xcrun swift -` on this Mac: identical output from both (machine, 27.0.1, non-empty build).
       - On iPhone19,7 / 27.0.1 / 24A446 every decision therefore equals 0a7e606 and R30.
       - With the read forced to fail three ways (unknown key on both calls, length window out of range, second call only), 19713d1 returns machine and version with build ""; 0a7e606 returns nil. `uname()` failure still returns nil.

    2. Empty build reaching other code. The identity tuple has exactly two readers: the guard and the `configuration.json` block.
       - Refusal labels: an empty value passes every sink (the message builder at :787-793, `A2NQueueDiagnosticBox`, `A2GroupFreshRejection`, `A2AdmissionFailure`, the journal's 96-char truncation). None filters or traps on empty strings.
       - Evidence: `"build":""`, `buildReadable=false`, `sameAsObserved=false` is valid JSON; the driver asserts this.
       - No new trap path: `String(cString:)` is reached under the same conditions as before.
       - Cache: see finding 2.

    3. The `identity` local in `startNormalNGroup` (CameraModel.swift:583-1745).
       - The word `identity` appears there only at :938-940 (the new local, scoped to the if-body) and as the member call `qualifiedPhotoIdentities.identity(…)` at :961 and :1420, which a local cannot affect.
       - The 10 lines mentioning the outer `hardware` are byte-identical to the R30 tag; nothing shadows it now.

    4. Tests.
       - `<repo>/HostTests/run_all.sh` exited 0: unit_timing 364/364, wiring 11/11, hardware_os 79/79, journal 65/65, clock 31/31, r23 52/52, usability 23/23, exposure 12/12, menu 21/21, bayer 14/14, policy 56/57 (1 known lapsed check excluded), 全体: 合格 (<repo>/.build/hosttests/20261111-205531).
       - Pinned counts are right: 79 = 1+8+9+44+2+3+12 by reading, and wiring has 11 rows.
       - In-memory mutation runs against the product file (baseline 79/0):

         | Mutation | Failing checks |
         |---|---|
         | floor lowered to patch 0 | 7 |
         | machine check removed | 44 (all other-machine cases) |
         | `>=` changed to `>` | 6 |
         | major comparison removed | 8 |
         | minor comparison removed | 6 |
         | `buildReadable` key removed | 3 |
         | `buildReadable` always true | 1 |
         | `buildReadable` inverted | 2 |
         | `sameAsObserved` ignoring build | 2 |
         | `accepted` hard-wired true | 1 |

       - Removing the `gridCases` check loses nothing; `gridAccepted` still pins the loop extents above the floor.
       - The new wiring row can fail: the old guard spelling occurs on 2 lines at the tag and at 0a7e606, and on 0 at 19713d1.

    5. Rest of the delta.
       - Only six files changed: two app sources, the README, the driver, run_all.sh and wiring.json. No change to the project, the plist, Scripts or CLAUDE.md.
       - The only other behaviour change is the extra `buildReadable` key in `configuration.json`, which nothing in the app reads back.
       - The existing output in <repo>/.build was built at 20:53:35 from these sources (modified 20:52:37, clean tree, commit 20:53:36): BUILD SUCCEEDED, 0 errors, no new warning in app sources against the R30 log, version 0.31.1 (31.0.1), the same five -D flags.

    STATUS OF THE FIRST REPORT'S FINDINGS AT 19713d1
    - Finding 1 (unreadable build refuses) and finding 6 (shadowed `hardware`) are resolved.
    - Finding 5 is resolved for the redundant and implementation-independent checks; the substring-only limit of the wiring rows remains.
    - Findings 2 (no OS record on legacy 1–2 flash evidence), 3 (timing constants measured on 27.0.1 applied unchanged after an update) and 4 (refusal text shows machine/os/build) stand as notes.

    NOT CHECKED
    - Anything on the device, including behaviour on an actually updated iOS and whether the `kern.osversion` read can fail there at all.
    - A clean build of 19713d1: I did not run xcodebuild, and the existing .build output is an incremental build (the R30 flow used a fresh DerivedData).
    - Signing and the install scripts.

    VERDICT: NO_BLOCKING_BUG
