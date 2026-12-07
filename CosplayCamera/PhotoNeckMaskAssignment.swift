import Foundation
import CoreGraphics

/// A soft region below each chin, intersected with body-skin confidence. Hair,
/// clothing and the rest of the body are excluded; nearby people never share pixels.
enum PhotoNeckMaskAssignment {
    static func masks(confidence: [UInt8], width: Int, height: Int, faces: [PhotoFaceGeometry], aspect: CGFloat) -> [[UInt8]] {
        guard width > 0, height > 0, width <= 512, height <= 512,
              confidence.count == width * height, aspect.isFinite, aspect > 0 else { return [] }
        var result = faces.map { _ in [UInt8](repeating: 0, count: confidence.count) }
        let regions = faces.enumerated().compactMap { index, face -> (Int, CGPoint, CGPoint, CGPoint, CGFloat, CGFloat)? in
            guard face.supportsDetailedShape else { return nil }
            let eyes = [PhotoFaceGeometry.center(face.leftEye), PhotoFaceGeometry.center(face.rightEye)].sorted { $0.x < $1.x }
            let dx = (eyes[1].x - eyes[0].x) * aspect, dy = eyes[1].y - eyes[0].y
            let length = max(0.0001, hypot(dx, dy)), axis = CGPoint(x: dx / length, y: dy / length)
            let down = CGPoint(x: axis.y, y: -axis.x)
            let chin = face.contour[18]
            let center = CGPoint(x: chin.x * aspect + down.x * face.bounds.height * 0.24,
                                 y: chin.y + down.y * face.bounds.height * 0.24)
            return (index, center, axis, down, face.bounds.width * aspect * 0.34, face.bounds.height * 0.35)
        }
        for i in confidence.indices where confidence[i] > 0 {
            let p = CGPoint(x: (CGFloat(i % width) + 0.5) / CGFloat(width) * aspect,
                            y: 1 - (CGFloat(i / width) + 0.5) / CGFloat(height))
            let candidates = regions.compactMap { r -> (Int, CGFloat)? in
                let dx = p.x - r.1.x, dy = p.y - r.1.y
                let x = (dx * r.2.x + dy * r.2.y) / r.4
                let y = (dx * r.3.x + dy * r.3.y) / r.5
                let distance = x * x + y * y
                return distance < 1 ? (r.0, distance) : nil
            }.sorted { $0.1 < $1.1 }
            guard let first = candidates.first else { continue }
            let t = min(1, max(0, (first.1 - 0.2) / 0.8))
            let boundary = 1 - t * t * (3 - 2 * t)
            let ownership = candidates.count > 1 ? min(1, max(0, (candidates[1].1 - first.1 - 0.1) / 0.3)) : 1
            result[first.0][i] = UInt8((Double(confidence[i]) * Double(boundary * ownership)).rounded())
        }
        return result
    }
}
