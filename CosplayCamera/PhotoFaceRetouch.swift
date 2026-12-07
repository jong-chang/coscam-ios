import UIKit
import SwiftUI
import Photos
import CoreImage
import Metal

/// Geometry is normalized to the oriented original image. No person identification is performed.
struct PhotoFaceGeometry: Codable, Equatable, Identifiable {
    let id: Int
    let bounds: CGRect
    let leftEye: [CGPoint]
    let rightEye: [CGPoint]
    let contour: [CGPoint]
    let leftBrow: [CGPoint]
    let rightBrow: [CGPoint]
    let lips: [CGPoint]
    let innerLips: [CGPoint]
    var nose: [CGPoint]? = nil
    var skinMask: PhotoFaceSkinMask? = nil
    var hairMask: PhotoFaceSkinMask? = nil
    var neckMask: PhotoFaceSkinMask? = nil
    var analysisVersion: Int? = nil
    var hairRefinementVersion: Int? = nil
    func identified(_ id: Int) -> Self {
        Self(id: id, bounds: bounds, leftEye: leftEye, rightEye: rightEye, contour: contour,
             leftBrow: leftBrow, rightBrow: rightBrow, lips: lips, innerLips: innerLips,
             nose: nose, skinMask: skinMask, hairMask: hairMask, neckMask: neckMask, analysisVersion: analysisVersion, hairRefinementVersion: hairRefinementVersion)
    }
    var usesSkinProtection: Bool { [2, 3, 4].contains(analysisVersion ?? 0) }
    var supportsDetailedShape: Bool { usesSkinProtection && contour.count == 36 && supportsEyes }
    var isValid: Bool {
        guard id >= 0, [bounds.minX, bounds.minY, bounds.width, bounds.height].allSatisfy(\.isFinite),
              bounds.width > 0, bounds.height > 0, bounds.minX >= 0, bounds.minY >= 0,
              bounds.maxX <= 1.01, bounds.maxY <= 1.01 else { return false }
        return [leftEye, rightEye, contour, leftBrow, rightBrow, lips, innerLips, nose ?? []].allSatisfy {
            $0.count <= 256 && $0.allSatisfy { $0.x.isFinite && $0.y.isFinite && (-0.1...1.1).contains($0.x) && (-0.1...1.1).contains($0.y) }
        }
    }
    var supportsEyes: Bool { leftEye.count >= 4 && rightEye.count >= 4 }
    var supportsContour: Bool { contour.count >= 8 && supportsEyes }
    var supportsFolds: Bool { (nose?.count ?? 0) >= 3 && lips.count >= 5 && contour.count >= 8 && supportsEyes }
    var supportsMakeup: Bool { lips.count >= 5 }
    static func center(_ points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        return CGPoint(x: points.map(\.x).reduce(0, +) / CGFloat(points.count), y: points.map(\.y).reduce(0, +) / CGFloat(points.count))
    }
}

enum FaceMakeupColor: String, Codable, CaseIterable, Identifiable {
    case rose, coral, red, plum, peach
    var id: String { rawValue }
    var title: String {
        switch self { case .rose: return "ローズ"; case .coral: return "コーラル"; case .red: return "レッド"; case .plum: return "プラム"; case .peach: return "ピーチ" }
    }
    var components: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .rose: return (0.72, 0.20, 0.36)
        case .coral: return (0.95, 0.30, 0.22)
        case .red: return (0.78, 0.06, 0.12)
        case .plum: return (0.46, 0.12, 0.36)
        case .peach: return (0.96, 0.48, 0.32)
        }
    }
    var color: Color { let (r, g, b) = components; return Color(red: r, green: g, blue: b) }
    var ciColor: CIColor { let (r, g, b) = components; return CIColor(red: r, green: g, blue: b) }
}

enum PhotoHairColor: String, Codable, CaseIterable, Identifiable {
    case brown, copper, gold, pink, lavender, blue, silver
    var id: String { rawValue }
    var title: String {
        switch self { case .brown: return "ブラウン"; case .copper: return "カッパー"; case .gold: return "ゴールド"; case .pink: return "ピンク"; case .lavender: return "ラベンダー"; case .blue: return "ブルー"; case .silver: return "シルバー" }
    }
    var components: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .brown: return (0.44, 0.28, 0.18)
        case .copper: return (0.76, 0.30, 0.13)
        case .gold: return (0.78, 0.63, 0.32)
        case .pink: return (0.84, 0.32, 0.53)
        case .lavender: return (0.57, 0.39, 0.75)
        case .blue: return (0.23, 0.42, 0.75)
        case .silver: return (0.68, 0.70, 0.74)
        }
    }
    var color: Color { let (r,g,b) = components; return Color(red: r, green: g, blue: b) }
    var vector: CIVector { let (r,g,b) = components; return CIVector(x: r, y: g, z: b) }
}

struct PhotoFaceValues: Codable, Equatable {
    static let maximumStrength = 150.0
    var eyes = 0.0
    var contour = 0.0
    var skin = 0.0
    var lips = 0.0
    var blush = 0.0
    var folds = 0.0
    var lipColor = FaceMakeupColor.rose
    var blushColor = FaceMakeupColor.peach
    var skinBrightness = 0.0
    var skinWarmth = 0.0
    var hairBrightness = 0.0
    var hairTint = 0.0
    var hairShine = 0.0
    var hairColor = PhotoHairColor.brown
    var chinLength = 0.0
    var jawWidth = 0.0
    var browHeight = 0.0
    var noseWidth = 0.0
    var neckWrinkles = 0.0
    var foreheadWrinkles = 0.0
    var mascara = 0.0
    var lashes = 0.0
    var hairCoverage = 0.0
    var hairFeather = 0.0
    var hairIncludesBrows = false
    var hairIncludesBeard = false
    var isNeutral: Bool { PhotoFaceControl.allCases.filter(\.isIntensity).allSatisfy { self[keyPath: $0.keyPath] == 0 } }
    var normalized: Self {
        var value = self
        for control in PhotoFaceControl.allCases {
            let n = value[keyPath: control.keyPath]
            value[keyPath: control.keyPath] = n.isFinite ? min(control.range.upperBound, max(control.range.lowerBound, n)) : 0
        }
        return value
    }
}

// Missing values in older saved edits and presets mean “off”, never a lost edit.
extension PhotoFaceValues {
    enum CodingKeys: String, CodingKey { case eyes, contour, skin, lips, blush, folds, lipColor, blushColor, skinBrightness, skinWarmth, hairBrightness, hairTint, hairShine, hairColor, chinLength, jawWidth, browHeight, noseWidth, neckWrinkles, foreheadWrinkles, mascara, lashes, hairCoverage, hairFeather, hairIncludesBrows, hairIncludesBeard }
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        eyes = try c.decodeIfPresent(Double.self, forKey: .eyes) ?? 0
        contour = try c.decodeIfPresent(Double.self, forKey: .contour) ?? 0
        skin = try c.decodeIfPresent(Double.self, forKey: .skin) ?? 0
        lips = try c.decodeIfPresent(Double.self, forKey: .lips) ?? 0
        blush = try c.decodeIfPresent(Double.self, forKey: .blush) ?? 0
        folds = try c.decodeIfPresent(Double.self, forKey: .folds) ?? 0
        lipColor = try c.decodeIfPresent(FaceMakeupColor.self, forKey: .lipColor) ?? .rose
        blushColor = try c.decodeIfPresent(FaceMakeupColor.self, forKey: .blushColor) ?? .peach
        skinBrightness = try c.decodeIfPresent(Double.self, forKey: .skinBrightness) ?? 0
        skinWarmth = try c.decodeIfPresent(Double.self, forKey: .skinWarmth) ?? 0
        hairBrightness = try c.decodeIfPresent(Double.self, forKey: .hairBrightness) ?? 0
        hairTint = try c.decodeIfPresent(Double.self, forKey: .hairTint) ?? 0
        hairShine = try c.decodeIfPresent(Double.self, forKey: .hairShine) ?? 0
        hairColor = try c.decodeIfPresent(PhotoHairColor.self, forKey: .hairColor) ?? .brown
        chinLength = try c.decodeIfPresent(Double.self, forKey: .chinLength) ?? 0
        jawWidth = try c.decodeIfPresent(Double.self, forKey: .jawWidth) ?? 0
        browHeight = try c.decodeIfPresent(Double.self, forKey: .browHeight) ?? 0
        noseWidth = try c.decodeIfPresent(Double.self, forKey: .noseWidth) ?? 0
        neckWrinkles = try c.decodeIfPresent(Double.self, forKey: .neckWrinkles) ?? 0
        foreheadWrinkles = try c.decodeIfPresent(Double.self, forKey: .foreheadWrinkles) ?? 0
        mascara = try c.decodeIfPresent(Double.self, forKey: .mascara) ?? 0
        lashes = try c.decodeIfPresent(Double.self, forKey: .lashes) ?? 0
        hairCoverage = try c.decodeIfPresent(Double.self, forKey: .hairCoverage) ?? 0
        hairFeather = try c.decodeIfPresent(Double.self, forKey: .hairFeather) ?? 0
        hairIncludesBrows = try c.decodeIfPresent(Bool.self, forKey: .hairIncludesBrows) ?? false
        hairIncludesBeard = try c.decodeIfPresent(Bool.self, forKey: .hairIncludesBeard) ?? false
    }
    func scaled(by strength: Double) -> Self {
        var result = self
        let amount = strength.isFinite ? min(Self.maximumStrength, max(0, strength)) / 100 : 0
        for control in PhotoFaceControl.allCases where control.isIntensity { result[keyPath: control.keyPath] *= amount }
        return result.normalized
    }
}

struct PhotoFaceEdit: Codable, Equatable, Identifiable {
    let geometry: PhotoFaceGeometry
    var values = PhotoFaceValues()
    var id: Int { geometry.id }

    func changingValues(to proposed: PhotoFaceValues, using analyzed: PhotoFaceGeometry) -> Self {
        let next = proposed.normalized
        var updated = analyzed
        let changedHair = next.hairBrightness != values.hairBrightness || next.hairTint != values.hairTint ||
            next.hairShine != values.hairShine || next.hairColor != values.hairColor ||
            next.hairCoverage != values.hairCoverage || next.hairFeather != values.hairFeather ||
            next.hairIncludesBrows != values.hairIncludesBrows || next.hairIncludesBeard != values.hairIncludesBeard
        if changedHair { updated.hairRefinementVersion = 2 }
        else {
            updated.hairRefinementVersion = geometry.hairRefinementVersion
            updated.hairMask = geometry.hairMask
        }
        return Self(geometry: updated, values: next)
    }
}

enum PhotoFaceCategory: String, CaseIterable, Identifiable {
    case face, skin, makeup, hair
    var id: String { rawValue }
    var title: String {
        switch self { case .face: return "顔"; case .skin: return "肌"; case .makeup: return "メイク"; case .hair: return "髪" }
    }
}

enum PhotoFaceControl: String, CaseIterable, Identifiable {
    case eyes, contour, skin, folds, lips, blush, skinBrightness, skinWarmth, hairBrightness, hairTint, hairShine, chinLength, jawWidth, browHeight, noseWidth, neckWrinkles, foreheadWrinkles, mascara, lashes, hairCoverage, hairFeather
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mascara: return "マスカラ"; case .lashes: return "まつ毛"; case .hairCoverage: return "範囲"; case .hairFeather: return "境界ぼかし"
        case .eyes: return "目の大きさ"; case .contour: return "輪郭"; case .skin: return "なめらかさ"; case .lips: return "リップ"; case .blush: return "チーク"; case .folds: return "ほうれい線"
        case .skinBrightness: return "肌の明るさ"; case .skinWarmth: return "肌の色味"
        case .hairBrightness: return "髪の明るさ"; case .hairTint: return "髪色"; case .hairShine: return "髪のツヤ"
        case .chinLength: return "顎の長さ"; case .jawWidth: return "えらの幅"; case .browHeight: return "眉の高さ"; case .noseWidth: return "鼻の幅"; case .neckWrinkles: return "首のシワ"; case .foreheadWrinkles: return "額のシワ"
        }
    }
    var symbol: String {
        switch self { case .mascara, .lashes: return "eye"; case .hairCoverage: return "plus.magnifyingglass"; case .hairFeather: return "circle.dotted"; case .eyes: return "eye"; case .contour: return "face.smiling"; case .skin: return "sparkles"; case .lips: return "mouth"; case .blush: return "paintpalette"; case .folds, .neckWrinkles, .foreheadWrinkles: return "wand.and.stars"; case .skinBrightness, .hairBrightness: return "sun.max"; case .skinWarmth: return "thermometer.medium"; case .hairTint: return "paintpalette"; case .hairShine: return "sparkles"; case .chinLength, .browHeight: return "arrow.up.and.down"; case .jawWidth, .noseWidth: return "arrow.left.and.right" }
    }
    var keyPath: WritableKeyPath<PhotoFaceValues, Double> {
        switch self { case .mascara: return \.mascara; case .lashes: return \.lashes; case .hairCoverage: return \.hairCoverage; case .hairFeather: return \.hairFeather; case .eyes: return \.eyes; case .contour: return \.contour; case .skin: return \.skin; case .lips: return \.lips; case .blush: return \.blush; case .folds: return \.folds; case .skinBrightness: return \.skinBrightness; case .skinWarmth: return \.skinWarmth; case .hairBrightness: return \.hairBrightness; case .hairTint: return \.hairTint; case .hairShine: return \.hairShine; case .chinLength: return \.chinLength; case .jawWidth: return \.jawWidth; case .browHeight: return \.browHeight; case .noseWidth: return \.noseWidth; case .neckWrinkles: return \.neckWrinkles; case .foreheadWrinkles: return \.foreheadWrinkles }
    }
    var isIntensity: Bool { self != .hairCoverage && self != .hairFeather }
    var range: ClosedRange<Double> {
        if self == .hairCoverage { return -100...100 }; if self == .hairFeather { return 0...100 }
        return [.eyes, .contour, .skinBrightness, .skinWarmth, .hairBrightness, .chinLength, .jawWidth, .browHeight, .noseWidth].contains(self) ? -PhotoFaceValues.maximumStrength...PhotoFaceValues.maximumStrength : 0...PhotoFaceValues.maximumStrength }
    var isShape: Bool { [.eyes, .contour, .chinLength, .jawWidth, .browHeight, .noseWidth].contains(self) }
    var category: PhotoFaceCategory {
        switch self { case .eyes, .contour, .chinLength, .jawWidth, .browHeight, .noseWidth: return .face; case .skin, .folds, .skinBrightness, .skinWarmth, .neckWrinkles, .foreheadWrinkles: return .skin; case .lips, .blush, .mascara, .lashes: return .makeup; case .hairBrightness, .hairTint, .hairShine, .hairCoverage, .hairFeather: return .hair }
    }
    func supported(by face: PhotoFaceGeometry) -> Bool {
        switch self {
        case .eyes: return face.supportsEyes
        case .contour: return face.supportsContour
        case .skin: return face.contour.count >= 8
        case .lips: return face.supportsMakeup
        case .blush: return face.supportsMakeup && face.supportsEyes
        case .folds: return face.supportsFolds
        case .skinBrightness, .skinWarmth: return face.usesSkinProtection && face.skinMask != nil
        case .hairBrightness, .hairTint, .hairShine, .hairCoverage, .hairFeather: return face.hairMask != nil
        case .mascara, .lashes: return face.supportsDetailedShape && face.leftEye.count == 16 && face.rightEye.count == 16
        case .chinLength, .jawWidth: return face.supportsDetailedShape
        case .browHeight: return face.supportsDetailedShape && face.leftBrow.count >= 4 && face.rightBrow.count >= 4
        case .noseWidth: return face.supportsDetailedShape && (face.nose?.count ?? 0) >= 10
        case .neckWrinkles: return face.neckMask != nil
        case .foreheadWrinkles: return face.usesSkinProtection && face.skinMask != nil && face.hairMask != nil && face.leftBrow.count >= 4 && face.rightBrow.count >= 4
        }
    }
}

enum PhotoFaceAnalysis {
    private static let queue = DispatchQueue(label: "camera.face-retouch-analysis", qos: .userInitiated)
    // Accessed exclusively on queue. Model loading and inference never run on the UI thread.
    private static var engine: PhotoFaceMediaPipe?
    static func detect(_ image: UIImage) async throws -> [PhotoFaceGeometry] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                autoreleasepool {
                    do {
                        guard let source = PhotoRetouchRenderer.orientedSource(image) else { throw CocoaError(.fileReadCorruptFile) }
                        if engine == nil { engine = try PhotoFaceMediaPipe() }
                        let geometry = try engine!.detect(source)
                        continuation.resume(returning: geometry)
                    } catch { continuation.resume(throwing: error) }
                }
            }
        }
    }
}

enum PhotoFaceRenderer {
    static var canReshape: Bool { loaded.0 != nil && PhotoFaceDeformation.available }
    static var kernelDiagnostic: String { loaded.1 }
    private static let skinKernel: CIColorKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: "photoSkinDetail", fromMetalLibraryData: data)
    }()
    private static let naturalFoldKernel: CIColorKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: "photoNaturalFoldLift", fromMetalLibraryData: data)
    }()
    private static func colorKernel(_ name: String) -> CIColorKernel? {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: name, fromMetalLibraryData: data)
    }
    private static let skinToneKernel = colorKernel("photoSkinTone")
    private static let skinCoverageKernel = colorKernel("photoSkinCoverage")
    private static let cheekKernel = colorKernel("photoCheekColor")
    private static let hairToneKernel = colorKernel("photoHairTone")
    private static let neckKernel = colorKernel("photoNeckWrinkle")
    private static let foreheadKernel: CIKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? CIKernel(functionName: "photoForeheadWrinkle", fromMetalLibraryData: data)
    }()
    private static let foldKernel: CIColorKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: "photoFoldLift", fromMetalLibraryData: data)
    }()
    private static let loaded: (CIWarpKernel?, String) = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib") else { return (nil, "Metal library missing") }
        do { return (try CIWarpKernel(functionName: "photoFaceWarp", fromMetalLibraryData: Data(contentsOf: url)), "ready") }
        catch { return (nil, error.localizedDescription) }
    }()

    private static func point(_ p: CGPoint, in extent: CGRect) -> CGPoint {
        CGPoint(x: extent.minX + p.x * extent.width, y: extent.minY + p.y * extent.height)
    }
    private static func vector(_ p: CGPoint) -> CIVector { CIVector(x: p.x, y: p.y) }
    private static func deform(_ image: CIImage, center: CGPoint, radii: CGPoint, axis: CGPoint, amount: Double, mode: Int) throws -> CIImage {
        guard let warp = loaded.0 else { throw CocoaError(.featureUnsupported) }
        let padding = max(radii.x, radii.y) * 0.4
        guard let result = warp.apply(extent: image.extent,
            roiCallback: { _, rect in rect.insetBy(dx: -padding, dy: -padding) },
            image: image.clampedToExtent(), arguments: [vector(center), vector(radii), vector(axis), amount, Double(mode)]) else { throw CocoaError(.featureUnsupported) }
        return result.cropped(to: image.extent)
    }

    /// All geometry is normalized to bottom-left image coordinates.
    private static func mask(face: PhotoFaceGeometry, extent: CGRect, kind: PhotoFaceControl, strength: Double, source: CIImage? = nil, darkening: Bool = false) -> CIImage? {
        let scale = min(1, 1024 / max(extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded())), height = max(1, Int((extent.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        let size = CGSize(width: width, height: height)
        func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
        func polygon(_ points: [CGPoint], expanded: CGFloat = 0) {
            guard points.count >= 3 else { return }
            context.beginPath(); context.move(to: pt(points[0]))
            for point in points.dropFirst() { context.addLine(to: pt(point)) }
            context.closePath()
            if expanded > 0 { context.setLineWidth(expanded); context.setLineJoin(.round); context.drawPath(using: .fillStroke) }
            else { context.fillPath() }
        }
        context.setFillColor(gray: 0, alpha: 1); context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(gray: 1, alpha: 1)
        let faceWidth = face.bounds.width * size.width
        switch kind {
        case .skin:
            if face.usesSkinProtection { context.fill(CGRect(origin: .zero, size: size)) }
            else { polygon(face.contour) }
            context.setFillColor(gray: 0, alpha: 1); context.setStrokeColor(gray: 0, alpha: 1)
            for points in [face.leftEye, face.rightEye, face.lips] { polygon(points, expanded: faceWidth * 0.008) }
        case .skinBrightness, .skinWarmth:
            // The mesh oval ends partway up the forehead. Tone must follow the
            // segmented skin instead; only makeup/features are excluded here.
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(gray: 0, alpha: 1); context.setStrokeColor(gray: 0, alpha: 1)
            for points in [face.leftEye, face.rightEye, face.lips] { polygon(points, expanded: faceWidth * 0.002) }
        case .browHeight:
            context.setStrokeColor(gray: 1, alpha: 1)
            for points in [face.leftBrow, face.rightBrow, face.leftEye, face.rightEye] { polygon(points, expanded: faceWidth * 0.025) }
        case .foreheadWrinkles:
            guard kind.supported(by: face) else { return nil }
            let brows = [PhotoFaceGeometry.center(face.leftBrow), PhotoFaceGeometry.center(face.rightBrow)].map(pt).sorted { $0.x < $1.x }
            let length = max(1, hypot(brows[1].x - brows[0].x, brows[1].y - brows[0].y))
            let axis = CGPoint(x: (brows[1].x - brows[0].x) / length, y: (brows[1].y - brows[0].y) / length)
            let up = CGPoint(x: -axis.y, y: axis.x)
            let center = CGPoint(x: (brows[0].x + brows[1].x) / 2, y: (brows[0].y + brows[1].y) / 2)
            let browTop = (face.leftBrow + face.rightBrow).map(pt).map { ($0.x - center.x) * up.x + ($0.y - center.y) * up.y }.max() ?? 0
            func corner(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: center.x + axis.x * x + up.x * y, y: center.y + axis.y * x + up.y * y)
            }
            // The mesh's top point is not the hairline. Extend upward and let
            // connected skin and the expanded hair exclusion select the forehead.
            let points = [corner(-faceWidth * 0.52, browTop + faceWidth * 0.045),
                          corner(faceWidth * 0.52, browTop + faceWidth * 0.045),
                          corner(faceWidth * 0.52, faceWidth * 0.85),
                          corner(-faceWidth * 0.52, faceWidth * 0.85)]
            context.beginPath(); context.move(to: points[0])
            for p in points.dropFirst() { context.addLine(to: p) }; context.closePath(); context.fillPath()
        case .folds:
            guard face.supportsFolds, let nose = face.nose else { return nil }
            // Locate the two short creases from nose wings to mouth corners.
            // Work in the eye-line basis so the mask follows head tilt.
            let eyes = [PhotoFaceGeometry.center(face.leftEye), PhotoFaceGeometry.center(face.rightEye)].sorted { $0.x < $1.x }
            let left = pt(eyes[0]), right = pt(eyes[1])
            let distance = max(1, hypot(right.x - left.x, right.y - left.y))
            let axis = CGPoint(x: (right.x - left.x) / distance, y: (right.y - left.y) / distance)
            let down = CGPoint(x: axis.y, y: -axis.x)
            func horizontal(_ p: CGPoint) -> CGFloat { let p = pt(p); return p.x * axis.x + p.y * axis.y }
            func shifted(_ p: CGPoint, side: CGFloat, downAmount: CGFloat) -> CGPoint {
                CGPoint(x: p.x + axis.x * side + down.x * downAmount, y: p.y + axis.y * side + down.y * downAmount)
            }
            context.saveGState()
            context.beginPath(); context.move(to: pt(face.contour[0]))
            for p in face.contour.dropFirst() { context.addLine(to: pt(p)) }
            context.closePath(); context.clip()
            context.setStrokeColor(gray: 1, alpha: 1)
            context.setLineWidth(faceWidth * 0.065); context.setLineCap(.round)
            let noseOrdered = nose.sorted { horizontal($0) < horizontal($1) }
            let mouthOrdered = face.lips.sorted { horizontal($0) < horizontal($1) }
            for sign: CGFloat in [-1, 1] {
                let wing = pt(sign < 0 ? noseOrdered.first! : noseOrdered.last!)
                let corner = pt(sign < 0 ? mouthOrdered.first! : mouthOrdered.last!)
                let start = shifted(wing, side: sign * faceWidth * 0.025, downAmount: faceWidth * 0.025)
                let end = shifted(corner, side: sign * faceWidth * 0.07, downAmount: faceWidth * 0.055)
                let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                let curve = shifted(middle, side: sign * faceWidth * 0.035, downAmount: 0)
                context.beginPath(); context.move(to: start); context.addQuadCurve(to: end, control: curve); context.strokePath()
            }
            context.restoreGState()
            context.setFillColor(gray: 0, alpha: 1); context.setStrokeColor(gray: 0, alpha: 1)
            polygon(face.lips, expanded: faceWidth * 0.025)
            polygon(nose, expanded: faceWidth * 0.012)
        case .lips:
            polygon(face.lips)
            context.setFillColor(gray: 0, alpha: 1)
            polygon(face.innerLips)
        case .blush:
            let mouth = PhotoFaceGeometry.center(face.lips)
            for eye in [face.leftEye, face.rightEye] {
                let e = PhotoFaceGeometry.center(eye)
                let c = pt(CGPoint(x: e.x + (e.x - mouth.x) * 0.13, y: mouth.y + (e.y - mouth.y) * 0.48))
                let rx = faceWidth * 0.14, ry = face.bounds.height * size.height * 0.085
                context.fillEllipse(in: CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2))
            }
        default: return nil
        }
        guard let cg = context.makeImage() else { return nil }
        let feather = max(0.6, faceWidth * (kind == .blush ? 0.085 : (kind == .foreheadWrinkles ? 0.025 : (kind == .folds ? 0.017 : 0.008))))
        let local = CIImage(cgImage: cg).applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: feather])
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: strength, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: strength, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: strength, w: 0)])
        var result = local.transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat(width), y: extent.height / CGFloat(height)))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY)).cropped(to: extent)
        if kind == .foreheadWrinkles {
            guard let skin = PhotoSkinToneMask.fitted(face: face, extent: extent),
                  let hair = face.hairMask?.fitted(to: extent) else { return nil }
            let exclusion = hair.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: max(1, face.bounds.width * extent.width * 0.01)])
                .applyingFilter("CIColorInvert").cropped(to: extent)
            result = result.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: skin])
                .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: exclusion])
        } else if (kind == .skin || kind == .skinBrightness || kind == .skinWarmth), face.usesSkinProtection {
            guard var protection = PhotoSkinToneMask.fitted(face: face, extent: extent) else { return nil }
            // The same person's neck transitions into the facial region. Do not
            // apply this to an unassigned whole-image body/skin mask.
            if let neck = face.neckMask?.fitted(to: extent) {
                let continuation = neck.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0.65, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0.65, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0.65, w: 0)])
                protection = protection.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: continuation])
            }
            result = result.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: protection])
            if let source, let kernel = skinCoverageKernel {
                let local = source.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1, face.bounds.width * extent.width * 0.018)]).cropped(to: extent)
                let search = mask(face: face, extent: extent, kind: .browHeight, strength: 1) ?? CIImage(color: .black).cropped(to: extent)
                result = kernel.apply(extent: extent, arguments: [source, local, result, search, kind == .skin ? 1.0 : 0.0, darkening ? 1.0 : 0.0]) ?? result
            }
        } else if kind == .skin || kind == .folds || kind == .blush,
           let protection = face.skinMask?.fitted(to: extent) {
            // Apply confidence after feathering; feathering must not spread over hair or clothing.
            result = result.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: protection])
        }
        return result
    }

    static func apply(_ image: CIImage, edits: [PhotoFaceEdit], analysisSource: CIImage? = nil) throws -> CIImage {
        let evidence = analysisSource ?? image
        var output = image
        let extent = image.extent
        for edit in edits.sorted(by: { $0.id < $1.id }) {
            let face = edit.geometry, value = edit.values.normalized
            guard face.isValid, !value.isNeutral else { continue }
            let faceWidth = face.bounds.width * extent.width
            if face.usesSkinProtection && face.skinMask?.image == nil {
                throw CocoaError(.fileReadCorruptFile)
            }
            // Lift only locally darker, low-frequency folds. Fine texture and bright regions
            // are not blurred or replaced. The amount is bounded in the kernel.
            if value.folds > 0, face.supportsFolds {
                guard let kernel = face.usesSkinProtection ? naturalFoldKernel : foldKernel else { throw CocoaError(.featureUnsupported) }
                if let area = mask(face: face, extent: extent, kind: .folds, strength: value.folds / 100) {
                    let fine = output.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.8, faceWidth * 0.009)]).cropped(to: extent)
                    let broad = output.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(2, faceWidth * 0.05)]).cropped(to: extent)
                    guard let lifted = kernel.apply(extent: extent, arguments: [output, fine, broad, area]) else { throw CocoaError(.featureUnsupported) }
                    output = lifted
                }
            }
            if value.foreheadWrinkles > 0, PhotoFaceControl.foreheadWrinkles.supported(by: face) {
                guard let kernel = foreheadKernel,
                      let area = mask(face: face, extent: extent, kind: .foreheadWrinkles, strength: value.foreheadWrinkles / 100) else { throw CocoaError(.featureUnsupported) }
                let brows = [PhotoFaceGeometry.center(face.leftBrow), PhotoFaceGeometry.center(face.rightBrow)].sorted { $0.x < $1.x }
                let a = point(brows[0], in: extent), b = point(brows[1], in: extent)
                let length = max(1, hypot(b.x - a.x, b.y - a.y))
                let axis = CGPoint(x: (b.x - a.x) / length, y: (b.y - a.y) / length)
                let radius = max(1.5, faceWidth * 0.012)
                let fine = output.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.5, faceWidth * 0.0015)]).cropped(to: extent)
                guard let adjusted = kernel.apply(extent: extent, roiCallback: { _, r in r.insetBy(dx: -radius * 2, dy: -radius * 2) },
                    arguments: [output, fine, area, vector(axis), radius]) else { throw CocoaError(.featureUnsupported) }
                output = adjusted
            }
            // Skin and makeup are applied before warping, so they move with the facial features.
            if value.skin > 0, face.contour.count >= 8,
               let skinMask = mask(face: face, extent: extent, kind: .skin, strength: value.skin / 100 * 0.65, source: evidence) {
                if face.usesSkinProtection {
                    guard let kernel = skinKernel else { throw CocoaError(.featureUnsupported) }
                    let fine = output.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.5, faceWidth * 0.002)]).cropped(to: extent)
                    let broad = output.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1, faceWidth * 0.012)]).cropped(to: extent)
                    guard let skin = kernel.apply(extent: extent, arguments: [output, fine, broad, skinMask]) else { throw CocoaError(.featureUnsupported) }
                    output = skin
                } else {
                    // Preserve the appearance of edits saved with the previous renderer.
                    let soft = output.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.5, faceWidth * 0.006)]).cropped(to: extent)
                    output = soft.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: output, kCIInputMaskImageKey: skinMask])
                }
            }
            if value.skinBrightness != 0 || value.skinWarmth != 0 {
                guard face.usesSkinProtection, let kernel = skinToneKernel,
                      let area = mask(face: face, extent: extent, kind: .skinBrightness, strength: 1, source: evidence, darkening: value.skinBrightness < 0),
                      let adjusted = kernel.apply(extent: extent, arguments: [output, area, value.skinBrightness / 100, value.skinWarmth / 100]) else { throw CocoaError(.featureUnsupported) }
                output = adjusted
            }
            if value.hairBrightness != 0 || value.hairTint > 0 || value.hairShine > 0 {
                var headValues = value
                let separateFacialHair = (face.hairRefinementVersion ?? 0) >= 2
                if separateFacialHair { headValues.hairIncludesBrows = false; headValues.hairIncludesBeard = false }
                guard let area = PhotoHairRefinement.adjustedMask(face: face, source: evidence, values: headValues), let kernel = hairToneKernel,
                      let adjusted = kernel.apply(extent: extent, arguments: [output, area, value.hairBrightness / 100, value.hairTint / 100, value.hairShine / 100, value.hairColor.vector]) else { throw CocoaError(.featureUnsupported) }
                output = adjusted
                if separateFacialHair && (value.hairIncludesBrows || value.hairIncludesBeard) {
                    output = try PhotoHairRefinement.applyFacialTone(output, evidence: evidence, face: face, values: value)
                }
            }
            if value.neckWrinkles > 0, face.neckMask != nil {
                guard let area = face.neckMask?.fitted(to: extent), let kernel = neckKernel else { throw CocoaError(.fileReadCorruptFile) }
                let fine = output.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.5, faceWidth * 0.0015)]).cropped(to: extent)
                let broad = output.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1.5, faceWidth * 0.022)]).cropped(to: extent)
                guard let adjusted = kernel.apply(extent: extent, arguments: [output, fine, broad, area, value.neckWrinkles / 100]) else { throw CocoaError(.featureUnsupported) }
                output = adjusted
            }
            for (kind, amount, color) in [(PhotoFaceControl.lips, value.lips, value.lipColor), (.blush, value.blush, value.blushColor)] where amount > 0 && kind.supported(by: face) {
                // Keep the original 0…100 response. Above it, lip coverage
                // approaches full pigment without extrapolating a blend past 1.
                let coverage = kind == .lips ? min(amount, 100) / 100 * 0.85 + max(0, amount - 100) / 50 * 0.15 : amount / 100 * 0.55
                if let area = mask(face: face, extent: extent, kind: kind, strength: coverage) {
                    if kind == .blush {
                        let (r, g, b) = color.components
                        guard let kernel = cheekKernel, let colored = kernel.apply(extent: extent,
                            arguments: [output, area, CIVector(x: r, y: g, z: b)]) else { throw CocoaError(.featureUnsupported) }
                        output = colored
                    } else {
                        let colored = CIImage(color: color.ciColor).cropped(to: extent).applyingFilter("CIColorBlendMode", parameters: [kCIInputBackgroundImageKey: output])
                        output = colored.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: output, kCIInputMaskImageKey: area])
                    }
                }
            }
            if value.mascara > 0 || value.lashes > 0 {
                output = try PhotoLashRenderer.apply(output, face: face, values: value, analysisSource: analysisSource)
            }
            if face.supportsDetailedShape {
                output = try PhotoFaceDeformation.apply(output, face: face, values: value)
            } else {
            let eyes = [PhotoFaceGeometry.center(face.leftEye), PhotoFaceGeometry.center(face.rightEye)].sorted { $0.x < $1.x }
            let a = point(eyes[0], in: extent), b = point(eyes[1], in: extent)
            let length = max(1, hypot(b.x - a.x, b.y - a.y)), axis = CGPoint(x: (b.x - a.x) / length, y: (b.y - a.y) / length)
            let faceHeight = face.bounds.height * extent.height
            let down = CGPoint(x: axis.y, y: -axis.x)
            if face.supportsDetailedShape {
                if value.chinLength != 0 {
                    output = try deform(output, center: point(face.contour[18], in: extent),
                        radii: CGPoint(x: faceHeight * 0.28, y: faceWidth * 0.36), axis: down,
                        amount: value.chinLength / 100 * 0.23, mode: 2)
                }
                if value.jawWidth != 0 {
                    let chin = point(face.contour[18], in: extent)
                    let center = CGPoint(x: chin.x - down.x * faceHeight * 0.17, y: chin.y - down.y * faceHeight * 0.17)
                    output = try deform(output, center: center, radii: CGPoint(x: faceWidth * 0.64, y: faceHeight * 0.24), axis: axis,
                        amount: -value.jawWidth / 100 * 0.18, mode: 1)
                }
                if value.noseWidth != 0, PhotoFaceControl.noseWidth.supported(by: face), let nose = face.nose {
                    output = try deform(output, center: point(PhotoFaceGeometry.center(nose), in: extent),
                        radii: CGPoint(x: faceWidth * 0.22, y: faceHeight * 0.22), axis: axis,
                        amount: -value.noseWidth / 100 * 0.25, mode: 1)
                }
                if value.browHeight != 0, PhotoFaceControl.browHeight.supported(by: face) {
                    for brow in [face.leftBrow, face.rightBrow] {
                        let up = CGPoint(x: -down.x, y: -down.y)
                        output = try deform(output, center: point(PhotoFaceGeometry.center(brow), in: extent),
                            radii: CGPoint(x: faceHeight * 0.09, y: faceWidth * 0.23), axis: up,
                            amount: value.browHeight / 100 * 0.35, mode: 2)
                    }
                }
            }
            if value.eyes != 0, face.supportsEyes {
                for points in [face.leftEye, face.rightEye] {
                    let center = point(PhotoFaceGeometry.center(points), in: extent)
                    let eyeWidth = max(faceWidth * 0.12, ((points.map(\.x).max() ?? 0) - (points.map(\.x).min() ?? 0)) * extent.width)
                    output = try deform(output, center: center, radii: CGPoint(x: eyeWidth * 1.12, y: eyeWidth * 0.82), axis: axis, amount: value.eyes / 100 * 0.23, mode: 0)
                }
            }
            if value.contour != 0, face.supportsContour {
                let center = point(CGPoint(x: face.bounds.midX, y: face.bounds.minY + face.bounds.height * 0.36), in: extent)
                output = try deform(output, center: center, radii: CGPoint(x: faceWidth * 0.64, y: face.bounds.height * extent.height * 0.42), axis: axis, amount: value.contour / 100 * 0.24, mode: 1)
            }
            }
        }
        return output.cropped(to: extent)
    }
}
