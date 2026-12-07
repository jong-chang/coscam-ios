import SwiftUI
import AVFoundation
import Photos
import ImageIO
import CoreMotion
import Vision
import GoogleSignIn
import UniformTypeIdentifiers

struct CameraView: View {
    #if COSCAM_A2_MAIN_CM_UNLIT_DRIVER
    // The exclusive research body owns the same production model types here;
    // it receives this pair and never constructs an independent camera/flash.
    @StateObject private var camera = CameraModel()
    @StateObject private var externalFlash = ExternalFlash()
    var body: some View {
        A2MainCMUnlitResearchView(camera:camera,flash:externalFlash)
    }
    #else
    @StateObject private var camera = CameraModel()
    @StateObject private var level = CameraLevel()
    @StateObject private var externalFlash = ExternalFlash()
    @StateObject private var shutterTimer = CameraShutterTimer()
#if COSCAM_A2_NATIVE_PAIR_TRIAL
    @StateObject private var nativePairTrial = A2NativeSessionTrial()
#endif
    private var nativePairOwnsUI: Bool {
#if COSCAM_A2_NATIVE_PAIR_TRIAL
        nativePairTrial.ownsUI
#else
        false
#endif
    }
    private func nativePairAllowsCameraStart() -> Bool {
#if COSCAM_A2_NATIVE_PAIR_TRIAL
        // Synchronous, idempotent first-foreground preparation. No auth argument
        // returns true without driver hooks/IO; inactive opt-in defers startup.
        return nativePairTrial.prepareBeforeCameraStart(camera: camera, flash: externalFlash,
            uiMayStart: { !captureSheetShown && !shutterTimer.isRunning && activeControl.isEmpty })
#else
        return true
#endif
    }
    @AppStorage("camera.selfTimerSeconds") private var selfTimerSeconds = 0
    @AppStorage("camera.doubleShot") private var doubleShot = false
    @AppStorage("camera.showGrid") private var showGrid = false
    @AppStorage("camera.showLevel") private var showLevel = false
    @AppStorage("camera.showAdjustmentControls") private var showAdjustmentControls = true
    @Environment(\.scenePhase) private var phase
    @State private var showingPhoto = false
    @State private var showingSettings = false
    @State private var showingExternalFlash = false
    @State private var noticeExpired = false
    @State private var showingSets = false
    @State private var showingVerificationPreset = false
    @State private var showingCaptureDiagnostics = false
    @State private var timingShareFiles: ShareFiles?
    @State private var activeControl = ""
#if DEBUG && COSCAM_INTERNAL_TOOLS && COSCAM_A2_OFFICIAL_TRANSPORT && COSCAM_A2_OPTICAL_ONCE && COSCAM_A2_OPTICAL_UI
    @State private var a2SelectedDeviceID: UUID?
    @State private var a2SelectedComparison: A2UIComparison = .proRAWFlash
    @State private var showingA2Comparison = false
    private func selectA2Comparison(_ comparison: A2UIComparison) {
        guard !controlsBusy else { return }
        a2SelectedComparison = comparison
        showingA2Comparison = false
    }
    private var a2ComparisonSheet: some View {
        ScrollView {
        VStack(spacing: 12) {
            Text("A2比較設定").font(.headline)
            Text("選択だけでは撮影しません。主1倍・ISO100・1/30秒・現在の実絞りを保持します。")
                .font(.caption).multilineTextAlignment(.center)
            ForEach(A2UIComparison.availableCases) { comparison in
                Button { selectA2Comparison(comparison) } label: {
                    HStack {
                        Text(comparison.title)
                        Spacer()
                        if a2SelectedComparison == comparison { Image(systemName: "checkmark") }
                    }.padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.bordered).disabled(controlsBusy)
                    .accessibilityIdentifier("a2Experiment.comparison." + comparison.rawValue)
                    .accessibilityValue(a2SelectedComparison == comparison ? "選択中" : "未選択")
            }
            Button("閉じる") { showingA2Comparison = false }.frame(minHeight: 44)
                .accessibilityIdentifier("a2Experiment.comparison.close")
        }.padding(20)
        }.presentationDetents([.large])
    }
    private func scanForA2ExperimentDevices() {
        guard !controlsBusy, externalFlash.a2UserSelectionAvailable else { return }
        a2SelectedDeviceID = nil
        externalFlash.scanA2ForUser()
    }
    private func selectA2ExperimentDevice(_ deviceID: UUID) {
        guard !controlsBusy, externalFlash.a2UserSelectionAvailable,
              externalFlash.a2UserDevices.contains(where: { $0.id == deviceID }) else { return }
        a2SelectedDeviceID = deviceID
    }
    private var a2ExperimentSelectionHint: String {
        guard let deviceID = a2SelectedDeviceID,
              let selected = externalFlash.a2UserDevices.first(where: { $0.id == deviceID }) else {
            return "A2を検索して選択してください"
        }
        return "\(selected.name)を選択済み。1枚撮影を押してください"
    }
    private var a2ExperimentControls: some View {
        VStack(spacing: 3) {
            HStack(spacing: 8) {
                Button { scanForA2ExperimentDevices() } label: {
                    Text(externalFlash.scanning ? "検索し直す" : "A2を検索")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.disabled(controlsBusy || !externalFlash.a2UserSelectionAvailable)
                    .accessibilityIdentifier("a2Experiment.scan")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if externalFlash.a2UserDevices.isEmpty {
                            Text("A2を選ぶ").foregroundStyle(.secondary)
                                .accessibilityIdentifier("a2Experiment.select")
                        }
                        ForEach(externalFlash.a2UserDevices) { device in
                            Button { selectA2ExperimentDevice(device.id) } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: a2SelectedDeviceID == device.id ? "checkmark.circle.fill" : "circle")
                                    Text(device.name).lineLimit(1)
                                }.padding(.horizontal, 8).frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                    .background(a2SelectedDeviceID == device.id ? Color.yellow.opacity(0.18) : Color.white.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain)
                                .disabled(controlsBusy || !externalFlash.a2UserSelectionAvailable)
                                .accessibilityLabel(device.name)
                                .accessibilityValue(a2SelectedDeviceID == device.id ? "選択中" : "未選択")
                                .accessibilityAddTraits(a2SelectedDeviceID == device.id ? .isSelected : [])
                                .accessibilityIdentifier("a2Experiment.device." + device.id.uuidString)
                        }
                    }
                }.frame(height: 44)
                Button("比較設定") { showingA2Comparison = true }
                    .frame(minHeight: 44).disabled(controlsBusy || captureSheetShown)
                    .accessibilityIdentifier("a2Experiment.comparison.open")
                if camera.a2DiagnosticRunning {
                    ProgressView().tint(.yellow)
                    Button("停止") { camera.cancelA2OpticalUserCapture(using: externalFlash) }
                        .frame(minWidth: 44, minHeight: 44).accessibilityIdentifier("a2Experiment.stop")
                }
            }.font(.caption)
            Button("A2実験で1枚撮影") {
                guard let deviceID = a2SelectedDeviceID, !shutterTimer.isRunning, !captureSheetShown else { return }
                activeControl = ""
                camera.startA2OpticalOnceFromUser(using: externalFlash, deviceID: deviceID, comparison: a2SelectedComparison)
            }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                .disabled(controlsBusy || captureSheetShown || camera.a2UserCaptureReadiness != nil ||
                    a2SelectedDeviceID.map { !externalFlash.a2UserCanStart(deviceID: $0) } != false)
                .accessibilityIdentifier("a2Experiment.capture")
            Text("\(a2SelectedComparison.title)・主1倍・ISO100・1/30秒・M 1/128・\(a2SelectedComparison.apiDelay.rawValue) ms（未校正）")
                .font(.caption2).multilineTextAlignment(.center)
            Text(camera.a2UserCaptureStatus.isEmpty
                ? camera.a2UserCaptureReadiness ?? a2ExperimentSelectionHint : camera.a2UserCaptureStatus)
                .font(.caption2).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("a2Experiment.status")
            if !camera.a2DiagnosticRunning, !camera.a2UserCaptureStatus.isEmpty,
               let reason = camera.a2UserCaptureReadiness {
                Text(reason).font(.caption2).multilineTextAlignment(.center)
            }
            if !camera.a2DiagnosticRunning && a2SelectedDeviceID == nil {
                Text(externalFlash.status).font(.caption2).multilineTextAlignment(.center)
            }
        }.padding(.horizontal, 16).foregroundStyle(.yellow)
            .sheet(isPresented: $showingA2Comparison) { a2ComparisonSheet }
    }
#endif
    private var adjustmentControlsVisible: Bool { showAdjustmentControls }
    private var a2GroupUIBlocksLegacy: Bool {
        A2GroupSelectionUIModel.blocksLegacySelection(A2GroupSelectionStore().load())
    }
    private var a2VerificationPresetTargetSelected: Bool {
        switch A2GroupSelectionStore().load() {
        case .group(let record): return record.enabled ? record.selection.expectedCount >= 3 : externalFlash.ordinaryA2Selected
        case .invalid(.malformedGroup), .invalid(.wrongGroupType): return false
        default: return externalFlash.ordinaryA2Selected
        }
    }
    private var legacyFixedFlashUIEligible: Bool { !externalFlash.ordinaryA2Selected && !a2GroupUIBlocksLegacy }
    private var availableExposureModes: [Int] {
        externalFlash.captureEnabled && legacyFixedFlashUIEligible ? [] : camera.cameraControls.exposureModes
    }
    private var ordinaryA2Enabled: Bool { externalFlash.captureEnabled && (externalFlash.ordinaryA2Selected || a2GroupUIBlocksLegacy) }
    private var fixedFlashLocked: Bool { externalFlash.captureEnabled && legacyFixedFlashUIEligible && externalFlash.fixedProfileEnabled }
    private var showDiagnostics: Bool {
#if DEBUG && COSCAM_INTERNAL_TOOLS && COSCAM_A2_OFFICIAL_TRANSPORT && COSCAM_A2_OPTICAL_ONCE && COSCAM_A2_OPTICAL_UI
        false
#else
        (CameraDeveloperTools.enabled && !CameraDeveloperTools.arguments.contains { $0.hasPrefix("--cos-cam-check-metered-") || $0 == "--cos-cam-check-power-restore" || $0 == "--cos-cam-check-iso-reporting" || $0 == "--cos-cam-check-video-latency" }) || camera.timingTestRunning || camera.ordinaryFlashObservationActive
#endif
    }
    private var cameraControlsBusy: Bool { camera.a2FlashTakeActive || camera.verificationPresetApplying || externalFlash.a2ClockDiagnosticBusy || externalFlash.nGroupBusy || camera.a2DiagnosticRunning || camera.continuousControlsAdjusting || camera.flashBaselineCheckRunning || camera.restoringFlashBaseline || !camera.ready || camera.busy || camera.controlsApplying || camera.fixedFlashPreparing || camera.timingTestRunning || camera.lensCheckRunning || camera.edgeCheckRunning || camera.whiteBalanceApplying }
    private var controlsBusy: Bool { nativePairOwnsUI || cameraControlsBusy || shutterTimer.isRunning }
    private var normalWarmControlReleaseAvailable:Bool {
        #if COSCAM_A2_NORMAL_WARM_SAVED
        return !nativePairOwnsUI && !shutterTimer.isRunning && camera.normalWarmCanRequestControlRetirement
        #else
        return false
        #endif
    }
    @discardableResult private func retireWarmBeforeControl()->Bool {
        #if COSCAM_A2_NORMAL_WARM_SAVED
        return camera.retireNormalNWarmForControlInteraction(using:externalFlash)
        #else
        return false
        #endif
    }
    @ViewBuilder private var normalWarmSavedControl:some View {
        #if COSCAM_A2_NORMAL_WARM_SAVED
        if a2GroupUIBlocksLegacy {
            HStack {
                Button(camera.normalWarmSavedEnabled ? "継続接続 オン":"継続接続 オフ") {
                    _=camera.setNormalWarmSavedEnabled(!camera.normalWarmSavedEnabled,using:externalFlash)
                }.accessibilityIdentifier("normalWarm.mode")
                    .disabled(controlsBusy && !normalWarmControlReleaseAvailable)
                if camera.normalWarmSavedSessionActive {
                    Button("接続を終了") {_=retireWarmBeforeControl()}
                        .disabled(!normalWarmControlReleaseAvailable)
                        .accessibilityIdentifier("normalWarm.stop")
                }
            }.font(.caption).buttonStyle(.bordered).frame(minHeight:44)
            if !camera.normalWarmSavedStatus.isEmpty {
                Text(camera.normalWarmSavedStatus).font(.caption2).foregroundStyle(.secondary)
                    .accessibilityIdentifier("normalWarm.status")
            }
        }
        #endif
    }
    private var captureAvailable: Bool {
        guard !nativePairOwnsUI, !camera.verificationPresetApplying else { return false }
        if ordinaryA2Enabled {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if camera.canRecoverKnownNoPhoto(using:externalFlash) {return true} // cleanup-only input
#endif
            return camera.ordinaryA2CaptureReadiness(using: externalFlash) == nil
        }
        return !cameraControlsBusy && camera.controlsReady && camera.whiteBalanceReady &&
            (!externalFlash.captureEnabled || externalFlash.canTest)
    }
    private var timerSeconds: Int { [3, 10].contains(selfTimerSeconds) ? selfTimerSeconds : 0 }
    private var timerLabel: String { timerSeconds == 0 ? "なし" : "\(timerSeconds)秒" }
    private var captureSheetShown: Bool {
#if DEBUG && COSCAM_INTERNAL_TOOLS && COSCAM_A2_OFFICIAL_TRANSPORT && COSCAM_A2_OPTICAL_ONCE && COSCAM_A2_OPTICAL_UI
        showingPhoto || showingSettings || showingExternalFlash || showingSets || showingVerificationPreset || showingA2Comparison
#else
        showingPhoto || showingSettings || showingExternalFlash || showingSets || showingVerificationPreset
#endif
    }
    private var captureDiagnosticsExpanded: Binding<Bool> {
        Binding(get: {
            showingCaptureDiagnostics || (!ordinaryA2Enabled && camera.a2DiagnosticRunning) ||
                camera.timingTestRunning || camera.ordinaryFlashObservationActive
        }, set: { showingCaptureDiagnostics = $0 })
    }
    private var canOpenFlashSettingsFromNotice: Bool {
        externalFlash.captureEnabled && !externalFlash.connected &&
            !externalFlash.connecting && !controlsBusy
    }
    private var verificationPresetControl: some View {
        let snapshot = camera.verificationPresetSnapshot(using: externalFlash)
        let detailedStatus = shutterTimer.isRunning
            ? "セルフタイマーの終了を待ってください" : snapshot.blockReason ?? snapshot.status
        let summary: String
        if shutterTimer.isRunning { summary = "セルフタイマーの終了を待ってください" }
        else if let reason = snapshot.blockReason { summary = reason }
        else if camera.verificationPresetApplying { summary = "撮影設定を確認中…" }
        else if snapshot.cameraReadbackVerified { summary = "カメラ設定を確認済み" }
        else if snapshot.status == "現在の設定の一致は未確認です" { summary = "設定の確認が必要です" }
        else { summary = snapshot.status }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Button {
                    guard !controlsBusy, !shutterTimer.isRunning, !captureSheetShown,
                          camera.verificationPresetSnapshot(using: externalFlash).canApply else { return }
                    activeControl = ""
                    camera.applyVerificationPreset(using: externalFlash)
                } label: {
                    HStack(spacing: 6) {
                        if camera.verificationPresetApplying { ProgressView().controlSize(.small) }
                        Label("A2プリセット", systemImage: "slider.horizontal.3")
                        Spacer(minLength: 0)
                        Text("適用").fontWeight(.semibold)
                    }.font(.caption).padding(.horizontal, 12).frame(minHeight: 44)
                        .background(.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain)
                    .disabled(!snapshot.canApply || controlsBusy || shutterTimer.isRunning || captureSheetShown)
                    .accessibilityLabel("今回の検証設定を適用")
                    .accessibilityHint("メイン1倍・通常RAW・手動1/30秒・ISO100・対応確認後のF2.2・色温度3200Kに合わせ、従来トリガーと共通の希望光量もM1/128へ変更します。読み戻しで確認し、撮影と発光は開始しません")
                    .accessibilityIdentifier("verificationPreset.apply")
                Button { showingVerificationPreset = true } label: {
                    Image(systemName: "info.circle").frame(width: 44, height: 44)
                }.buttonStyle(.plain).disabled(controlsBusy && !camera.verificationPresetApplying)
                    .accessibilityLabel("今回の検証設定の差分と確認状態")
                    .accessibilityIdentifier("verificationPreset.details")
            }
            Text(summary)
                .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                .accessibilityLabel(detailedStatus)
                .accessibilityIdentifier("verificationPreset.status")
        }.padding(.horizontal, 16)
    }
    private var verificationPresetDetails: some View {
        let snapshot = camera.verificationPresetSnapshot(using: externalFlash)
        return NavigationStack {
            Form {
                Section("合わせる条件") {
                    Text("メイン1倍・通常RAW（Bayer）・M・1/30秒・ISO100・F2.2（対応確認後）・WB固定3200 K・追従オフ・サイレント撮影オフ・外部フラッシュオン・共通の希望光量M1/128")
                    Text(snapshot.apertureStatus)
                    Text("一般の絞り操作は読み取り専用です。このプリセットだけは検証値F2.2の対応可否を確認して要求し、実値の読み戻しで確認します。変更できず実絞りも検証値に合わない場合は適用しません。撮影時の同期判定は別に行います。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("希望光量は従来トリガーとも共通で、適用するとM1/128へ変更します。灯体の実設定は次の撮影で要求し、読み戻せません。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("現在との差分") {
                    if snapshot.differences.isEmpty { Text("希望値との差分はありません") }
                    ForEach(Array(snapshot.differences.enumerated()), id: \.offset) { _, difference in Text(difference) }
                }.accessibilityIdentifier("verificationPreset.differences")
                Section("確認状態") {
                    Text(snapshot.status)
                    if let reason = snapshot.blockReason { Text(reason).foregroundStyle(.secondary) }
                    LabeledContent("カメラ設定の読み戻し", value: snapshot.cameraReadbackVerified ? "確認済み" : "未確認")
                    Text(snapshot.flashPowerStatus)
                    Text(externalFlash.ordinaryA2SecondaryDeviceID == nil ? "対象は選択したA2・1台です" : "対象は選択したA2・2台です")
                    Text("2台目の選択表示は、灯体の接続・準備完了の読み戻しではありません。灯体の実モード・実光量・チャージ完了・光学同期は未確認です。カメラ設定の読み戻しも、写真への照射を証明しません。適用だけでは撮影・接続・発光しません。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !camera.a2UserCaptureStatus.isEmpty {
                    Section("直近の撮影") {
                        Text(camera.a2UserCaptureStatus)
                            .accessibilityIdentifier("a2Capture.detailedStatus")
                    }
                }
            }.navigationTitle("A2プリセット").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了") { showingVerificationPreset = false }.frame(minHeight: 44) } }
        }.preferredColorScheme(.dark)
    }
    private func pressShutter() {
        // Shared guard for white button and any future hardware capture callback.
        // Any onCameraCaptureEvent handler must call this guarded route.
        guard !nativePairOwnsUI else { return }
#if DEBUG && COSCAM_INTERNAL_TOOLS && COSCAM_A2_OFFICIAL_TRANSPORT && COSCAM_A2_OPTICAL_ONCE && COSCAM_A2_OPTICAL_UI
        guard !showingA2Comparison else { return }
#endif
        if ordinaryA2Enabled || externalFlash.hasPendingA2EmissionComparison {
            let attempt = camera.makeLedgerAttempts(count: 1, timerSeconds: 0, using: externalFlash)[0]
            guard !captureSheetShown, !shutterTimer.isRunning, captureAvailable else {
                externalFlash.clearArmedA2PhaseComparison(); externalFlash.invalidateArmedA2EmissionComparison()
                CaptureAttemptJournal.shared.record(.admissionRejected, attempt: attempt,
                    labels: ["reason": "ordinaryA2ViewAdmission"])
                return
            }
            camera.dismissCaptureGuidance()
            camera.shootNormally(using: externalFlash, ledgerAttempt: attempt)
            return // One tap, one shared capture; never timer/double-shot or legacy fallback.
        }
        if shutterTimer.isRunning { shutterTimer.cancel(); return }
        guard captureAvailable else {
            camera.makeLedgerAttempts(count: doubleShot ? 2 : 1, timerSeconds: timerSeconds, using: externalFlash)
                .forEach { CaptureAttemptJournal.shared.record(.admissionRejected, attempt: $0, labels: ["reason": "viewAdmission"]) }
            return
        }
        let ledgerAttempts = camera.makeLedgerAttempts(count: doubleShot ? 2 : 1, timerSeconds: timerSeconds, using: externalFlash)
        camera.dismissCaptureGuidance()
        let flashEnabled = externalFlash.captureEnabled
        let connection = externalFlash.authenticatedConnection
        shutterTimer.start(seconds: timerSeconds, twice: doubleShot, flashEnabled: flashEnabled, ledgerAttempts: ledgerAttempts,
            isValid: {
                UIApplication.shared.applicationState == .active &&
                externalFlash.captureEnabled == flashEnabled &&
                (!flashEnabled || (externalFlash.connected && externalFlash.authenticatedConnection == connection))
            }, isReady: { camera.readyForShutterSequence(using: externalFlash, requireStableFlash: shutterTimer.shotNumber > 1) },
            capture: { completed in camera.shootNormally(using: externalFlash, ledgerAttempt: shutterTimer.currentLedgerAttemptID) { success in completed(success) } })
    }
    private var timerSwitch: some View {
        VStack(spacing: 2) {
            Image(systemName: "timer").font(.system(size: 21))
            Text(ordinaryA2Enabled ? "1枚" : timerLabel).font(.caption2.monospacedDigit())
        }.frame(width: 44, height: 56)
            .foregroundStyle(!ordinaryA2Enabled && (timerSeconds > 0 || doubleShot) ? Color.yellow : Color.white)
            .overlay(alignment: .topTrailing) {
                if doubleShot && !ordinaryA2Enabled {
                    Text("2").font(.system(size: 10, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 16, height: 16).background(.yellow, in: Circle())
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .gesture(LongPressGesture(minimumDuration: 3).exclusively(before: TapGesture()).onEnded { value in
                guard !controlsBusy, !ordinaryA2Enabled else { return }
                switch value {
                case .first(true): doubleShot.toggle(); UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                case .second: selfTimerSeconds = timerSeconds == 0 ? 3 : timerSeconds == 3 ? 10 : 0
                default: break
                }
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("セルフタイマー")
            .accessibilityValue(ordinaryA2Enabled ? "A2・タイマーなし・1枚撮影" : timerLabel + (doubleShot ? "・2回撮影" : "・1回撮影"))
            .accessibilityHint(ordinaryA2Enabled ? "A2は1回の操作で1枚撮影します。元のタイマー設定は保持します" : "タップでなし・3秒・10秒を切り替え。3秒長押しで2回撮影を切り替えます")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if !controlsBusy && !ordinaryA2Enabled { selfTimerSeconds = timerSeconds == 0 ? 3 : timerSeconds == 3 ? 10 : 0 } }
            .accessibilityAction(named: doubleShot ? "1回撮影にする" : "2回撮影にする") { if !controlsBusy && !ordinaryA2Enabled { doubleShot.toggle() } }
            .accessibilityIdentifier("camera.selfTimer")
            .disabled(controlsBusy || ordinaryA2Enabled)
    }
    private var transientNotice: Bool {
        ["写真と撮影セットに保存しました", "P1に現在の設定を保存しました", "P2に現在の設定を保存しました"].contains(camera.message) || ordinaryA2SavedNotice
    }
    private var ordinaryA2SavedNotice: Bool {
        ordinaryA2Enabled && !camera.a2DiagnosticRunning &&
            camera.ordinaryA2Outcome?.operationSucceeded == true &&
            camera.a2UserCaptureStatus == "写真は保存しました。カメラ設定は復帰しました。照射の安定性は未確認です"
    }
    private var noticeRevision: String {
        camera.message + "|" + camera.a2UserCaptureStatus + "|" + (ordinaryA2SavedNotice ? "a2Saved" : "")
    }
    private var captureNotice: String? {
        if ordinaryA2Enabled, !camera.a2DiagnosticRunning, let armed=externalFlash.a2EmissionComparisonArmedTitle { return "次の1枚："+armed }
        if !camera.a2DiagnosticRunning, externalFlash.hasPendingA2EmissionComparison { return "比較の予約が失効しました。予約を取り消すか新しく予約してください" }
        if let notice = shutterTimer.notice { return notice }
        if shutterTimer.stage == .waiting { return "2枚目の準備中…" }
        if shutterTimer.stage == .capturing && shutterTimer.totalShots == 2 { return "\(shutterTimer.shotNumber)/2枚目を撮影中…" }
        if !camera.ready { return nil } // The preview already shows camera startup/errors.
        if camera.restoringFlashBaseline { return "基本設定に戻しています…" }
        if camera.whiteBalanceApplying { return "色温度を適用中…" }
        if camera.controlsApplying { return "撮影設定を適用中…" }
        if camera.fixedFlashPreparing { return "フラッシュを準備中…" }
        if camera.busy { return "撮影中…" }
        if camera.captureGuidance != nil { return nil } // Avoid repeating diagnostics as generic status.
        if ordinaryA2Enabled {
            if camera.a2DiagnosticRunning { return camera.a2UserCaptureStatus }
            if let reason = camera.ordinaryA2CaptureReadiness(using: externalFlash) { return reason }
            if let armed=externalFlash.a2PhaseComparisonArmedTitle { return "次の1枚のみ："+armed+"（二灯・位相比較）" }
            if ordinaryA2SavedNotice { return noticeExpired ? nil : "保存しました" }
            return camera.a2UserCaptureStatus.isEmpty ? nil : camera.a2UserCaptureStatus
        }
        if externalFlash.captureEnabled && !externalFlash.canTest {
            if externalFlash.connecting { return "フラッシュに接続中…" }
            if !externalFlash.connected { return "フラッシュ未接続" }
            return externalFlash.captureReadiness
        }
        if transientNotice { return noticeExpired ? nil : "保存しました" }
        if ["基本設定に戻しました", "撮影できます", "光の検出準備完了・白いシャッターで撮影できます", "固定条件の準備完了・白いシャッターで撮影できます"].contains(camera.message) { return nil }
        return camera.message.isEmpty ? nil : camera.message
    }
    private func toggleFlash() {
        if retireWarmBeforeControl() {return}
        externalFlash.captureEnabled.toggle()
        if externalFlash.captureEnabled && !a2GroupUIBlocksLegacy {
            externalFlash.resumeConnection()
            if externalFlash.ordinaryA2Selected ? externalFlash.ordinaryA2DeviceID == nil : externalFlash.rememberedName == nil { showingExternalFlash = true }
        }
    }
    private func lensButton(_ lens: CameraLens) -> some View {
        Button {
            if retireWarmBeforeControl() {return}
            guard lens != camera.selectedLens || !camera.flashBaselineAlreadyApplied(using: externalFlash) else { return }
            activeControl = ""; camera.selectLensOrRestore(lens, using: externalFlash)
        } label: {
            Text(lens.title).font(.subheadline.weight(.semibold))
                .padding(.horizontal, 10).frame(minHeight: 44)
                .background(camera.selectedLens == lens ? Color.yellow : Color.white.opacity(0.12), in: Capsule())
                .foregroundStyle(camera.selectedLens == lens ? Color.black : Color.white)
        }.buttonStyle(.plain).disabled((controlsBusy && !normalWarmControlReleaseAvailable && camera.selectingBaselineLens != lens) || camera.ordinaryFlashObservationActive || camera.meteredCheckRunning || (fixedFlashLocked && !externalFlash.opticalSyncEnabled))
            .accessibilityLabel("\(lens.title)カメラ")
            .accessibilityHint(externalFlash.captureEnabled ? "選択中にもう一度押すと、今の画角のフラッシュ基本設定に戻します" : "カメラを選びます")
            .accessibilityAddTraits(camera.selectedLens == lens ? .isSelected : [])
    }
    private func controlButton(_ title: String, key: String, value: String) -> some View {
        Button {
            // R22: keep warm across ISO/SS/WB/aperture/zoom; next admission re-evaluates clocks.
            // Explicit "接続を終了" remains available for a full physical cut.
            if (key == "shutter" || key == "iso") && camera.exposureChoice != 2 {
                camera.exposureChoice = 2
                activeControl = key
            } else if key == "aperture" && camera.exposureChoice == 0 {
                camera.exposureChoice = 1
                activeControl = key
            } else {
                activeControl = activeControl == key ? "" : key
            }
        } label: {
            VStack(spacing: 3) {
                Text(title).font(.caption2)
                Text(value).font(.caption.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            }.frame(maxWidth: .infinity, minHeight: 44)
                .background(activeControl == key ? Color.yellow.opacity(0.2) : Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(activeControl == key ? .yellow : .white)
        }.buttonStyle(.plain).disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || (fixedFlashLocked && !(externalFlash.opticalSyncEnabled &&
            ["iso", "shutter", "brightness", "aperture", "zoom"].contains(key))) || (camera.busy && !normalWarmControlReleaseAvailable) || camera.fixedFlashPreparing || camera.timingTestRunning || shutterTimer.isRunning)
    }
    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let width = min(geometry.size.width, geometry.size.height * 3 / 4)
                CameraPreview(session: camera.session, onFocus: { if !controlsBusy { camera.selectFocus(at: $0) } }, onTrack: { if !controlsBusy { camera.trackObject(in: $0) } }, objectBounds: camera.objectBounds, faces: camera.detectedFaces, trackedID: camera.trackedFaceID)
                    .overlay(alignment: .top) {
                        if !camera.trackingStatus.isEmpty {
                            Text(camera.trackingStatus).font(.caption).padding(6)
                                .background(.black.opacity(0.4), in: Capsule())
                                .padding(8).allowsHitTesting(false)
                        }
                    }
                    .overlay { FramingGuides(grid: showGrid, level: showLevel, motion: level) }
                    .overlay(alignment: .bottom) {
                        if let notice = captureNotice {
                            HStack(spacing: 8) {
                                Text(notice).font(.caption).lineLimit(2)
                                    .accessibilityIdentifier(externalFlash.hasArmedA2EmissionComparison && !camera.a2DiagnosticRunning ? "a2EmissionComparison.armedCamera" : "cameraStatus.text")
                                if canOpenFlashSettingsFromNotice {
                                    Button(ordinaryA2Enabled ? "設定" : "接続") { showingExternalFlash = true }.font(.caption.weight(.semibold))
                                }
                            }.padding(6).background(.black.opacity(0.45), in: Capsule())
                                .padding(.horizontal, 28).padding(.bottom, 4)
                                .accessibilityIdentifier("cameraStatus")
                                .allowsHitTesting(canOpenFlashSettingsFromNotice)
                        } else if camera.flashComparisonInProgress {
                            Text("光の写りを比較中…").font(.caption).padding(8)
                                .background(.black.opacity(0.6),in:Capsule()).padding(.bottom,4)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay { if !camera.ready { Text(camera.message).padding().background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12)) } }
                    .frame(width: width, height: width * 4 / 3)
                    .overlay {
                        if adjustmentControlsVisible && !camera.meteredCheckRunning && !camera.lensCheckRunning && !camera.edgeCheckRunning {
                            CameraAdjustmentRails(camera: camera, locked: controlsBusy || camera.ordinaryFlashObservationActive || (fixedFlashLocked && !externalFlash.opticalSyncEnabled))
                                .overlay {
                                    if normalWarmControlReleaseAvailable {
                                        Color.clear.contentShape(Rectangle()).onTapGesture {_=retireWarmBeforeControl()}
                                    }
                                }
                        }
                    }
                    .clipped()
                    .overlay(alignment: .top) {
                        if let guidance = camera.captureGuidance, guidance.noticeTitle != nil,
                           !camera.busy, !camera.fixedFlashPreparing, !shutterTimer.isRunning {
                            CaptureGuidanceCard(guidance: guidance)
                                .padding(.horizontal, 28).padding(.top, 40)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        if shutterTimer.remaining > 0 {
                            Text(String(shutterTimer.remaining))
                                .font(.system(size: 88, weight: .semibold, design: .rounded).monospacedDigit())
                                .shadow(color: .black, radius: 8)
                                .accessibilityIdentifier("camera.timerCountdown")
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
            VStack(spacing: 2) {
                HStack(spacing: 8) {
                    ShootingSetButton(store: camera.shootingSets) { if !retireWarmBeforeControl() {showingSets = true} }.disabled(controlsBusy && !normalWarmControlReleaseAvailable)
                    Button { showAdjustmentControls.toggle() } label: {
                        Label(showAdjustmentControls ? "調整を隠す" : "調整を表示", systemImage: "slider.horizontal.3")
                            .font(.caption).padding(.horizontal, 10).frame(minHeight: 44)
                            .background(.black.opacity(0.45), in: Capsule())
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier("toggleAdjustmentControls")
                        .accessibilityValue(showAdjustmentControls ? "表示中" : "非表示")
                    Button(action: toggleFlash) {
                        Label(externalFlash.captureEnabled ? "オン" : "オフ", systemImage: externalFlash.captureEnabled ? "bolt.fill" : "bolt.slash")
                            .font(.caption.weight(.semibold)).padding(.horizontal, 10).frame(minHeight: 44)
                            .foregroundStyle(externalFlash.captureEnabled ? Color.yellow : Color.white)
                            .background(.black.opacity(0.45), in: Capsule())
                    }.buttonStyle(.plain).disabled(controlsBusy && !normalWarmControlReleaseAvailable)
                        .accessibilityLabel("外部フラッシュ")
                        .accessibilityValue(externalFlash.captureEnabled ? "オン" : "オフ")
                        .accessibilityHint("タップで切り替え、長押しで接続設定を開きます")
                        .accessibilityIdentifier("toggleExternalFlash")
                        .contextMenu { Button("接続設定", systemImage: "antenna.radiowaves.left.and.right") { if !retireWarmBeforeControl() {showingExternalFlash = true} } }
                }.padding(.horizontal, 16)

            normalWarmSavedControl
            if a2VerificationPresetTargetSelected { verificationPresetControl }

            if adjustmentControlsVisible {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    ForEach(availableExposureModes, id: \.self) { index in
                        let title = ["自動", "絞り優先", "手動"][index]
                        Button { if !retireWarmBeforeControl() {camera.exposureChoice = index} } label: {
                            Text(title).font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(camera.exposureChoice == index ? Color.yellow.opacity(0.2) : Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
                                .foregroundStyle(camera.exposureChoice == index ? .yellow : .white)
                        }.buttonStyle(.plain).disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || (fixedFlashLocked && !externalFlash.opticalSyncEnabled) || (camera.busy && !normalWarmControlReleaseAvailable) || camera.fixedFlashPreparing || camera.timingTestRunning || shutterTimer.isRunning)
                            .accessibilityAddTraits(camera.exposureChoice == index ? .isSelected : [])
                    }
                    ForEach(Array(["背景をやわらかく", "衣装までくっきり"].enumerated()), id: \.offset) { index, name in
                        Button { if !retireWarmBeforeControl() {camera.loadPreset(index + 1)} } label: {
                            Text("P\(index + 1)").font(.caption2.weight(.medium))
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(camera.presetName == "P\(index + 1)" ? Color.yellow.opacity(0.25) : Color.black.opacity(0.3), in: Capsule())
                                .foregroundStyle(camera.presetName == "P\(index + 1)" ? .yellow : .white)
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("プリセット\(index + 1)")
                            .contextMenu {
                                Button("現在の設定をP\(index + 1)に保存") { if !retireWarmBeforeControl() {camera.savePreset(index + 1)} }
                            }
                            .disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || fixedFlashLocked || !camera.ready || (camera.busy && !normalWarmControlReleaseAvailable) || camera.fixedFlashPreparing || camera.timingTestRunning || shutterTimer.isRunning)
                    }
                    if externalFlash.captureEnabled && externalFlash.timingAdjustmentEnabled && !a2GroupUIBlocksLegacy {
                        Spacer(minLength: 0)
                        FlashTimingQuickControl(flash: externalFlash, timingRange: camera.userFlashTimingRange,
                                                controlsLocked: controlsBusy)
                    }
                }
            }.padding(.horizontal, 16)
            }
                if adjustmentControlsVisible && externalFlash.captureEnabled {
                    if legacyFixedFlashUIEligible {
                    HStack {
                        Text(camera.restoringFlashBaseline ? "基本設定に変更中…" :
                            (camera.hasFlashBaselineExposure(using: externalFlash) ? (camera.currentFlashBaseline?.summary ?? "") : "選択中のレンズ・倍率を再タップで基本設定"))
                            .font(.caption2).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 16)
                    }
                    FlashPowerControl(flash: externalFlash, compact: true, controlsLocked: controlsBusy || camera.ordinaryFlashObservationActive)
                        .overlay {
                            if normalWarmControlReleaseAvailable {Color.clear.contentShape(Rectangle()).onTapGesture {_=retireWarmBeforeControl()}}
                        }
                        .foregroundStyle(.yellow).padding(.horizontal, 16)
                        .accessibilityIdentifier("cameraFlashPower")
                }

#if DEBUG && COSCAM_INTERNAL_TOOLS
                if !camera.meteredCheckRunning && camera.meteredCheckStatus.hasPrefix("比較撮影を停止") {
                    Text(camera.meteredCheckStatus).font(.caption).foregroundStyle(.orange)
                        .padding(8).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
                }
#endif


#if DEBUG && COSCAM_INTERNAL_TOOLS
                if showDiagnostics && !camera.ordinaryFlashObservationStatus.isEmpty {
                    HStack {
                        Text(camera.ordinaryFlashObservationStatus).font(.caption2)
                        if camera.ordinaryFlashObservationActive {
                            Button("計測停止") { camera.stopOrdinaryFlashObservation(reason: "計測を停止しました") }
                                .font(.caption).frame(minHeight: 44)
                        }
                    }.foregroundStyle(.yellow).accessibilityIdentifier("ordinaryFlashObservation")
                }
#endif


#if DEBUG && COSCAM_INTERNAL_TOOLS && COSCAM_A2_OFFICIAL_TRANSPORT && COSCAM_A2_OPTICAL_ONCE && COSCAM_A2_OPTICAL_UI
                DisclosureGroup(isExpanded: captureDiagnosticsExpanded) {
                    a2ExperimentControls
                } label: {
                    Label("撮影診断", systemImage: "wrench.and.screwdriver")
                }.font(.caption).padding(.horizontal, 16)
                    .accessibilityIdentifier("camera.captureDiagnostics")
#endif

#if DEBUG && COSCAM_INTERNAL_TOOLS
                if showDiagnostics {
                DisclosureGroup(isExpanded: captureDiagnosticsExpanded) {
                VStack(spacing: 2) {
                    Text("自動テスト専用の条件（白いシャッターには適用しません）")
                        .font(.caption2).multilineTextAlignment(.center)
                    HStack {
                        Button {
                            activeControl = ""
                            camera.startTimingTest(using: externalFlash)
                        } label: {
                            Label(camera.timingTestButtonTitle, systemImage: "bolt.badge.clock")
                                .font(.caption.weight(.semibold)).frame(minHeight: 44)
                        }.disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || !camera.ready || camera.busy || camera.fixedFlashPreparing || camera.timingTestRunning || camera.ordinaryFlashObservationActive || camera.timingTestSteps == nil)
                            .accessibilityIdentifier("flashTimingTest")
                        Button { if !retireWarmBeforeControl() {showingSettings = true} } label: {
                            Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
                        }.disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || camera.busy || camera.fixedFlashPreparing || camera.timingTestRunning)
                            .accessibilityLabel("時間差テストの条件")
                        if camera.timingTestRunning {
                            ProgressView().tint(.yellow)
                            Button("停止") { camera.cancelTimingTest(using: externalFlash) }
                                .frame(minWidth: 60, minHeight: 44).accessibilityIdentifier("stopFlashTimingTest")
                        }
                    }
                    Text(camera.timingTestStatus.isEmpty
                         ? camera.timingTestConditions
                         : camera.timingTestStatus)
                        .font(.caption2).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("flashTimingTestStatus")
                    if !camera.timingTestRunning && !camera.timingExportURLs.isEmpty {
                        Button("テストの\(camera.timingExportURLs.count)枚を共有", systemImage: "square.and.arrow.up") {
                            timingShareFiles = ShareFiles(urls: camera.timingExportURLs)
                        }.font(.caption).frame(minHeight: 44).disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || camera.busy)
                    }
                }.padding(.horizontal, 16).foregroundStyle(.yellow)
                } label: {
                    Label("撮影診断", systemImage: "wrench.and.screwdriver")
                }.font(.caption).padding(.horizontal, 16)
                    .accessibilityIdentifier("camera.captureDiagnostics")
                }
#endif


                HStack(spacing: 8) {
                    if showAdjustmentControls {
                        Button { activeControl = activeControl == "brightness" ? "" : "brightness" } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "plusminus")
                                Text(String(format: "%+.1f", camera.brightness)).monospacedDigit()
                            }.frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("露出補正")
                            .accessibilityValue(String(format: "%+.1f EV", camera.brightness))
                            .accessibilityIdentifier("exposureCompensationControl")
                            .disabled(camera.exposureChoice == 2 || controlsBusy)
                    }
                    Spacer(minLength: 0)
                    if !camera.zoomPresets.isEmpty {
                        ForEach(camera.zoomPresets, id: \.self) { factor in
                            Button {
                                guard camera.selectedLens != .main || abs(camera.zoom-factor) >= 0.001 ||
                                      !camera.flashBaselineAlreadyApplied(using: externalFlash) else { return }
                                activeControl = ""; camera.selectLensOrRestore(.main, zoom: factor, using: externalFlash)
                            } label: {
                                Text(CameraControls.zoomLabel(factor)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                                    .frame(minWidth: 44, minHeight: 44)
                                    .foregroundStyle(camera.selectedLens == .main && abs(camera.zoom - factor) < 0.001 ? Color.yellow : Color.white)
                            }
                            .disabled((controlsBusy && camera.selectingBaselineZoom != factor) || camera.ordinaryFlashObservationActive || (fixedFlashLocked && !externalFlash.opticalSyncEnabled))
                            .accessibilityIdentifier("zoomPreset-\(CameraControls.zoomLabel(factor))")
                            .accessibilityHint(externalFlash.captureEnabled ? "メインカメラの画角を選びます。選択中にもう一度押すとフラッシュ基本設定に戻します" : "メインカメラの画角を選びます")
                            .accessibilityAddTraits(camera.selectedLens == .main && abs(camera.zoom - factor) < 0.001 ? .isSelected : [])
                        }
                    }
                    if camera.canAdjustZoom && showAdjustmentControls {
                            Button { activeControl = activeControl == "zoom" ? "" : "zoom" } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "magnifyingglass")
                                    Text(String(format: "%.2f×", camera.displayedZoom)).monospacedDigit()
                                }.frame(minWidth: 64, minHeight: 44)
                            }.accessibilityLabel("ズームを細かく調整")
                                .accessibilityValue(String(format: "%.2f倍", camera.displayedZoom))
                                .accessibilityIdentifier("zoomFineControl")
                                .disabled(controlsBusy)
                    }
                }.font(.caption).buttonStyle(.plain).padding(.horizontal, 20)
                if showAdjustmentControls {
                if activeControl == "brightness" || activeControl == "zoom" {
                    HStack {
                        if activeControl == "brightness" {
                            Slider(value: $camera.brightness, in: -2...2, step: 0.1,
                                onEditingChanged: { camera.setContinuousAdjustment(.exposureCompensation, editing: $0) }).accessibilityLabel("露出補正")
                        } else {
                            Slider(value: Binding(
                                get: { camera.cameraControls.zoomSliderPosition(camera.zoom) },
                                set: { camera.zoom = camera.cameraControls.zoomAtSliderPosition($0) }), in: 0...1,
                                onEditingChanged: { camera.setContinuousAdjustment(.zoom, editing: $0) }).accessibilityLabel("ズーム倍率")
                                .accessibilityValue(String(format: "%.2f倍", camera.displayedZoom))
                            Text(String(format: "%.2f×", camera.displayedZoom)).font(.caption.monospacedDigit())
                        }
                        Button { activeControl = "" } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                            .accessibilityLabel("調整を閉じる")
                    }.padding(.horizontal, 20).disabled(controlsBusy && !camera.continuousControlsAdjusting)
                }
                }
                if camera.availableLenses.count > 1 {
                    HStack(spacing: 0) {
                        HStack {
                            if camera.availableLenses.contains(.ultraWide) { lensButton(.ultraWide) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        // Keep the shutter's column empty to avoid accidental baseline resets.
                        Color.clear.frame(width: 80, height: 44).allowsHitTesting(false)
                        HStack(spacing: 8) {
                            ForEach(camera.availableLenses.filter { $0 != .ultraWide }) { lens in
                                lensButton(lens)
                            }
                        }.frame(maxWidth: .infinity, alignment: .trailing)
                    }.padding(.horizontal, 28).padding(.top, 12)
                }
                HStack(spacing: 0) {
                    HStack {
                        Button { showingPhoto = true } label: {
                            Group {
                                if let image = camera.lastPhoto { Image(uiImage: image).resizable().scaledToFill() }
                                else { Image(systemName: "photo").font(.title2) }
                            }.frame(width: 56, height: 56).clipped().background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                        }.disabled(controlsBusy || (camera.lastPhoto == nil && camera.lastAssetID == nil && camera.shootingSets.sets.allSatisfy { $0.assets.isEmpty }))
                            .accessibilityLabel("撮った写真を見る").accessibilityHint("左右にスワイプして前後の写真を見られます")
                        if camera.unsavedFlashAvailable {
                            Button { camera.saveUnlitPhoto() } label: {
                                Image(systemName: "square.and.arrow.down").frame(width:44,height:44)
                            }.disabled(controlsBusy).accessibilityLabel("保存を見送った写真を保存")
                                .accessibilityIdentifier("flash.saveHeldPhoto")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if ordinaryA2Enabled && camera.a2DiagnosticRunning {
                        Button("中止") { camera.cancelA2OpticalUserCapture(using: externalFlash) }
                            .buttonStyle(.bordered).accessibilityIdentifier("a2Ordinary.cancel")
                    }
                    Button(action: pressShutter) {
                        Circle().fill(.white).frame(width: 66, height: 66).padding(6).overlay(Circle().stroke(.white, lineWidth: 3))
                            .overlay {
                                if shutterTimer.isRunning {
                                    Image(systemName: "xmark").font(.title2.weight(.bold)).foregroundStyle(.black)
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                if externalFlash.captureEnabled {
                                    Image(systemName: "bolt.fill").font(.caption.bold())
                                        .foregroundStyle((ordinaryA2Enabled ? captureAvailable : externalFlash.canTest) ? .yellow : .gray)
                                        .padding(6).background(.black, in: Circle())
                                }
                            }
                    }.disabled(!shutterTimer.isRunning && !captureAvailable)
                        .opacity(!shutterTimer.isRunning && !captureAvailable ? 0.4 : 1)
                        .accessibilityLabel(shutterTimer.isRunning ? "残りの撮影を取り消す" : externalFlash.captureEnabled ? "外部フラッシュで写真を撮る" : "写真を撮る")
                        .accessibilityIdentifier("camera.shutter")
                    HStack(spacing: 4) {
                        timerSwitch
                        Button { if !retireWarmBeforeControl() {showingSettings = true} } label: {
                            Image(systemName: "gearshape").font(.title2).frame(width: 44, height: 56)
                        }.disabled(controlsBusy && !normalWarmControlReleaseAvailable).accessibilityLabel("カメラの設定")
                    }.frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, 28).padding(.vertical, 2)
        }.fixedSize(horizontal: false, vertical: true)
            // Repeated diagnostic writes change normal readiness indicators.
            // Keep the live preview and Stop overlay, without flickering controls.
            .opacity(camera.meteredCheckRunning ? 0 : 1)
            .disabled(camera.verificationPresetApplying || externalFlash.a2ClockDiagnosticBusy || camera.restoringFlashBaseline || camera.flashBaselineCheckRunning)
            .allowsHitTesting(!camera.meteredCheckRunning && !camera.lensCheckRunning && !camera.edgeCheckRunning)
        }
        .task(id: noticeRevision) {
            noticeExpired = false
            guard transientNotice else { return }
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            noticeExpired = true
        }
        .onChange(of: camera.brightness) { _, _ in if !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.applyControls() } }
        .onChange(of: camera.aperture) { _, _ in if !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.applyControls() } }
        .onChange(of: camera.exposureChoice) { _, mode in
            guard !camera.verificationPresetApplying, !externalFlash.a2ClockDiagnosticBusy, !camera.a2DiagnosticRunning else { return }
            if externalFlash.captureEnabled && legacyFixedFlashUIEligible && mode != 2 && !CameraDeveloperTools.enabled {
                activeControl = ""
                if legacyFixedFlashUIEligible && !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.prepareFixedFlash(using: externalFlash) }
                return
            }
            guard !camera.edgeCheckRunning, !camera.meteredCheckRunning, !camera.timingTestRunning, !camera.fixedFlashPreparing, !camera.busy,
                  !fixedFlashLocked || externalFlash.opticalSyncEnabled else { activeControl = ""; return }
            activeControl = ""
            camera.applyControls()
        }
        .onChange(of: camera.shutter) { _, _ in if !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.applyControls() } }
        .onChange(of: camera.sensitivity) { _, _ in if !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.applyControls() } }
        .onChange(of: camera.zoom) { _, _ in camera.dismissCaptureGuidance(); if !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.applyControls() } }
        .onChange(of: activeControl) { old, new in
            if old != new && !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy { camera.finishContinuousAdjustment() }
        }
        .onChange(of: showAdjustmentControls) { _, shown in
            if !shown && !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy { camera.finishContinuousAdjustment() }
        }
        .onChange(of: camera.selectedLens) { _, _ in activeControl = ""; camera.dismissCaptureGuidance() }
        .onChange(of: camera.photoFormat) { _, _ in guard !camera.verificationPresetApplying, !externalFlash.a2ClockDiagnosticBusy else { return }; activeControl = ""; camera.enforceCaptureFormatControls() }
        .onChange(of: camera.rawChoice) { _, _ in guard !camera.verificationPresetApplying, !externalFlash.a2ClockDiagnosticBusy else { return }; activeControl = ""; camera.enforceCaptureFormatControls() }
        .background(.black).foregroundStyle(.white).preferredColorScheme(.dark)
        .task {
            guard nativePairAllowsCameraStart() else { return }
            camera.start(using: externalFlash); externalFlash.resumeConnection(); camera.shootingSets.reconcileLibrary()
#if COSCAM_A2_NATIVE_PAIR_TRIAL
            nativePairTrial.startAfterCameraStart()
#endif
            if showLevel { level.start() }
            #if DEBUG && COSCAM_INTERNAL_TOOLS && !COSCAM_A2_OPTICAL_UI
            camera.startEdgeCheckFromAuthorizedLaunch()
            camera.startLensCheckFromAuthorizedLaunch()
            camera.startFlashBaselineCheckFromAuthorizedLaunch(using: externalFlash)
            camera.startNormalSaveCheckFromAuthorizedLaunch(using: externalFlash)
            camera.startA2OpticalOnceFromAuthorizedLaunch(using: externalFlash)
            camera.startOrdinaryFlashObservationFromAuthorizedLaunch()
            camera.startTimingTestFromAuthorizedLaunch(using: externalFlash)
            camera.checkFixedShutterFromAuthorizedLaunch(using: externalFlash)
            camera.startMeteredFlashCheckFromAuthorizedLaunch(using: externalFlash)
            camera.previewCaptureGuidanceFromAuthorizedLaunch()
            // Read-only hardware inspection of the normal recent-photo viewer.
            if CameraDeveloperTools.arguments.contains("--cos-cam-preview-recent") { showingPhoto = true }
            #endif
        }
#if DEBUG && COSCAM_INTERNAL_TOOLS
        .overlay {
            if camera.flashBaselineCheckRunning {
                VStack(spacing:16) {
                    ProgressView()
                    Text(camera.flashBaselineCheckStatus.isEmpty ? "基本設定を確認中" : camera.flashBaselineCheckStatus)
                    Button("停止") { camera.cancelFlashBaselineCheck() }.buttonStyle(.borderedProminent)
                }.padding(24).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:20))
            }
            if camera.edgeCheckRunning {
                VStack(spacing: 16) {
                    ProgressView()
                    Text("調整操作の撮影確認中")
                    Button("停止") { camera.cancelEdgeCheck() }.buttonStyle(.borderedProminent)
                }.padding(24).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
            }
            if camera.lensCheckRunning {
                VStack(spacing: 16) {
                    ProgressView()
                    Text("カメラの切り替えを確認中")
                    Button("停止") { camera.cancelLensCheck() }.buttonStyle(.borderedProminent)
                }.padding(24).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
            }
            if camera.meteredCheckRunning {
                ZStack {
                    Color.black.opacity(0.65).ignoresSafeArea()
                    VStack(spacing: 20) {
                        ProgressView()
                        Text(camera.meteredCheckStatus)
                        Button("停止") { camera.cancelMeteredFlashCheck() }.buttonStyle(.borderedProminent)
                    }
                }
            }
        }
#endif
        .onChange(of: camera.ready) { _, _ in if legacyFixedFlashUIEligible && !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.prepareFixedFlash(using: externalFlash) } }
        .onChange(of: camera.whiteBalanceApplying) { _, applying in
            if !applying && camera.whiteBalanceReady { if legacyFixedFlashUIEligible && !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.prepareFixedFlash(using: externalFlash) } }
        }
        .onChange(of: camera.controlsApplying) { _, applying in
            if !applying && camera.controlsReady { if legacyFixedFlashUIEligible && !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.prepareFixedFlash(using: externalFlash) } }
        }
        .onChange(of: externalFlash.connected) { _, _ in if legacyFixedFlashUIEligible && !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.prepareFixedFlash(using: externalFlash) } }
        .onChange(of: externalFlash.ordinaryA2Selected) { _, selected in
            shutterTimer.cancel(); activeControl = ""
            if !selected && !a2GroupUIBlocksLegacy && !camera.verificationPresetApplying && !camera.a2DiagnosticRunning { camera.prepareFixedFlash(using: externalFlash) }
        }
        .onChange(of: externalFlash.captureEnabled) { _, _ in activeControl = ""; if legacyFixedFlashUIEligible && !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.prepareFixedFlash(using: externalFlash) } }
        .onChange(of: externalFlash.opticalSyncEnabled) { _, _ in if legacyFixedFlashUIEligible && !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.prepareFixedFlash(using: externalFlash) } }
        .onChange(of: externalFlash.fixedProfileEnabled) { _, _ in activeControl = ""; if legacyFixedFlashUIEligible && !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.prepareFixedFlash(using: externalFlash) } }
        .onChange(of: camera.timingTestRunning) { _, running in if !running { if legacyFixedFlashUIEligible && !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.prepareFixedFlash(using: externalFlash) } } }
        .onChange(of: showLevel) { _, enabled in if enabled && phase == .active { level.start() } else { level.stop() } }
        .onDisappear {
#if COSCAM_A2_NATIVE_PAIR_TRIAL
            nativePairTrial.stopNewShots(reason: "viewDisappeared")
#endif
            shutterTimer.cancel(); camera.cancelTimingTest(using: externalFlash); level.stop()
        }
#if COSCAM_A2_NATIVE_PAIR_TRIAL
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            // A finite catch for .task/scenePhase-active arriving while UIKit is
            // still inactive. No default, prepared, started or completed run
            // can claim this explicit deferred-first-start notification path.
            guard nativePairTrial.claimDeferredForegroundReevaluation(arguments: ProcessInfo.processInfo.arguments),
                  nativePairAllowsCameraStart() else { return }
            camera.start(using: externalFlash); externalFlash.resumeConnection(); camera.shootingSets.reconcileLibrary()
            nativePairTrial.startAfterCameraStart()
            if showLevel { level.start() }
        }
#endif
        .onChange(of: phase) { _, value in
            if value == .active {
                guard nativePairAllowsCameraStart() else { return }
                camera.start(using: externalFlash); externalFlash.resumeConnection()
#if COSCAM_A2_NATIVE_PAIR_TRIAL
                nativePairTrial.startAfterCameraStart()
#endif
                if legacyFixedFlashUIEligible && !camera.verificationPresetApplying && !externalFlash.a2ClockDiagnosticBusy && !camera.a2DiagnosticRunning { camera.prepareFixedFlash(using: externalFlash) }
                camera.shootingSets.reconcileLibrary(); if showLevel { level.start() }
            } else {
#if COSCAM_A2_NATIVE_PAIR_TRIAL
                nativePairTrial.stopNewShots() // Latch first; preserve existing product lifecycle below.
#endif
                shutterTimer.cancel(); camera.cancelTimingTest(using: externalFlash); camera.stop(); level.stop()
            }
        }
        .onChange(of: captureSheetShown) { _, shown in if shown { shutterTimer.cancel() } }
        .onChange(of: captureAvailable) { _, ready in
            if !ready && shutterTimer.stage == .countdown { shutterTimer.cancel() }
        }
        .sheet(isPresented: $showingSets) { ShootingSetPicker(store: camera.shootingSets).onAppear { camera.shootingSets.reconcileLibrary() } }
        .sheet(isPresented: $showingVerificationPreset) { verificationPresetDetails }
        .sheet(item: $timingShareFiles) { files in PhotoShareSheet(urls: files.urls) }
        .sheet(isPresented: $showingExternalFlash) {
            NavigationStack {
                ExternalFlashSettings(flash: externalFlash, controlsLocked: controlsBusy || camera.ordinaryFlashObservationActive, timingRange: camera.userFlashTimingRange)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了") { guard !externalFlash.a2ClockDiagnosticBusy else { return }; showingExternalFlash = false }.disabled(externalFlash.a2ClockDiagnosticBusy) } }
            }.preferredColorScheme(.dark).interactiveDismissDisabled(externalFlash.a2ClockDiagnosticBusy)
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                Form {
                    Section {
                        Picker("保存形式", selection: $camera.photoFormat) {
                            Text("JPEG・互換性優先").tag("jpeg")
                            if camera.supportsHEIF { Text("HEIF・容量を節約").tag("heif") }
                            if camera.supportsRAW { Text("RAW（DNG）・編集用").tag("raw") }
                        }.disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || fixedFlashLocked || camera.busy || camera.fixedFlashPreparing || camera.timingTestRunning || shutterTimer.isRunning)
                        if camera.photoFormat == "raw" {
                            Picker("RAWの種類", selection: $camera.rawChoice) {
                                ForEach(camera.rawChoices, id: \.self) { choice in
                                    Text(CameraModel.rawLabel(choice)).tag(choice)
                                }
                            }.pickerStyle(.navigationLink)
                                .disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || fixedFlashLocked || camera.busy || camera.fixedFlashPreparing || camera.timingTestRunning || shutterTimer.isRunning)
                        }
                    } header: { Text("写真") } footer: {
                        Text("端末が対応するRAW形式だけを表示します。すべてDNGで保存します。ロスレスは情報を保ち、ロッシーは一部の情報を削って容量を減らします。JPEG XLロッシーの品質は80%です。")
                    }
                    Section("照明") {
                        NavigationLink("外部フラッシュ") {
                            ExternalFlashSettings(flash: externalFlash, controlsLocked: controlsBusy || camera.ordinaryFlashObservationActive, timingRange: camera.userFlashTimingRange)
                        }.accessibilityIdentifier("camera.flashSettings")
                    }

#if DEBUG && COSCAM_INTERNAL_TOOLS
                    if showDiagnostics {
                    Section {
                        Picker("テスト方式", selection: $camera.timingTestMode) {
                            Text("露出切替・発光なし（6枚）").tag(15)
                            Text("1/15秒の光検出（25枚）").tag(14)
                            Text("ISO追従の再確認（31枚）").tag(13)
                            Text("ISO追従（31枚）").tag(12)
                            Text("光の検出を再確認（16枚）").tag(11)
                            Text("光を検出して撮影／62 ms比較（20枚）").tag(10)
                            Text("発光から撮影まで50／62／75 ms（34枚）").tag(9)
                            Text("4つのシャッター速度を比較（45枚）").tag(8)
                            Text("1/30秒で同期候補を反復（20枚）").tag(7)
                            Text("同期候補−50 msを反復（20枚）").tag(6)
                            Text("前後−330〜＋20 msを比較（43枚）").tag(4)
                            Text("遅延360〜520 msを比較（41枚）").tag(3)
                            Text("オン・オフを比較（20枚）").tag(2)
                            Text("時間差を順に変更").tag(1)
                            Text("同じ条件で3枚").tag(0)
                        }
                        if [8, 9, 10, 11, 12, 13, 14, 15].contains(camera.timingTestMode) {
                            Text(camera.timingTestConditions)
                        }
                        if camera.timingTestMode == 7 {
                            Text("同期候補の時間差・ISO100・発光1/128・保存形式はそのまま、露光時間だけ1/30秒に広げます。発光が一部だけ写る状態が減るかを、オフ5枚と反復撮影で比較します。")
                        }
                        if camera.timingTestMode == 6 {
                            Text("発光を捉えた候補の再現確認。手動1/125秒・ISO100・発光1/128のまま、撮影指示の50 ms前に発光命令を送ります。±5 msの条件と発光オフも比較します。")
                        }
                        if camera.timingTestMode == 4 {
                            Text("手動1/125秒・ISO100。−330〜＋20 msを10 ms刻みで、順番を変えて比較します。負は発光命令が先、正は撮影指示が先です。発光オフ6枚と、最初の慣らし1枚を保存します。")
                        }
                        if camera.timingTestMode == 3 {
                            Text("手動1/125秒・ISO100。＋360〜＋520 msを10 ms刻みで各2回、順番を変えて比較します。発光オフ6枚と、最初に比較から除外する慣らし1枚を保存します。指定値だけでなく写真ごとの実測時刻で比較します。")
                        }
                        if camera.timingTestMode == 2 {
                            Text("発光＋50 ms固定。オフ→オン→オン→オフを5回繰り返し、撮影順の偏りを抑えます。")
                        }
                        if camera.timingTestMode == 1 {
                            Stepper("発光の時間差・開始 \(camera.timingSweep.startMilliseconds) ms", value: $camera.timingSweep.startMilliseconds, in: -600...600)
                            Stepper("終了 \(camera.timingSweep.endMilliseconds) ms", value: $camera.timingSweep.endMilliseconds, in: -600...600)
                            Picker("刻み幅", selection: $camera.timingSweep.stepMilliseconds) {
                                ForEach([1, 2, 5, 10, 25, 50], id: \.self) { Text("\($0) ms").tag($0) }
                            }
                            Toggle("最初に発光オフを1枚撮る", isOn: $camera.timingSweep.includeReference)
                        }
                        if ![8, 9, 10, 11, 12, 13, 14, 15].contains(camera.timingTestMode) {
                            Picker("保存後の待ち時間", selection: $camera.timingTestIntervalSeconds) {
                                ForEach([5, 10, 20], id: \.self) { Text("\($0)秒").tag($0) }
                            }
                        }
                        if let count = camera.timingTestSteps?.count {
                            Text("合計\(count)枚。撮影画面の黄色いボタンで開始します。")
                        } else {
                            Text("開始・終了の範囲を確認し、合計101枚以内になる刻み幅を選んでください。").foregroundStyle(.orange)
                        }
                    } header: { Text("フラッシュの時間差テスト") } footer: {
                        Text("撮影指示を基準に、＋は発光が後、−は発光が先です。テスト発光は撮影完了の通知では取り消しません。露出・光量・保存形式は同じまま比較し、設定値と実測値を写真に残します。指定値どおりの間隔を保証するものではありません。撮影中はカメラ・被写体・照明を固定してください。")
                    }.disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || camera.busy || camera.fixedFlashPreparing || camera.timingTestRunning)
                    }
#endif


                    Section("シャッター音") {
                        Toggle("シャッター音を消す", isOn: $camera.silentShutter)
                            .disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || !camera.ready || !camera.supportsSilentShutter || camera.busy)
                        Text(!camera.ready ? "対応状況を確認中" : camera.supportsSilentShutter
                             ? "通常撮影で消音を利用できます。"
                             : "現在の端末状態では、写真撮影の公式消音機能は利用できません。")
                            .font(.caption)
                    }
                    Section("フォーカス") {
                        Text("被写体をダブルタップすると、顔以外も細い黄色枠で追跡します。シングルタップで解除し、その位置にピントを合わせます。見失った場合は選んだ部分の見た目を使って再検出します。角度・照明の変化や似た模様では再検出できない場合があります。その場合は再度ダブルタップしてください。")
                            .font(.caption)
                        Toggle("顔を選んで追従", isOn: $camera.faceTrackingEnabled)
                            .disabled(externalFlash.a2ClockDiagnosticBusy || !camera.faceTrackingAvailable)
                        Text("白い顔枠をタップすると黄色になり追従します。見失った後、顔が一つなら自動で再検出します。複数の顔がある場合は再度選んでください。個人を識別する機能ではないため、別の人が一人だけ入った場合もその顔に合わせます。顔以外をタップすると追従を解除します。").font(.caption)
                    }
                    Section("撮影ガイド") {
                        Toggle("調整コントロールを表示", isOn: $showAdjustmentControls)
                        Toggle("グリッド（3×3）", isOn: $showGrid)
                        Toggle("水平器", isOn: $showLevel)
                        Text("ガイドは写真には保存されません。水平になると中央の線が黄色になります。").font(.caption)
                    }.disabled(externalFlash.a2ClockDiagnosticBusy)
                    Section("プリセット") {
                        Text("撮影画面で調整してから保存します。P1・P2を押すと保存した設定を呼び出せます。").font(.caption)
                        ForEach(1...2, id: \.self) { slot in
                            Button("現在の設定をP\(slot)に保存") { camera.savePreset(slot) }
                                .disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || !camera.ready || camera.busy || camera.fixedFlashPreparing || camera.timingTestRunning || shutterTimer.isRunning)
                        }
                        Text(camera.message).font(.caption)
                    }

#if DEBUG && COSCAM_INTERNAL_TOOLS
                    if showDiagnostics {
                    Section("比較テスト") {
                        Button("絞りの実機検証") { camera.checkAperture() }.disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || !camera.ready || camera.busy || camera.fixedFlashPreparing || camera.timingTestRunning || shutterTimer.isRunning)
                        Button("3枚で絞りを比較撮影") { camera.comparePhotos() }.disabled(externalFlash.a2ClockDiagnosticBusy || camera.a2DiagnosticRunning || !camera.ready || camera.busy || camera.fixedFlashPreparing || camera.timingTestRunning || shutterTimer.isRunning)
                        NavigationLink("撮った比較写真を見る") { ComparisonGallery() }
                        if !camera.diagnostic.isEmpty { Text(camera.diagnostic).font(.caption.monospaced()) }
                    }
                    }
#endif

                    Section("アプリ情報") {
                        NavigationLink("ライセンス") { ThirdPartyLicenses() }
                    }
                }.disabled(camera.verificationPresetApplying)
                    .navigationTitle("設定").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完了") { guard !externalFlash.a2ClockDiagnosticBusy else { return }; showingSettings = false }.disabled(externalFlash.a2ClockDiagnosticBusy) }
            }.preferredColorScheme(.dark).interactiveDismissDisabled(externalFlash.a2ClockDiagnosticBusy)
        }
        .sheet(isPresented: $showingPhoto) {
LastPhotoReview(camera: camera, store: camera.shootingSets)
        }
        // View input lock only. The native entry uses the unchanged model predicate.
        // The disabled environment also reaches any presented controls.
        .disabled(nativePairOwnsUI)
        .allowsHitTesting(!nativePairOwnsUI)
    }
    #endif
}
