import Foundation
import AVFoundation
import CoreImage
import ImageIO

// The two host-clock deadlines are chosen before either action runs. Detection
// is evidence only; it is never an admission condition for this path.
struct FlashIndependentPlan: Equatable {
    let captureHost: Double
    let commandHost: Double
    let correctionMilliseconds: Double
    static let provisionalOffsetMilliseconds = -50.0
    init?(now: Double, correctionMilliseconds: Double) {
        guard now.isFinite, correctionMilliseconds.isFinite,
              FlashUserTimingPlan.range.contains(correctionMilliseconds) else { return nil }
        self.correctionMilliseconds = correctionMilliseconds
        captureHost = now + 0.12
        commandHost = captureHost + (Self.provisionalOffsetMilliseconds + correctionMilliseconds) / 1000
    }
}

// Separate single-use actions share cancellation. A late timer records its
// actual time but does not manufacture a failed photograph before acquisition.
final class FlashIndependentGate: FlashCaptureCancellation {
    enum Action { case command, capture }
    private let lock = NSLock()
    private var cancelled = false, sent = false, requested = false
    private var timers: [DispatchSourceTimer] = []
    private let onCancel: (Bool) -> Void
    init(onCancel: @escaping (Bool) -> Void = { _ in }) { self.onCancel = onCancel }
    func schedule(at due: Double, on queue: DispatchQueue, action: @escaping () -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { return }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timers.append(timer)
        timer.setEventHandler { [weak self] in
            guard let self, !self.isCancelled else { timer.cancel(); timer.setEventHandler {}; return }
            let remaining = due - CaptureTiming.now
            if remaining > 0 {
                timer.schedule(deadline: .now() + remaining, leeway: .nanoseconds(0))
                return
            }
            timer.cancel(); timer.setEventHandler {}; action()
        }
        let remaining = max(0, due - CaptureTiming.now)
        timer.schedule(deadline: .now() + remaining, leeway: .nanoseconds(0))
        timer.resume()
    }
    func consume(_ action: Action, now: Double, due: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, now.isFinite, due.isFinite, now >= due else { return false }
        switch action {
        case .command: guard !sent else { return false }; sent = true
        case .capture: guard !requested else { return false }; requested = true
        }
        return true
    }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    @discardableResult func cancel() -> Bool {
        lock.lock()
        guard !cancelled else { lock.unlock(); return false }; cancelled = true
        let pending = timers, wasRequested = requested; timers.removeAll()
        lock.unlock()
        pending.forEach { $0.cancel(); $0.setEventHandler {} }
        onCancel(wasRequested)
        return true
    }
    deinit { timers.forEach { $0.cancel(); $0.setEventHandler {} } }
}

struct FlashIndependentRecord: Codable, Equatable {
    let plannedCaptureHost: Double
    let plannedCommandHost: Double
    let correctionMilliseconds: Double
    let saveUnlit: Bool
    let provisionalBaseline: Bool
}

struct FlashImageAssessment: Codable, Equatable {
    enum Verdict: String, Codable { case lightDifference, noVisibleDifference, unknown }
    let verdict: Verdict
    let reason: String
    var title: String {
        switch verdict {
        case .lightDifference: return "比較画像より明るい部分あり（全面照明は未判定）"
        case .noVisibleDifference: return "比較画像との光の差を確認できません"
        case .unknown: return "判定できないため保存"
        }
    }
    func shouldSave(saveUnlit: Bool) -> Bool { saveUnlit || verdict != .noVisibleDifference }
    static func unknown(_ reason: String) -> Self { .init(verdict: .unknown, reason: reason) }
}

// Small linear-light images, developed identically from two actual photos.
// Never normalize their gains: doing so can erase a real full-frame flash.
enum FlashPhotoComparison {
    static func assess(photo: [Float], reference: [Float]) -> FlashImageAssessment {
        guard photo.count == reference.count, photo.count >= 4096,
              photo.allSatisfy({ $0.isFinite && $0 >= 0 }), reference.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return .unknown("invalidImages") }
        let n = Double(photo.count)
        let meanP = photo.reduce(0.0) { $0 + Double($1) } / n
        let meanR = reference.reduce(0.0) { $0 + Double($1) } / n
        var varianceP = 0.0, varianceR = 0.0, covariance = 0.0, difference = 0.0
        var maximumPositive = 0.0, maximumAbsolute = 0.0, clipped = 0, lifted = 0, positive = 0
        for (p, r) in zip(photo, reference) {
            let a = Double(p), b = Double(r), d = a - b
            varianceP += pow(a-meanP,2); varianceR += pow(b-meanR,2); covariance += (a-meanP)*(b-meanR)
            difference += abs(d); maximumPositive = max(maximumPositive,d); maximumAbsolute = max(maximumAbsolute,abs(d))
            if a > 0.97 || b > 0.97 || a < 0.003 || b < 0.003 { clipped += 1 }
            if d > 0 { positive += 1 }
            if d > max(0.015, b*0.15) { lifted += 1 }
        }
        guard Double(clipped)/n < 0.01, sqrt(varianceR/n) > 0.03, sqrt(varianceP/n) > 0.03 else { return .unknown("clippingOrLowTexture") }
        let correlation = covariance / sqrt(varianceP * varianceR)
        guard correlation > 0.998 else { return .unknown("sceneOrProcessingChanged") }
        if Double(lifted)/n > 0.1 { return .init(verdict: .lightDifference, reason: "positiveImageDifference") }
        // Preserve coherent weak illumination even if each individual pixel
        // is below the stronger-light threshold. Do not subtract global gain.
        if meanP-meanR > 0.00005 || (Double(positive)/n > 0.7 && meanP > meanR) {
            return .unknown("weakPositiveDifference")
        }
        // Preserve a narrow positive band along either axis, not just means.
        if photo.count == 128*128 {
            for i in 0..<128 {
                var row = 0.0, column = 0.0
                for j in 0..<128 {
                    row += Double(photo[i*128+j]-reference[i*128+j])
                    column += Double(photo[j*128+i]-reference[j*128+i])
                }
                if max(row,column)/128 > 0.0002 { return .unknown("possibleNarrowBand") }
            }
        }
        // Conservative equivalence, not proof of zero photons. Any small bright
        // region, motion, noise or tone difference defaults to retaining the photo.
        guard difference/n < 0.0015, maximumPositive < 0.007,
              maximumAbsolute < 0.015 else { return .unknown("differenceInconclusive") }
        return .init(verdict: .noVisibleDifference, reason: "nearIdenticalPhotographs")
    }
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static func pixels(_ source: CIImage) -> [Float]? {
        guard source.extent.width > 0, source.extent.height > 0,
              let color = CGColorSpace(name: CGColorSpace.linearSRGB) else { return nil }
        let image = source.transformed(by: CGAffineTransform(translationX: -source.extent.minX, y: -source.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: 128/source.extent.width, y: 128/source.extent.height))
        var rgba = [Float](repeating: 0, count: 128*128*4)
        rgba.withUnsafeMutableBytes { bytes in
            context.render(image, toBitmap: bytes.baseAddress!, rowBytes: 128*4*MemoryLayout<Float>.size,
                bounds: CGRect(x: 0,y: 0,width: 128,height: 128), format: .RGBAf, colorSpace: color)
        }
        return stride(from:0,to:rgba.count,by:4).map { rgba[$0]*0.2126 + rgba[$0+1]*0.7152 + rgba[$0+2]*0.0722 }
    }
    static func assess(photo: Data, reference: Data) -> FlashImageAssessment {
        func properties(_ data: Data) -> [String:Any]? {
            CGImageSourceCreateWithData(data as CFData,nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0,0,nil) as? [String:Any] }
        }
        guard let a = properties(photo), let b = properties(reference),
              let ae = a[kCGImagePropertyExifDictionary as String] as? [String:Any],
              let be = b[kCGImagePropertyExifDictionary as String] as? [String:Any] else { return .unknown("missingMetadata") }
        for key in [kCGImagePropertyExifExposureTime, kCGImagePropertyExifFNumber] {
            guard let av = ae[key as String] as? NSNumber, let bv = be[key as String] as? NSNumber,
                  abs(av.doubleValue-bv.doubleValue) < max(0.000001,av.doubleValue*0.001) else { return .unknown("exposureChanged") }
        }
        guard let ai = ae[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber],
              let bi = be[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], ai == bi,
              a[kCGImagePropertyOrientation as String] as? Int == b[kCGImagePropertyOrientation as String] as? Int else { return .unknown("isoOrOrientationChanged") }
        guard let pf = CIRAWFilter(imageData:photo,identifierHint:nil),
              let rf = CIRAWFilter(imageData:reference,identifierHint:nil),
              pf.nativeSize == rf.nativeSize, pf.orientation == rf.orientation else { return .unknown("rawPipelineUnavailable") }
        let neutral = pf.neutralChromaticity
        for filter in [pf,rf] {
            filter.exposure = 0; filter.baselineExposure = 0; filter.boostAmount = 0; filter.boostShadowAmount = 0
            filter.shadowBias = 0
            filter.neutralChromaticity = neutral
            if filter.isLocalToneMapSupported { filter.localToneMapAmount = 0 }
            if filter.isContrastSupported { filter.contrastAmount = 0 }
            if filter.isSharpnessSupported { filter.sharpnessAmount = 0 }
            if filter.isDetailSupported { filter.detailAmount = 0 }
            filter.scaleFactor = 0.25
        }
        guard let pi = pf.outputImage, let ri = rf.outputImage,
              let p = pixels(pi), let r = pixels(ri) else { return .unknown("developmentFailed") }
        return assess(photo:p,reference:r)
    }
}

// Owns the temporary, flash-OFF comparison only. No Photos write and no flash
// callbacks; all completion/timeout races resolve exactly once on camera queue.
final class FlashReferencePhoto: NSObject, AVCapturePhotoCaptureDelegate {
    let completion: (Data?, Double?) -> Void
    let clock: CMClock?
    private let lock = NSLock()
    private var data: Data?, timestamp: Double?
    init(clock: CMClock?, completion: @escaping (Data?,Double?) -> Void) { self.clock = clock; self.completion = completion }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let result = error == nil ? photo.fileDataRepresentation() : nil
        let time = CaptureTiming.photoTime(photo.timestamp, clock:clock)
        lock.lock(); defer { lock.unlock() }
        data = result; timestamp = time
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        lock.lock(); let result = data, time = timestamp; lock.unlock()
        completion(error == nil ? result : nil, time)
    }
}

// A single recoverable original, kept in Application Support, never Photos.
// Atomic manifest replacement prevents an interrupted comparison losing a shot.
final class FlashHeldPhotoStore {
    struct Entry: Codable, Equatable { let id: UUID; let setID: String }
    private let root: URL
    private let lock = NSLock()
    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("FlashHeldPhoto")
    }
    private var manifest: URL { root.appendingPathComponent("latest.json") }
    private func current() -> Entry? { (try? Data(contentsOf:manifest)).flatMap { try? JSONDecoder().decode(Entry.self,from:$0) } }
    var available: Bool { lock.lock(); defer { lock.unlock() }; return current().map { FileManager.default.fileExists(atPath:file($0.id).path) } ?? false }
    private func file(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".photo") }
    func write(_ data: Data, id: UUID, setID: String) throws {
        lock.lock(); defer { lock.unlock() }
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let previous = current()
        try data.write(to:file(id),options:.atomic)
        try JSONEncoder().encode(Entry(id:id,setID:setID)).write(to:manifest,options:.atomic)
        if let previous, previous.id != id { try? FileManager.default.removeItem(at:file(previous.id)) }
    }
    func load() -> (Entry,Data)? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = current(), let data = try? Data(contentsOf:file(entry.id)) else { return nil }
        return (entry,data)
    }
    func clear(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard current()?.id == id else { return }
        try? FileManager.default.removeItem(at:manifest)
        try? FileManager.default.removeItem(at:file(id))
    }
}
