import Foundation

enum CameraLens: String, CaseIterable, Codable, Identifiable {
    case ultraWide, main, telephoto
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ultraWide: return "超広角"
        case .main: return "メイン"
        case .telephoto: return "望遠"
        }
    }
}

/// Controls come from the selected physical camera, not an iPhone model list.
struct CameraControls: Equatable, Codable {
    var fixedAperture: Double = 2.2
    var apertureRange: ClosedRange<Double>?
    var aperturePriority = false
    var manualExposure = false
    var zoomRange: ClosedRange<Double> = 1...1
    var zoomDisplayMultiplier: Double = 1

    init(fixedAperture: Double = 2.2, minimumAperture: Double? = nil,
         maximumAperture: Double? = nil, aperturePriority: Bool = false,
         manualExposure: Bool = false, minimumZoom: Double = 1, maximumZoom: Double = 1,
         zoomDisplayMultiplier: Double = 1) {
        self.fixedAperture = fixedAperture.isFinite && fixedAperture > 0 ? fixedAperture : 2.2
        if let low = minimumAperture, let high = maximumAperture,
           low.isFinite, high.isFinite, low > 0, high > low {
            apertureRange = low...high
        }
        self.aperturePriority = apertureRange != nil && aperturePriority
        self.manualExposure = manualExposure
        if minimumZoom.isFinite, maximumZoom.isFinite, minimumZoom >= 1, maximumZoom >= minimumZoom {
            zoomRange = minimumZoom...maximumZoom
        }
        self.zoomDisplayMultiplier = zoomDisplayMultiplier.isFinite && zoomDisplayMultiplier > 0 ? zoomDisplayMultiplier : 1
    }
    var exposureModes: [Int] { [0] + (aperturePriority ? [1] : []) + (manualExposure ? [2] : []) }
    func mode(_ requested: Int) -> Int { exposureModes.contains(requested) ? requested : 0 }
    func aperture(_ requested: Double) -> Double {
        guard let range = apertureRange else { return fixedAperture }
        return min(max(requested.isFinite ? requested : range.lowerBound, range.lowerBound), range.upperBound)
    }
    func zoom(_ requested: Double, bayerRAW: Bool = false) -> Double {
        if bayerRAW { return 1 }
        return min(max(requested.isFinite ? requested : 1, zoomRange.lowerBound), zoomRange.upperBound)
    }
    func zoomPresets(bayerRAW: Bool = false) -> [Double] {
        // These are framing shortcuts, not claims about the stock Camera's
        // additional-lens processing or the physical camera's focal length.
        if bayerRAW { return [] }
        return [1.0, 28.0 / 24, 35.0 / 24, 2.0].filter { zoomRange.contains($0) }
    }
    // UI uses the main camera as 1x. Capture and synchronization keep using the
    // selected physical camera's native zoom factor (e.g. tele 4x * crop 2x = 8x).
    func displayZoom(_ deviceZoom: Double) -> Double { deviceZoom * zoomDisplayMultiplier }

    // Equal travel changes magnification by an equal ratio, so a large hardware
    // maximum doesn't squeeze the useful low-zoom range into a few pixels.
    func zoomSliderPosition(_ deviceZoom: Double) -> Double {
        let span = log(zoomRange.upperBound / zoomRange.lowerBound)
        guard span > 0 else { return 0 }
        return log(zoom(deviceZoom) / zoomRange.lowerBound) / span
    }
    func zoomAtSliderPosition(_ position: Double) -> Double {
        let p = min(max(position.isFinite ? position : 0, 0), 1)
        if p == 0 { return zoomRange.lowerBound }
        if p == 1 { return zoomRange.upperBound }
        return zoom(zoomRange.lowerBound * pow(zoomRange.upperBound / zoomRange.lowerBound, p))
    }

    static func displayZoomMultipliers(constituents: [CameraLens?], switchOverFactors: [Double]) -> [CameraLens: Double] {
        let factors = [1.0] + switchOverFactors
        guard constituents.count == factors.count, let main = constituents.firstIndex(of: .main),
              factors.allSatisfy({ $0.isFinite && $0 > 0 }),
              zip(factors, factors.dropFirst()).allSatisfy({ $0 < $1 }) else { return [:] }
        var result: [CameraLens: Double] = [:]
        for (index, lens) in constituents.enumerated() {
            guard let lens, result[lens] == nil else { continue }
            result[lens] = factors[index] / factors[main]
        }
        return result
    }
    static func zoomLabel(_ factor: Double) -> String {
        factor.rounded() == factor ? String(format: "%.0f×", factor) : String(format: "%.1f×", factor)
    }
}
