import UIKit
import CoreImage

extension PhotoHairRefinement {
    private static let facialToneKernel: CIColorKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"), let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: "photoFacialHairTone", fromMetalLibraryData: data)
    }()
    static func applyFacialTone(_ image: CIImage, evidence: CIImage, face: PhotoFaceGeometry, values: PhotoFaceValues) throws -> CIImage {
        let extent = image.extent, fw = face.bounds.width * extent.width
        guard let skin = face.skinMask?.fitted(to:extent,numeric:true), let kernel = facialToneKernel else { throw CocoaError(.featureUnsupported) }
        var output = image
        let fine = evidence.clampedToExtent().applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:max(0.5,fw*0.004)]).cropped(to:extent)
        let dark = evidence.clampedToExtent().applyingFilter("CIMorphologyMinimum",parameters:[kCIInputRadiusKey:max(1,fw*0.015)])
            .applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:max(0.5,fw*0.003)]).cropped(to:extent)
        for beard in [false,true] where beard ? values.hairIncludesBeard : values.hairIncludesBrows {
            let region = facialRegion(face:face,extent:extent,brows:!beard,beard:beard)
            guard var gate = facialHairMask(face:face,source:evidence,brows:!beard,beard:beard),
                  let weighted = facialSkinReferenceKernel?.apply(extent:extent,arguments:[evidence,skin,region]) else { throw CocoaError(.featureUnsupported) }
            if values.hairFeather > 0 {
                let radius = max(0.3,fw*0.012*values.hairFeather/100)
                let inner = region.clampedToExtent().applyingFilter("CIMorphologyMinimum",parameters:[kCIInputRadiusKey:radius])
                    .applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:radius*0.65]).cropped(to:extent)
                gate = gate.applyingFilter("CIMultiplyCompositing",parameters:[kCIInputBackgroundImageKey:inner])
            }
            let local = weighted.clampedToExtent().applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:max(1,fw*0.08)]).cropped(to:extent)
            let fallback = weighted.applyingFilter("CIAreaAverage",parameters:[kCIInputExtentKey:CIVector(cgRect:extent)]).clampedToExtent()
            guard let adjusted = kernel.apply(extent:extent,arguments:[output,evidence,fine,dark,local,fallback,gate,
                values.hairBrightness/100,values.hairTint/100,values.hairShine/100,values.hairColor.vector,values.hairCoverage/100]) else { throw CocoaError(.featureUnsupported) }
            output = adjusted
        }
        return output
    }
    private static let facialHairKernel: CIColorKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"), let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: "photoFacialHairCoverage", fromMetalLibraryData: data)
    }()
    private static let coverageKernel: CIColorKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"), let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: "photoHairCoverageAdjust", fromMetalLibraryData: data)
    }()
    private static let facialRefinementKernel: CIColorKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"), let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: "photoBeardRefinement", fromMetalLibraryData: data)
    }()
    private static let facialSkinReferenceKernel: CIColorKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"), let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: "photoHairSkinReference", fromMetalLibraryData: data)
    }()
    private static let beardSeedKernel: CIColorKernel? = {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"), let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: "photoBeardSeed", fromMetalLibraryData: data)
    }()
    static func adjustedMask(face: PhotoFaceGeometry, source: CIImage, values: PhotoFaceValues) -> CIImage? {
        guard var area = mask(face: face, source: source) else { return nil }
        let v = values.normalized, extent = source.extent
        // Move the confidence threshold, never grow opaque blocks into adjacent skin.
        if v.hairCoverage != 0 {
            guard let adjusted = coverageKernel?.apply(extent: extent, arguments: [area, v.hairCoverage / 100]) else { return nil }
            area = adjusted
        }
        if v.hairFeather > 0 {
            let radius = face.bounds.width * extent.width * 0.025 * v.hairFeather / 100
            let inside = area.clampedToExtent().applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: radius])
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius * 0.65]).cropped(to: extent)
            area = area.applyingFilter("CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: inside])
        }
        if v.hairIncludesBrows || v.hairIncludesBeard {
            guard let extra = facialHairMask(face: face, source: source, brows: v.hairIncludesBrows, beard: v.hairIncludesBeard) else { return nil }
            // Overlapping bangs and brows must not receive the color twice.
            area = area.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: extra])
        }
        return area.cropped(to: extent)
    }
    static func facialHairMask(face: PhotoFaceGeometry, source: CIImage, brows: Bool, beard: Bool) -> CIImage? {
        let extent = source.extent, fw = face.bounds.width * extent.width
        guard let skin = face.skinMask?.fitted(to: extent, numeric: true), let kernel = facialHairKernel else { return nil }
        let broad = source.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1, fw * 0.023)]).cropped(to: extent)
        let detail = source.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.5, fw * 0.004)]).cropped(to: extent)
        var result = CIImage(color: .black).cropped(to: extent)
        for isBeard in [false,true] where isBeard ? beard : brows {
            let region = facialRegion(face: face, extent: extent, brows: !isBeard, beard: isBeard)
            guard let strands = kernel.apply(extent: extent, arguments: [source, broad, detail, region, skin]),
                  let weighted = facialSkinReferenceKernel?.apply(extent: extent, arguments: [source, skin, region]) else { return nil }
            let reference = isBeard
                ? weighted.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: extent)]).clampedToExtent()
                : weighted.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1,fw * 0.085)]).cropped(to:extent)
            let density = strands.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1,fw * (isBeard ? 0.015 : 0.010))]).cropped(to: extent)
            var support = CIImage(color: .white).cropped(to:extent)
            if isBeard {
                let core = facialRegion(face:face,extent:extent,brows:false,beard:true,beardMargin:0)
                    .clampedToExtent().applyingFilter("CIMorphologyMinimum",parameters:[kCIInputRadiusKey:max(1,fw*0.015)]).cropped(to:extent)
                guard let seed = beardSeedKernel?.apply(extent:extent, arguments:[strands,density,source,reference,core]) else {return nil}
                support = seed.clampedToExtent().applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:max(1,fw*0.012)])
                    .applyingFilter("CIMorphologyMaximum",parameters:[kCIInputRadiusKey:max(1,fw*0.018)])
                    .applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:max(0.5,fw*0.007)]).cropped(to:extent)
            }
            guard var refined = facialRefinementKernel?.apply(extent: extent, arguments: [strands,density,source,reference,region,support,detail,isBeard ? 1.0 : 0.0]) else { return nil }
            if let hair = face.hairMask?.fitted(to:extent,numeric:true) {
                refined = refined.applyingFilter("CIMultiplyCompositing",parameters:[kCIInputBackgroundImageKey:hair.applyingFilter("CIColorInvert")])
            }
            result = result.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: refined])
        }
        return result.cropped(to:extent)
    }

    private static func facialRegion(face: PhotoFaceGeometry, extent: CGRect, brows: Bool, beard: Bool, beardMargin: CGFloat = 0.05) -> CIImage {
        let scale = min(1, 2048 / max(extent.width, extent.height)), size = CGSize(width: max(1, (extent.width * scale).rounded()), height: max(1, (extent.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let c = renderer.cgContext, fw = face.bounds.width * size.width
            c.setFillColor(UIColor.black.cgColor); c.fill(CGRect(origin: .zero, size: size))
            func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: (1-p.y) * size.height) }
            func polygon(_ pts: [CGPoint], expand: CGFloat = 0) {
                guard pts.count >= 3 else { return }
                c.beginPath(); c.move(to: point(pts[0])); for p in pts.dropFirst() { c.addLine(to: point(p)) }; c.closePath()
                c.setLineWidth(expand * 2); c.setLineJoin(.round); c.drawPath(using: expand > 0 ? .fillStroke : .fill)
            }
            if beard, face.supportsDetailedShape, let nose = face.nose, !nose.isEmpty {
                c.saveGState()
                // Follow the eye-line when the head is rolled. Only below the nose.
                let eyes = [PhotoFaceGeometry.center(face.leftEye), PhotoFaceGeometry.center(face.rightEye)].map(point).sorted { $0.x < $1.x }
                let dx = eyes[1].x-eyes[0].x, dy = eyes[1].y-eyes[0].y, length = max(1,hypot(dx,dy))
                let axis = CGPoint(x: dx/length,y: dy/length), down = CGPoint(x: -dy/length,y: dx/length)
                let n = nose.map(point).max { $0.x * down.x + $0.y * down.y < $1.x * down.x + $1.y * down.y }!
                func p(_ x: CGFloat,_ y: CGFloat)->CGPoint { CGPoint(x:n.x+axis.x*x+down.x*y,y:n.y+axis.y*x+down.y*y) }
                c.beginPath(); c.move(to:p(-fw,0)); c.addLine(to:p(fw,0)); c.addLine(to:p(fw,fw)); c.addLine(to:p(-fw,fw));c.closePath(); c.clip()
                // The visible beard can extend past the landmark contour. A soft
                // search margin avoids cutting it off; strand density still gates color.
                c.setFillColor(UIColor.white.cgColor); c.setStrokeColor(UIColor.white.cgColor)
                polygon(face.contour, expand: fw * beardMargin)
                c.restoreGState()
            }
            if brows {
                c.setFillColor(UIColor.white.cgColor); c.setStrokeColor(UIColor.white.cgColor)
                polygon(face.leftBrow, expand: fw * 0.015); polygon(face.rightBrow, expand: fw * 0.015)
            }
            c.setFillColor(UIColor.black.cgColor); c.setStrokeColor(UIColor.black.cgColor)
            polygon(face.lips, expand: fw * 0.025)
            polygon(face.nose ?? [], expand: fw * 0.012)
            polygon(face.leftEye, expand: fw * 0.022); polygon(face.rightEye, expand: fw * 0.022)
        }
        return CIImage(cgImage: image.cgImage!, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(scaleX: extent.width/size.width,y:extent.height/size.height))
            .transformed(by: CGAffineTransform(translationX:extent.minX,y:extent.minY))
            .applyingFilter("CIGaussianBlur", parameters:[kCIInputRadiusKey:max(0.3,face.bounds.width*extent.width*0.008)]).cropped(to:extent)
    }
}
