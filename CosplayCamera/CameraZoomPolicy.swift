import Foundation

// Product zoom is expressed relative to the main camera. AVFoundation's
// hardware maximum can exceed 100x per physical camera; it is not the range
// advertised by Camera or a useful default for a photography control.
enum CameraZoomPolicy {
    static let maximumDisplayedZoom = 40.0

    static func maximumNativeZoom(hardwareMaximum: Double, displayMultiplier: Double) -> Double {
        let hardware = hardwareMaximum.isFinite && hardwareMaximum >= 1 ? hardwareMaximum : 1
        let multiplier = displayMultiplier.isFinite && displayMultiplier > 0 ? displayMultiplier : 1
        return min(hardware, max(1, maximumDisplayedZoom / multiplier))
    }
}
