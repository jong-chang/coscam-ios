#!/usr/bin/env python3
"""R22 host policy checks (source + clock regression). No device."""
import json, hashlib, sys
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
PROJ = ROOT / "Project/CosplayCamera"
checks = []
ok = True

def chk(name, cond, detail=None):
    global ok
    ok &= bool(cond)
    checks.append({"check": name, "passed": bool(cond), "detail": detail})

cm = (PROJ / "CameraModel.swift").read_text()
co = (PROJ / "A2GroupCoordinator.swift").read_text()
lane = (PROJ / "A2GroupPeripheralLane.swift").read_text()
cv = (PROJ / "CameraView.swift").read_text()


chk("P0: banner hard-lock string removed from CameraModel",
    "多灯は今回の検証設定（主1×・Bayer RAW・M1/30・ISO100・WB3200 K）に合わせてください" not in cm)
chk("P0: normalNCameraCaptureEligible present", "normalNCameraCaptureEligible" in cm)
chk("P0: requestCurrent uses CaptureEligible not ConfigurationMatches",
    "self.normalNCameraCaptureEligible" in cm and
    "current==selection && self.normalNCameraConfigurationMatches" not in cm)
chk("P2: mid-session messaging re-sync not end",
    "設定変更後は同期を取り直します" in cm and "設定変更時は接続を終了します" not in cm)
chk("P2: stateSemanticChanged warm re-sync status",
    "設定変更を反映しました。同期の安定を待っています" in cm)
# controlButton action must keep warm; lens/flash/settings sheets may still retire (intentional).
_i = cv.find("private func controlButton")
_head = cv[_i:_i+900] if _i >= 0 else ""
chk("P2: CameraView controlButton does not retire warm",
    "keep warm across ISO/SS/WB" in _head and
    "retireWarmBeforeControl" not in _head.split("} label:", 1)[0])
chk("P2: CameraView keeps explicit stop button",
    'Button("接続を終了")' in cv and "retireWarmBeforeControl()" in cv)

chk("P3: qualityNotReady bounded retry present",
    "retryBudgetSeconds=2.0" in cm and "同期の安定を待っています…" in cm)
chk("P3: no threshold relaxation markers",
    "maximumResidualSpanMilliseconds = 10.0" in (PROJ/"A2ClockProjection.swift").read_text())
chk("P4: delayed-delivery keys in refusal allowlist",
    "a2ClockDelayedDeliveryCandidates" in co and "a2ClockRawResidualSpanMs" in co and
    "recent_a2ClockDelayedDeliveryCandidates" in co)
chk("P5: FEC8 observation-only note (no gate)",
    "charge-ready / recycle-signal investigation" in lane and "do NOT gate shutter" in lane)
chk("clock: R21 exclusion still present",
    "delivery-delayed sample exclusion" in (PROJ/"A2ClockProjection.swift").read_text() or
    "DelayedDelivery" in (PROJ/"A2ClockProjection.swift").read_text() or
    "a2ClockDelayedDeliveryExcluded" in (PROJ/"A2ClockProjection.swift").read_text())

chk("R22v2: observation timeout clears activeRunID",
    "observationTimedOut=true" in cm and
    "if warm.activeRunID == record.context.runID {warm.activeRunID=nil}" in cm)
chk("R22v2: canRequest allows stopRequested escape",
    "warm.activeRunID==nil || warm.stopRequested" in cm and
    "normalNWarmSavedPhotoGenuinelyInFlight" in cm)
chk("R22v2: inFlight guards apiEntered until observationTimedOut",
    "observationTimedOut" in cm and "GenuinelyInFlight" in cm and
    "completeNormalNWarmPhysicalRetirement(warm)" in cm)
chk("R22v2: thresholds unchanged",
    "maximumResidualSpanMilliseconds = 10.0" in (PROJ/"A2ClockProjection.swift").read_text() and
    "retryBudgetSeconds=2.0" in cm)


# --- R22v3: user settings applied + WB5600 safe lock ---
pol = (PROJ / "A2OpticalPolicy.swift").read_text()
chk("R22v3: warm path no longer forces legacy(thirtieth) profile literal",
    "let profile=A2ExposureProfile.legacy(shutter:.thirtieth)" not in cm and
    "normalNWarmUserExposureProfile()" in cm)
chk("R22v3: usableOrdinary catalog present",
    "static func usableOrdinary" in pol and "fromUIDenominator" in pol)
chk("R22v3: usableOrdinary admits ISO800 and SS250",
    "800" in pol and "twoFifty = 250" in pol and "oneTwentyFive = 125" in pol)
chk("R22v3: requiresWBApplicationObservation is research-only",
    "var requiresWBApplicationObservation: Bool { researchEnvelope }" in pol and
    "whiteBalanceKelvin == 5600" not in [l for l in pol.splitlines() if "requiresWBApplicationObservation" in l][0])
chk("R22v3: applyWhiteBalance observation is research-only",
    "requiresApplicationObservation = a2ResearchEnabled" in cm and
    "temperature == 5600" not in [l for l in cm.splitlines() if "requiresApplicationObservation" in l][0])
chk("R22v3: observation timeout cancels task and clears busy",
    "a2GroupTask?.cancel()" in cm and
    "a2GroupTask=nil" in cm and
    "busy=false" in cm[cm.find("func noteNormalNWarmSavedObservationTimeout"):cm.find("func noteNormalNWarmSavedObservationTimeout")+1200])
chk("R22v3: WB5600 rejection no longer demands a2WBApplication identity",
    "WB5600 Kの反映時刻が未確認" not in cm and
    "WB5600 Kのロック適用を待っています" in cm)
chk("R22v3: mid-session control change re-applies controls",
    "case .iso, .shutter, .aperture, .mode, .brightness, .zoom:" in cm and
    "applyControls(qualifiedParent: nil)" in cm)
chk("R22v3: thresholds still unchanged",
    "maximumResidualSpanMilliseconds = 10.0" in (PROJ/"A2ClockProjection.swift").read_text() and
    "retryBudgetSeconds=2.0" in cm)

# Clock regression: reuse evaluate.py if candidate results exist
clock_eval = Path(__file__).with_name("evaluation.json")
if clock_eval.exists():
    ev = json.loads(clock_eval.read_text())
    chk("clock regression evaluation.passed", ev.get("passed") is True, {"n": len(ev.get("checks",[]))})
else:
    chk("clock regression evaluation.json present", False, "run Tests.swift evaluate.py first")


# --- R22v3b: experimental must not override non-1/30 UI shutter ---
chk("R22v3b: settingsRejection prefers usableOrdinary before experimental",
    "usableOrdinary owns UI shutter" in pol or "R22v3b: usableOrdinary owns UI shutter" in pol)
chk("R22v3b: a2RequestedExposureProfile prefers usableOrdinary",
    "never let experimentalOrdinary" in cm and "guard let shutterCase = A2OpticalShutter.fromUIDenominator" in cm)
chk("R22v3b: usableOrdinary excludes quarter shutter",
    "allowedShutter" in pol and ".quarter" not in pol.split("allowedShutter")[1].split("]")[0])
chk("R22v3b: observation timeout cancel gated by a2GroupRunID",
    "R22v3b: cancel/clear busy only for THIS timed-out run" in cm)
chk("R22v3b: profileVersion 5600 stays v2 without observation",
    "if whiteBalanceKelvin == 5600 { return 2 }" in pol and "requiresWBApplicationObservation ? 2" not in pol)


chk("R22v3c: warm readiness includes ordinaryA2SettingsRejection",
    "R22v3c: warm Take must see the same A2 catalog rejection" in cm)
chk("R22v3c: normalNWarmUserExposureProfile no silent coerce",
    "No silent 1/30 / WB coerce (R22v3c)" in cm)
chk("R22v3c: warm Take aborts when profile nil",
    "guard let profile=self.normalNWarmUserExposureProfile()" in cm)

# --- R22v4: owner usability-first (N-light) + lost-pick fix ---
rails = (PROJ / "CameraAdjustmentRails.swift").read_text()
edge = (PROJ / "CameraEdgeSlider.swift").read_text()
nreadiness = cm[cm.find("private func normalNReadiness("):cm.find("private func normalNDispatchObject(")]
chk("R22v4: N readiness uses normalNA2SettingsRejection (not the 1/2-light ordinary one)",
    "if let reason=normalNA2SettingsRejection {return reason}" in nreadiness and
    "if let reason=ordinaryA2SettingsRejection {return reason}" not in nreadiness)
chk("R22v4: 1/2-light ordinary path still uses strict ordinaryA2SettingsRejection",
    cm.count("if let reason=ordinaryA2SettingsRejection {return reason}") >= 1 and
    "A2OrdinaryCapture.settingsRejection(mainLens:selectedLens == .main" in cm)
chk("R22v4: strict v3c guard strings still present for 1/2-light",
    "A2は主カメラ1倍で撮影してください" in pol and "A2は手動露出にしてください" in pol and "A2はホワイトバランスのオートをOFFにしてください" in pol)
chk("R22v4: warm Take profile comes from the same usability-first decision",
    "return A2OrdinaryCapture.usabilityFirstNGroup(normalNUsabilityInput).profile" in cm and
    "return A2OrdinaryCapture.usabilityFirstNGroup(normalNUsabilityInput).rejection" in cm)
chk("R22v4: usability excluded from profile identity and encoding",
    "private(set) var usability: A2UsabilityRelaxation? = nil" in pol and
    "static func == (l: Self, r: Self) -> Bool" in pol and
    "case shutter, iso, whiteBalanceKelvin, whiteBalanceTint, nominalAperture, flashPower, profileVersion, researchEnvelope }" in pol)
chk("R22v4: snapshot/validators accept the selected usability lens only",
    "lens:CameraLens.a2Usability(profile.usability?.lens ?? .main)" in cm and
    "device.deviceType == lens.deviceType" in cm and
    "device.deviceType == usabilityLens.deviceType" in cm and "guard type == usabilityType" in cm)
chk("R22v4: main lens keeps exact device/format identity",
    'usabilityLens != .main || device.uniqueID=="com.apple.avfoundation.avcapturedevice.built-in_video:0"' in cm and
    "dimensions.width==4032 && dimensions.height==3024 && subtype==875704422" in cm)
chk("R22v4: WB auto skips locked-gain proof only when the run is WB auto",
    "if profile.usability?.whiteBalanceAuto == true { return true }" in cm)
chk("R22v4 (review-1 V2/S1/S3/S4): metered Take never touches the UI selection (no onChange→applyControls race)",
    "assignUISelection: profile.usability?.meteredExposure != true" in cm and
    "        if assignUISelection {\n            stateAssign(.mode(2))" in cm and
    "restoreUsabilityUI" not in cm and "usabilityUIBefore" not in cm)
chk("R22v4 (review-1 S2): relaxation recorded in N result and failure evidence",
    '"usabilityRelaxation":usabilityEvidence],name:"result.json"' in cm and
    '"usabilityRelaxation":usabilityEvidence,"reason":failure' in cm and '"schema":"coscam-N-usability-relaxation-v1"' in cm)
chk("R22v4 (review-1 S5): non-main format keeps 420f subtype",
    "subtype==875704422 && photo.width>0 && photo.height>0" in cm)
chk("R22v4 (review-1 S7): pending pick bounded (5 s) and cleared on lens/mode/WB-auto change",
    "pendingPickLifetime: TimeInterval = 5" in rails and "onChange(of: camera.selectedLens) { _, _ in clearPendingPick() }" in rails and
    "onChange(of: camera.exposureChoice) { _, _ in clearPendingPick() }" in rails and "onChange(of: camera.whiteBalanceAuto) { _, _ in clearPendingPick() }" in rails)
chk("R22v4: research mode unchanged (falls back to v3c path)",
    "if a2ResearchEnabled {return ordinaryA2SettingsRejection}" in cm and
    "if a2ResearchEnabled { return a2RequestedExposureProfile }" in cm)
chk("R22v4: zoom 1x / Bayer / tracking guards kept in usability policy",
    "A2はズーム1×で撮影してください" in pol and 'i.format != "raw" || i.rawChoice != "bayer"' in pol and "if i.tracking" in pol)
chk("R22v4: rails no longer drop picks while locked (pending + apply on unlock)",
    "guard !locked, CameraControlSteps" not in rails and "pick(.iso(value))" in rails and
    "pick(.shutter(seconds))" in rails and "pick(.whiteBalance(value))" in rails and
    "guard !now, let value = pendingPick, let at = pendingPickAt else { return }" in rails)
chk("R22v4: no blanket .disabled(locked) over the direct-select menus",
    "}.disabled(locked).opacity(locked ? 0.45 : 1)" not in rails and
    ".disabled(locked || adjacent(higher: higher) == nil)" in edge and ".frame(height: 44).disabled(locked)" in edge)
cvsrc = (PROJ / "CameraView.swift").read_text()
chk("R22v4 (review-2/3 BLOCKING): a2FlashTakeActive published from N run ID and 1/2-light A2 task",
    "private var a2GroupRunID:UUID? { didSet { refreshA2FlashTakeActive() } }" in cm and
    "private var a2OpticalTask: Task<Void, Never>? { didSet { refreshA2FlashTakeActive() } }" in cm and
    "let active=a2GroupRunID != nil || a2OpticalTask != nil" in cm and "@Published private(set) var a2FlashTakeActive=false" in cm)
chk("R22v4 (review-2/3 BLOCKING): rails lock + never queue/replay a pick during any A2 flash Take",
    "private var cameraControlsBusy: Bool { camera.a2FlashTakeActive ||" in cvsrc and
    "if camera.a2FlashTakeActive { clearPendingPick(); return }" in rails and
    "guard !camera.a2FlashTakeActive, !camera.busy else { return }" in rails and
    "onChange(of: camera.a2FlashTakeActive) { _, active in if active { clearPendingPick() } }" in rails and
    "normalNTakeActive" not in rails + cvsrc + cm)
_nil = cm[cm.find("guard let profile=self.normalNWarmUserExposureProfile() else {"):]
_nil = _nil[:_nil.find("return")]
chk("R22v4 (review-3 BLOCKING): nil-profile early exit clears a2GroupRunID (no permanent lock)",
    "if self.a2GroupRunID==runID {self.a2GroupRunID=nil}" in _nil and "self.busy=false" in _nil)
chk("R22v4 (review-2 SF-1): evidence maps non-finite meter values to null",
    "let finiteOrNull:(Double)->Any = { value in value.isFinite ? value as Any : NSNull() as Any }" in cm and '"meterISOAtTake":finiteOrNull(self.actualISO)' in cm)
chk("R22v4 (review-2 SF-2): non-main photo size must be supported by the active format",
    "device.activeFormat.supportedMaxPhotoDimensions.contains(where:{$0.width==photo.width && $0.height==photo.height})" in cm)
chk("R22v4: compiled usability differential tests passed",
    json.loads(Path(__file__).with_name("usability-evaluation.json").read_text()).get("passed") is True
    if Path(__file__).with_name("usability-evaluation.json").exists() else False)
chk("R22v4: thresholds / sync physics unchanged",
    "maximumResidualSpanMilliseconds = 10.0" in (PROJ/"A2ClockProjection.swift").read_text() and "retryBudgetSeconds=2.0" in cm)

out = {"schema":"r22-usability-host-policy-v3","passed":ok,"checks":checks}
Path(__file__).with_name("policy-evaluation.json").write_text(json.dumps(out, indent=2, ensure_ascii=False)+"\n")
print("POLICY", "PASSED" if ok else "FAILED", sum(c["passed"] for c in checks), "/", len(checks))
for c in checks:
    if not c["passed"]:
        print(" FAIL", c)
sys.exit(0 if ok else 1)
