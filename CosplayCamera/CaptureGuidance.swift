import Foundation

// Keep observed failures separate from suggested adjustments. A missing optical
// event does not prove weak power; a late frame does not prove a BLE failure.
enum CaptureIssue: String, CaseIterable {
    case lightNotDetected, frameTooOld, processingLate, settingsChanged, timingCorrection
    case cameraNotReady, flashConnection, flashPower, opticalPreparation
    case exposureNotApplied, whiteBalanceNotApplied, unsupportedFormat, captureFailed
    case photoPermission, storageFull, photoSaveFailed, albumRegistration
    case flashMetadata, frameMismatch, verification, exportFailed, partialIllumination

    static func opticalFailure(_ reasons: [String]) -> CaptureIssue? {
        let reasons = Set(reasons)
        if !reasons.isDisjoint(with: ["sessionStopped", "deviceMissing", "photoNotReady"]) { return .cameraNotReady }
        if !reasons.isDisjoint(with: ["staleExposure", "exposureChanged"]) { return .settingsChanged }
        if !reasons.isDisjoint(with: ["deliveryAge", "deadline"]) { return .processingLate }
        if reasons.contains("frameAge") { return .frameTooOld }
        if !reasons.isDisjoint(with: ["opticalTimeout", "noDetection"]) { return .lightNotDetected }
        if reasons.isEmpty || reasons == ["cancelledOrConsumed"] { return nil }
        return .captureFailed
    }
}

struct CaptureGuidanceContext: Equatable {
    let lens: CameraLens
    let zoom: Double
    let baselineShutter: Int?
    var framing: String { "\(lens.title) \(CameraControls.zoomLabel(zoom))" }
    var baselineAdvice: String {
        guard let speed = baselineShutter else {
            return "倍率ボタンを選び、もう一度押してその画角の基本設定へ戻してください。"
        }
        return "選択中のレンズ・倍率をもう一度押し、基本設定（1/\(speed)秒）へ戻して試してください。"
    }
}

struct CaptureGuidance: Equatable {
    enum Action { case adjustments, flashSettings, cameraSettings, appSettings, photos, none }
    let issue: CaptureIssue
    let title: String
    let advice: String
    let action: Action
    let photoSaved: Bool

    // Saved-photo diagnostics remain recorded without interrupting the camera.
    // Unsaved results use a short, nonblocking notice over the preview.
    var noticeTitle: String? { photoSaved ? nil : briefTitle }
    var isBrief: Bool { noticeTitle != nil }
    var briefTitle: String {
        switch issue {
        case .lightNotDetected: return "光を検出できませんでした"
        case .frameTooOld, .processingLate: return "タイミングが合いませんでした"
        case .photoPermission, .storageFull, .photoSaveFailed: return "保存できませんでした"
        case .frameMismatch: return "写真は保存済み・光の写りを確認してください"
        default: return title
        }
    }

    static func make(_ issue: CaptureIssue, context: CaptureGuidanceContext) -> CaptureGuidance {
        func help(_ title: String, _ advice: String, _ action: Action = .none, saved: Bool = false) -> CaptureGuidance {
            CaptureGuidance(issue: issue, title: title, advice: advice, action: action, photoSaved: saved)
        }
        let timingAdvice = context.lens == .telephoto
            ? "望遠の同期はまだ不安定です。光量やISOを上げる対処ではありません。メインでの撮影も試してください。"
            : "調整の目安はシャッター速度です。\(context.baselineAdvice)基本設定でも同期を保証するものではありません。"
        switch issue {
        case .lightNotDetected:
            return help("光を検出できませんでした",
                "本体の充電完了と光の向きを確認。実際に発光していて被写体が暗い場合だけ、フラッシュ光量を1段上げて試してください。明るい場合は画角の基本設定へ戻してください。", .adjustments)
        case .frameTooOld:
            return help("光に撮影が間に合いませんでした", timingAdvice, .adjustments)
        case .processingLate:
            return help("撮影処理が時間内に進みませんでした",
                "設定を触らず少し待って、もう一度撮影してください。繰り返す場合はアプリを開き直してください。光量やISOを変える必要はありません。")
        case .settingsChanged:
            return help("撮影前に設定が変わりました",
                "レンズ・倍率・露出の切り替えが終わるまで待ち、設定を触らず撮影してください。", .adjustments)
        case .cameraNotReady:
            return help("カメラの準備が整っていません",
                "少し待ってもう一度撮影してください。続く場合はアプリを開き直してください。光量の調整は不要です。")
        case .flashConnection:
            return help("フラッシュに接続できていません",
                "トリガーの電源と接続を確認してください。シャッター速度やISOの変更は不要です。", .flashSettings)
        case .flashPower:
            return help("光量の送信を確認できませんでした",
                "トリガーに再接続し、選んだ光量を送り直してください。光量の数値を強くする必要はありません。", .flashSettings)
        case .timingCorrection:
            return help("設定でタイミング補正を調整してください", "撮影条件に合う範囲に変更してください。", .flashSettings)
        case .opticalPreparation:
            return help("光を検出する準備が整いませんでした",
                "構図と照明を固定して再度撮影してください。続く場合は選択中のレンズ・倍率をもう一度押して基本設定へ戻してください。", .adjustments)
        case .exposureNotApplied:
            return help("露出設定が反映されませんでした",
                "\(context.baselineAdvice)F値・速度・ISOを一度に変えず、1項目ずつ調整してください。", .adjustments)
        case .whiteBalanceNotApplied:
            return help("色温度が反映されませんでした",
                "黄色い色温度バーの「自動」に戻して試してください。フラッシュ光量の変更は不要です。", .adjustments)
        case .unsupportedFormat:
            return help("この保存形式で撮影を準備できません",
                "カメラ設定の保存形式を確認してください。光量・ISOの変更では解消しません。", .cameraSettings)
        case .captureFailed:
            return help("写真を作成できませんでした",
                "原因を特定できないため設定は変えず、一度撮り直してください。繰り返す場合はアプリを開き直してください。")
        case .photoPermission:
            return help("写真を保存できませんでした",
                "iPhoneの設定でCOS CAMの写真への追加を許可してください。撮影パラメーターの変更は不要です。", .appSettings)
        case .storageFull:
            return help("保存先の空き容量が不足しています",
                "iPhoneの空き容量を確保してから撮り直してください。光量・速度・ISOの変更は不要です。")
        case .photoSaveFailed:
            return help("写真の保存に失敗しました",
                "写真のアクセス許可とiPhoneの空き容量を確認してください。撮影パラメーターの変更は不要です。", .appSettings)
        case .albumRegistration:
            return help("写真は保存済み・撮影セットへの登録に失敗",
                "iPhoneの写真アプリで確認できます。撮り直す前に保存済みの写真を確認してください。光量などの変更は不要です。", saved: true)
        case .flashMetadata:
            return help("写真は保存済み・フラッシュ情報を記録できません",
                "写真自体は残っています。光量や露出を変えても記録処理の問題は解消しません。まず写りを確認してください。", .photos, saved: true)
        case .frameMismatch:
            return help("写真は保存済み・光と撮影時刻がずれました",
                "まず写りを確認してください。\(timingAdvice)", .photos, saved: true)
        case .verification:
            return help("写真は保存済み・撮影条件を確認できません",
                "まず写りを確認してください。原因を特定できていないため、光量やISOを一律に変更しないでください。", .photos, saved: true)
        case .exportFailed:
            return help("写真は保存済み・原本の取り出しに失敗",
                "写真アプリには保存されています。空き容量を確認してください。撮影パラメーターの変更は不要です。", .photos, saved: true)
        case .partialIllumination:
            // A preview-based warning, not a verdict on the saved original.
            return help("写真は保存済み・光が一部に届いていない可能性",
                "光がフレームの境目に重なり、画面の端側に光が入っていない可能性があります。写りを確認し、欠けていれば設定はそのままでもう一度撮影してください。光量やISOを上げても防げません。", .photos, saved: true)
        }
    }
}
