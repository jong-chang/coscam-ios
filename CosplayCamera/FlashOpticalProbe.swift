import Foundation
import CoreMedia
import CoreVideo

// Owns only numeric snapshots, never a sample/pixel buffer. Admission is
// bounded; a slow disk cannot grow an unbounded backlog on the video callback.
final class FlashProbeRecording {
    let id: UUID
    let file: URL
    private let writer: DispatchQueue
    private let lock = NSLock()
    private let capacity: Int
    private let background: Bool
    private let maximumBytes: Int?
    private var writtenBytes = 0, sizeRejected = 0
    private var byteLimitReached = false
    private var closed = false
    private var finishedResult: Bool?
    private var pending = 0, accepted = 0, dropped = 0, highWater = 0, errors = 0
    private var handle: FileHandle?
    private var chunks = Data()
    private var chunkCount = 0
    private struct Metric {
        var count = 0
        var total = 0.0, maximum = 0.0
        mutating func add(_ seconds: Double) {
            count += 1; total += seconds; maximum = max(maximum, seconds)
        }
        var json: [String: Any] {
            ["count":count,"meanMilliseconds":count == 0 ? 0 : total / Double(count) * 1000,
             "maxMilliseconds":maximum * 1000]
        }
    }
    private var producer = Metric(), encoding = Metric(), waiting = Metric()
    private static func encode(_ entry: [String: Any]) -> Data? {
        // Foundation may raise an Objective-C exception for NaN rather than
        // a Swift Error. Reject invalid numbers before invoking its writer.
        guard JSONSerialization.isValidJSONObject(entry) else { return nil }
        return try? JSONSerialization.data(withJSONObject: entry)
    }

    init(id: UUID, file: URL, background: Bool, capacity: Int = 64, maximumBytes: Int? = nil,
         writer: DispatchQueue = DispatchQueue(label: "camera.optical-probe-encoding", qos: .utility)) {
        self.id = id; self.file = file; self.background = background; self.capacity = capacity
        self.maximumBytes = maximumBytes
        self.writer = writer
        do { handle = try FileHandle(forWritingTo: file) } catch { errors += 1 }
    }
    @discardableResult func append(_ details: [String: Any], frameStarted: Double? = nil) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return false }
        guard pending < capacity else { dropped += 1; return false }
        accepted += 1; pending += 1; highWater = max(highWater, pending)
        var entry = details
        entry["probeID"] = id.uuidString; entry["recordSequence"] = accepted
        let encodingStart = CaptureTiming.now
        let inlineData = background ? nil : Self.encode(entry)
        let inlineSeconds = CaptureTiming.now - encodingStart
        let queued = CaptureTiming.now
        if let frameStarted { producer.add(queued - frameStarted) }
        writer.async { [self, entry] in
            let started = CaptureTiming.now
            let bytes = background ? Self.encode(entry) : inlineData
            let seconds = background ? CaptureTiming.now - started : inlineSeconds
            if let bytes { write(bytes) }
            lock.lock()
            if bytes == nil { errors += 1 }
            if frameStarted != nil { encoding.add(seconds); waiting.add(started - queued) }
            pending -= 1
            lock.unlock()
        }
        return true
    }
    // Only called by writer. Batch disk writes without delaying detection.
    private func write(_ bytes: Data, summary: Bool = false) {
        if let maximumBytes, writtenBytes + bytes.count + 1 + (summary ? 0 : 8192) > maximumBytes {
            lock.lock(); byteLimitReached = true; closed = true; sizeRejected += 1; lock.unlock()
            return
        }
        chunks.append(bytes); chunks.append(0x0A); chunkCount += 1
        writtenBytes += bytes.count + 1
        if chunkCount >= 30 { flush() }
    }
    private func flush() {
        guard !chunks.isEmpty else { return }
        do {
            guard let handle else { throw CocoaError(.fileWriteUnknown) }
            try handle.write(contentsOf: chunks)
        } catch { lock.lock(); errors += 1; lock.unlock() }
        chunks.removeAll(keepingCapacity: true); chunkCount = 0
    }
    func drain() { writer.sync { flush() } }
    @discardableResult func finish() -> Bool {
        lock.lock(); closed = true; lock.unlock()
        // No new admissions. Drain accepted records into this generation's
        // file before the final integrity marker or a new diagnostic session.
        return writer.sync {
            if let finishedResult { return finishedResult }
            flush()
            lock.lock()
            let summary: [String: Any] = ["kind":"configuration","event":"probe_recording_summary",
                "probeID":id.uuidString,"host":CaptureTiming.now,"backgroundEncoding":background,
                "capacity":capacity,"accepted":accepted,"dropped":dropped,"errors":errors,
                "byteLimitReached":byteLimitReached,"sizeRejected":sizeRejected,"writtenBytesBeforeSummary":writtenBytes,
                "maximumBytes":maximumBytes as Any? ?? NSNull(),
                "highWater":highWater,"pending":pending,"frameProducer":producer.json,
                "frameEncoding":encoding.json,"encodingQueueWait":waiting.json]
            lock.unlock()
            if let bytes = try? JSONSerialization.data(withJSONObject: summary) { write(bytes, summary: true); flush() }
            do { try handle?.close() } catch { lock.lock(); errors += 1; lock.unlock() }
            handle = nil
            lock.lock(); defer { lock.unlock() }
            let healthy = dropped == 0 && errors == 0 && pending == 0 && !byteLimitReached
            finishedResult = healthy
            return healthy
        }
    }
}

// Five consecutive frame intervals, after the settings boundary. Timestamp
// regularity is distinct from frame delivery latency or optical pulse timing.
struct FlashFrameCadence {
    private var points: [(pts: Double, arrival: Double)] = []
    mutating func add(pts: Double, arrival: Double) {
        guard pts.isFinite, arrival.isFinite else { points = []; return }
        if let last = points.last, pts <= last.pts { points = [] }
        points.append((pts, arrival))
        if points.count > 6 { points.removeFirst() }
    }
    func stablePeriod(after boundary: Double, now: Double) -> Double? {
        guard points.count == 6, points.allSatisfy({ $0.pts >= boundary && $0.arrival >= boundary }),
              let last = points.last, now >= last.arrival, now - last.arrival < 0.5 else { return nil }
        let intervals = zip(points.dropFirst(), points).map { $0.pts - $1.pts }
        let median = intervals.sorted()[2]
        guard median > 0, median < 1,
              intervals.allSatisfy({ abs($0 - median) <= max(0.001, median * 0.05) }) else { return nil }
        return median
    }
    func reference(after boundary: Double, now: Double) -> FlashFrameReference? {
        guard let period = stablePeriod(after: boundary, now: now), let last = points.last else { return nil }
        return FlashFrameReference(pts: last.pts, arrival: last.arrival, period: period)
    }
}

struct FlashBrightnessSample {
    let pts: Double
    let arrival: Double
    let mean: Double
    let rows: [Double]
    let columns: [Double]
}

// Comparison eligibility only. Never permits or prevents the primary capture.
struct FlashAmbientSnapshot {
    let firstPTS: Double
    let lastPTS: Double
    let mean: Double
    let rows: [Double]
    let columns: [Double]
    init?(samples: [FlashBrightnessSample], now: Double, after: Double = -.infinity) {
        guard samples.count >= 12, let first = samples.first, let last = samples.last,
              now.isFinite, now >= last.arrival, now-last.arrival < 0.2,
              samples.allSatisfy({ sample in
                  sample.pts.isFinite && sample.pts > after && sample.arrival.isFinite && sample.pts <= sample.arrival &&
                  sample.mean.isFinite && sample.rows.count == 16 && sample.columns.count == 16 &&
                  sample.rows.allSatisfy(\.isFinite) && sample.columns.allSatisfy(\.isFinite) &&
                  abs(sample.mean-first.mean) < 0.001 &&
                  zip(sample.rows,first.rows).allSatisfy { abs($0-$1) < 0.002 } &&
                  zip(sample.columns,first.columns).allSatisfy { abs($0-$1) < 0.002 }
              }) else { return nil }
        firstPTS = first.pts
        lastPTS = last.pts
        let count = Double(samples.count)
        mean = samples.map(\.mean).reduce(0,+)/count
        rows = (0..<16).map { index in samples.reduce(0) { $0+$1.rows[index] }/count }
        columns = (0..<16).map { index in samples.reduce(0) { $0+$1.columns[index] }/count }
    }
    func matches(_ other: Self) -> Bool {
        abs(mean-other.mean) < 0.001 &&
        zip(rows,other.rows).allSatisfy { abs($0-$1) < 0.002 } &&
        zip(columns,other.columns).allSatisfy { abs($0-$1) < 0.002 }
    }
    func matches(_ sample: FlashBrightnessSample) -> Bool {
        sample.mean.isFinite && sample.rows.count == 16 && sample.columns.count == 16 &&
        abs(mean-sample.mean) < 0.001 &&
        zip(rows,sample.rows).allSatisfy { abs($0-$1) < 0.002 } &&
        zip(columns,sample.columns).allSatisfy { abs($0-$1) < 0.002 }
    }
}

// A single bounded pulse observation. Detection and capture are separate so a
// disconnect, cancellation or delayed camera queue can still reject capture.
final class FlashOpticalCaptureGate: FlashCaptureCancellation {
    let commandTime: Double
    let deadline: Double
    let baselineMean: Double
    let frameAgeLimit: Double
    private let threshold: Double
    private let baselineRows: [Double]
    private let baselineColumns: [Double]
    private let lock = NSLock()
    private var detected: FlashOpticalObservation?
    private var finished = false
    private let observesTiming: Bool
    init?(commandTime: Double, baseline: [FlashBrightnessSample], frameAgeLimit: Double = 0.028, observesTiming: Bool = false) {
        self.observesTiming = observesTiming
        guard frameAgeLimit.isFinite, (0.008...0.1).contains(frameAgeLimit) else { return nil }
        self.frameAgeLimit = frameAgeLimit
        let samples = baseline.filter { $0.arrival <= commandTime && $0.arrival >= commandTime - 0.6 && $0.pts < commandTime - 0.08 }
        guard commandTime.isFinite, samples.count >= 6,
              let last = samples.last, commandTime - last.arrival < 0.2,
              samples.allSatisfy({ $0.mean.isFinite && $0.rows.count == 16 && $0.columns.count == 16 }) else { return nil }
        self.commandTime = commandTime; deadline = commandTime + 0.4
        let mean = samples.map(\.mean).reduce(0,+) / Double(samples.count)
        baselineMean = mean
        let variance = samples.map { pow($0.mean - mean, 2) }.reduce(0,+) / Double(samples.count - 1)
        guard sqrt(variance) <= max(0.01, mean * 0.05) else { return nil }
        threshold = max(baselineMean * 1.15, baselineMean + max(0.02, sqrt(variance) * 3))
        baselineRows = (0..<16).map { i in samples.map { $0.rows[i] }.reduce(0,+) / Double(samples.count) }
        baselineColumns = (0..<16).map { i in samples.map { $0.columns[i] }.reduce(0,+) / Double(samples.count) }
    }
    func offer(_ sample: FlashBrightnessSample, now: Double) -> FlashOpticalObservation? {
        lock.lock(); defer { lock.unlock() }
        guard !finished, detected == nil, now.isFinite, sample.pts.isFinite,
              sample.arrival.isFinite, sample.mean.isFinite, sample.rows.count == 16, sample.columns.count == 16,
              sample.pts >= commandTime, sample.pts <= sample.arrival,
              sample.arrival >= commandTime, now >= sample.arrival,
              now <= deadline, (observesTiming || now - sample.arrival <= 0.008),
              sample.mean > threshold else { return nil }
        let rows = zip(sample.rows, baselineRows).filter { $0 > max($1 * 1.1, $1 + 0.025) }.count
        let columns = zip(sample.columns, baselineColumns).filter { $0 > max($1 * 1.1, $1 + 0.025) }.count
        // Reject a small isolated highlight. This is evidence of light, not a
        // guarantee that the saved subject will be uniformly illuminated.
        guard rows >= 4, columns >= 4 else { return nil }
        let observation = FlashOpticalObservation(framePTS: sample.pts, arrivalHost: sample.arrival,
            detectionHost: now, baselineMean: baselineMean, observedMean: sample.mean, frameAgeLimitMilliseconds: frameAgeLimit * 1000)
        detected = observation
        return observation
    }
    func consume(now: Double) -> Bool {
        consumeFailure(now: now) == nil
    }
    func consumeFailure(now: Double) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return "cancelledOrConsumed" }
        guard let detected else { return "noDetection" }
        finished = true
        guard now.isFinite && now >= detected.detectionHost else { return "invalidClock" }
        // In user adjustment mode these are observations, not predictions
        // that discard a shot. Cancellation and single consumption still apply.
        if !observesTiming {
            guard now <= deadline else { return "deadline" }
            guard now - detected.arrivalHost <= 0.008 else { return "deliveryAge" }
            guard now - detected.framePTS <= frameAgeLimit else { return "frameAge" }
        }
        return nil
    }
    func timingWarnings(now: Double) -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard let detected else { return [] }
        var reasons: [String] = []
        if now > deadline { reasons.append("deadline") }
        if now - detected.arrivalHost > 0.008 { reasons.append("deliveryAge") }
        if now - detected.framePTS > frameAgeLimit { reasons.append("frameAge") }
        return reasons
    }
    @discardableResult func cancel() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return false }; finished = true; return true
    }
}

// Development diagnostic, explicitly enabled for a bounded test only. Samples
// existing video frames without changing their format or exposure. Video PTS is
// an observation of received light, not a hardware strobe timestamp.
final class FlashOpticalProbe {
    private let lock = NSLock()
    private let root: URL
    private let maximumRecordingBytes: Int?
    init(root: URL? = nil, maximumRecordingBytes: Int? = nil) {
        self.root = root ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("FlashOpticalProbe")
        self.maximumRecordingBytes = maximumRecordingBytes
    }
    private let fileQueue = DispatchQueue(label: "camera.optical-probe-file")
    private var active: FlashProbeRecording?
    private var lastRecordingHealthy = true
    // The baseline switch is development-only; it never changes the detector.
    private var backgroundEncoding: Bool {
        #if DEBUG && COSCAM_INTERNAL_TOOLS
        return !CameraDeveloperTools.arguments.contains("--cos-cam-inline-probe-baseline")
        #else
        return true
        #endif
    }
    private var monitoringID: UUID?
    // Routine use keeps only 30 luma summaries in memory, no continuous log.
    func startMonitoring() {
        lock.lock(); defer { lock.unlock() }
        if monitoringID == nil { monitoringID = UUID(); if active == nil { brightnessHistory = [] } }
    }
    func stopMonitoring() {
        lock.lock()
        monitoringID = nil
        var pending: [(FlashSplitResult?) -> Void] = []
        if active == nil {
            opticalCapture?.gate.cancel(); opticalCapture = nil; brightnessHistory = []
            pending = clearSplitHistory()
        }
        lock.unlock()
        pending.forEach { $0(nil) }
    }
    func ambientForComparison(after: Double = -.infinity) -> FlashAmbientSnapshot? {
        lock.lock(); defer { lock.unlock() }
        return FlashAmbientSnapshot(samples: Array(brightnessHistory.suffix(12)), now: CaptureTiming.now, after: after)
    }
    // Keep a small latched result through RAW processing, even when the luma
    // ring buffer has already forgotten a late pulse or camera movement.
    private var ambientWatches: [UUID: (baseline: FlashAmbientSnapshot, unchanged: Bool)] = [:]
    func watchAmbient(_ baseline: FlashAmbientSnapshot) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let id = UUID(); ambientWatches[id] = (baseline,true); return id
    }
    func endAmbientWatch(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ambientWatches.removeValue(forKey:id)?.unchanged ?? false
    }
    var captureReady: Bool { makeCaptureGate(commandTime: CaptureTiming.now) != nil }
    private var frames = 0
    private var cadence = FlashFrameCadence()
    private var exposureBoundary = -Double.infinity
    // Clear old luma and invalidate an already detected frame on any setting
    // change. A future boundary blocks queued frames while hardware applies it.
    func resetExposure(after boundary: Double) {
        lock.lock()
        exposureBoundary = boundary
        opticalCapture?.gate.cancel(); opticalCapture = nil
        brightnessHistory = []; cadence = FlashFrameCadence()
        for id in Array(ambientWatches.keys) { ambientWatches[id]?.unchanged = false }
        let pending = clearSplitHistory()
        lock.unlock()
        pending.forEach { $0(nil) }
    }
    private var brightnessHistory: [FlashBrightnessSample] = []
    private var opticalCapture: (gate: FlashOpticalCaptureGate, action: (FlashOpticalObservation) -> Void)?
    // Readout-axis profiles for the partial-illumination warning only. Kept in
    // memory (about four seconds at 15 fps), never logged in routine use.
    private var fineHistory: [(pts: Double, rows: [Double])] = []
    private typealias SplitRequest = (commandTime: Double, framePTS: Double, expires: Double,
                                      completion: (FlashSplitResult?) -> Void)
    private var splitRequests: [SplitRequest] = []
    // Evaluated once the frame after the photo frame arrives; nil when the
    // neighbours or baseline are unavailable. Completion runs off the lock.
    func requestSplitCheck(commandTime: Double, framePTS: Double, completion: @escaping (FlashSplitResult?) -> Void) {
        lock.lock()
        let accepted = active != nil || monitoringID != nil
        if accepted { splitRequests.append((commandTime, framePTS, CaptureTiming.now + 1, completion)) }
        lock.unlock()
        if !accepted { completion(nil) }
    }
    // Caller holds the lock; returned completions must be called after unlocking.
    private func clearSplitHistory() -> [(FlashSplitResult?) -> Void] {
        fineHistory = []
        let pending = splitRequests.map(\.completion)
        splitRequests = []
        return pending
    }
    // Caller holds the lock. Neighbours must be adjacent frames, not a gap.
    private func evaluateSplitRequests(now: Double) -> [((FlashSplitResult?) -> Void, FlashSplitResult?)] {
        var completed: [((FlashSplitResult?) -> Void, FlashSplitResult?)] = []
        let intervals = zip(fineHistory.dropFirst(), fineHistory).map { $0.pts - $1.pts }.sorted()
        let period = intervals.isEmpty ? nil : intervals[intervals.count / 2]
        splitRequests.removeAll { request in
            guard let n = fineHistory.firstIndex(where: { abs($0.pts - request.framePTS) < 0.000001 }),
                  n + 1 < fineHistory.count else {
                if now > request.expires { completed.append((request.completion, nil)); return true }
                return false
            }
            var result: FlashSplitResult?
            if n > 0, let period, period > 0,
               abs(fineHistory[n].pts - fineHistory[n-1].pts - period) <= period * 0.25,
               abs(fineHistory[n+1].pts - fineHistory[n].pts - period) <= period * 0.25 {
                let baseline = fineHistory.filter { $0.pts < request.commandTime - 0.08 }
                    .suffix(FlashSplitCheck.baselineCount).map(\.rows)
                result = FlashSplitCheck.evaluate(framePTS: request.framePTS, baseline: Array(baseline),
                    previous: fineHistory[n-1].rows, photo: fineHistory[n].rows, next: fineHistory[n+1].rows)
            }
            completed.append((request.completion, result))
            return true
        }
        return completed
    }
    func makeCaptureGate(commandTime: Double, frameAgeLimit: Double = 0.028, observesTiming: Bool = false) -> FlashOpticalCaptureGate? {
        lock.lock(); defer { lock.unlock() }
        guard active != nil || monitoringID != nil else { return nil }
        return FlashOpticalCaptureGate(commandTime: commandTime, baseline: brightnessHistory, frameAgeLimit: frameAgeLimit, observesTiming: observesTiming)
    }
    func arm(_ gate: FlashOpticalCaptureGate, action: @escaping (FlashOpticalObservation) -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard active != nil || monitoringID != nil, opticalCapture == nil else { return false }
        opticalCapture = (gate, action); return true
    }
    func disarm(_ gate: FlashOpticalCaptureGate) {
        lock.lock(); defer { lock.unlock() }
        if opticalCapture?.gate === gate { opticalCapture = nil }
        gate.cancel()
    }
    func stableFramePeriod(after boundary: Double) -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard active != nil || monitoringID != nil else { return nil }
        return cadence.stablePeriod(after: boundary, now: CaptureTiming.now)
    }
    func frameReference(after boundary: Double) -> FlashFrameReference? {
        lock.lock(); defer { lock.unlock() }
        guard active != nil || monitoringID != nil else { return nil }
        return cadence.reference(after: boundary, now: CaptureTiming.now)
    }
    var frameCount: Int { lock.lock(); defer { lock.unlock() }; return frames }

    @discardableResult func begin() -> UUID {
        end()
        let id = UUID()
        let file = root.appendingPathComponent(id.uuidString + ".jsonl")
        fileQueue.sync {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try? Data().write(to: file)
            let manifest: [String:String] = ["id":id.uuidString,"file":file.lastPathComponent]
            if let data = try? JSONSerialization.data(withJSONObject: manifest) {
                try? data.write(to: root.appendingPathComponent("latest.json"), options:.atomic)
            }
        }
        let recording = FlashProbeRecording(id:id,file:file,background:backgroundEncoding,maximumBytes:maximumRecordingBytes)
        lock.lock(); active = recording; lastRecordingHealthy = true
        frames = 0; cadence = FlashFrameCadence(); brightnessHistory = []
        let pending = clearSplitHistory(); lock.unlock()
        pending.forEach { $0(nil) }
        return id
    }
    @discardableResult func end() -> Bool {
        lock.lock()
        let recording = active
        opticalCapture?.gate.cancel(); opticalCapture = nil
        active = nil; brightnessHistory = []
        let pending = clearSplitHistory()
        lock.unlock()
        pending.forEach { $0(nil) }
        let healthy = recording?.finish()
        fileQueue.sync {}
        lock.lock(); defer { lock.unlock() }
        if let healthy { lastRecordingHealthy = healthy }
        return lastRecordingHealthy
    }
    func drainRecording() {
        lock.lock(); let recording = active; lock.unlock()
        recording?.drain()
    }
    @discardableResult func observe(_ sample: CMSampleBuffer, clock: CMClock?, sourceCallbackHost: Double? = nil) -> FlashBrightnessSample? {
        let callbackHost = CaptureTiming.now
        lock.lock(); let selectedID = active?.id ?? monitoringID; lock.unlock()
        guard let selectedID, let pixel = CMSampleBufferGetImageBuffer(sample),
              CVPixelBufferGetPlaneCount(pixel) > 0,
              let pts = CaptureTiming.photoTime(CMSampleBufferGetPresentationTimeStamp(sample), clock: clock) else { return nil }
        let arrival = CaptureTiming.now
        CVPixelBufferLockBaseAddress(pixel, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        guard let data = CVPixelBufferGetBaseAddressOfPlane(pixel,0)?.assumingMemoryBound(to:UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(pixel,0), height = CVPixelBufferGetHeightOfPlane(pixel,0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixel,0)
        guard width >= 64, height >= 64 else { return nil }
        var rows = [Double](repeating:0,count:16), columns = rows
        var saturated = 0
        for gy in 0..<64 {
            let y = (2*gy+1)*height/128
            for gx in 0..<64 {
                let x = (2*gx+1)*width/128
                let value = Double(data[y*stride+x])/255
                if value >= 0.98 { saturated += 1 }
                rows[gy/4] += value/256
                columns[gx/4] += value/256
            }
        }
        let sampleValue = FlashBrightnessSample(pts: pts, arrival: arrival, mean: rows.reduce(0,+)/16,
                                                rows: rows, columns: columns)
        let lumaCompletedHost = CaptureTiming.now
        lock.lock()
        guard (active?.id ?? monitoringID) == selectedID, pts >= exposureBoundary else { lock.unlock(); return nil }
        frames += 1; cadence.add(pts: pts, arrival: arrival)
        brightnessHistory.append(sampleValue)
        for id in Array(ambientWatches.keys) {
            if let watch = ambientWatches[id], watch.unchanged, !watch.baseline.matches(sampleValue) {
                ambientWatches[id]?.unchanged = false
            }
        }
        if brightnessHistory.count > 30 { brightnessHistory.removeFirst(brightnessHistory.count - 30) }
        var delivery: ((FlashOpticalObservation) -> Void)?
        var observation: FlashOpticalObservation?
        if let capture = opticalCapture, let detected = capture.gate.offer(sampleValue, now: CaptureTiming.now) {
            opticalCapture = nil; delivery = capture.action; observation = detected
        }
        lock.unlock()
        // Deliver before JSON encoding/file work, without holding the probe lock.
        if let observation { delivery?(observation) }
        // Readout-axis profile for the partial-illumination warning. Computed
        // after the capture callback; the existing detector's workload is unchanged.
        var fineRows = [Double](repeating: 0, count: 128)
        var fineRowSaturation = fineRows
        for gy in 0..<128 {
            let y = (2 * gy + 1) * height / 256
            for gx in 0..<32 {
                let x = (2 * gx + 1) * width / 64
                let value = Double(data[y * stride + x]) / 255
                fineRows[gy] += value / 32
                if value >= 0.98 { fineRowSaturation[gy] += 1.0 / 32 }
            }
        }
        lock.lock()
        var completedSplits: [((FlashSplitResult?) -> Void, FlashSplitResult?)] = []
        if (active?.id ?? monitoringID) == selectedID, pts >= exposureBoundary {
            if let last = fineHistory.last, pts <= last.pts { fineHistory = [] }
            fineHistory.append((pts, fineRows))
            if fineHistory.count > 60 { fineHistory.removeFirst(fineHistory.count - 60) }
            if !splitRequests.isEmpty { completedSplits = evaluateSplitRequests(now: CaptureTiming.now) }
        }
        let recording = active
        lock.unlock()
        for (completion, result) in completedSplits { completion(result) }
        guard let recording, recording.id == selectedID else { return sampleValue }
        // The remaining profiles are diagnostic only.
        var fineColumns = [Double](repeating: 0, count: 128)
        var fineColumnSaturation = fineColumns
        for gx in 0..<128 {
            let x = (2 * gx + 1) * width / 256
            for gy in 0..<32 {
                let y = (2 * gy + 1) * height / 64
                let value = Double(data[y * stride + x]) / 255
                fineColumns[gx] += value / 32
                if value >= 0.98 { fineColumnSaturation[gx] += 1.0 / 32 }
            }
        }
        let entry: [String:Any] = ["hostPTS":pts,"arrivalHost":arrival,
                                  "sourceCallbackHost":sourceCallbackHost ?? callbackHost,
                                  "callbackHost":callbackHost,"lumaCompletedHost":lumaCompletedHost,
                                  "fineCompletedHost":CaptureTiming.now,"rows":rows,"columns":columns,
                                  "fineColumns":fineColumns,
                                  "fineRowSaturation":fineRowSaturation,"fineColumnSaturation":fineColumnSaturation,
                                  "fineRows":fineRows,"pixelFormat":CVPixelBufferGetPixelFormatType(pixel),
                                  "mean":sampleValue.mean,"saturatedFraction":Double(saturated)/4096,"width":width,"height":height]
        return recording.append(entry, frameStarted:callbackHost) ? sampleValue : nil
    }

    func recentLightEvidence(since command: Double) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return brightnessHistory.filter { $0.arrival >= command - 0.2 && $0.arrival <= command + 0.5 }
            .suffix(18).map { ["pts":$0.pts, "arrival":$0.arrival, "mean":$0.mean,
                              "rows":$0.rows, "columns":$0.columns] }
    }
    func configuration(_ details: [String:Any]) {
        var entry = details; entry["kind"] = "configuration"; entry["host"] = CaptureTiming.now
        // Retain only discrete shutter outcomes in routine use. Continuous
        // preview/brightness logging still requires an explicit diagnostic run.
        if let event = details["event"] as? String,
           ["optical_capture_rejected", "optical_capture_requested", "optical_capture_timeout",
            "partial_warning_evaluated", "partial_warning_presented", "user_timing_started", "user_timing_scheduled",
            "user_timing_sent", "user_timing_cancelled", "user_timing_observed", "user_timing_result",
            "independent_scheduled", "independent_command", "independent_capture", "independent_photo_assessment"].contains(event) {
            fileQueue.async { [root, entry] in
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let url = root.appendingPathComponent("recent-captures.json")
                var records = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
                records.append(entry)
                if let data = try? JSONSerialization.data(withJSONObject: Array(records.suffix(240)), options: [.sortedKeys]) {
                    try? data.write(to: url, options: .atomic)
                }
            }
        }
        lock.lock(); let recording = active; lock.unlock()
        recording?.append(entry)
    }
    // Opt-in counters only; ordinary preview does not enqueue per-frame logs.
    func recordCallbackTiming(start: Double, opticalEnd: Double, trackingActive: Bool) {
        let end = CaptureTiming.now
        lock.lock(); let recording = active; lock.unlock()
        guard let recording else { return }
        recording.append(["kind":"configuration","event":"video_callback_timing","host":end,
            "startHost":start,"opticalEndHost":opticalEnd,"endHost":end,
            "trackingActive":trackingActive])
    }
    func observeDrop(_ sample: CMSampleBuffer, clock: CMClock?) {
        lock.lock()
        let enabled = active != nil
        opticalCapture?.gate.cancel(); opticalCapture = nil
        brightnessHistory = []; cadence = FlashFrameCadence()
        let pending = clearSplitHistory()
        lock.unlock()
        pending.forEach { $0(nil) }
        guard enabled else { return }
        var details: [String: Any] = ["event": "dropped_video_frame"]
        if let pts = CaptureTiming.photoTime(CMSampleBufferGetPresentationTimeStamp(sample), clock: clock) {
            details["droppedHostPTS"] = pts
        }
        if let reason = CMGetAttachment(sample, key: kCMSampleBufferAttachmentKey_DroppedFrameReason,
                                        attachmentModeOut: nil) {
            details["reason"] = String(describing: reason)
        }
        configuration(details)
    }
    func markTrial(index: Int, on: Bool, commandTime: Double?) {
        var entry: [String:Any] = ["kind":"trial","index":index,"on":on,"host":CaptureTiming.now]
        if let commandTime { entry["commandHost"] = commandTime }
        lock.lock(); let recording = active; lock.unlock()
        recording?.append(entry)
    }
}
