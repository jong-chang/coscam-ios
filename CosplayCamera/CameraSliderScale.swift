import Foundation

struct CameraSliderScale {
    let bounds: ClosedRange<Double>
    let logarithmic: Bool
    func position(of value: Double) -> Double {
        guard value.isFinite, bounds.upperBound > bounds.lowerBound else { return 0 }
        let value = min(max(value, bounds.lowerBound), bounds.upperBound)
        if logarithmic && bounds.lowerBound > 0 {
            return log(value / bounds.lowerBound) / log(bounds.upperBound / bounds.lowerBound)
        }
        return (value - bounds.lowerBound) / (bounds.upperBound - bounds.lowerBound)
    }
    func value(at position: Double) -> Double {
        let position = position.isFinite ? min(max(position, 0), 1) : 0
        if logarithmic && bounds.lowerBound > 0 {
            return bounds.lowerBound * pow(bounds.upperBound / bounds.lowerBound, position)
        }
        return bounds.lowerBound + (bounds.upperBound - bounds.lowerBound) * position
    }
}
