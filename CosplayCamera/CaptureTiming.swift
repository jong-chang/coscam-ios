import Foundation
import CoreMedia

struct CaptureTimingSummary: Codable, Equatable {
    var buttonToRequestMilliseconds: Double?
    var requestToPreparationMilliseconds: Double?
    var requestToShutterNoticeMilliseconds: Double?
    var requestToEndNoticeMilliseconds: Double?
    var requestToPhotoTimestampMilliseconds: Double?
    var requestToFlashCommandMilliseconds: Double?
    var photoTimestampToFlashCommandMilliseconds: Double?
    var exposureSeconds: Double?
    var isoAtRequest: Double?
    var exposureAtRequestSeconds: Double?
    var adjustingExposureAtRequest: Bool?
    var adjustingFocusAtRequest: Bool?
    var manualExposureAtRequest: Bool?
    var zeroShutterLagEnabled: Bool?
    var responsiveCaptureEnabled: Bool?
    var minimumFrameDurationSeconds: Double?
    var maximumFrameDurationSeconds: Double?
}

// Every stage uses the host clock. Convert the photo's session-clock timestamp
// before comparing it; a photo PTS is not a guarantee of every sensor row's
// exposure interval, and command time is not optical flash time.
final class CaptureTiming {
    enum Stage: String { case button, request, preparation, shutterNotice, endNotice, flashCommand, photo, apiInvocation, apiReturn }
    private let lock = NSLock()
    private let journal: CaptureAttemptJournal
    private var ledgerAttempt: UUID?
    private var ledgerEmitted = Set<String>()
    private var times: [String: Double] = [:]
    private var details = CaptureTimingSummary()
    private let id = UUID().uuidString
    private let date = Date()
    private static let fileQueue = DispatchQueue(label: "camera.capture-timing-file")

    static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
    static func photoTime(_ time: CMTime, clock: CMClock?) -> Double? {
        guard time.isNumeric, let clock else { return nil }
        let converted = CMSyncConvertTime(time, from: clock, to: CMClockGetHostTimeClock())
        return converted.isNumeric && converted.seconds.isFinite ? converted.seconds : nil
    }
    init(buttonTime: Double = CaptureTiming.now, journal: CaptureAttemptJournal = .shared) {
        self.journal = journal
        mark(.button, at: buttonTime)
    }
    func mark(_ stage: Stage, at time: Double) {
        guard time.isFinite else { return }
        lock.lock(); defer { lock.unlock() }
        // A duplicate callback must not silently change this shot's origin.
        if times[stage.rawValue] == nil { times[stage.rawValue] = time }
    }
    var ledgerAttemptID: UUID? { lock.lock(); defer { lock.unlock() }; return ledgerAttempt }
    func attachLedgerAttempt(_ attempt: UUID) {
        lock.lock(); defer { lock.unlock() }
        if ledgerAttempt == nil { ledgerAttempt = attempt }
    }
    // Called AFTER the actual capturePhoto/writeValue invocation. mark(),
    // requested() and pipeline() preserve their old, lightweight critical path.
    // Every explicit invocation is recorded, including duplicates.
    func recordLedgerInvocation(_ stage: Stage, at time: Double) {
        guard [.apiInvocation, .apiReturn, .flashCommand].contains(stage), time.isFinite else { return }
        if let attempt = ledgerAttemptID { ledgerMark(stage, time: time, attempt: attempt) }
        flushLedgerSnapshot()
    }
    func flushLedgerSnapshot() {
        lock.lock()
        guard let attempt = ledgerAttempt else { lock.unlock(); return }
        let excluded = [Stage.button.rawValue, Stage.flashCommand.rawValue, Stage.apiInvocation.rawValue, Stage.apiReturn.rawValue]
        let pending = times.filter { !excluded.contains($0.key) && !ledgerEmitted.contains($0.key) }
        pending.keys.forEach { ledgerEmitted.insert($0) }
        let state = details
        lock.unlock()
        for (name, time) in pending {
            if let stage = Stage(rawValue: name) { ledgerMark(stage, time: time, attempt: attempt) }
        }
        if let request = time(.request) {
            var values: [String: Double] = [:], flags: [String: Bool] = [:]
            if let value = state.isoAtRequest { values["iso"] = value }
            if let value = state.exposureAtRequestSeconds { values["exposureSeconds"] = value }
            if let value = state.manualExposureAtRequest { flags["manualExposure"] = value }
            if let value = state.adjustingExposureAtRequest { flags["adjustingExposure"] = value }
            if let value = state.adjustingFocusAtRequest { flags["adjustingFocus"] = value }
            journal.record(.cameraReadback, attempt: attempt, host: request, values: values, flags: flags)
        }
        var values: [String: Double] = [:], flags: [String: Bool] = [:]
        if let value = state.minimumFrameDurationSeconds { values["minimumFrameDuration"] = value }
        if let value = state.maximumFrameDurationSeconds { values["maximumFrameDuration"] = value }
        if let value = state.zeroShutterLagEnabled { flags["zeroShutterLag"] = value }
        if let value = state.responsiveCaptureEnabled { flags["responsiveCapture"] = value }
        if !values.isEmpty || !flags.isEmpty { journal.record(.pipelineReadback, attempt: attempt, values: values, flags: flags) }
        if let value = state.exposureSeconds { journal.record(.photoReadback, attempt: attempt, values: ["exposureSeconds": value]) }
    }
    private func ledgerMark(_ stage: Stage, time: Double, attempt: UUID) {
        let mapped: CaptureAttemptJournal.Stage?
        switch stage {
        case .button: mapped = nil
        case .request: mapped = .request
        case .preparation: mapped = .preparation
        case .shutterNotice: mapped = .shutterNotice
        case .endNotice: mapped = .endNotice
        case .flashCommand: mapped = .bleWriteRequested
        case .photo: mapped = .photoTimestamp
        case .apiInvocation: mapped = .apiInvocation
        case .apiReturn: mapped = .apiReturn
        }
        if let mapped { journal.record(mapped, attempt: attempt, host: time) }
    }
    func time(_ stage: Stage) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return times[stage.rawValue]
    }
    func requested(at time: Double, iso: Double?, exposure: Double?, adjustingExposure: Bool?, adjustingFocus: Bool?, manual: Bool?) {
        mark(.request, at: time)
        lock.lock(); defer { lock.unlock() }
        details.isoAtRequest = iso.flatMap { $0.isFinite ? $0 : nil }
        details.exposureAtRequestSeconds = exposure.flatMap { $0.isFinite ? $0 : nil }
        details.adjustingExposureAtRequest = adjustingExposure
        details.adjustingFocusAtRequest = adjustingFocus
        details.manualExposureAtRequest = manual
    }
    func pipeline(zeroShutterLag: Bool, responsiveCapture: Bool,
                  minimumFrameDuration: Double?, maximumFrameDuration: Double?) {
        lock.lock(); defer { lock.unlock() }
        details.zeroShutterLagEnabled = zeroShutterLag
        details.responsiveCaptureEnabled = responsiveCapture
        details.minimumFrameDurationSeconds = minimumFrameDuration.flatMap { $0.isFinite ? $0 : nil }
        details.maximumFrameDurationSeconds = maximumFrameDuration.flatMap { $0.isFinite ? $0 : nil }
    }
    func photo(at time: Double?, exposure: Double?) {
        if let time { mark(.photo, at: time) }
        lock.lock(); defer { lock.unlock() }
        details.exposureSeconds = exposure.flatMap { $0.isFinite ? $0 : nil }
    }
    func snapshot() -> CaptureTimingSummary {
        lock.lock(); defer { lock.unlock() }
        func delta(_ from: Stage, _ to: Stage) -> Double? {
            guard let a = times[from.rawValue], let b = times[to.rawValue] else { return nil }
            return (b - a) * 1000
        }
        var result = details
        result.buttonToRequestMilliseconds = delta(.button, .request)
        result.requestToPreparationMilliseconds = delta(.request, .preparation)
        result.requestToShutterNoticeMilliseconds = delta(.request, .shutterNotice)
        result.requestToEndNoticeMilliseconds = delta(.request, .endNotice)
        result.requestToPhotoTimestampMilliseconds = delta(.request, .photo)
        result.requestToFlashCommandMilliseconds = delta(.request, .flashCommand)
        result.photoTimestampToFlashCommandMilliseconds = delta(.photo, .flashCommand)
        return result
    }
    func persist(testShot: FlashTimingTestShot? = nil) {
        struct Entry: Encodable { let id: String; let attemptID: UUID?; let date: Date; let timing: CaptureTimingSummary; let testShot: FlashTimingTestShot?; let hostTimes: [String:Double] }
        lock.lock(); let hostTimes = times; lock.unlock()
        let entry = Entry(id: id, attemptID: ledgerAttemptID, date: date, timing: snapshot(), testShot: testShot, hostTimes: hostTimes)
        Self.fileQueue.async {
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
            guard let data = try? encoder.encode(entry) else { return }
            let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("capture-timing.jsonl")
            var lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            lines.append(String(decoding: data, as: UTF8.self))
            try? lines.suffix(300).joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
