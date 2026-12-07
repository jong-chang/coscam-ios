import UIKit
import CoreImage

struct PhotoCrop: Equatable {
    let ratio: Double
    var zoom = 1.0
    var x = 0.0
    var y = 0.0
    static func ratio(for choice: String?) -> Double? {
        switch choice {
        case "1:1": return 1
        case "4:5": return 4.0 / 5
        case "5:4": return 5.0 / 4
        case "16:9": return 16.0 / 9
        case "9:16": return 9.0 / 16
        default: return nil
        }
    }
    static func saved(for id: String, defaults: UserDefaults = .standard) -> PhotoCrop? {
        let choices = defaults.dictionary(forKey: "camera.cropChoices") as? [String: String]
        guard let ratio = ratio(for: choices?[id]) else { return nil }
        let zoom = defaults.double(forKey: "camera.cropZoom." + id)
        let offset = defaults.array(forKey: "camera.cropOffset." + id) as? [Double] ?? []
        return PhotoCrop(ratio: ratio, zoom: zoom, x: offset.count == 2 ? offset[0] : 0, y: offset.count == 2 ? offset[1] : 0)
    }
    /// Matches the preview's aspect-fill, scale and normalized image translation.
    /// CGRect here uses the oriented CGImage's top-left pixel coordinates.
    func pixelRect(size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, ratio.isFinite, ratio > 0 else { return .zero }
        let scale = zoom.isFinite ? min(5, max(1, zoom)) : 1
        let cropWidth = min(size.width, size.height * ratio) / scale
        let cropHeight = cropWidth / ratio
        let dx = x.isFinite ? min(1, max(-1, x)) : 0
        let dy = y.isFinite ? min(1, max(-1, y)) : 0
        // Round the dimensions before locating the crop so edges remain inside the source.
        let width = max(1, floor(cropWidth)), height = max(1, floor(cropHeight))
        return CGRect(x: ((size.width - width) * (1 - dx) / 2).rounded(),
                      y: ((size.height - height) * (1 - dy) / 2).rounded(), width: width, height: height)
    }
    func apply(to image: UIImage, clockwiseQuarterTurns: Int = 0) throws -> UIImage {
        let source: CGImage
        if image.imageOrientation == .up, let cg = image.cgImage { source = cg }
        else {
            guard let input = PhotoRetouchRenderer.orientedSource(image),
                  let cg = CIContext().createCGImage(input, from: input.extent) else { throw CocoaError(.fileReadCorruptFile) }
            source = cg
        }
        let turns = PhotoRotation.turns(clockwiseQuarterTurns)
        let originalSize = turns % 2 == 0 ? CGSize(width: source.width, height: source.height) : CGSize(width: source.height, height: source.width)
        let rect = PhotoRotation.displayRect(pixelRect(size: originalSize), size: originalSize, turns: turns)
        guard !rect.isEmpty, let cropped = source.cropping(to: rect) else { throw CocoaError(.fileReadCorruptFile) }
        return UIImage(cgImage: cropped)
    }
}
