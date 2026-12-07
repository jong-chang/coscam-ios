import UIKit
import CoreImage
import Vision

/// Builds a fresh depth recipe for one original photograph. Nil is a deliberate
/// refusal for insufficient subject/background evidence; inference/read errors throw.
enum PhotoDepthBatch {
    private static let queue = DispatchQueue(label: "camera.photo-depth-batch", qos: .userInitiated)
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func prepare(image: UIImage, amount: Double) async throws -> PhotoDepthAdjustment? {
        let strength = amount.isFinite ? min(100, max(0, amount)) : 0
        guard strength > 0 else { return nil }
        try Task.checkCancellation()
        let analyzed: PhotoDepthAdjustment
        do { analyzed = try await PhotoDepthAnalysis.prepare(image) }
        catch PhotoDepthAnalysis.AnalysisError.insufficientDepth { return nil }
        try Task.checkCancellation()
        let result: PhotoDepthAdjustment? = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                autoreleasepool {
                    do {
                        guard let source = PhotoRetouchRenderer.orientedSource(image) else { throw CocoaError(.fileReadCorruptFile) }
                        let detection = VNDetectFaceRectanglesRequest()
                        #if targetEnvironment(simulator)
                        detection.usesCPUOnly = true
                        #endif
                        try VNImageRequestHandler(ciImage: source, options: [:]).perform([detection])
                        let observations = detection.results ?? []
                        guard observations.contains(where: { $0.confidence >= 0.85 && $0.boundingBox.width * source.extent.width >= 40 && $0.boundingBox.height * source.extent.height >= 40 }) else {
                            continuation.resume(returning: nil)
                            return
                        }
                        let faces = observations.filter { $0.confidence >= 0.5 }.map(\.boundingBox)
                        continuation.resume(returning: try validated(analyzed, faces: faces, sourceSize: source.extent.size, amount: strength))
                    } catch { continuation.resume(throwing: error) }
                }
            }
        }
        try Task.checkCancellation()
        return result
    }

    /// Shares the acceptance rules with isolated renderer/evidence checks. Bounds
    /// use Vision's bottom-left normalized coordinates in the oriented original.
    static func validated(_ analyzed: PhotoDepthAdjustment, faces: [CGRect], sourceSize: CGSize, amount: Double) throws -> PhotoDepthAdjustment? {
        guard analyzed.version == 1, let depth = analyzed.depth.image, let person = analyzed.person.image,
              sourceSize.width.isFinite, sourceSize.height.isFinite,
              sourceSize.width > 0, sourceSize.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let strength = amount.isFinite ? min(100, max(0, amount)) : 0
        guard strength > 0, !faces.isEmpty else { return nil }
        let longest = max(depth.extent.width, depth.extent.height)
        let scale = min(1, 512 / longest)
        let width = max(1, Int(depth.extent.width * scale)), height = max(1, Int(depth.extent.height * scale))
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        guard let d = analyzed.depth.fitted(to: extent), let p = analyzed.person.fitted(to: extent) else { throw CocoaError(.fileReadCorruptFile) }
        var depths = [Float](repeating: 0, count: width * height)
        var persons = depths
        context.render(d, toBitmap: &depths, rowBytes: width * 4, bounds: extent, format: .Rf, colorSpace: nil)
        context.render(p, toBitmap: &persons, rowBytes: width * 4, bounds: extent, format: .Rf, colorSpace: nil)
        guard depths.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              persons.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { throw CocoaError(.fileReadCorruptFile) }
        // A real person occupies enough of the frame to support a stable mask.
        // A near-full-frame mask leaves no confidently identified background.
        let subjectCoverage = Double(persons.filter { $0 >= 0.55 }.count) / Double(persons.count)
        guard subjectCoverage >= 0.005, subjectCoverage <= 0.92 else { return nil }

        var facePlanes: [(median: Double, lower: Double)] = []
        var hasUsableFace = false
        for face in faces {
            guard [face.minX, face.minY, face.width, face.height].allSatisfy(\.isFinite),
                  face.width > 0, face.height > 0 else { return nil }
            let bounded = face.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !bounded.isNull, bounded.width > 0, bounded.height > 0 else { return nil }
            let faceWidth = bounded.width * sourceSize.width, faceHeight = bounded.height * sourceSize.height
            // Even a small confidently detected face must be covered. Unresolvable
            // faces make the whole batch recipe uncertain rather than unprotected.
            guard faceWidth >= 16, faceHeight >= 16 else { return nil }
            hasUsableFace = hasUsableFace || (faceWidth >= 40 && faceHeight >= 40)
            let center = bounded.insetBy(dx: bounded.width * 0.08, dy: bounded.height * 0.08)
            let x0 = max(0, Int(floor(center.minX * Double(width))))
            let x1 = min(width, Int(ceil(center.maxX * Double(width))))
            let y0 = max(0, Int(floor(center.minY * Double(height))))
            let y1 = min(height, Int(ceil(center.maxY * Double(height))))
            guard x1 - x0 >= 2, y1 - y0 >= 2 else { return nil }
            var faceDepths: [Float] = []
            var confident = 0, count = 0
            var confidence = 0.0
            for y in y0..<y1 {
                for x in x0..<x1 {
                    // Core Image's bitmap rows are top-first; Vision rectangles
                    // are bottom-first. Preserve this mapping for off-center faces.
                    let index = (height - 1 - y) * width + x, mask = persons[index]
                    count += 1
                    confidence += Double(mask)
                    if mask >= 0.55 { confident += 1; faceDepths.append(depths[index]) }
                }
            }
            guard Double(confident) / Double(count) >= 0.75, confidence / Double(count) >= 0.65 else { return nil }
            faceDepths.sort()
            let lower = Double(faceDepths[faceDepths.count / 10])
            let upper = Double(faceDepths[min(faceDepths.count - 1, faceDepths.count * 9 / 10)])
            guard upper - lower <= 0.32 else { return nil }
            facePlanes.append((Double(faceDepths[faceDepths.count / 2]), lower))
        }
        // Choose the farthest verified face plane. A nearer object/person is never
        // mistaken for background, and all people remain protected by the mask.
        guard hasUsableFace, let plane = facePlanes.min(by: { $0.median < $1.median }) else { return nil }
        let range = min(0.22, max(0.12, plane.median - plane.lower + 0.02))
        let backgroundCount = depths.indices.reduce(0) { total, index in
            total + (persons[index] <= 0.10 && plane.median - Double(depths[index]) >= range + 0.08 ? 1 : 0)
        }
        guard Double(backgroundCount) / Double(depths.count) >= 0.04 else { return nil }

        var value = analyzed.normalized
        value.focus = plane.median
        value.subjectFocus = plane.median
        value.range = range
        value.amount = strength
        value.protectPerson = true
        value.backgroundOnly = true
        // Expand protection slightly before fitting to output resolution. This
        // covers uncertain edges without mixing subject color into the blur.
        let edgeRadius = max(person.extent.width, person.extent.height) * 0.002
        let protected = person.clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: max(1, edgeRadius)]).cropped(to: person.extent)
        value.person = try PhotoDepthAnalysis.encode(protected)
        return value.normalized
    }
}
