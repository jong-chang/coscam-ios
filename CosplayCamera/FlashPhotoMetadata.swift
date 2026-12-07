import Foundation
import ImageIO

struct FlashOpticalObservation: Codable, Equatable {
    let framePTS: Double
    let arrivalHost: Double
    let detectionHost: Double
    let baselineMean: Double
    let observedMean: Double
    var frameAgeLimitMilliseconds: Double? = nil
}

// Stored inside Exif UserComment, so original-file sharing carries the settings.
// This describes the app's commands, not an optical measurement of the flash.
struct FlashPhotoMetadata: Codable, Equatable {
    enum Outcome: String, Codable {
        case disabled, pending, commandSent, cancelled, captureEnded, missedDeadline, sendFailed

        var title: String {
            switch self {
            case .disabled: return "連動オフ"
            case .pending: return "送信結果未確認"
            case .commandSent: return "発光命令を送信済み"
            case .cancelled: return "送信中止"
            case .captureEnded: return "撮影完了のため送信中止"
            case .missedDeadline: return "タイミング超過で送信中止"
            case .sendFailed: return "発光命令を送信できませんでした"
            }
        }
    }

    let version: Int
    let enabled: Bool
    let group: String
    let mode: String
    let requestedStops: Int?
    let appliedStops: Int?
    let anchor: String?
    let delayMilliseconds: Int?
    var commandOffsetMilliseconds: Int?
    var outcome: Outcome
    var timing: CaptureTimingSummary?
    var testShot: FlashTimingTestShot?
    var userTiming: FlashUserTimingRecord?
    var independentCapture: FlashIndependentRecord?
    var qualifiedTiming: QualifiedPhotoTimingRecord?
    var imageAssessment: FlashImageAssessment?
    var opticalObservation: FlashOpticalObservation?
    var exposurePreparation: FlashExposurePreparation?
    var multiDiagnostic: FlashMultiDiagnostic?

    init(enabled: Bool, requestedStops: Int? = nil, appliedStops: Int? = nil,
         anchor: String? = nil, delayMilliseconds: Double? = nil, commandOffsetMilliseconds: Int? = nil,
         multiDiagnostic: FlashMultiDiagnostic? = nil) {
        version = 1
        self.enabled = enabled
        group = "A"; mode = multiDiagnostic == nil ? "M" : "Multi"
        self.multiDiagnostic = multiDiagnostic
        self.requestedStops = requestedStops.flatMap { (0...8).contains($0) ? $0 : nil }
        self.appliedStops = appliedStops.flatMap { (0...8).contains($0) ? $0 : nil }
        self.anchor = anchor
        self.delayMilliseconds = delayMilliseconds.flatMap { $0.isFinite ? Int(min(200, max(0, $0)).rounded()) : nil }
        self.commandOffsetMilliseconds = commandOffsetMilliseconds.flatMap { (-600...600).contains($0) ? $0 : nil }
        outcome = enabled ? .pending : .disabled
    }

    private static let marker = "COS_CAM_FLASH_V1:"

    func adding(to original: [String: Any]) throws -> [String: Any] {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(self), as: UTF8.self)
        var metadata = original
        var exif = original[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let previous = exif[kCGImagePropertyExifUserComment as String] as? String ?? ""
        let keptLines = previous.components(separatedBy: "\n").filter { !$0.hasPrefix(Self.marker) && !$0.isEmpty }
        exif[kCGImagePropertyExifUserComment as String] = (keptLines + [Self.marker + json]).joined(separator: "\n")
        metadata[kCGImagePropertyExifDictionary as String] = exif
        return metadata
    }

    static func read(from properties: [String: Any]) -> FlashPhotoMetadata? {
        guard let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any],
              let comment = exif[kCGImagePropertyExifUserComment as String] as? String,
              let line = comment.components(separatedBy: "\n").last(where: { $0.hasPrefix(marker) }),
              let record = try? JSONDecoder().decode(Self.self, from: Data(line.dropFirst(marker.count).utf8)),
              record.version == 1 else { return nil }
        return record
    }

    static func read(from data: Data) -> FlashPhotoMetadata? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return nil }
        return read(from: properties)
    }

    var rows: [(String, String)] {
        var result = [("シャッター連動", enabled ? "オン" : "オフ")]
        if let testShot {
            result.append(("フラッシュ計測", "\(testShot.index)/\(testShot.total)枚目・\(testShot.description)"))
            if let seconds = testShot.intervalSeconds {
                result.append(("計測の撮影間隔", "保存後\(seconds)秒"))
            }
        }
        guard enabled else { return result }
        result.append(("グループ・モード", "\(group)・\(mode)"))
        if let multiDiagnostic {
            result.append(("連続発光の試験指定", "\(multiDiagnostic.count)回・\(multiDiagnostic.hertz) Hz（実発光回数は未確認）"))
        }
        if let stops = appliedStops, (0...8).contains(stops) {
            result.append(("送信済み光量", "1/\(1 << stops)"))
        } else { result.append(("送信済み光量", "未確認")) }
        if requestedStops != appliedStops, let stops = requestedStops, (0...8).contains(stops) {
            result.append(("選択した光量", "1/\(1 << stops)"))
        }
        if let anchor {
            let name = anchor == "independentSchedule" ? "光検出を待たずに発光と撮影を予約" : anchor == "opticalDetection" ? "プレビューで光を検出して撮影" : anchor == "commandOffset" ? "撮影指示との時間差（−は発光が先）" : anchor == "flashCommand" ? "発光命令を基準に撮影指示を遅延" : anchor == "preparation" ? "早め（撮影準備時）" : anchor == "shutter" ? "従来（撮影通知時）" : "未確認"
            result.append(("発光タイミングの基準", name))
        }
        if let userTiming {
            result.append(("発光タイミング補正", String(format: "%+.0f ミリ秒", userTiming.correctionMilliseconds)))
            result.append(("予定に対する送信差", String(format: "%+.1f ミリ秒", (userTiming.actualCommandHost-userTiming.plannedCommandHost)*1000)))
            if userTiming.sendTimingMatched == false { result.append(("送信時刻", "予定との差を記録して撮影")) }
        }
        if let independentCapture {
            result.append(("発光時刻の補正", String(format: "%+.0f ms", independentCapture.correctionMilliseconds)))
            result.append(("保存判定", independentCapture.saveUnlit ? "すべて保存" : "発光なしの画像と比較"))
        }
        if let imageAssessment { result.append(("写真の光", imageAssessment.title)) }
        if let delayMilliseconds { result.append(("設定した発光遅延", "\(delayMilliseconds) ミリ秒")) }
        if let commandOffsetMilliseconds {
            result.append(("固定条件の時間差", "\(commandOffsetMilliseconds) ミリ秒（発光命令 − 撮影指示）"))
        }
        result.append(("命令の送信結果", outcome.title))
        return result
    }

    var timingRows: [(String, String)] {
        guard let timing else { return [] }
        var result: [(String, String)] = []
        if let value = timing.requestToPhotoTimestampMilliseconds {
            result.append(("撮影指示 → 写真の時刻", String(format: "%.1f ミリ秒", value)))
        }
        if let value = timing.requestToFlashCommandMilliseconds {
            if anchor == "commandOffset" {
                result.append(("撮影指示 → 発光命令（実測）", String(format: "%+.2f ミリ秒", value)))
            } else if anchor == "flashCommand" {
                result.append(("発光命令 → 撮影指示（実測）", String(format: "%.2f ミリ秒", -value)))
            } else {
                result.append(("撮影指示 → 発光命令", String(format: "%.1f ミリ秒", value)))
            }
        }
        if let value = timing.photoTimestampToFlashCommandMilliseconds {
            result.append(("写真の時刻 → 発光命令", String(format: "%+.1f ミリ秒", value)))
        }
        return result
    }
}

// Shared by the main-queue Bluetooth controller and camera's serial save queue.
final class FlashPhotoRecord {
    let timing: CaptureTiming
    private let lock = NSLock()
    private var value: FlashPhotoMetadata
    private var completionObservers: [() -> Void] = []
    init(_ value: FlashPhotoMetadata, buttonTime: Double = CaptureTiming.now) {
        self.value = value
        timing = CaptureTiming(buttonTime: buttonTime)
    }
    func setTestShot(_ shot: FlashTimingTestShot?) {
        lock.lock(); defer { lock.unlock() }
        value.testShot = shot
    }
    func finish(_ outcome: FlashPhotoMetadata.Outcome) {
        lock.lock()
        guard value.outcome == .pending, outcome != .pending else { lock.unlock(); return }
        value.outcome = outcome
        let callbacks = completionObservers
        completionObservers.removeAll()
        lock.unlock()
        callbacks.forEach { $0() }
    }
    // Photo processing can finish before a deliberately delayed test flash.
    // Serialize metadata only after send/cancel/failure, without blocking queues.
    func whenFinished(_ callback: @escaping () -> Void) {
        lock.lock()
        if value.outcome == .pending {
            completionObservers.append(callback)
            lock.unlock()
        } else {
            lock.unlock()
            callback()
        }
    }
    func setExposurePreparation(_ preparation: FlashExposurePreparation) {
        lock.lock(); value.exposurePreparation = preparation; lock.unlock()
        CaptureAttemptJournal.shared.record(.settingsApplied, attempt: timing.ledgerAttemptID, host: preparation.appliedHost,
            values: ["exposureSeconds": preparation.actualExposure, "iso": preparation.actualISO,
                "aperture": preparation.aperture, "zoom": preparation.zoom,
                "appliedHost": preparation.appliedHost, "callbackHost": preparation.callbackHost],
            labels: ["configurationGeneration": preparation.generation.uuidString])
    }
    func setUserTiming(_ timing: FlashUserTimingRecord) {
        lock.lock(); value.userTiming = timing; lock.unlock()
    }
    func setQualifiedTiming(_ timing: QualifiedPhotoTimingRecord) {
        lock.lock(); value.qualifiedTiming = timing; lock.unlock()
    }
    func markQualifiedCancellation() {
        lock.lock(); value.qualifiedTiming?.cancelled = true; lock.unlock()
    }
    func setIndependentCapture(_ value: FlashIndependentRecord) {
        lock.lock(); self.value.independentCapture = value; lock.unlock()
    }
    func setImageAssessment(_ value: FlashImageAssessment) {
        lock.lock(); self.value.imageAssessment = value; lock.unlock()
    }
    func setOpticalObservation(_ observation: FlashOpticalObservation) {
        lock.lock(); value.opticalObservation = observation; lock.unlock()
    }
    func snapshot() -> FlashPhotoMetadata {
        lock.lock(); defer { lock.unlock() }
        var result = value
        result.timing = timing.snapshot()
        return result
    }
}
