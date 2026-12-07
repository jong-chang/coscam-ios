import Foundation

// Partial-illumination warning, frozen before validation
// (work/flash-selected-exposure/SPLIT-WARNING-FROZEN.md). A pulse that lands
// while the rolling readout crosses a frame boundary puts part of its light
// into the neighbouring preview frame. Along the readout axis (buffer rows),
// bins anchored at one end then hold most of their increment in frame N-1 or
// N+1 instead of the photo frame N. Advisory only: it reads the preview, not
// the saved original, and never retakes or re-fires.
struct FlashSplitResult: Equatable {
    let framePTS: Double
    let leadingRun: Int
    let trailingRun: Int
    let minimumShare: Double?
    let evaluatedBins: Int
    let baselineFrames: Int
    var warn: Bool { max(leadingRun, trailingRun) >= FlashSplitCheck.minimumRun }
}

enum FlashSplitCheck {
    static let bins = 128
    static let minimumIncrement = 0.02
    static let photoShare = 0.5
    static let minimumRun = 2
    static let baselineCount = 12
    static let minimumBaseline = 6

    // Profiles are 128-bin means along the buffer rows (the sensor readout axis).
    static func evaluate(framePTS: Double, baseline: [[Double]], previous: [Double],
                         photo: [Double], next: [Double]) -> FlashSplitResult? {
        guard baseline.count >= minimumBaseline,
              ([previous, photo, next] + baseline).allSatisfy({ $0.count == bins && $0.allSatisfy(\.isFinite) }) else { return nil }
        let base = (0..<bins).map { j in baseline.map { $0[j] }.reduce(0, +) / Double(baseline.count) }
        let shares: [Double?] = (0..<bins).map { j in
            let d0 = photo[j] - base[j]
            let total = d0 + max(0, previous[j] - base[j]) + max(0, next[j] - base[j])
            return total <= minimumIncrement ? nil : d0 / total
        }
        // Count bins that moved to a neighbour, from one end until the first
        // bin that stayed in the photo frame. Unevaluated bins are skipped.
        func run(_ values: [Double?]) -> Int {
            var count = 0
            for value in values {
                guard let value else { continue }
                if value < photoShare { count += 1 } else { break }
            }
            return count
        }
        let valid = shares.compactMap { $0 }
        return FlashSplitResult(framePTS: framePTS, leadingRun: run(shares), trailingRun: run(shares.reversed()),
                                minimumShare: valid.min(), evaluatedBins: valid.count, baselineFrames: baseline.count)
    }
}
