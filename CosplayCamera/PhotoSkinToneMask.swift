import CoreImage
import CryptoKit
import UIKit

/// Tone changes follow segmented facial skin, not the face mesh's oval: its top
/// landmark is on the forehead and is not the hairline. Keep connected skin above
/// that landmark, while excluding disconnected faces/background in the crop.
enum PhotoSkinToneMask {
    private final class Entry: NSObject {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }
    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 24
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    static func fitted(face: PhotoFaceGeometry, extent: CGRect) -> CIImage? {
        guard let mask = face.skinMask, let input = mask.image,
              input.bitsPerComponent == 8, input.bitsPerPixel == 8,
              input.colorSpace?.model == .monochrome else { return nil }
        let region = mask.bounds ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let key = "\(SHA256.hash(data: mask.png))|\(region)|\(face.bounds)" as NSString
        let selected: CGImage
        if let stored = cache.object(forKey: key) { selected = stored.image }
        else {
            guard let data = input.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
            let width = input.width, height = input.height
            guard CFDataGetLength(data) >= input.bytesPerRow * height else { return nil }
            let core = face.bounds.insetBy(dx: face.bounds.width * 0.1, dy: face.bounds.height * 0.15)
            var visited = [Bool](repeating: false, count: width * height)
            var kept = [UInt8](repeating: 0, count: width * height)
            func value(_ i: Int) -> UInt8 { bytes[(i / width) * input.bytesPerRow + i % width] }
            for start in visited.indices where !visited[start] && value(start) > 0 {
                var component = [start], cursor = 0, seeds = 0
                visited[start] = true
                while cursor < component.count {
                    let i = component[cursor]; cursor += 1
                    let x = i % width, y = i / width
                    let p = CGPoint(x: region.minX + (CGFloat(x) + 0.5) / CGFloat(width) * region.width,
                                    y: region.minY + (1 - (CGFloat(y) + 0.5) / CGFloat(height)) * region.height)
                    if core.contains(p) { seeds += 1 }
                    for next in [x > 0 ? i - 1 : -1, x + 1 < width ? i + 1 : -1,
                                 y > 0 ? i - width : -1, y + 1 < height ? i + width : -1] {
                        if next >= 0 && !visited[next] && value(next) > 0 {
                            visited[next] = true; component.append(next)
                        }
                    }
                }
                if seeds >= 4 { for i in component { kept[i] = value(i) } }
            }
            guard let provider = CGDataProvider(data: Data(kept) as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
            selected = image
            cache.setObject(Entry(image), forKey: key, cost: width * height)
        }
        let raw = CIImage(cgImage: selected)
            .transformed(by: CGAffineTransform(scaleX: extent.width * region.width / CGFloat(selected.width), y: extent.height * region.height / CGFloat(selected.height)))
            .transformed(by: CGAffineTransform(translationX: extent.minX + region.minX * extent.width, y: extent.minY + region.minY * extent.height))
            .composited(over: CIImage(color: .black).cropped(to: extent)).cropped(to: extent)
        // Feather inward. Multiplying by the original confidence prevents blur from
        // extending the correction onto hair, clothes or background.
        let soft = raw.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.6, face.bounds.width * extent.width * 0.012)]).cropped(to: extent)
        return soft.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: raw])
    }
}
