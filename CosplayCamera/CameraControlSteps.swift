import Foundation

// Nominal presentation candidates, not camera capabilities or an apply receipt.
// Callers supply actual ISO/exposure bounds and separately validate WB gains.
// Current settings are never inserted, clamped or changed by building a catalog.
enum CameraControlSteps {
    // Explicit nominal seconds near and above one second preserve conventional
    // 0.8/0.6/0.3s labels; reciprocating invented 1.3/1.6 denominators would not.
    static let nominalShutterDurations: [Double] = [
        15, 13, 10, 8, 6, 5, 4, 3.2, 2.5, 2, 1.6, 1.3, 1,
        0.8, 0.6, 0.5, 0.4, 0.3,
        1.0/4, 1.0/5, 1.0/6, 1.0/8, 1.0/10, 1.0/13, 1.0/15,
        1.0/20, 1.0/25, 1.0/30, 1.0/40, 1.0/50, 1.0/60, 1.0/80,
        1.0/100, 1.0/125, 1.0/160, 1.0/200, 1.0/250, 1.0/320, 1.0/400,
        1.0/500, 1.0/640, 1.0/800, 1.0/1000, 1.0/1250, 1.0/1600,
        1.0/2000, 1.0/2500, 1.0/3200, 1.0/4000, 1.0/5000, 1.0/6400, 1.0/8000
    ].sorted()

    private static let initialISO: [Double] = [
        25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640,
        800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000,
        10000, 12800, 16000, 20000, 25600, 32000, 40000, 51200, 64000,
        80000, 102400
    ]

    static func iso(_ bounds: ClosedRange<Double>?) -> [Double] {
        guard let bounds else { return [] }
        return iso(minimum: bounds.lowerBound, maximum: bounds.upperBound)
    }

    static func iso(minimum: Double, maximum: Double) -> [Double] {
        guard validBounds(minimum, maximum) else { return [] }
        var candidates = initialISO
        // Continue the nominal third-stop family at high ISO without overflow
        // or an unbounded loop. Finite Double's exponent limits this to <1024
        // batches; actual iPhone ranges need only the initial small catalog.
        var upper: [Double] = [128000, 160000, 204800]
        for _ in 0..<1024 {
            guard upper[0].isFinite, upper[0] <= maximum else { break }
            candidates.append(contentsOf: upper.filter { $0.isFinite && $0 <= maximum })
            upper = upper.map { $0 * 2 }
        }
        return clipped(candidates, minimum: minimum, maximum: maximum, endpoints: true)
    }

    // Canonical values are exposure DURATION in ascending seconds, so next is
    // longer/slower and previous is shorter/faster. Existing camera.shutter is
    // a reciprocal denominator: callers convert 1/current and 1/result.
    static func shutterDurations(_ bounds: ClosedRange<Double>?) -> [Double] {
        guard let bounds else { return [] }
        return shutterDurations(minimum: bounds.lowerBound, maximum: bounds.upperBound)
    }

    static func shutterDurations(minimum: Double, maximum: Double) -> [Double] {
        guard validBounds(minimum, maximum) else { return [] }
        return clipped(nominalShutterDurations, minimum: minimum, maximum: maximum, endpoints: true)
    }

    // A bounded nominal Kelvin search grid only. This does not claim physical
    // temperature endpoints or usable gains. The camera owner must filter each
    // candidate by its original, unclamped gains and revalidate before apply.
    static func whiteBalanceCandidates(minimum: Double, maximum: Double) -> [Double] {
        guard validBounds(minimum, maximum) else { return [] }
        let first = (minimum / 100).rounded(.up), last = (maximum / 100).rounded(.down)
        var candidates: [Double] = []
        if first <= last {
            guard last - first < 10000, let lower = Int(exactly: first), let upper = Int(exactly: last) else { return [] }
            candidates = (lower...upper).map { Double($0) * 100 }
        }
        candidates.append(contentsOf: [3200, 5600])
        return clipped(candidates, minimum: minimum, maximum: maximum, endpoints: false)
    }

    // These are strict numerical neighbors even for legacy/off-grid values.
    // nil means no neighbor: the caller disables that direction. Returning the
    // current endpoint would conceal an action that cannot advance.
    static func next(in values: [Double], after current: Double) -> Double? {
        guard validValue(current) else { return nil }
        return normalized(values).first { $0 > current }
    }

    static func previous(in values: [Double], before current: Double) -> Double? {
        guard validValue(current) else { return nil }
        return normalized(values).last { $0 < current }
    }

    // Explicit slider/selection helper, never an automatic migration of an
    // existing setting. Ties choose the smaller semantic value deterministically.
    static func nearest(in values: [Double], to proposed: Double) -> Double? {
        guard let index = nearestIndex(in: values, to: proposed) else { return nil }
        return normalized(values)[index]
    }

    static func nearestIndex(in values: [Double], to proposed: Double) -> Int? {
        guard validValue(proposed) else { return nil }
        let catalog = normalized(values)
        guard !catalog.isEmpty else { return nil }
        if proposed <= catalog[0] { return 0 }
        if proposed >= catalog[catalog.count - 1] { return catalog.count - 1 }
        // Compare the two positive finite distances to avoid adding
        // candidates (which could overflow for valid large physical endpoints).
        let upper = catalog.firstIndex { $0 >= proposed }!
        if catalog[upper] == proposed { return upper }
        return proposed - catalog[upper - 1] <= catalog[upper] - proposed ? upper - 1 : upper
    }

    static func value(at index: Int, in values: [Double]) -> Double? {
        let catalog = normalized(values)
        guard catalog.indices.contains(index) else { return nil }
        return catalog[index]
    }

    static func normalized(_ values: [Double]) -> [Double] {
        Array(Set(values.filter(validValue))).sorted()
    }

    private static func validValue(_ value: Double) -> Bool { value.isFinite && value > 0 }

    private static func validBounds(_ minimum: Double, _ maximum: Double) -> Bool {
        validValue(minimum) && validValue(maximum) && minimum <= maximum
    }

    private static func clipped(_ candidates: [Double], minimum: Double, maximum: Double, endpoints: Bool) -> [Double] {
        var result = candidates.filter { validValue($0) && $0 >= minimum && $0 <= maximum }
        if endpoints { result.append(contentsOf: [minimum, maximum]) }
        return normalized(result)
    }
}
