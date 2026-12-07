import Foundation

// An observed video cadence is a clock reference, not a sensor exposure start.
// Both desired and actual request times are retained; timer precision is never
// assumed when fitting the frame-selection rule from saved photo timestamps.
struct FlashFrameReference: Equatable {
    let pts: Double
    let arrival: Double
    let period: Double
}

struct FlashPhasePlan: Equatable {
    let reference: FlashFrameReference
    let targetPTS: Double
    let phase: Double
    let due: Double

    init?(reference: FlashFrameReference, phase: Double, now: Double) {
        guard reference.pts.isFinite, reference.arrival.isFinite, reference.period.isFinite,
              now.isFinite, phase.isFinite, (0..<1).contains(phase),
              (0.013...0.101).contains(reference.period), reference.arrival >= reference.pts,
              now >= reference.arrival, now - reference.arrival < 0.15 else { return nil }
        self.reference = reference
        self.phase = phase
        // Plan ahead without depending on a callback for the target frame.
        let periods = ceil((now + 0.008 - reference.pts) / reference.period)
        guard periods >= 1, periods <= 2 else { return nil }
        targetPTS = reference.pts + periods * reference.period
        due = targetPTS + phase * reference.period
    }
}

struct FlashFrameSelectionStep: Equatable {
    let shutter: Int
    let phase: Double
    let round: Int

    // Scan a complete period before assuming where the selection boundary is.
    // The second round reverses the transitions, without adaptive reshooting.
    static let coarse: [Self] = {
        let phases = [0, 4, 2, 6, 1, 5, 3, 7]
        let speeds = [30, 125, 15, 60]
        var first: [Self] = []
        for (index, phase) in phases.enumerated() {
            for offset in 0..<4 {
                first.append(Self(shutter: speeds[(offset + index) % 4], phase: Double(phase) / 8, round: 1))
            }
        }
        return first + first.reversed().map { Self(shutter: $0.shutter, phase: $0.phase, round: 2) }
    }()
}

// Repeated interior points test selection reliability, separately from a
// sub-millisecond boundary fit. Failures remain in the full denominator.
extension FlashFrameSelectionStep {
    // Independent confirmation; no boundary fitting or adaptive retries.
    // Each sampled phase occurs ten times, after one separate warmup.
    static let cadence28Interior: [Self] = {
        let phases: [Double] = [0.2,0.3,0.4,0.5,0.6,0.7]
        return [Self(shutter:125,phase:0.5,round:0)] + (0..<10).flatMap { round in
            let base = round % 2 == 0 ? phases : Array(phases.reversed())
            return (0..<base.count).map {
                Self(shutter:125,phase:base[($0+round)%base.count],round:round+1)
            }
        }
    }()
    // OFF-only selection calibration for the same ProRAW format at 28fps.
    // First two rounds calibrate; the remaining rounds are held out. Reverse
    // and rotate the fixed order without adapting it to observed photo PTS.
    static let cadence28: [Self] = {
        let phases: [Double] = [0,0.5,0.025,0.75,0.125,0.625,0.05,0.375,0.25,0.875,0.9,0.95,0.925,0.975]
        return [Self(shutter:125,phase:0.5,round:0)] + (0..<4).flatMap { round in
            let base = round % 2 == 0 ? phases : Array(phases.reversed())
            let shift = round >= 2 ? 5 : 0
            return (0..<base.count).map {
                Self(shutter:125,phase:base[($0+shift)%base.count],round:round+1)
            }
        }
    }()
    static let rawPreparation: [Self] = (0..<60).map {
        Self(shutter:60, phase:0.5, round:$0/15+1)
    }
    static let interior: [Self] = {
        let speeds = [60,30,125,15]
        var result: [Self] = []
        for round in 0..<10 {
            let order = round % 2 == 0 ? speeds : Array(speeds.reversed())
            for phase in (round % 2 == 0 ? [0.375,0.5] : [0.5,0.375]) {
                for speed in order { result.append(Self(shutter:speed,phase:phase,round:round+1)) }
            }
        }
        return result
    }()
}

final class FlashCapturePipelineHistory {
    private let lock = NSLock()
    private var pending = Set<Int64>()
    private var processed: Double?
    private var finished: Double?
    func requested(_ id: Int64) { lock.lock(); pending.insert(id); lock.unlock() }
    func processingFinished(at time: Double) { lock.lock(); processed=time; lock.unlock() }
    func captureFinished(_ id: Int64, at time: Double) { lock.lock(); pending.remove(id); finished=time; lock.unlock() }
    func snapshot() -> (pending: Int, processed: Double?, finished: Double?) {
        lock.lock(); defer { lock.unlock() }; return (pending.count,processed,finished)
    }
}

struct FlashEmissionPhaseStep: Equatable {
    let shutter: Int
    let phase: Double
    let round: Int
    let on: Bool
    var timestampLeadMilliseconds = 0
    var stage = "scan"
    var radioLeadMilliseconds = 15
    var radioBurst = false
    var radioEventClass: Int? = nil
    var radioCycleParity: Int? = nil
    var radioEventParity: Int? = nil
    // Selected-exposure diagnostic. Event parity is index % 2, independent
    // of the older 30fps ten-event cycle classification.
    static let cadence28: [Self] = {
        let phases = [0,12,6,18,3,15,9,21,1,13,7,19,4,16,10,22,2,14,8,20,5,17,11,23]
        var result: [Self] = []
        for (position, phase) in phases.enumerated() {
            if position == 0 || position == 12 {
                result.append(Self(shutter:125,phase:Double(phase)/24,round:1,on:false,
                    stage:"cadence28_control",radioLeadMilliseconds:20,radioEventParity:position % 2))
            }
            for parity in [position % 2,1-position % 2] {
                result.append(Self(shutter:125,phase:Double(phase)/24,round:1,on:true,
                    stage:"cadence28_calibration",radioLeadMilliseconds:20,radioEventParity:parity))
            }
        }
        result.append(Self(shutter:125,phase:0,round:1,on:false,
            stage:"cadence28_control",radioLeadMilliseconds:20,radioEventParity:1))
        return result
    }()
    // Receipt/optical correspondence only. Longer diagnostic exposure makes
    // a short pulse less likely to fall in an unobserved interval. This is not
    // the selected exposure of ordinary photography or a success criterion.
    static let responseOptics: [Self] = radioGrid.map {
        Self(shutter:30,phase:$0.phase,round:$0.round,on:$0.on,
             stage:"response_optics",radioLeadMilliseconds:20)
    }
    // Fixed event classes, paired cycle parities. The second pass reverses
    // each pair's order; no optical result changes this preselected schedule.
    static let radioClasses: [Self] = {
        var result: [Self] = []
        var seed: UInt64 = 2026093002
        var firstParity: [Int: Int] = [:]
        for round in 1...2 {
            var classes = Array(0..<10)
            for i in stride(from:9,through:1,by:-1) {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                classes.swapAt(i,Int((seed >> 32) % UInt64(i+1)))
            }
            for (position,eventClass) in classes.enumerated() {
                if position % 5 == 0 {
                    result.append(Self(shutter:125,phase:0,round:round,on:false,stage:"class_control",
                        radioEventClass:eventClass,radioCycleParity:0))
                }
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let parity = round == 1 ? Int((seed >> 32) % 2) : 1-firstParity[eventClass]!
                if round == 1 { firstParity[eventClass] = parity }
                for p in [parity,1-parity] {
                    result.append(Self(shutter:125,phase:0,round:round,on:true,stage:"class_scan",
                        radioEventClass:eventClass,radioCycleParity:p))
                }
            }
        }
        return result
    }()
    // Balanced factorial diagnostic, shuffled before any outcome is observed.
    // Exposure is applied once; each trial compares a burst with an equally
    // long silent window. OFF controls remain separate from the 40 cells.
    static let radioFactors: [Self] = {
        var result: [Self] = []
        var seed: UInt64 = 2026093001
        for round in 1...4 {
            result.append(Self(shutter:125,phase:0.82,round:round,on:false,stage:"factor_control"))
            var cells = [15,18,21,24,27].flatMap { lead in [false,true].map { burst in
                Self(shutter:125,phase:0.82,round:round,on:true,
                     stage:burst ? "factor_burst" : "factor_silent",radioLeadMilliseconds:lead,radioBurst:burst)
            } }
            for index in stride(from:cells.count-1,through:1,by:-1) {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                cells.swapAt(index,Int((seed >> 32) % UInt64(index+1)))
            }
            result += cells
        }
        return result
    }()
    // Independent reconnect validation. The scan is descriptive only; its
    // results never change the preselected candidate in this run.
    static let radioConfirmation: [Self] = {
        var result = [Self(shutter:125,phase:0,round:1,on:false,stage:"reconnect_scan")]
        result += [0,5,2,7,4,9,1,6,3,8].map {
            Self(shutter:125,phase:Double($0)/10,round:1,on:true,stage:"reconnect_scan")
        }
        for (block,count) in [7,7,6].enumerated() {
            result.append(Self(shutter:125,phase:0.895,round:block+2,on:false,stage:"candidate_confirmation"))
            result += (0..<count).map { _ in
                Self(shutter:125,phase:0.895,round:block+2,on:true,stage:"candidate_confirmation")
            }
        }
        return result
    }()
    static let radioGrid: [Self] = {
        let phases = [0,5,2,7,4,9,1,6,3,8]
        var result: [Self] = []
        for round in 1...3 {
            let order = round == 2 ? Array(phases.reversed()) : round == 3 ? Array(phases.dropFirst(4))+Array(phases.prefix(4)) : phases
            for (index,phase) in order.enumerated() {
                if index == 0 { result.append(Self(shutter:125,phase:Double(phase)/10,round:round,on:false)) }
                result.append(Self(shutter:125,phase:Double(phase)/10,round:round,on:true))
            }
        }
        return result
    }()
    static let timestampProbe: [Self] = (0..<4).flatMap { round in
        let offsets = [[150,0,300],[300,150,0],[0,300,150],[150,300,0]][round]
        return [Self(shutter:15,phase:0.25,round:round+1,on:false)] + offsets.map {
            Self(shutter:15,phase:0.25,round:round+1,on:true,timestampLeadMilliseconds:$0)
        }
    }
    static let coarse: [Self] = {
        var result: [Self] = []
        for (index, step) in FlashFrameSelectionStep.coarse.enumerated() {
            if index % 8 == 0 {
                let controlShutter = [15,30,60,125][(index/8)%4]
                result.append(Self(shutter:controlShutter, phase:step.phase, round:step.round, on:false))
            }
            result.append(Self(shutter:step.shutter, phase:step.phase, round:step.round, on:true))
        }
        return result
    }()
}

// Host callback lattice only. This is not a measured radio airtime, and the
// modulo residual does not identify which connection event carries a command.
struct FlashRadioClockFit: Codable {
    let period: Double
    let phaseHost: Double
    let concentration: Double
    let holdoutP95: Double
    let holdoutMaximum: Double
    let blockMedianRange: Double
    let consecutiveTail: Bool
    var qualified: Bool { holdoutP95 <= 0.002 && blockMedianRange <= 0.002 && !consecutiveTail }

    static func wrapped(_ value:Double,period:Double) -> Double {
        value - (value / period).rounded(.down) * period
    }
    func residual(_ host:Double) -> Double {
        Self.wrapped(host-phaseHost+period/2,period:period)-period/2
    }
    static func percentile(_ values:[Double],_ p:Double) -> Double {
        let v = values.sorted(), x = Double(values.count-1)*p
        let i = Int(x)
        return v[i] + (v[min(i+1,v.count-1)]-v[i])*(x-Double(i))
    }
    static func estimate(_ hosts:[Double]) -> Self? {
        guard hosts.count == 160, hosts.allSatisfy(\.isFinite),
              zip(hosts,hosts.dropFirst()).allSatisfy({ $1 > $0 }) else { return nil }
        let origin = hosts[0], training = hosts.prefix(80)
        var candidates: [(period:Double,phase:Double,r:Double)] = []
        for k in 0..<35 {
            let period = (7.5+1.25*Double(k))/1000
            let angles = training.map { 2*Double.pi*($0-origin)/period }
            let real = angles.reduce(0) { $0 + cos($1) } / 80
            let imaginary = angles.reduce(0) { $0 + sin($1) } / 80
            candidates.append((period,origin+wrapped(atan2(imaginary,real)/(2*Double.pi),period:1)*period,
                               hypot(real,imaginary)))
        }
        guard let best = candidates.max(by: { $0.r < $1.r }) else { return nil }
        let errors = hosts.suffix(80).map { wrapped($0-best.phase+best.period/2,period:best.period)-best.period/2 }
        let medians = stride(from:0,to:80,by:20).map { percentile(Array(errors[$0..<($0+20)]),0.5) }
        let tail = (0..<78).contains { i in
            errors[i..<(i+3)].allSatisfy { $0 > 0.002 } || errors[i..<(i+3)].allSatisfy { $0 < -0.002 }
        }
        return Self(period:best.period,phaseHost:best.phase,concentration:best.r,
                    holdoutP95:percentile(errors.map(abs),0.95),holdoutMaximum:errors.map(abs).max()!,
                    blockMedianRange:medians.max()!-medians.min()!,consecutiveTail:tail)
    }
}

struct FlashRadioEventConstraint: Equatable {
    let eventClass: Int
    let cycleParity: Int
    init?(eventClass: Int, cycleParity: Int) {
        guard (0..<10).contains(eventClass), (0...1).contains(cycleParity) else { return nil }
        self.eventClass = eventClass; self.cycleParity = cycleParity
    }
    func matches(_ index: Int) -> Bool {
        index >= 0 && index % 10 == eventClass && (index / 10) % 2 == cycleParity
    }
}

struct FlashRadioEmissionPlan {
    let reference: FlashFrameReference
    let eventHost: Double
    let targetPTS: Double
    let due: Double
    let actualVideoPhase: Double
    let phaseError: Double
    let lead: Double
    let eventIndex: Int
    // Diagnostic validation only: do not move a reserved event when new
    // frames arrive. Reject a changed clock and retain the planned attempt.
    func cadence28Residual(latest: FlashFrameReference, now: Double) -> Double? {
        guard now.isFinite, latest.pts.isFinite, latest.arrival.isFinite,
              latest.arrival >= latest.pts, now >= latest.arrival, now-latest.arrival < 0.075,
              abs(latest.period-1.0/28) < 0.0001 else { return nil }
        let residual = FlashRadioClockFit.wrapped(latest.pts-reference.pts+reference.period/2,
                                                  period:reference.period)-reference.period/2
        return abs(residual) <= 0.0005 ? residual : nil
    }
    init?(reference:FlashFrameReference,clock:FlashRadioClockFit,desiredPhase:Double,now:Double,lead:Double = 0.015,
          diagnosticConstraint: FlashRadioEventConstraint? = nil, diagnostic28EventParity: Int? = nil) {
        guard clock.qualified, (0..<1).contains(desiredPhase), now.isFinite,
              clock.phaseHost.isFinite, clock.period.isFinite, (0.0075...0.05).contains(clock.period),
              lead.isFinite, (0.015...0.027).contains(lead), lead < clock.period,
              (0.013...0.101).contains(reference.period), reference.pts.isFinite,
              reference.arrival >= reference.pts, now >= reference.arrival,
              now-reference.arrival < 0.15 else { return nil }
        if diagnosticConstraint != nil {
            guard abs(clock.period-0.030) < 0.000001,
                  abs(reference.period-1.0/30) < 0.0001 else { return nil }
        }
        if let diagnostic28EventParity {
            guard diagnosticConstraint == nil, (0...1).contains(diagnostic28EventParity),
                  abs(clock.period-0.030) < 0.000001,
                  abs(reference.period-1.0/28) < 0.0001 else { return nil }
        }
        self.lead = lead
        let first = ceil((now+lead+0.008-clock.phaseHost)/clock.period)
        guard first >= 0, first < Double(Int.max-60) else { return nil }
        let horizon = diagnostic28EventParity != nil ? 1.6 : diagnosticConstraint == nil ? 0.35 : 0.65
        let count = diagnostic28EventParity != nil ? 54 : diagnosticConstraint == nil ? 12 : 22
        var choices: [(event:Double,phase:Double,error:Double,index:Int)] = []
        for k in 0..<count {
            let index = Int(first)+k
            let event = clock.phaseHost+(first+Double(k))*clock.period
            guard event-now <= horizon else { break }
            if let diagnosticConstraint, !diagnosticConstraint.matches(index) { continue }
            if let diagnostic28EventParity, index % 2 != diagnostic28EventParity { continue }
            let phase = FlashRadioClockFit.wrapped(event-reference.pts,period:reference.period)/reference.period
            let error = FlashRadioClockFit.wrapped(phase-desiredPhase+0.5,period:1)-0.5
            choices.append((event,phase,error,index))
            if diagnosticConstraint != nil { break }
        }
        guard let best = choices.min(by: { abs($0.error)<abs($1.error) }) else { return nil }
        guard diagnostic28EventParity == nil || abs(best.error) <= 1.0/32 else { return nil }
        self.reference = reference; eventHost = best.event
        eventIndex = best.index
        targetPTS = best.event-best.phase*reference.period
        due = best.event-lead; actualVideoPhase = best.phase; phaseError = best.error
    }
}

// User-adjustable emission phase. Reference PTS is already in the host clock.
// Zero is an uncalibrated repeatable phase, NOT a measured exposure-window centre.
// This is opt-in; disabling it retains the ordinary immediate-emission path.
struct FlashUserTimingPlan: Equatable {
    static let range: ClosedRange<Double> = -30...30
    static func allowedRange(period: Double) -> ClosedRange<Double> {
        // Keep both endpoints within a single phase cycle, with a 1 ms margin.
        let limit = period.isFinite && (0.013...0.101).contains(period)
            ? min(30, max(1, floor(period * 500 - 1))) : 15
        return -limit...limit
    }
    let reference: FlashFrameReference
    let correctionMilliseconds: Double
    let nominal: Double
    let due: Double
    init?(reference: FlashFrameReference, correctionMilliseconds: Double, now: Double) {
        guard Self.range.contains(correctionMilliseconds), correctionMilliseconds.isFinite,
              Self.allowedRange(period: reference.period).contains(correctionMilliseconds),
              [reference.pts, reference.arrival, reference.period, now].allSatisfy(\.isFinite),
              (0.013...0.101).contains(reference.period), reference.arrival >= reference.pts,
              now >= reference.arrival, now - reference.arrival < 0.15,
              reference.arrival - reference.pts < 0.25 else { return nil }
        self.reference = reference; self.correctionMilliseconds = correctionMilliseconds
        // Same target cycle for both signs; even -30 ms stays at least 8 ms ahead.
        nominal = reference.pts + ceil((now + 0.038 - reference.pts) / reference.period) * reference.period
        due = nominal + correctionMilliseconds / 1000
    }
    func canSend(latest: FlashFrameReference, now: Double) -> Bool {
        guard [latest.pts, latest.arrival, latest.period, now].allSatisfy(\.isFinite),
              now >= due, now - due <= 0.003,
              latest.pts >= reference.pts, latest.arrival >= latest.pts,
              now >= latest.arrival, now - latest.arrival < 0.15,
              abs(latest.period - reference.period) <= 0.0007 else { return false }
        let cycles = (latest.pts - reference.pts) / reference.period
        return abs(cycles - cycles.rounded()) * reference.period <= 0.0015
    }
}

struct FlashUserTimingRecord: Codable, Equatable {
    let correctionMilliseconds: Double
    let referencePTS: Double
    let framePeriod: Double
    let nominalCommandHost: Double
    let plannedCommandHost: Double
    let actualCommandHost: Double
    var sendTimingMatched: Bool? = nil
}
