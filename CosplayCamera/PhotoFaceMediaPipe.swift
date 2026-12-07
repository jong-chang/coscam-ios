import UIKit
import CoreImage
import ImageIO
import Vision
import MediaPipeTasksVision

/// A bounded, versioned mask in the oriented original's coordinates. Persisting it with
/// the edit keeps thumbnails, subsequent edits and full-resolution exports consistent.
struct PhotoFaceSkinMask: Codable, Equatable {
    let version: Int
    let png: Data
    var bounds: CGRect? = nil
    var image: CGImage? {
        let region = bounds ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        guard [region.minX, region.minY, region.width, region.height].allSatisfy(\.isFinite),
              region.width > 0, region.height > 0, region.minX >= 0, region.minY >= 0,
              region.maxX <= 1.001, region.maxY <= 1.001,
              version == 1, png.count <= 1_048_576,
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...512).contains(width), (1...512).contains(height) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    func fitted(to extent: CGRect, numeric: Bool = false) -> CIImage? {
        guard let image else { return nil }
        let region = bounds ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        return CIImage(cgImage: image, options: numeric ? [.colorSpace: NSNull()] : [:])
            .transformed(by: CGAffineTransform(scaleX: extent.width * region.width / CGFloat(image.width), y: extent.height * region.height / CGFloat(image.height)))
            .transformed(by: CGAffineTransform(translationX: extent.minX + region.minX * extent.width, y: extent.minY + region.minY * extent.height))
            .composited(over: CIImage(color: .black).cropped(to: extent)).cropped(to: extent)
    }
}

/// Used only by the background photo-edit analysis queue, never the capture pipeline.
final class PhotoFaceMediaPipe {
    private let landmarker: FaceLandmarker
    private let segmenter: ImageSegmenter
    private let context = CIContext(options: [.cacheIntermediates: false])

    init() throws {
        guard let face = Bundle.main.path(forResource: "face_landmarker", ofType: "task"),
              let skin = Bundle.main.path(forResource: "selfie_multiclass_256x256", ofType: "tflite") else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let landmarks = FaceLandmarkerOptions()
        landmarks.baseOptions.modelAssetPath = face
        landmarks.runningMode = .image
        landmarks.numFaces = 1
        landmarks.minFaceDetectionConfidence = 0.5
        landmarks.minFacePresenceConfidence = 0.5
        landmarks.outputFaceBlendshapes = false
        landmarks.outputFacialTransformationMatrixes = false
        landmarker = try FaceLandmarker(options: landmarks)
        let segmentation = ImageSegmenterOptions()
        segmentation.baseOptions.modelAssetPath = skin
        segmentation.runningMode = .image
        segmentation.shouldOutputConfidenceMasks = true
        segmentation.shouldOutputCategoryMask = false
        segmenter = try ImageSegmenter(options: segmentation)
    }

    private func input(_ source: CIImage, maximumDimension: CGFloat) throws -> MPImage {
        let scale = min(1, maximumDimension / max(source.extent.width, source.extent.height))
        let reduced = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(reduced, from: reduced.extent, format: .RGBA8,
                                            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try MPImage(uiImage: UIImage(cgImage: cg))
    }

    func detect(_ source: CIImage) throws -> [PhotoFaceGeometry] {
        // The bundled short-range detector alone misses small faces in group photos.
        // Locate each person with Vision, then analyze that person's crop at model resolution.
        let request = VNDetectFaceRectanglesRequest()
        #if targetEnvironment(simulator)
        request.usesCPUOnly = true
        #endif
        try VNImageRequestHandler(ciImage: source, options: [:]).perform([request])
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let regions = (request.results ?? []).prefix(10).map { observation in
            observation.boundingBox.insetBy(dx: -observation.boundingBox.width * 0.4,
                                           dy: -observation.boundingBox.height * 0.4).intersection(unit)
        }
        let faces = try regions.compactMap { region -> PhotoFaceGeometry? in
            let crop = CGRect(x: source.extent.minX + region.minX * source.extent.width,
                              y: source.extent.minY + region.minY * source.extent.height,
                              width: region.width * source.extent.width, height: region.height * source.extent.height)
            let local = source.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            let result = try landmarker.detect(image: input(local, maximumDimension: 512))
            guard let landmarks = result.faceLandmarks.first else { return nil }
            guard landmarks.count == 478 else { return nil }
            let protection = try skinMask(local, bounds: region)
            func points(_ indices: [Int]) -> [CGPoint] {
                indices.map { CGPoint(x: region.minX + CGFloat(landmarks[$0].x) * region.width,
                                      y: region.minY + (1 - CGFloat(landmarks[$0].y)) * region.height) }
            }
            // Ordered contours from MediaPipe's canonical mesh topology (Apache 2.0).
            let oval = points([10,338,297,332,284,251,389,356,454,323,361,288,397,365,379,378,400,377,152,148,176,149,150,136,172,58,132,93,234,127,162,21,54,103,67,109])
            let x = oval.map(\.x), y = oval.map(\.y)
            guard let minX = x.min(), let maxX = x.max(), let minY = y.min(), let maxY = y.max() else { return nil }
            let bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            let geometry = PhotoFaceGeometry(id: 0, bounds: bounds,
                leftEye: points([33,7,163,144,145,153,154,155,133,173,157,158,159,160,161,246]),
                rightEye: points([263,249,390,373,374,380,381,382,362,398,384,385,386,387,388,466]),
                contour: oval,
                leftBrow: points([70,63,105,66,107,55,65,52,53,46]),
                rightBrow: points([300,293,334,296,336,285,295,282,283,276]),
                lips: points([61,185,40,39,37,0,267,269,270,409,291,375,321,405,314,17,84,181,91,146]),
                innerLips: points([78,191,80,81,82,13,312,311,310,415,308,324,318,402,317,14,87,178,88,95]),
                nose: points([168,193,122,196,3,51,45,220,115,48,64,98,97,2,326,327,294,278,344,440,275,281,248,419,351,417]),
                skinMask: protection, analysisVersion: 4, hairRefinementVersion: 2)
            return geometry.isValid ? geometry : nil
        }.sorted { $0.bounds.midX == $1.bounds.midX ? $0.bounds.midY > $1.bounds.midY : $0.bounds.midX < $1.bounds.midX }
        guard !faces.isEmpty else { return [] }
        let hair = try confidenceMask(source, category: 1)
        let assigned = PhotoHairMaskAssignment.masks(confidence: hair.bytes, width: hair.width, height: hair.height, faces: faces.map(\.bounds))
        let body = try confidenceMask(source, category: 2)
        let necks = PhotoNeckMaskAssignment.masks(confidence: body.bytes, width: body.width, height: body.height,
                                                 faces: faces, aspect: source.extent.width / source.extent.height)
        return try faces.enumerated().map { index, original in
            var face = original.identified(index)
            // A tiny uncertain patch is not sufficient to enable hair editing.
            if assigned[index].filter({ $0 > 128 }).count >= max(12, Int(face.bounds.width * face.bounds.height * Double(hair.width * hair.height) * 0.03)) {
                face.hairMask = try encodedMask(assigned[index], width: hair.width, height: hair.height, bounds: unit)
            }
            if necks[index].filter({ $0 > 32 }).count >= max(12, Int(face.bounds.width * face.bounds.height * Double(body.width * body.height) * 0.03)) {
                face.neckMask = try encodedMask(necks[index], width: body.width, height: body.height, bounds: unit)
            }
            return face
        }
    }

    private func skinMask(_ source: CIImage, bounds: CGRect) throws -> PhotoFaceSkinMask {
        let mask = try confidenceMask(source, category: 3)
        return try encodedMask(mask.bytes, width: mask.width, height: mask.height, bounds: bounds)
    }

    private func confidenceMask(_ source: CIImage, category: Int) throws -> (bytes: [UInt8], width: Int, height: Int) {
        let result = try segmenter.segment(image: input(source, maximumDimension: 512))
        guard let masks = result.confidenceMasks, masks.count == 6,
              masks.allSatisfy({ $0.width == masks[0].width && $0.height == masks[0].height }),
              (1...512).contains(masks[0].width), (1...512).contains(masks[0].height) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let width = masks[0].width, height = masks[0].height
        let values = masks.map(\.float32Data)
        var bytes = [UInt8](repeating: 0, count: width * height)
        for i in bytes.indices {
            // Model classes: hair=1, face skin=3. Ambiguous pixels remain protected.
            let confidence = values[category][i]
            let competing = (0..<6).filter { $0 != category }.map { values[$0][i] }.max() ?? 1
            guard confidence.isFinite, competing.isFinite else { continue }
            let certainty = min(1, max(0, (confidence - 0.5) / 0.35))
            let separation = min(1, max(0, (confidence - competing - 0.15) / 0.4))
            bytes[i] = UInt8((255 * certainty * separation).rounded())
        }
        return (bytes, width, height)
    }

    private func encodedMask(_ bytes: [UInt8], width: Int, height: Int, bounds: CGRect) throws -> PhotoFaceSkinMask {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let png = UIImage(cgImage: image).pngData() else { throw CocoaError(.fileReadCorruptFile) }
        return PhotoFaceSkinMask(version: 1, png: png, bounds: bounds)
    }
}
