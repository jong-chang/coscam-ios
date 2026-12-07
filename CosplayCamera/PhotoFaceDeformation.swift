import CoreImage
import UIKit

/// A single inverse map from edited positions to the unwarped photograph. Every
/// feature is defined in the original coordinate system; edits never stack warps.
enum PhotoFaceDeformation {
    struct Field {
        let bounds: CGRect
        let width: Int
        let height: Int
        let offsets: [SIMD2<Double>]
        let scale: Double
        let minimumJacobian: Double
        let maximumJacobian: Double
        let maximumDisplacement: Double
    }
    private struct Anchor { var source: SIMD2<Double>; var target: SIMD2<Double> }
    private final class Entry: NSObject { let field: Field; init(_ f: Field) { field = f } }
    private static let cache: NSCache<NSString, Entry> = { let c = NSCache<NSString, Entry>(); c.countLimit = 12; return c }()
    private static let kernel: CIKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"), let data = try? Data(contentsOf: url) else { return nil }
        return try? CIKernel(functionName: "photoFaceRemap", fromMetalLibraryData: data)
    }()
    static var available: Bool { kernel != nil }
    private static func dot(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.x + a.y * b.y }
    private static func length(_ a: SIMD2<Double>) -> Double { sqrt(dot(a, a)) }
    private static func smooth(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

    static func field(face: PhotoFaceGeometry, values: PhotoFaceValues, aspect: Double) -> Field? {
        let input = values.normalized
        let amplitude = [input.eyes, input.contour, input.chinLength, input.jawWidth, input.browHeight, input.noseWidth].map { abs($0) }.max()! / 100
        var v = input
        if amplitude > 0 {
            v.eyes /= amplitude; v.contour /= amplitude; v.chinLength /= amplitude
            v.jawWidth /= amplitude; v.browHeight /= amplitude; v.noseWidth /= amplitude
        }
        guard face.supportsDetailedShape, aspect > 0,
              [v.eyes, v.contour, v.chinLength, v.jawWidth, v.browHeight, v.noseWidth].contains(where: { $0 != 0 }) else { return nil }
        let points = face.contour + face.leftEye + face.rightEye + face.leftBrow + face.rightBrow + face.lips + face.innerLips + (face.nose ?? [])
        let key = "\(amplitude)|\(points)|\(aspect)|\(v.eyes),\(v.contour),\(v.chinLength),\(v.jawWidth),\(v.browHeight),\(v.noseWidth)" as NSString
        if let entry = cache.object(forKey: key) { return entry.field }
        func p(_ point: CGPoint) -> SIMD2<Double> { SIMD2(Double(point.x) * aspect, Double(point.y)) }
        func center(_ points: [CGPoint]) -> SIMD2<Double> { p(PhotoFaceGeometry.center(points)) }
        let eyeCenters = [center(face.leftEye), center(face.rightEye)].sorted { $0.x < $1.x }
        let horizontal = (eyeCenters[1] - eyeCenters[0]) / max(0.00001, length(eyeCenters[1] - eyeCenters[0]))
        var down = SIMD2(horizontal.y, -horizontal.x)
        let chin = p(face.contour[18]), eyeMid = (eyeCenters[0] + eyeCenters[1]) * 0.5
        if dot(chin - eyeMid, down) < 0 { down = -down }
        let fw = Double(face.bounds.width) * aspect
        let fh = Double(face.bounds.height)
        let ovalCenter = center(face.contour)
        let noseCenter = face.nose.map(center) ?? eyeMid
        let leftWidth = max(fw * 0.1, abs(dot(p(face.contour[28]) - noseCenter, horizontal)))
        let rightWidth = max(fw * 0.1, abs(dot(p(face.contour[8]) - noseCenter, horizontal)))
        let poseScale = min(1, max(0.35, min(leftWidth, rightWidth) / max(leftWidth, rightWidth) * 1.65))
        // The complete lips, eyes and nose constrain shape. A moving feature remains
        // a coherent contour rather than being reduced to an unprotected center.
        let lipPoints = (face.lips + face.innerLips).map(p)
        let featurePoints = (face.leftEye + face.rightEye + face.leftBrow + face.rightBrow + (face.nose ?? [])).map(p)
        let fixedFeatures = lipPoints + featurePoints
        var anchors: [Anchor] = []
        func add(_ source: SIMD2<Double>, _ delta: SIMD2<Double>, cap: Double) {
            let n = length(delta)
            let d = delta * min(1, cap / max(0.000001, n))
            guard source.x.isFinite, source.y.isFinite, d.x.isFinite, d.y.isFinite else { return }
            if anchors.contains(where: { length($0.source - source) < 0.00001 }) { return }
            anchors.append(Anchor(source: source, target: source + d))
        }
        for point in lipPoints { add(point, .zero, cap: 0) }
        for (i, point) in face.contour.enumerated() {
            let source = p(point)
            var delta = SIMD2<Double>.zero
            if (8...28).contains(i) {
                let t = Double(i - 8) / 20
                let side = dot(source - ovalCenter, horizontal)
                let lower = sin(t * .pi)
                let contourWeight = pow(max(0, sin(t * .pi)), 0.7) * min(1, abs(side) / max(0.00001, fw * 0.2))
                delta -= horizontal * (side >= 0 ? 1 : -1) * fw * 0.038 * (v.contour / 100) * contourWeight
                let jawWeight = max(exp(-pow((Double(i) - 13) / 3.8, 2)), exp(-pow((Double(i) - 23) / 3.8, 2)))
                delta += horizontal * (side >= 0 ? 1 : -1) * fw * 0.034 * (v.jawWidth / 100) * jawWeight
                let lipDistance = lipPoints.map { length($0 - chin) }.min() ?? fh * 0.12
                let chinWeight = pow(max(0, cos((Double(i) - 18) * .pi / 12)), 2)
                delta += down * lipDistance * 0.22 * (v.chinLength / 100) * chinWeight * lower
                delta *= poseScale
            }
            let nearest = fixedFeatures.map { length($0 - source) }.min() ?? fw * 0.2
            add(source, delta, cap: min(fw * 0.045, nearest * 0.22))
        }
        for eye in [face.leftEye, face.rightEye] {
            let c = center(eye)
            for point in eye {
                let source = p(point), delta = (source - c) * (v.eyes / 100 * 0.13)
                add(source, delta, cap: fw * 0.015)
            }
            add(c, .zero, cap: 0)
        }
        for (brow, eye) in [(face.leftBrow, face.leftEye), (face.rightBrow, face.rightEye)] {
            let gap = abs(dot(center(brow) - center(eye), down))
            for point in brow { add(p(point), -down * gap * 0.16 * (v.browHeight / 100), cap: gap * 0.18) }
        }
        if let nose = face.nose {
            let c = center(nose)
            for point in nose {
                let source = p(point)
                add(source, horizontal * dot(source - c, horizontal) * (v.noseWidth / 100 * 0.14), cap: fw * 0.018)
            }
        }
        // Fixed exterior anchors confine movement. A smooth zero boundary protects
        // pixels beyond the face neighborhood, including image edges.
        let normalized = face.bounds.insetBy(dx: -face.bounds.width * 0.38, dy: -face.bounds.height * 0.28).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let bounds = CGRect(x: normalized.minX * aspect, y: normalized.minY, width: normalized.width * aspect, height: normalized.height)
        for point in face.contour {
            let q = ovalCenter + (p(point) - ovalCenter) * 1.48
            add(q, .zero, cap: 0)
        }
        for i in 0...16 {
            let t = Double(i) / 16
            for q in [SIMD2(bounds.minX + bounds.width * t, bounds.minY), SIMD2(bounds.minX + bounds.width * t, bounds.maxY), SIMD2(bounds.minX, bounds.minY + bounds.height * t), SIMD2(bounds.maxX, bounds.minY + bounds.height * t)] { add(q, .zero, cap: 0) }
        }
        let nx = 97, ny = 97
        let sx = bounds.width / Double(nx - 1), sy = bounds.height / Double(ny - 1)
        var offsets = [SIMD2<Double>](repeating: .zero, count: nx * ny)
        // Moving least squares similarity interpolation, directly target -> source.
        func displacement(_ q: SIMD2<Double>) -> SIMD2<Double> {
            var total = 0.0, pc = SIMD2<Double>.zero, qc = SIMD2<Double>.zero
            var weights = [Double](); weights.reserveCapacity(anchors.count)
            for anchor in anchors {
                let delta = anchor.target - q, d2 = dot(delta, delta)
                if d2 < 1e-14 { return anchor.source - q }
                let w = 1 / (d2 * d2 + 1e-13)
                weights.append(w); total += w; pc += anchor.target * w; qc += anchor.source * w
            }
            pc /= total; qc /= total
            var mu = 0.0, a = 0.0, b = 0.0
            for i in anchors.indices {
                let x = anchors[i].target - pc, y = anchors[i].source - qc, w = weights[i]
                mu += w * dot(x, x); a += w * dot(x, y); b += w * (x.x * y.y - x.y * y.x)
            }
            guard mu > 1e-15 else { return qc - q }
            let x = q - pc
            return qc + SIMD2(a * x.x - b * x.y, b * x.x + a * x.y) / mu - q
        }
        for y in 0..<ny { for x in 0..<nx {
            let q = SIMD2(bounds.minX + Double(x) * sx, bounds.minY + Double(y) * sy)
            let edge = min(q.x - bounds.minX, bounds.maxX - q.x, q.y - bounds.minY, bounds.maxY - q.y)
            offsets[y * nx + x] = displacement(q) * smooth(edge / max(fw * 0.12, 0.00001))
        } }
        func jacobianRange(_ scale: Double) -> (Double, Double) {
            var minimum = 1.0, maximum = 1.0
            // Bound the actual bilinear grid at every cell corner. Its Jacobian
            // determinant is affine inside a cell, so central differences alone
            // would miss a fold close to an anchor.
            for y in 0..<(ny - 1) { for x in 0..<(nx - 1) {
                let i = y * nx + x
                let dx0 = (offsets[i + 1] - offsets[i]) * (scale / sx)
                let dx1 = (offsets[i + nx + 1] - offsets[i + nx]) * (scale / sx)
                let dy0 = (offsets[i + nx] - offsets[i]) * (scale / sy)
                let dy1 = (offsets[i + nx + 1] - offsets[i + 1]) * (scale / sy)
                for dx in [dx0, dx1] { for dy in [dy0, dy1] {
                    let determinant = (1 + dx.x) * (1 + dy.y) - dx.y * dy.x
                    minimum = min(minimum, determinant); maximum = max(maximum, determinant)
                } }
            } }
            return (minimum, maximum)
        }
        // Scale the entire smooth field, never clamp isolated pixels into creases.
        var scale = 1.0
        let initial = jacobianRange(1)
        if initial.0 < 0.78 || initial.1 > 1.28 {
            var low = 0.0, high = 1.0
            for _ in 0..<14 { let mid = (low + high) / 2, r = jacobianRange(mid); if r.0 >= 0.78 && r.1 <= 1.28 { low = mid } else { high = mid } }
            scale = low
        }
        // Build one safe full-strength field, then interpolate its intensity.
        // Re-solving at every strength can shrink an edit when the safety bound
        // starts applying, making a slider reverse near its upper end.
        let baselineScale = scale
        scale *= amplitude
        if amplitude > 1 {
            // Extend the same displacement direction, never rebuild a competing
            // shape at 150. Preserve every <=100 result and retain positive cell
            // Jacobians; attenuate all displacements together if needed.
            let maximumScale = baselineScale * PhotoFaceValues.maximumStrength / 100
            let extended = jacobianRange(maximumScale)
            if extended.0 < 0.70 || extended.1 > 1.38 {
                var low = baselineScale, high = maximumScale
                for _ in 0..<14 {
                    let mid = (low + high) / 2, range = jacobianRange(mid)
                    if range.0 >= 0.70 && range.1 <= 1.38 { low = mid } else { high = mid }
                }
                scale = min(scale, low)
            }
        }
        let range = jacobianRange(scale)
        offsets = offsets.map { $0 * scale }
        let field = Field(bounds: normalized, width: nx, height: ny,
            offsets: offsets.map { SIMD2($0.x / aspect, $0.y) }, scale: scale,
            minimumJacobian: range.0, maximumJacobian: range.1,
            maximumDisplacement: offsets.map(length).max() ?? 0)
        cache.setObject(Entry(field), forKey: key)
        return field
    }

    static func apply(_ image: CIImage, face: PhotoFaceGeometry, values: PhotoFaceValues) throws -> CIImage {
        let extent = image.extent
        guard let field = field(face: face, values: values, aspect: extent.width / extent.height) else { return image }
        guard let kernel else { throw CocoaError(.featureUnsupported) }
        var pixels = [Float](); pixels.reserveCapacity(field.offsets.count * 4)
        // Core Image bitmap rows start at the top, while our mesh rows start
        // at minimum Y. Reversing rows is essential: otherwise a chin field
        // moves the forehead even though its numerical Jacobian is valid.
        for y in (0..<field.height).reversed() { for x in 0..<field.width {
            let offset = field.offsets[y * field.width + x]
            pixels += [Float(offset.x), Float(offset.y), 0, 1]
        } }
        let data = pixels.withUnsafeBytes { Data($0) }
        let rect = CGRect(x: extent.minX + field.bounds.minX * extent.width, y: extent.minY + field.bounds.minY * extent.height, width: field.bounds.width * extent.width, height: field.bounds.height * extent.height)
        let sx = rect.width / CGFloat(field.width - 1), sy = rect.height / CGFloat(field.height - 1)
        let grid = CIImage(bitmapData: data, bytesPerRow: field.width * 16, size: CGSize(width: field.width, height: field.height), format: .RGBAf, colorSpace: nil)
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: rect.minX - sx / 2, y: rect.minY - sy / 2))
        let margin = field.maximumDisplacement * extent.height + 4
        guard let output = kernel.apply(extent: extent, roiCallback: { index, r in index == 0 ? r.insetBy(dx: -margin, dy: -margin) : grid.extent }, arguments: [image, grid, CIVector(x: extent.width, y: extent.height), CIVector(cgRect: rect), CIVector(cgRect: extent)]) else { throw CocoaError(.featureUnsupported) }
        return output.cropped(to: extent)
    }
}
