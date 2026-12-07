import SwiftUI

struct CameraAdjustmentRails: View {
    @ObservedObject var camera: CameraModel
    let locked: Bool

    private var durationBounds: ClosedRange<Double>? {
        CameraRailPresentation.selectableDurationBounds(actual: camera.actualExposureDurationBounds,
            denominator: camera.shutterBounds)
    }
    private var duration: Double {
        let current = camera.exposureChoice == 2
            ? (camera.shutter.isFinite && camera.shutter > 0 ? 1 / camera.shutter : .nan)
            : camera.actualDuration
        // Display only: reciprocal storage can differ from its catalog duration
        // by an ULP. This never writes or migrates an unrelated off-grid value.
        return CameraEdgeSelection.canonical(current, in: CameraControlSteps.shutterDurations(durationBounds),
            relativeTolerance: 1e-12)
    }
    private var iso: Double { camera.exposureChoice == 2 ? camera.sensitivity : camera.actualISO }

    // R22v4 (tele ISO 400→100): a direct pick made while the rails are locked (lens switch,
    // 撮影設定を適用中…, WB applying) was silently dropped, or its open menu was disabled under
    // the finger. Keep the latest pick and apply it, re-validated, when the lock clears.
    // Bounded: only a short transient lock is bridged (5 s), and a lens / exposure-mode /
    // WB-auto change made meanwhile discards the queued pick (it belonged to other settings).
    enum PendingPick: Equatable { case shutter(Double), iso(Double), whiteBalance(Double) }
    @State private var pendingPick: PendingPick?
    @State private var pendingPickAt: Date?
    private static let pendingPickLifetime: TimeInterval = 5
    private func pick(_ value: PendingPick) {
        // R22v4 (review-2/3): never queue across any A2 flash Take (N or 1/2-light); its busy gaps must not see a replay.
        if camera.a2FlashTakeActive { clearPendingPick(); return }
        if locked { pendingPick = value; pendingPickAt = Date(); return }
        clearPendingPick(); apply(value)
    }
    private func clearPendingPick() { pendingPick = nil; pendingPickAt = nil }
    private func apply(_ value: PendingPick) {
        switch value {
        case .shutter(let seconds):
            guard CameraControlSteps.shutterDurations(durationBounds).contains(seconds) else { return }
            preserveMeteredSettings()
            camera.shutter = 1 / seconds
        case .iso(let iso):
            guard CameraControlSteps.iso(camera.actualISOEndpoints).contains(iso) else { return }
            preserveMeteredSettings()
            camera.sensitivity = iso
        case .whiteBalance(let kelvin):
            guard camera.validWhiteBalanceTemperatures.contains(kelvin) else { return }
            camera.chooseWhiteBalance(temperature: kelvin)
        }
    }

    private func preserveMeteredSettings() {
        guard camera.exposureChoice != 2 else { return }
        if let bounds = camera.actualISOEndpoints, camera.actualISO > 0 {
            camera.sensitivity = min(max(camera.actualISO, bounds.lowerBound), bounds.upperBound)
        }
        if let bounds = durationBounds, camera.actualDuration > 0 {
            camera.shutter = 1 / min(max(camera.actualDuration, bounds.lowerBound), bounds.upperBound)
        }
        camera.exposureChoice = 2
    }

    private var apertureReadout: some View {
        Text(camera.actualAperture.isFinite && camera.actualAperture > 0
             ? String(format: "実絞り F%.1f・読取", camera.actualAperture) : "実絞り・未確認")
            .font(.caption.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 10).frame(minHeight: 44)
            .background(.black.opacity(0.4), in: Capsule())
            .accessibilityLabel("実絞り・読み取り専用")
            .accessibilityValue(camera.actualAperture.isFinite && camera.actualAperture > 0
                ? String(format: "F%.1f", camera.actualAperture) : "未確認")
            .accessibilityIdentifier("fixedApertureLabel")
            .allowsHitTesting(false)
    }

    @ViewBuilder private func shutterControl(compact: Bool) -> some View {
        if let bounds = durationBounds {
            CameraEdgeSlider(title: "速度", value: duration, bounds: bounds,
                vertical: true, color: .blue, automatic: camera.exposureChoice != 2,
                stepValues: CameraControlSteps.shutterDurations(bounds),
                quickValues: [1.0/30, 1.0/60, 1.0/125, 1.0/250], reversed: true,
                lowerStepTitle: "速く", higherStepTitle: "遅く", compact: compact, relativeStepTolerance: 1e-12,
                locked: locked, format: CameraRailPresentation.shutterLabel, commit: { seconds in
                    pick(.shutter(seconds))
                }).accessibilityIdentifier("shutterRail")
        }
    }

    @ViewBuilder private func isoControl(compact: Bool) -> some View {
        if let bounds = camera.actualISOEndpoints {
            CameraEdgeSlider(title: "ISO", value: iso, bounds: bounds,
                vertical: true, color: .green, automatic: camera.exposureChoice != 2,
                stepValues: CameraControlSteps.iso(bounds), quickValues: [100, 200, 400, 800], compact: compact,
                locked: locked, format: CameraRailPresentation.isoLabel, commit: { value in
                    pick(.iso(value))
                }).accessibilityIdentifier("isoRail")
        }
    }

    @ViewBuilder private func whiteBalanceControl(compact: Bool) -> some View {
        HStack(spacing: 4) {
            if let bounds = camera.whiteBalanceBounds, !camera.validWhiteBalanceTemperatures.isEmpty {
                CameraEdgeSlider(title: "色温度", value: camera.whiteBalanceAuto ? camera.actualWhiteBalanceTemperature : camera.whiteBalanceTemperature,
                    bounds: bounds, color: .yellow, automatic: camera.whiteBalanceAuto,
                    stepValues: camera.validWhiteBalanceTemperatures, quickValues: [3200, 5600], compact: compact,
                    locked: locked, format: { "\(Int($0.rounded())) K" }, commit: { value in
                        pick(.whiteBalance(value))
                    }).accessibilityIdentifier("whiteBalanceRail")
            } else {
                Text(camera.whiteBalanceAuto ? "固定できる色温度がありません" : "固定WBを確認できません。自動に戻せます")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("whiteBalanceUnavailable")
            }
            Button("自動") { guard !locked else { return }; camera.toggleWhiteBalanceAuto() }
                .font(.caption.weight(.semibold)).frame(width: 44, height: 44)
                .background(.black.opacity(0.4), in: Capsule())
                .foregroundStyle(camera.whiteBalanceAuto ? .yellow : .white)
                .disabled(locked || (camera.whiteBalanceAuto && camera.validWhiteBalanceTemperatures.isEmpty))
                .accessibilityLabel("ホワイトバランスの自動")
                .accessibilityValue(camera.whiteBalanceAuto ? "オン" : "オフ")
                .accessibilityHint(camera.whiteBalanceAuto ? "タップで現在の色温度に固定します" : "タップで自動に戻します")
                .accessibilityIdentifier("whiteBalanceAuto")
        }
    }

    var body: some View {
        GeometryReader { geometry in
            // On a short preview use the same direct-selection menus, reserving
            // separate top and bottom bands instead of overlapping touch targets.
            let compact = geometry.size.height < 360 || geometry.size.width < 320
            ZStack {
                VStack {
                    HStack(spacing: 4) {
                        if compact && camera.cameraControls.manualExposure { shutterControl(compact: true) }
                        Spacer(minLength: 0)
                        apertureReadout
                        Spacer(minLength: 0)
                        if compact && camera.cameraControls.manualExposure { isoControl(compact: true) }
                    }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 2).padding(.top, 4)
                if !compact && camera.cameraControls.manualExposure {
                    HStack {
                        shutterControl(compact: false)
                        Spacer(minLength: 0)
                        isoControl(compact: false)
                    }.padding(.horizontal, 2).padding(.top, 56).padding(.bottom, 120)
                }
                VStack {
                    Spacer(minLength: 0)
                    whiteBalanceControl(compact: compact)
                }.padding(.horizontal, compact ? 12 : 72).padding(.bottom, 24)
            // R22v4: no blanket .disabled(locked) — each slider locks its own drag/steps.
            }.opacity(locked ? 0.45 : 1)
            .onChange(of: locked) { _, now in
                guard !now, let value = pendingPick, let at = pendingPickAt else { return }
                clearPendingPick()
                guard !camera.a2FlashTakeActive, !camera.busy else { return }
                if Date().timeIntervalSince(at) <= Self.pendingPickLifetime { apply(value) }
            }
            .onChange(of: camera.a2FlashTakeActive) { _, active in if active { clearPendingPick() } }
            .onChange(of: camera.selectedLens) { _, _ in clearPendingPick() }
            .onChange(of: camera.exposureChoice) { _, _ in clearPendingPick() }
            .onChange(of: camera.whiteBalanceAuto) { _, _ in clearPendingPick() }
        }
    }
}

// Labels describe the actual selected duration/endpoints, without replacing
// them by a rounded reciprocal denominator.
enum CameraRailPresentation {
    static func selectableDurationBounds(actual: ClosedRange<Double>?, denominator: ClosedRange<Double>) -> ClosedRange<Double>? {
        guard let actual, actual.lowerBound.isFinite, actual.upperBound.isFinite, actual.lowerBound > 0,
              denominator.lowerBound.isFinite, denominator.upperBound.isFinite, denominator.lowerBound > 0 else { return nil }
        let lower = max(actual.lowerBound, 1 / denominator.upperBound)
        let upper = min(actual.upperBound, 1 / denominator.lowerBound)
        guard lower <= upper else { return nil }
        return lower...upper
    }
    static func shutterLabel(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "未確認" }
        if seconds >= 0.3 { return String(format: "%.3g秒", seconds) }
        let denominator = 1 / seconds
        if denominator < Double(Int.max), abs(denominator - denominator.rounded()) < 0.000001 {
            return "1/\(Int(denominator.rounded()))"
        }
        return String(format: "%.3g ms", seconds * 1000)
    }
    static func isoLabel(_ value: Double) -> String {
        guard value.isFinite, value > 0, value < Double(Int.max) else { return "未確認" }
        return abs(value - value.rounded()) < 0.000001 ? String(Int(value.rounded())) : String(format: "%.1f", value)
    }
}
