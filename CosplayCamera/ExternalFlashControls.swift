import SwiftUI

@MainActor struct ExternalFlashSettings: View {
    @ObservedObject var flash: ExternalFlash
    var controlsLocked = false
    @State private var showingDetailsAndDiagnostics = false
    @State private var groupSelectionRevision = 0
    private var diagnosticLocked: Bool { controlsLocked || flash.verificationPresetSessionActive || flash.a2ClockDiagnosticBusy || flash.ordinaryA2Busy || flash.nGroupBusy }
    private var groupSelectionBlocksLegacy: Bool {
        _ = groupSelectionRevision
        return A2GroupSelectionUIModel.blocksLegacySelection(A2GroupSelectionStore().load())
    }
    var timingRange: ClosedRange<Double> = -15...15
    // Selection presentation is kept together so a future peer-list binding can
    // replace these existing slots without changing the ordinary capture controls.
    @ViewBuilder private var ordinaryA2TargetSummary: some View {
        LabeledContent("撮影先", value: flash.ordinaryA2Name ?? "A2")
            .accessibilityIdentifier("a2Ordinary.selectedTarget")
        if let secondName = flash.ordinaryA2SecondaryName {
            LabeledContent("2台目", value: secondName)
                .accessibilityIdentifier("a2Dual.selectedSecondary")
            Button("2台目を外して1台撮影に戻す") {
                guard !diagnosticLocked else { return }
                flash.clearOrdinaryA2SecondaryTarget()
            }.accessibilityIdentifier("a2Dual.removeSecondary")
        }
        LabeledContent("使用台数", value: flash.ordinaryA2SecondaryDeviceID == nil ? "1台" : "2台")
            .accessibilityIdentifier("a2Ordinary.selectedCount")
    }
    private var detailsAndDiagnosticsExpanded: Binding<Bool> {
        Binding(get: { showingDetailsAndDiagnostics || flash.a2ClockDiagnosticBusy },
                set: { showingDetailsAndDiagnostics = $0 })
    }
    @ViewBuilder private var a2DetailsAndDiagnostics: some View {
        if flash.ordinaryA2Selected, flash.ordinaryA2SecondaryDeviceID != nil {
            Section {
                Text("Aは1台目、Bは2台目です。両方の接続・時計・出力準備を揃え、早い帯74–77 msで次の1枚だけ比較します。")
                    .font(.caption)
                Button("次の1枚：OFF（送信0）") { flash.armA2EmissionComparison(.off) }
                    .disabled(diagnosticLocked || !flash.canArmA2EmissionComparison)
                    .accessibilityIdentifier("a2EmissionComparison.armOff")
                Button("次の1枚：Aのみ（送信1）") { flash.armA2EmissionComparison(.a) }
                    .disabled(diagnosticLocked || !flash.canArmA2EmissionComparison)
                    .accessibilityIdentifier("a2EmissionComparison.armA")
                Button("次の1枚：Bのみ（送信1）") { flash.armA2EmissionComparison(.b) }
                    .disabled(diagnosticLocked || !flash.canArmA2EmissionComparison)
                    .accessibilityIdentifier("a2EmissionComparison.armB")
                Button("次の1枚：AB（送信2）") { flash.armA2EmissionComparison(.ab) }
                    .disabled(diagnosticLocked || !flash.canArmA2EmissionComparison)
                    .accessibilityIdentifier("a2EmissionComparison.armAB")
            } header: { Text("共通早い帯・次の1枚だけ発光比較") } footer: {
                Text("1/30秒・ISO100・f/2.2・3200 K・Bayer RAWが必要です。予約は60秒で失効し、白いシャッター1回で消費します。OFFも両方を準備します。光学同期は未校正です。")
            }.disabled(diagnosticLocked)
            Section {
                Text("選択した2台で、次の白いシャッター1回だけ比較します。1/30秒・ISO100・3200 K・Bayer RAWの固定条件が必要です。")
                    .font(.caption)
                Button("次の1枚を早い帯（74–77 ms）で比較") { flash.armA2PhaseComparison(.early) }
                    .disabled(diagnosticLocked || !flash.canArmA2PhaseComparison)
                    .accessibilityIdentifier("a2PhaseComparison.armEarly")
                Button("次の1枚を中央帯（85–92 ms）で比較") { flash.armA2PhaseComparison(.central) }
                    .disabled(diagnosticLocked || !flash.canArmA2PhaseComparison)
                    .accessibilityIdentifier("a2PhaseComparison.armCentral")
            } header: { Text("二灯・次の1枚だけ位相比較") } footer: {
                Text("選択だけでは接続・発光しません。予約は60秒、前景を離れる操作、撮影先の変更で失効します。撮影失敗でも使い直しません。通常撮影は2台選択時に早い帯、1台選択時に中央帯です。光学同期は未校正です。")
            }.disabled(diagnosticLocked)
        }
        Section {
            Text("時計通信を15秒記録します。撮影・発光は行いません。接続待ちは最大15秒です。")
                .font(.caption)
            if flash.a2ClockDiagnosticBusy {
                ProgressView()
                Button("時計記録を停止") { flash.cancelA2ClockDiagnostic() }
                    .accessibilityIdentifier("a2Clock.stop")
            } else {
                ForEach(flash.devices.filter { FlashConnectionRoute.forName($0.name) == .a2StagedDiagnostic }) { device in
                    Button("\(device.name)の時計を記録") {
                        guard !controlsLocked else { return }
                        flash.beginA2ClockDiagnostic(deviceID: device.id)
                    }.disabled(diagnosticLocked || !flash.canStartA2ClockDiagnostic(deviceID: device.id))
                        .accessibilityIdentifier("a2Clock.start." + device.id.uuidString)
                }
            }
            if !flash.a2ClockDiagnosticStatus.isEmpty {
                Text(flash.a2ClockDiagnosticStatus).font(.caption).accessibilityIdentifier("a2Clock.status")
            }
            if let report = flash.a2ClockDiagnosticReport, !flash.a2ClockDiagnosticBusy {
                ShareLink("時計記録を書き出す", item: report).accessibilityIdentifier("a2Clock.export")
            }
        } header: { Text("A2時計記録（撮影なし）") } footer: {
            Text("検索したA2を選んで開始します。記録は自動停止し、再接続しません。この時計記録では撮影・発光しません。HCIとの照合は別途必要です。")
        }
        if flash.ordinaryA2Selected {
            Section {
                Text("撮影した原本は光の有無にかかわらず保存します。条件が成立しなければ撮影を中止します。自動の再発光・再撮影はありません。")
                Text("今回の検証設定はカメラ設定と共通の希望光量をM1/128へ変更します。希望光量は従来トリガーとも共通です。灯体の実設定は次の撮影で要求し、読み戻せません。タイミング補正と保存設定は保持します。")
                    .font(.caption)
            } header: { Text("A2の撮影と保存") }
        }
        if flash.ordinaryA2Selected {
            Section("撮影条件") {
                Text("実絞りは読み取り専用で、読取値を保持します。既存のA2検証経路はBayer RAW・主カメラ1倍・手動1/30秒・ISO100・実絞りf/2.2・WB固定3200K・追跡オフの1枚撮影を条件としています。撮影画面の「A2プリセット」で合わせ、読み戻しと差分を確認してください。照射と光学同期は未確認です。")
                Text("選択だけでは接続・発光しません。続けて撮る間は接続を再利用し、再準備が必要な場合は撮影時に確認します。準備が揃わないときは撮影せず、理由を表示します。")
                Text("複数台の選択表示は、各灯の接続・時計・チャージ完了や写真への照射を証明しません。")
                Text("従来トリガーの接続先は保持します。A2プリセットを適用すると、共通の希望光量はM1/128へ変わります。灯体の実設定は未読取で、ACKは読み戻しではありません。A2の元のモード・光量は撮影後に復元しません。")
            }.font(.caption)
        }
    }
    var body: some View {
        Form {
            Section {
                if flash.ordinaryA2Selected && !groupSelectionBlocksLegacy {
                    ordinaryA2TargetSummary
                    if !flash.ordinaryA2Busy {
                        Button("従来トリガーへ戻す") { flash.selectLegacyCaptureTarget() }
                            .accessibilityIdentifier("a2Ordinary.selectLegacy")
                    }
                }
                if flash.connected {
                    LabeledContent(flash.ordinaryA2Selected ? "主灯の接続" : "接続先",
                                   value: flash.ordinaryA2Selected ? (flash.ordinaryA2Name ?? "A2") : (flash.rememberedName ?? "トリガー"))
                } else {
                    Text(flash.status).font(.callout)
                }
                if flash.connected || flash.connecting { Button("切断") { flash.disconnect() } }
                else {
                    if !flash.ordinaryA2Selected && !groupSelectionBlocksLegacy {
                        SecureField("接続コード（初期値は0を6個）", text: $flash.code).keyboardType(.numberPad)
                        if let name = flash.rememberedName {
                            Button("\(name)に再接続") { flash.reconnect() }
                        }
                    }
                    Button(flash.scanning ? "検索し直す" : "トリガーを探す") { flash.scan() }
                    ForEach(flash.devices) { device in
                        if FlashConnectionRoute.forName(device.name) == .a2StagedDiagnostic {
                            Button("\(device.name)を撮影先に選ぶ") {
                                guard !diagnosticLocked else { return }
                                flash.selectOrdinaryA2Target(device)
                            }.disabled(groupSelectionBlocksLegacy).accessibilityIdentifier("a2Ordinary.select." + device.id.uuidString)
                            if flash.ordinaryA2Selected, device.id != flash.ordinaryA2DeviceID {
                                Button("\(device.name)を2台目に選ぶ") {
                                    guard !diagnosticLocked else { return }
                                    flash.selectOrdinaryA2SecondaryTarget(device)
                                }.disabled(groupSelectionBlocksLegacy).accessibilityIdentifier("a2Dual.selectSecondary." + device.id.uuidString)
                            }
                        } else if !flash.ordinaryA2Selected && !groupSelectionBlocksLegacy {
                            Button(device.name) { flash.connect(device) }
                        }
                    }
                }
            } header: { Text("Bluetooth接続") } footer: {
                Text(groupSelectionBlocksLegacy
                    ? "3台以上の撮影先は下の構成で選択します。保存だけでは接続・発光しません。"
                    : (flash.ordinaryA2Selected
                        ? "選んだA2で白いシャッターを使います。Godox公式アプリは終了してください。"
                        : "前回接続したトリガーは、アプリに戻ると自動で再接続します。Godox公式アプリは終了してください。接続コードは保存しません。変更したコードはアプリを起動し直した際に入力してください。"))
            }
            .disabled(diagnosticLocked)
            A2GroupSelectionControls(flash: flash, controlsLocked: diagnosticLocked) {
                groupSelectionRevision += 1
                flash.objectWillChange.send()
            }
            if flash.hasPendingA2EmissionComparison {
                Section {
                    if let armed=flash.a2EmissionComparisonArmedTitle {
                        Text("次の1枚："+armed).accessibilityIdentifier("a2EmissionComparison.armed")
                    } else if flash.hasPendingA2EmissionComparison {
                        Text("比較の予約が失効しました。予約を取り消すか新しく予約してください")
                            .accessibilityIdentifier("a2EmissionComparison.expired")
                    }
                    if flash.hasPendingA2EmissionComparison {
                        Button("発光比較の予約を取り消す") { flash.clearArmedA2EmissionComparison() }
                            .accessibilityIdentifier("a2EmissionComparison.cancel")
                    }
                } header: { Text("発光比較の予約") }
            }
            if let armed = flash.a2PhaseComparisonArmedTitle {
                Section {
                    Text("次の1枚：" + armed).accessibilityIdentifier("a2PhaseComparison.armed")
                    Button("比較の予約を取り消す") { flash.clearArmedA2PhaseComparison() }
                        .accessibilityIdentifier("a2PhaseComparison.cancel")
                } header: { Text("位相比較の予約") }
            }
            if !groupSelectionBlocksLegacy {
            Section {
                if flash.ordinaryA2Selected {
                    FlashPowerControl(flash: flash, controlsLocked: diagnosticLocked)
                } else {
                if flash.captureEnabled {
                FlashPowerControl(flash: flash, controlsLocked: diagnosticLocked)
                if CameraDeveloperTools.enabled || (flash.connected && flash.appliedStops != flash.stops && !flash.applying) {
                    Button("光量を適用") { flash.applyPower() }.disabled(diagnosticLocked || !flash.connected || flash.applying || flash.awaitingCapture || flash.coolingDown)
                }
                }
                Button { flash.test() } label: {
                    Label(flash.coolingDown ? "発光を準備中" : "発光を確認", systemImage: "bolt.fill")
                }.disabled(diagnosticLocked || !flash.canTest).opacity(!diagnosticLocked && flash.canTest ? 1 : 0.4)
                }
            } header: { Text(flash.ordinaryA2Selected ? "A2・固定光量" : "Aグループ・手動") } footer: {
                if !flash.ordinaryA2Selected { Text("フラッシュ本体とトリガーのチャンネル・IDを合わせてください。") }
            }
            }
            Section {
                Toggle("外部フラッシュを使う", isOn: $flash.captureEnabled)
                    .disabled(diagnosticLocked || flash.awaitingCapture)
#if DEBUG && COSCAM_INTERNAL_TOOLS
                if CameraDeveloperTools.enabled && !flash.ordinaryA2Selected && !groupSelectionBlocksLegacy {
                Toggle("同期用の撮影条件を維持", isOn: $flash.fixedProfileEnabled).disabled(diagnosticLocked)
                Toggle("光を検出して撮影", isOn: $flash.opticalSyncEnabled)
                    .disabled(diagnosticLocked || flash.awaitingCapture || !flash.fixedProfileEnabled)
                if flash.captureEnabled { Text(flash.captureReadiness).font(.callout) }
                if flash.captureEnabled && flash.fixedProfileEnabled {
                    Text(flash.opticalSyncEnabled ? "1/30秒・ISO100・F2.2・1倍・ProRAW\n光を検出して撮影・光量は調整できます" : "1/30秒・ISO100・F2.2・1倍・ProRAW\n発光命令を撮影指示の50 ms前に送信・光量は調整できます")
                    Text("白いシャッターに適用します。接続後は選んだ光量を自動送信します。")
                        .font(.caption)
                }
                if flash.captureEnabled && !flash.fixedProfileEnabled {
                    Picker("発光タイミングの基準", selection: $flash.captureAnchor) {
                        ForEach(FlashCaptureAnchor.allCases, id: \.self) { anchor in
                            Text(anchor.title).tag(anchor)
                        }
                    }.disabled(diagnosticLocked || flash.awaitingCapture)
                    VStack(alignment: .leading) {
                        Stepper(value: $flash.captureDelayMilliseconds, in: 0...200, step: 1) {
                            Text("発光の遅延：\(Int(flash.captureDelayMilliseconds)) ms")
                                .monospacedDigit()
                        }
                        Slider(value: $flash.captureDelayMilliseconds, in: 0...200, step: 1)
                            .accessibilityLabel("発光の遅延")
                            .accessibilityValue("\(Int(flash.captureDelayMilliseconds))ミリ秒")
                    }.disabled(diagnosticLocked || flash.awaitingCapture)
                }
                }
#endif
            } header: { Text("撮影") } footer: {
                Text(groupSelectionBlocksLegacy
                    ? "三灯以上の同期撮影は研究用です。実機での確認はこれからです。"
                    : (flash.ordinaryA2Selected
                        ? "撮影画面の「A2プリセット」で固定条件を適用できます。"
                        : "外部フラッシュは手動露出・ProRAWで撮影します。撮影画面で光量を調整できます。"))
            }
            if !flash.ordinaryA2Selected && !groupSelectionBlocksLegacy {
            Section {
                Toggle("光の検出を待たずに撮影", isOn: $flash.captureWithoutDetection)
                    .accessibilityIdentifier("flash.independentCapture")
                Toggle("フラッシュが写っていない写真も保存", isOn: $flash.saveUnlitPhotos)
                    .accessibilityIdentifier("flash.saveUnlit")
            } header: { Text("撮影と保存") } footer: {
                Text("タイミング補正がオン、または未照射写真の保存がオフのときも、検出を待たずに撮影します。保存をオフにすると撮影後に発光なしの比較画像を取得するため、少し時間がかかります。判定できない写真は保存します。")
            }.disabled(diagnosticLocked || flash.awaitingCapture)
            Section {
                Toggle("発光タイミングを調整", isOn: $flash.timingAdjustmentEnabled)
                    .accessibilityIdentifier("flash.timingEnabled")
                if flash.timingAdjustmentEnabled {
                    Stepper(value: $flash.timingCorrectionMilliseconds, in: timingRange, step: 1) {
                        LabeledContent("共通補正", value: String(format: "%+.0f ms", flash.timingCorrectionMilliseconds))
                    }.accessibilityIdentifier("flash.timingStep")
                    if !timingRange.contains(flash.timingCorrectionMilliseconds) {
                        Text("この撮影条件では ±\(Int(timingRange.upperBound)) ms以内に調整してください")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Slider(value: Binding(get: { min(timingRange.upperBound, max(timingRange.lowerBound, flash.timingCorrectionMilliseconds)) },
                        set: { flash.timingCorrectionMilliseconds = $0 }), in: timingRange, step: 1)
                        .accessibilityLabel("発光タイミング補正")
                        .accessibilityValue(String(format: "%+.0fミリ秒", flash.timingCorrectionMilliseconds))
                        .accessibilityIdentifier("flash.timingOffset")
                    HStack { Text("早める −"); Spacer(); Text("＋ 遅らせる") }.font(.caption).foregroundStyle(.secondary)
                }
                Button("標準のタイミングに戻す") { flash.resetTimingAdjustment() }
                    .accessibilityIdentifier("flash.timingReset")
                    .disabled(!flash.timingAdjustmentEnabled && flash.timingCorrectionMilliseconds == 0)
            } header: { Text("タイミング補正") } footer: {
                Text("機材に合わせて発光のタイミングを調整します。最適な値は未設定です。オフで標準動作に戻ります。")
            }.disabled(diagnosticLocked || flash.awaitingCapture || flash.applying || flash.coolingDown)
            }
            if !groupSelectionBlocksLegacy {
            Section {
                DisclosureGroup(isExpanded: detailsAndDiagnosticsExpanded) {
                    a2DetailsAndDiagnostics
                } label: {
                    Label("詳細と診断", systemImage: "info.circle")
                }.accessibilityIdentifier("flash.detailsAndDiagnostics")
            }
            }
        }.navigationTitle("外部フラッシュ").navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(flash.a2ClockDiagnosticBusy || flash.ordinaryA2PresentationBusy)
            .interactiveDismissDisabled(flash.a2ClockDiagnosticBusy || flash.ordinaryA2PresentationBusy)
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in groupSelectionRevision += 1 }
    }
}

@MainActor struct FlashPowerControl: View {
    @ObservedObject var flash: ExternalFlash
    var compact = false
    var controlsLocked = false
    private var groupSelectionBlocksLegacy: Bool {
        A2GroupSelectionUIModel.blocksLegacySelection(A2GroupSelectionStore().load())
    }
    private var disabled: Bool { controlsLocked || flash.verificationPresetSessionActive || groupSelectionBlocksLegacy || flash.ordinaryA2Selected || flash.ordinaryA2Busy || flash.applying || flash.awaitingCapture || flash.coolingDown }
    var body: some View {
        Group {
        if groupSelectionBlocksLegacy {
            A2GroupR23PowerControl(locked: controlsLocked || flash.nGroupBusy)
        } else if flash.ordinaryA2Selected {
            LabeledContent("A2光量", value: "M 1/128・固定")
                .accessibilityIdentifier("a2Ordinary.fixedPower")
                .accessibilityHint("読み取り専用です。灯体の実設定は未読取です")
        } else {
        VStack(spacing: 2) {
            HStack {
                Text("フラッシュ光量").font(.caption)
                Spacer()
                Menu {
                    ForEach(0...8, id: \.self) { stops in
                        Button { guard !disabled else { return }; flash.choosePower(stops) } label: {
                            if stops == flash.stops { Label("1/\(1 << stops)", systemImage: "checkmark") }
                            else { Text("1/\(1 << stops)") }
                        }
                    }
                } label: {
                    Text("1/\(1 << flash.stops)").font(.subheadline.monospacedDigit().weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44)
                }.disabled(disabled).accessibilityLabel("フラッシュ光量を直接選択")
                    .accessibilityValue("1/\(1 << flash.stops)")
                if flash.applying { ProgressView().controlSize(.small) }
                else if flash.appliedStops != flash.stops {
                    Text(flash.connected ? (flash.captureEnabled ? "未送信" : "発光オンで適用") : "未接続").font(.caption2)
                }
            }
            HStack(spacing: 8) {
                Button { guard !disabled else { return }; flash.choosePower(flash.stops + 1) } label: {
                    Image(systemName: "minus").frame(width: 44, height: 44)
                }.disabled(disabled || flash.stops >= 8).accessibilityLabel("フラッシュを一段弱くする")
                Slider(value: Binding(get: { Double(8 - flash.stops) }, set: { flash.stops = 8 - Int($0.rounded()) }),
                       in: 0...8, step: 1, onEditingChanged: { editing in
                    if !editing { flash.choosePower(flash.stops) }
                }).frame(minHeight: 44).disabled(disabled)
                    .accessibilityLabel("フラッシュ光量")
                    .accessibilityValue("1/\(1 << flash.stops)")
                Button { guard !disabled else { return }; flash.choosePower(flash.stops - 1) } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44)
                }.disabled(disabled || flash.stops <= 0).accessibilityLabel("フラッシュを一段強くする")
            }.buttonStyle(.plain)
            if !compact { HStack {
                Text("弱い 1/256")
                Spacer()
                Text("強い 1/1")
            }.font(.caption2).foregroundStyle(.secondary) }
        }
        }
        }.accessibilityIdentifier("flashPowerControl")
    }
}

// A shooting adjustment, independent of developer diagnostics and flash power.
@MainActor struct FlashTimingQuickControl: View {
    @ObservedObject var flash: ExternalFlash
    let timingRange: ClosedRange<Double>
    var controlsLocked = false
    private var groupSelectionBlocksLegacy: Bool {
        A2GroupSelectionUIModel.blocksLegacySelection(A2GroupSelectionStore().load())
    }
    private var locked: Bool { controlsLocked || groupSelectionBlocksLegacy || flash.nGroupBusy || flash.ordinaryA2Selected || flash.ordinaryA2Busy || flash.applying || flash.awaitingCapture || flash.coolingDown }
    private func step(_ amount: Double) {
        guard !locked else { return }
        // Display the real persisted value, including an out-of-range value after
        // a lens change. Only an explicit press moves it into the current range.
        flash.timingCorrectionMilliseconds = min(timingRange.upperBound,
            max(timingRange.lowerBound, flash.timingCorrectionMilliseconds + amount))
    }
    var body: some View {
        Group {
        if flash.ordinaryA2Selected || groupSelectionBlocksLegacy {
            Text("A2・固定撮影条件").font(.caption)
                .accessibilityIdentifier("a2Ordinary.fixedTiming")
        } else {
        HStack(spacing: 0) {
            Button { step(-1) } label: { Image(systemName: "minus").font(.system(size: 20, weight: .semibold))
                    .frame(width: 56, height: 48).contentShape(Rectangle()) }
                .disabled(locked || flash.timingCorrectionMilliseconds <= timingRange.lowerBound)
                .accessibilityLabel("発光を1ミリ秒早める").accessibilityIdentifier("flash.timingEarlier")
            Text(String(format: "%+.0f ms", flash.timingCorrectionMilliseconds))
                .font(.subheadline.monospacedDigit().weight(.semibold)).frame(minWidth: 64)
                .foregroundStyle(timingRange.contains(flash.timingCorrectionMilliseconds) ? Color.yellow : Color.orange)
                .accessibilityLabel("発光タイミング補正")
                .accessibilityValue(String(format: "%+.0fミリ秒", flash.timingCorrectionMilliseconds))
                .accessibilityIdentifier("flash.timingValue")
            Button { step(1) } label: { Image(systemName: "plus").font(.system(size: 20, weight: .semibold))
                    .frame(width: 56, height: 48).contentShape(Rectangle()) }
                .disabled(locked || flash.timingCorrectionMilliseconds >= timingRange.upperBound)
                .accessibilityLabel("発光を1ミリ秒遅らせる").accessibilityIdentifier("flash.timingLater")
        }.buttonStyle(.plain).foregroundStyle(.yellow)
            .background(.black.opacity(0.3), in: Capsule())
            .accessibilityElement(children: .contain)
        }
        }
    }
}

// R23v2: A2 group output power + recharge-wait mode. Stored only; each Take reads the
// values once at its start and freezes them into its evidence. Nothing is sent from here.
@MainActor struct A2GroupR23PowerControl: View {
    var locked = false
    @AppStorage(A2GroupR23Selections.powerKey) private var powerStops: Int = A2GroupPowerLevel.default.rawValue
    @AppStorage(A2GroupR23Selections.waitModeKey) private var waitMode: String = A2GroupRechargeWaitMode.adaptive.rawValue
    @AppStorage(A2GroupR26FireTiming.modeKey) private var fireTimingMode: Int = A2GroupR26FireTiming.automatic
    private var level: A2GroupPowerLevel? { A2GroupPowerLevel(rawValue: powerStops) }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                LabeledContent("A2希望光量", value: level.map { $0.label + ($0.confidence == .observedOfficialApp ? "" : "・推定コード") } ?? "未選択")
                    .accessibilityIdentifier("a2Group.fixedPower")
                    .accessibilityHint("各撮影の開始時に1回読み、全灯へ同じ光量を要求します。灯体の実設定は未読取です")
                Menu {
                    ForEach(A2GroupPowerLevel.allCases.reversed(), id: \.self) { p in
                        Button { guard !locked else { return }; powerStops = p.rawValue } label: {
                            if p == level { Label(p.label, systemImage: "checkmark") } else { Text(p.label) }
                        }
                    }
                } label: { Image(systemName: "slider.horizontal.3").frame(minWidth: 44, minHeight: 44) }
                    .disabled(locked).accessibilityLabel("A2の光量を選択").accessibilityIdentifier("a2Group.powerMenu")
            }
            if let level, level.confidence != .observedOfficialApp {
                Text("1/128以外は公式アプリの記録から導いた推定コード（A0 01 \(String(format: "%02X", level.wireValue)) …）です。ACKは光量の反映を保証しません（誤ったコードでもACKが返る可能性があります・未確認）。ACKが返らなければ撮影せずに中止します。写真の記録には適用光量を書きません。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            // R26: one line only (R25's long caption squeezed the live preview).
            HStack {
                LabeledContent("A2発光タイミング", value: A2GroupR26FireTiming.validMode(fireTimingMode) ? A2GroupR26FireTiming.label(fireTimingMode) : "未選択")
                    .accessibilityIdentifier("a2Group.fireTiming")
                    .accessibilityHint("自動はシャッター速度に合わせて発光を遅らせます。固定は研究用です")
                Menu {
                    ForEach([A2GroupR26FireTiming.automatic] + A2GroupR26FireTiming.fixedChoices.map { Int($0) }, id: \.self) { m in
                        Button { guard !locked else { return }; fireTimingMode = m } label: {
                            let text = m == A2GroupR26FireTiming.automatic ? "自動（推奨）" : A2GroupR26FireTiming.label(m)
                            if m == fireTimingMode { Label(text, systemImage: "checkmark") } else { Text(text) }
                        }
                    }
                } label: { Image(systemName: "timer").frame(minWidth: 44, minHeight: 44) }
                    .disabled(locked).accessibilityLabel("A2の発光タイミングを選択").accessibilityIdentifier("a2Group.fireTimingMenu")
            }
            Picker("充電待ち", selection: $waitMode) {
                ForEach(A2GroupRechargeWaitMode.allCases, id: \.rawValue) { m in Text(m.label).tag(m.rawValue) }
            }.pickerStyle(.segmented).disabled(locked).accessibilityIdentifier("a2Group.rechargeWaitMode")
            Text(waitMode == A2GroupRechargeWaitMode.adaptive.rawValue
                 ? "充電完了の信号は未確認です。1/128より強い光量では、各灯の応答時間・無応答・発光報告から学習した推定分だけ次の撮影を待ちます（固定待ちなし・未検証）。"
                 : "充電完了の信号は未確認です。推定値は記録のみで、撮影は待ちません。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
