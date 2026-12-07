import CoreImage
import UIKit

/// Refine the edge of this person's assigned hair. Legacy edits without a hair
/// refinement version retain their original rendering; new hair edits use the
/// source photograph as a guide, never the already recolored image.
enum PhotoHairRefinement {
    private static let kernel: CIKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? CIKernel(functionName: "photoHairBoundary", fromMetalLibraryData: data)
    }()

    private static let referenceKernel: CIColorKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: "photoHairSkinReference", fromMetalLibraryData: data)
    }()

    static func mask(face: PhotoFaceGeometry, source: CIImage) -> CIImage? {
        let extent = source.extent
        guard let hair = face.hairMask else { return nil }
        guard (face.hairRefinementVersion ?? 0) >= 1 else { return hair.fitted(to: extent) }
        guard let raw = hair.fitted(to: extent, numeric: true), let raster = hair.image,
              let skin = face.skinMask?.fitted(to: extent, numeric: true), let kernel,
              let referenceKernel,
              let weightedSkin = referenceKernel.apply(extent: extent, arguments: [source, skin, raw]) else { return nil }
        let reference = weightedSkin.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: extent)]).clampedToExtent()
        let region = hair.bounds ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let radius = max(1, min(face.bounds.width * extent.width * 0.025,
                              max(extent.width * region.width / CGFloat(raster.width), extent.height * region.height / CGFloat(raster.height)) * 1.5))
        let features = featureProtection(face: face, extent: extent)
        return kernel.apply(extent: extent,
            roiCallback: { _, rect in rect.insetBy(dx: -radius * 3, dy: -radius * 3) },
            arguments: [source.clampedToExtent(), raw.clampedToExtent(), skin.clampedToExtent(), features, reference, radius])
    }

    private static func featureProtection(face: PhotoFaceGeometry, extent: CGRect) -> CIImage {
        let scale = min(1, 1024 / max(extent.width, extent.height))
        let size = CGSize(width: max(1, (extent.width * scale).rounded()), height: max(1, (extent.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let c = renderer.cgContext
            c.setFillColor(UIColor.black.cgColor); c.fill(CGRect(origin: .zero, size: size))
            c.setFillColor(UIColor.white.cgColor); c.setStrokeColor(UIColor.white.cgColor)
            c.setLineWidth(face.bounds.width * size.width * 0.018); c.setLineJoin(.round)
            for points in [face.leftBrow, face.rightBrow, face.leftEye, face.rightEye, face.lips] where points.count >= 3 {
                func p(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * size.width, y: (1 - point.y) * size.height) }
                c.beginPath(); c.move(to: p(points[0]))
                for point in points.dropFirst() { c.addLine(to: p(point)) }
                c.closePath(); c.drawPath(using: .fillStroke)
            }
        }
        return CIImage(cgImage: image.cgImage!, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(scaleX: extent.width / size.width, y: extent.height / size.height))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.5, face.bounds.width * extent.width * 0.004)])
            .cropped(to: extent)
    }
}
