import Foundation

// The measured combination, kept in one place for UI, capture and metadata.
// An empirical BLE profile, not a guarantee of hardware exposure sync.
enum FixedFlashProfile {
    static let shutterDenominator = 30
    static let iso = 100.0
    static let aperture = 2.2
    static let zoom = 1.0
    static let stops = 7
    static let offsetMilliseconds = -50
    static let format = "raw"
    static let rawChoice = "pro-jpeg"
    static let title = "フラッシュ同期・1/30秒・ISO100"
    static func powerMatches(requested: Int, applied: Int?) -> Bool {
        (0...8).contains(requested) && applied == requested
    }
    static func matches(exposureMode: Int, shutter: Double, iso: Double, aperture: Double,
                        zoom: Double, format: String, rawChoice: String, followsISO: Bool = false) -> Bool {
        exposureMode == 2 && shutter == Double(shutterDenominator) && (followsISO ? (100...400).contains(iso) : iso == self.iso) &&
        aperture == self.aperture && zoom == self.zoom && format == self.format && rawChoice == self.rawChoice
    }
}

// Per-framing return points. They preserve the selected physical camera/crop;
// empirical defaults are not a guarantee of full-frame illumination.
struct FlashBaseline: Equatable {
    let lens: CameraLens
    let zoom: Double
    let shutter: Int
    let aperture: Double
    static let temperature = 3200.0
    // Debug-only tele experiment: lengthen the preview frame period without
    // touching exposure (e.g. --tele-frame-rate-10 with a 1/15 shutter).
    var frameRate: Int {
        #if DEBUG && COSCAM_INTERNAL_TOOLS
        if lens == .telephoto,
           let arg = CameraDeveloperTools.arguments.first(where: { $0.hasPrefix("--tele-frame-rate-") }),
           let fps = Int(arg.dropFirst("--tele-frame-rate-".count)), (1...30).contains(fps) { return fps }
        #endif
        return min(30, shutter)
    }
    var title: String { "\(lens.title) \(CameraControls.zoomLabel(zoom))" }
    var summary: String { String(format: "1/%d秒 · ISO100 · F%.1f", shutter, aperture) }
    var details: String { "\(title)の基本設定：\(summary)・3200K・ProRAW・光量1/128" }

    static func profile(lens: CameraLens, zoom: Double, controls: CameraControls) -> FlashBaseline? {
        // Never snap an arbitrary crop to a different field of view on reset.
        let candidates = lens == .main ? [1.0, 28.0/24, 35.0/24, 2.0] : [1.0]
        guard zoom.isFinite, let preset = candidates.first(where: { abs($0-zoom) < 0.001 }),
              controls.zoomRange.contains(preset) else { return nil }
        var speed = lens == .main ? (preset == 2 ? 12 : 30) : 15
        #if DEBUG && COSCAM_INTERNAL_TOOLS
        if lens == .telephoto && CameraDeveloperTools.arguments.contains("--tele-shutter-12") { speed = 12 }
        #endif
        return FlashBaseline(lens: lens, zoom: zoom, shutter: speed,
            aperture: controls.aperture(2.2))
    }
    func supports(controls: CameraControls, iso: ClosedRange<Double>, shutter: ClosedRange<Double>,
                  whiteBalance: ClosedRange<Double>?, rawChoices: [String]) -> Bool {
        controls.manualExposure && abs(controls.aperture(aperture)-aperture) < 0.01 &&
        controls.zoomRange.contains(zoom) && iso.contains(FixedFlashProfile.iso) &&
        shutter.contains(Double(self.shutter)) && whiteBalance?.contains(Self.temperature) == true &&
        rawChoices.contains(FixedFlashProfile.rawChoice)
    }
}
