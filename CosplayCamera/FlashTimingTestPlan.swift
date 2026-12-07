import Foundation

// Bounded field-use qualification. This records attempts, never retries a
// missed pulse, and does not declare a profile supported by the product.
enum FlashStaticQualification {
    static let steps: [(mode: Int, on: Bool, warmup: Bool)] =
        [(2, false, true)] + (0..<3).flatMap { _ in
            [(2, false, false)] + Array(repeating: (2, true, false), count: 10)
        }

    static func mayContinueMiss(reasons: [String], savedEvidence: Bool,
                                idle: Bool, unchanged: Bool) -> Bool {
        !savedEvidence && idle && unchanged && !reasons.isEmpty &&
            reasons.allSatisfy { ["frameAge", "deliveryAge", "opticalTimeout"].contains($0) }
    }
}

// Immutable per-photo settings for the bounded shutter-speed comparison.
// Absent on older records, so all previous photo metadata remains readable.
struct FlashExposureTestCondition: Codable, Equatable {
    let shutterDenominator: Int
    let iso: Double
    let round: Int
    let afterSaveWaitMilliseconds: Int

    var commandLeadMilliseconds: Int? = nil
    var opticalTrigger: Bool? = nil
    var commandOffsetMilliseconds: Int { -(commandLeadMilliseconds ?? 50) }

    var isValid: Bool {
        [15, 30, 60, 125].contains(shutterDenominator) && (iso == 100 || (shutterDenominator == 30 && opticalTrigger == true && (100...400).contains(iso))) &&
        (0...12).contains(round) && (10_000...11_000).contains(afterSaveWaitMilliseconds) &&
        (commandLeadMilliseconds == nil || [50, 62, 75].contains(commandLeadMilliseconds!)) &&
        (opticalTrigger != true || ([15, 30].contains(shutterDenominator) && commandLeadMilliseconds == nil))
    }
    func matches(exposure: Double, iso actualISO: Double, aperture: Double, zoom: Double, manual: Bool) -> Bool {
        let target = 1.0 / Double(shutterDenominator)
        return isValid && manual && abs(exposure - target) <= target * 0.05 &&
            abs(actualISO - iso) <= 3 && abs(aperture - 2.2) <= 0.06 && abs(zoom - 1) <= 0.01
    }
}

struct FlashTimingTestShot: Codable, Equatable {
    let batch: UUID
    let index: Int
    let total: Int
    var intervalSeconds: Int? = nil
    var captureDelayMilliseconds: Int? = nil
    var flashOffReference: Bool? = nil
    // Signed flash command time relative to the capture command. Legacy
    // captureDelayMilliseconds retains its original flash-first meaning.
    var flashOffsetMilliseconds: Int? = nil
    var warmupReference: Bool? = nil
    var exposureCondition: FlashExposureTestCondition? = nil

    var description: String {
        if let exposureCondition {
            let label = warmupReference == true ? "慣らし・オフ" : flashOffReference == true ? "発光オフ" : "発光あり"
            let timing = flashOffReference == true ? "" : exposureCondition.opticalTrigger == true ? "・光を検出して撮影" : exposureCondition.commandLeadMilliseconds.map { "・発光後\($0) ms" } ?? ""
            return "1/\(exposureCondition.shutterDenominator)秒・ISO\(Int(exposureCondition.iso))・\(label)\(timing)"
        }
        if warmupReference == true { return "慣らし・発光オフ（比較から除外）" }
        if flashOffReference == true { return "発光オフ・比較用" }
        if let offset = flashOffsetMilliseconds { return "発光 \(String(format: "%+d", offset)) ms" }
        if let delay = captureDelayMilliseconds { return "撮影指示 ＋\(delay) ms" }
        return "同じ条件"
    }
}

struct FlashTimingTestStep: Equatable {
    var captureDelayMilliseconds: Int? = nil
    var flashOffReference = false
    var flashOffsetMilliseconds: Int? = nil
    var warmupReference = false
    var exposureCondition: FlashExposureTestCondition? = nil
}

struct FlashTimingSweepConfiguration {
    var startMilliseconds = 20
    var endMilliseconds = 80
    var stepMilliseconds = 2
    var includeReference = true

    var steps: [FlashTimingTestStep]? {
        guard (-600...600).contains(startMilliseconds), (-600...600).contains(endMilliseconds),
              startMilliseconds <= endMilliseconds, (1...600).contains(stepMilliseconds) else { return nil }
        let count = (endMilliseconds - startMilliseconds) / stepMilliseconds + 1
        guard count + (includeReference ? 1 : 0) <= FlashTimingTestPlan.maximumShots else { return nil }
        var result = includeReference ? [FlashTimingTestStep(flashOffReference: true)] : []
        for delay in stride(from: startMilliseconds, through: endMilliseconds, by: stepMilliseconds) {
            result.append(FlashTimingTestStep(flashOffsetMilliseconds: delay))
        }
        return result
    }
}

// Cross-queue gate for an already-emitted test flash and its pending photo.
// Timers may run after cancellation; only consume grants a capture once.
protocol FlashCaptureCancellation: AnyObject {
    @discardableResult func cancel() -> Bool
}

final class FlashTimedCapture: FlashCaptureCancellation {
    let due: Double
    private let lock = NSLock()
    private var finished = false
    private var timer: DispatchSourceTimer?
    private var timerWasScheduled = false
    // A strict timer reduces voluntary coalescing, but is not a real-time
    // guarantee. Callers retain and inspect the actual invocation timestamps.
    func schedule(on queue: DispatchQueue, clock: @escaping () -> Double, action: @escaping () -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !finished, !timerWasScheduled else { return false }
        let now = clock()
        guard now.isFinite, now < due else { return false }
        let source = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timerWasScheduled = true; timer = source
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let permitted = !self.finished
            self.timer?.cancel(); self.timer = nil
            self.lock.unlock()
            if permitted { action() } // consume() rechecks cancellation at use.
        }
        source.schedule(deadline: .now() + (due - now), repeating: .never, leeway: .nanoseconds(0))
        source.resume()
        return true
    }
    init?(flashTime: Double, delayMilliseconds: Int) {
        guard flashTime.isFinite, (0...600).contains(delayMilliseconds) else { return nil }
        due = flashTime + Double(delayMilliseconds) / 1000
    }
    func consume(now: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return false }
        guard now.isFinite, now <= due + 0.05 else { finished = true; return false }
        guard now >= due else { return false }
        finished = true
        timer?.cancel(); timer = nil
        return true
    }
    @discardableResult func cancel() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return false }
        finished = true
        timer?.cancel(); timer = nil
        return true
    }
}

enum FlashTimingTestError: LocalizedError {
    case stopped(String)
    var errorDescription: String? {
        switch self { case .stopped(let message): return message }
    }
}

// The next shutter is permitted only after preparation, successful saving and
// the full interval. Cancellation is checked again after every suspension.
enum FlashTimingTestPlan {
    // Fixed before collection: change ISO on every shot, including references.
    // Rounds 1 and 6 are OFF, eight remaining rounds ON for each ISO.
    static let isoComparison: [FlashTimingTestStep] = {
        var result = [FlashTimingTestStep(flashOffReference: true, warmupReference: true,
            exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100,
                round: 0, afterSaveWaitMilliseconds: 10_500, opticalTrigger: true))]
        let orders: [[Double]] = [[200,400,100], [400,100,200], [100,200,400], [200,100,400], [100,400,200], [400,200,100], [200,400,100], [400,100,200], [100,200,400], [200,100,400]]
        for round in 1...10 {
            for iso in orders[round - 1] {
                result.append(FlashTimingTestStep(flashOffReference: round == 1 || round == 6,
                    exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: iso,
                        round: round, afterSaveWaitMilliseconds: 10_000 + ((round * 173 + Int(iso)) % 1001),
                        opticalTrigger: true)))
            }
        }
        return result
    }()

    // Independent confirmation: reverse every transition, with new OFF rounds
    // and waiting intervals; keep its statistics separate from the first run.
    static let isoConfirmation: [FlashTimingTestStep] = {
        let reversed = Array(isoComparison.dropFirst().reversed())
        var result = [isoComparison[0]]
        for (index, previous) in reversed.enumerated() {
            let round = index / 3 + 1
            let iso = previous.exposureCondition!.iso
            result.append(FlashTimingTestStep(flashOffReference: round == 2 || round == 7,
                exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: iso,
                    round: round, afterSaveWaitMilliseconds: 10_000 + ((round * 271 + Int(iso)) % 1001),
                    opticalTrigger: true)))
        }
        return result
    }()
    static let exposureCadenceCheck: [FlashTimingTestStep] = (0..<6).map { i in
        FlashTimingTestStep(flashOffReference: true, exposureCondition:
            FlashExposureTestCondition(shutterDenominator: i % 2 == 0 ? 30 : 15, iso: 100,
                round: i + 1, afterSaveWaitMilliseconds: 10_000, opticalTrigger: true))
    }
    static let longOpticalConfirmation: [FlashTimingTestStep] = {
        var result = [FlashTimingTestStep(flashOffReference: true, warmupReference: true,
            exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100,
                round: 0, afterSaveWaitMilliseconds: 10_500, opticalTrigger: true))]
        // Four prespecified six-shot blocks, with reference positions rotated.
        for block in 0..<4 {
            for position in 0..<6 {
                result.append(FlashTimingTestStep(flashOffReference: position == [0, 3, 5, 2][block],
                    exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100,
                        round: block + 1, afterSaveWaitMilliseconds: 10_000 + ((block * 197 + position * 163) % 1001),
                        opticalTrigger: true)))
            }
        }
        return result
    }()
    // Prespecified balanced order and seed-20260929 intervals from PLAN.md.
    // Uses the ordinary fixed-profile flash timer; only exposure varies.
    static let exposureComparison: [FlashTimingTestStep] = [
            FlashTimingTestStep(flashOffReference: true, warmupReference: true, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 0, afterSaveWaitMilliseconds: 10391)),
            FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 1, afterSaveWaitMilliseconds: 10530)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 1, afterSaveWaitMilliseconds: 10753)),
            FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100, round: 1, afterSaveWaitMilliseconds: 10297)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100, round: 1, afterSaveWaitMilliseconds: 10681)),
            FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 60, iso: 100, round: 1, afterSaveWaitMilliseconds: 10474)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 60, iso: 100, round: 1, afterSaveWaitMilliseconds: 10150)),
            FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 125, iso: 100, round: 1, afterSaveWaitMilliseconds: 10446)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 125, iso: 100, round: 1, afterSaveWaitMilliseconds: 10242)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100, round: 2, afterSaveWaitMilliseconds: 10614)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 60, iso: 100, round: 2, afterSaveWaitMilliseconds: 10374)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 125, iso: 100, round: 2, afterSaveWaitMilliseconds: 10493)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 2, afterSaveWaitMilliseconds: 10837)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 60, iso: 100, round: 3, afterSaveWaitMilliseconds: 10069)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 125, iso: 100, round: 3, afterSaveWaitMilliseconds: 10519)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 3, afterSaveWaitMilliseconds: 10009)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100, round: 3, afterSaveWaitMilliseconds: 10318)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 125, iso: 100, round: 4, afterSaveWaitMilliseconds: 10513)),
            FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 125, iso: 100, round: 4, afterSaveWaitMilliseconds: 10597)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 4, afterSaveWaitMilliseconds: 10606)),
            FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 4, afterSaveWaitMilliseconds: 10432)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100, round: 4, afterSaveWaitMilliseconds: 10916)),
            FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100, round: 4, afterSaveWaitMilliseconds: 10470)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 60, iso: 100, round: 4, afterSaveWaitMilliseconds: 10455)),
            FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 60, iso: 100, round: 4, afterSaveWaitMilliseconds: 10512)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 125, iso: 100, round: 5, afterSaveWaitMilliseconds: 10458)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 60, iso: 100, round: 5, afterSaveWaitMilliseconds: 10688)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100, round: 5, afterSaveWaitMilliseconds: 10135)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 5, afterSaveWaitMilliseconds: 10948)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 60, iso: 100, round: 6, afterSaveWaitMilliseconds: 10824)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100, round: 6, afterSaveWaitMilliseconds: 10714)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 6, afterSaveWaitMilliseconds: 10795)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 125, iso: 100, round: 6, afterSaveWaitMilliseconds: 10056)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100, round: 7, afterSaveWaitMilliseconds: 10944)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 7, afterSaveWaitMilliseconds: 10190)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 125, iso: 100, round: 7, afterSaveWaitMilliseconds: 10497)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 60, iso: 100, round: 7, afterSaveWaitMilliseconds: 10444)),
            FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 8, afterSaveWaitMilliseconds: 10128)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 8, afterSaveWaitMilliseconds: 10191)),
            FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 125, iso: 100, round: 8, afterSaveWaitMilliseconds: 10260)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 125, iso: 100, round: 8, afterSaveWaitMilliseconds: 10651)),
            FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 60, iso: 100, round: 8, afterSaveWaitMilliseconds: 10322)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 60, iso: 100, round: 8, afterSaveWaitMilliseconds: 10504)),
            FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100, round: 8, afterSaveWaitMilliseconds: 10927)),
            FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 15, iso: 100, round: 8, afterSaveWaitMilliseconds: 10148))
    ]
    // One bounded comparison: same exposure and ordinary scheduler, only the
    // flash-to-photo wait varies. Controls are shared across the three levels.
    static let leadComparison: [FlashTimingTestStep] = [
        FlashTimingTestStep(flashOffReference: true, warmupReference: true, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 0, afterSaveWaitMilliseconds: 10862, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 1, afterSaveWaitMilliseconds: 10117, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 1, afterSaveWaitMilliseconds: 10558, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 1, afterSaveWaitMilliseconds: 10248, commandLeadMilliseconds: 62)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 1, afterSaveWaitMilliseconds: 10845, commandLeadMilliseconds: 75)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 2, afterSaveWaitMilliseconds: 10942, commandLeadMilliseconds: 62)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 2, afterSaveWaitMilliseconds: 10794, commandLeadMilliseconds: 75)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 2, afterSaveWaitMilliseconds: 10581, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 3, afterSaveWaitMilliseconds: 10159, commandLeadMilliseconds: 75)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 3, afterSaveWaitMilliseconds: 10184, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 3, afterSaveWaitMilliseconds: 10031, commandLeadMilliseconds: 62)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 4, afterSaveWaitMilliseconds: 10244, commandLeadMilliseconds: 75)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 4, afterSaveWaitMilliseconds: 10984, commandLeadMilliseconds: 62)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 4, afterSaveWaitMilliseconds: 10211, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 5, afterSaveWaitMilliseconds: 10246, commandLeadMilliseconds: 62)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 5, afterSaveWaitMilliseconds: 10761, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 5, afterSaveWaitMilliseconds: 10819, commandLeadMilliseconds: 75)),
        FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 5, afterSaveWaitMilliseconds: 10247, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 6, afterSaveWaitMilliseconds: 10824, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 6, afterSaveWaitMilliseconds: 10934, commandLeadMilliseconds: 75)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 6, afterSaveWaitMilliseconds: 10422, commandLeadMilliseconds: 62)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 7, afterSaveWaitMilliseconds: 10378, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 7, afterSaveWaitMilliseconds: 10623, commandLeadMilliseconds: 62)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 7, afterSaveWaitMilliseconds: 10941, commandLeadMilliseconds: 75)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 8, afterSaveWaitMilliseconds: 10631, commandLeadMilliseconds: 62)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 8, afterSaveWaitMilliseconds: 10577, commandLeadMilliseconds: 75)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 8, afterSaveWaitMilliseconds: 10353, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 9, afterSaveWaitMilliseconds: 10433, commandLeadMilliseconds: 75)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 9, afterSaveWaitMilliseconds: 10482, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 9, afterSaveWaitMilliseconds: 10840, commandLeadMilliseconds: 62)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 10, afterSaveWaitMilliseconds: 10576, commandLeadMilliseconds: 75)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 10, afterSaveWaitMilliseconds: 10653, commandLeadMilliseconds: 62)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 10, afterSaveWaitMilliseconds: 10536, commandLeadMilliseconds: 50)),
        FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 10, afterSaveWaitMilliseconds: 10707, commandLeadMilliseconds: 50))
    ]
    static let adaptiveComparison: [FlashTimingTestStep] = [
        FlashTimingTestStep(flashOffReference: true, warmupReference: true, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 0, afterSaveWaitMilliseconds: 10264, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 1, afterSaveWaitMilliseconds: 10419, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 1, afterSaveWaitMilliseconds: 10281, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 1, afterSaveWaitMilliseconds: 10941, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 2, afterSaveWaitMilliseconds: 10419, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 2, afterSaveWaitMilliseconds: 10639, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 3, afterSaveWaitMilliseconds: 10016, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 3, afterSaveWaitMilliseconds: 10365, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 4, afterSaveWaitMilliseconds: 10195, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 4, afterSaveWaitMilliseconds: 10935, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 4, afterSaveWaitMilliseconds: 10560, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 5, afterSaveWaitMilliseconds: 10695, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 5, afterSaveWaitMilliseconds: 10954, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 6, afterSaveWaitMilliseconds: 10740, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 6, afterSaveWaitMilliseconds: 10825, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 7, afterSaveWaitMilliseconds: 10498, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 7, afterSaveWaitMilliseconds: 10017, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 8, afterSaveWaitMilliseconds: 10100, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 8, afterSaveWaitMilliseconds: 10229, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 8, afterSaveWaitMilliseconds: 10439, commandLeadMilliseconds: 62, opticalTrigger: false))
    ]
    static let adaptiveConfirmation: [FlashTimingTestStep] = [
        FlashTimingTestStep(flashOffReference: true, warmupReference: true, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 0, afterSaveWaitMilliseconds: 10418, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 1, afterSaveWaitMilliseconds: 10269, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 1, afterSaveWaitMilliseconds: 10932, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 2, afterSaveWaitMilliseconds: 10864, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 3, afterSaveWaitMilliseconds: 10127, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 4, afterSaveWaitMilliseconds: 10208, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 5, afterSaveWaitMilliseconds: 10764, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 6, afterSaveWaitMilliseconds: 10252, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 6, afterSaveWaitMilliseconds: 10824, commandLeadMilliseconds: 62, opticalTrigger: false)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 7, afterSaveWaitMilliseconds: 10701, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 8, afterSaveWaitMilliseconds: 10490, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 9, afterSaveWaitMilliseconds: 10791, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 10, afterSaveWaitMilliseconds: 10516, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 11, afterSaveWaitMilliseconds: 10397, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: false, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 12, afterSaveWaitMilliseconds: 10585, commandLeadMilliseconds: nil, opticalTrigger: true)),
        FlashTimingTestStep(flashOffReference: true, warmupReference: false, exposureCondition: FlashExposureTestCondition(shutterDenominator: 30, iso: 100, round: 12, afterSaveWaitMilliseconds: 10648, commandLeadMilliseconds: 62, opticalTrigger: false))
    ]
    static let maximumShots = 101
    static let intervalSeconds = 10
    // Repeated exploratory sampling agreed after reviewing the manual 1/125 s
    // timestamps. Fixed shuffled orders are reproducible and separate delay
    // from elapsed time. Analyze actual command-minus-photo PTS, not just targets.
    // The first OFF is a labeled warmup; six other OFF references span the run.
    static var focusedDelayComparison: [FlashTimingTestStep] {
        let orders = [
            [440, 370, 510, 400, 480, 360, 460, 520, 420, 390, 500, 450, 380, 490, 410, 470, 430],
            [490, 410, 360, 470, 520, 430, 380, 500, 450, 400, 460, 370, 510, 420, 480, 440, 390]
        ]
        var steps = [FlashTimingTestStep(flashOffReference: true, warmupReference: true)]
        for order in orders {
            for (index, delay) in order.enumerated() {
                steps.append(FlashTimingTestStep(flashOffsetMilliseconds: delay))
                if [4, 10, 16].contains(index) {
                    steps.append(FlashTimingTestStep(flashOffReference: true))
                }
            }
        }
        return steps
    }
    // Near-request exploration after the fully prepared automatic captures
    // produced PTS near the request rather than the earlier manual-shot delay.
    static var nearRequestComparison: [FlashTimingTestStep] {
        let offsets = [-300, -70, -280, -290, -110, -250, -320, -270, -10, -50, -100, -60, -210, -80, -230, -120, -160, -190, -30, -130, 10, 20, -20, -330, -170, -310, -180, -220, -140, -260, -200, -240, -40, -150, 0, -90]
        var steps = [FlashTimingTestStep(flashOffReference: true, warmupReference: true)]
        for (index, offset) in offsets.enumerated() {
            steps.append(FlashTimingTestStep(flashOffsetMilliseconds: offset))
            if (index + 1).isMultiple(of: 6) {
                steps.append(FlashTimingTestStep(flashOffReference: true))
            }
        }
        return steps
    }
    static var hitConfirmation: [FlashTimingTestStep] {
        let offsets = [-50, -55, -50, -45, -50, -50, -55, -50, -50, -45, -50, -50, -50, -50]
        var steps = [FlashTimingTestStep(flashOffReference: true, warmupReference: true)]
        for (index, offset) in offsets.enumerated() {
            steps.append(FlashTimingTestStep(flashOffsetMilliseconds: offset))
            if [2, 5, 8, 11, 13].contains(index) { steps.append(FlashTimingTestStep(flashOffReference: true)) }
        }
        return steps
    }
    // Five OFF / ON / ON / OFF blocks give ten of each condition and
    // counterbalance early/late placement within each pair.
    static var onOffComparison: [FlashTimingTestStep] {
        (0..<5).flatMap { _ in
            [FlashTimingTestStep(flashOffReference: true),
             FlashTimingTestStep(flashOffsetMilliseconds: 50),
             FlashTimingTestStep(flashOffsetMilliseconds: 50),
             FlashTimingTestStep(flashOffReference: true)]
        }
    }
    @MainActor static func run(
        steps: [FlashTimingTestStep] = Array(repeating: FlashTimingTestStep(), count: 3),
        intervalSeconds: Int = intervalSeconds,
        prepare: () async throws -> Void,
        validate: () throws -> Void,
        capture: (FlashTimingTestShot) async throws -> Void,
        interval: () async throws -> Void,
        progress: (Int) -> Void
    ) async throws {
        guard !steps.isEmpty, steps.count <= FlashTimingTestPlan.maximumShots, [5, 10, 20].contains(intervalSeconds),
              steps.allSatisfy({ step in
                  if let condition = step.exposureCondition {
                      guard condition.isValid, step.flashOffsetMilliseconds == nil,
                            step.captureDelayMilliseconds == nil,
                            (condition.round == 0) == step.warmupReference else { return false }
                  }
                  guard !step.warmupReference || step.flashOffReference else { return false }
                  if let offset = step.flashOffsetMilliseconds {
                      return !step.flashOffReference && step.captureDelayMilliseconds == nil && (-600...600).contains(offset)
                  }
                  guard let delay = step.captureDelayMilliseconds else { return true }
                  return !step.flashOffReference && (0...600).contains(delay)
              }) else {
            throw FlashTimingTestError.stopped("テスト条件を確認してください")
        }
        try Task.checkCancellation()
        try validate()
        try await prepare()
        let batch = UUID()
        for (offset, step) in steps.enumerated() {
            let index = offset + 1
            try Task.checkCancellation()
            try validate()
            try await capture(FlashTimingTestShot(batch: batch, index: index, total: steps.count,
                                                  intervalSeconds: intervalSeconds,
                                                  captureDelayMilliseconds: step.captureDelayMilliseconds,
                                                  flashOffReference: step.flashOffReference ? true : nil,
                                                  flashOffsetMilliseconds: step.flashOffsetMilliseconds,
                                                  warmupReference: step.warmupReference ? true : nil,
                                                  exposureCondition: step.exposureCondition))
            try Task.checkCancellation()
            progress(index)
            if index < steps.count { try await interval() }
        }
    }

    @MainActor static func wait(seconds: Double, timeoutMessage: String,
                                until condition: () throws -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while true {
            try Task.checkCancellation()
            if try condition() { return }
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw FlashTimingTestError.stopped(timeoutMessage)
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}
