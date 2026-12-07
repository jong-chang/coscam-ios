import UIKit
import CoreImage

/// Upper-lid makeup in original-image coordinates; applied before face deformation.
enum PhotoLashRenderer {
    static func apply(_ source: CIImage, face: PhotoFaceGeometry, values: PhotoFaceValues, analysisSource: CIImage? = nil) throws -> CIImage {
        guard values.mascara > 0 || values.lashes > 0 else { return source }
        guard let area = mask(face: face, extent: source.extent, values: values, source: analysisSource ?? source) else { return source }
        let ink = CIImage(color: CIColor(red: 0.10, green: 0.07, blue: 0.055)).cropped(to: source.extent)
        let toned = ink.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: source])
        return toned.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: source,kCIInputMaskImageKey:area])
    }
    static func mask(face: PhotoFaceGeometry, extent: CGRect, values: PhotoFaceValues, source: CIImage? = nil) -> CIImage? {
        guard face.supportsDetailedShape else { return nil }
        // Subpixel lashes need antialiasing even in a fit-to-screen preview.
        // Geometry thresholds must not remove an effect merely because it was resized.
        let scale = min(2, 4096 / max(extent.width,extent.height))
        let size = CGSize(width:max(1,(extent.width*scale).rounded()),height:max(1,(extent.height*scale).rounded()))
        // A small source probe locates the actual dark lash root outside the eye aperture.
        let probe = source.map { SourceProbe($0) }
        let format=UIGraphicsImageRendererFormat();format.scale=1
        let image=UIGraphicsImageRenderer(size:size,format:format).image { renderer in
            let c=renderer.cgContext
            c.setFillColor(UIColor.black.cgColor);c.fill(CGRect(origin:.zero,size:size))
            let eyes=[face.leftEye,face.rightEye]
            let widths=eyes.map { points -> CGFloat in
                guard points.count == 16 else { return 0 }
                return hypot((points[8].x-points[0].x)*size.width,(points[8].y-points[0].y)*size.height)
            }
            for (eyeIndex, eye) in eyes.enumerated() where eye.count == 16 {
                let points=eye.map { CGPoint(x:$0.x*size.width,y:(1-$0.y)*size.height) }
                let outer=points[0],inner=points[8],width=widths[eyeIndex]
                guard width>=4, width>=max(widths.max() ?? 0,1)*0.50 else { continue }
                let along=CGPoint(x:(inner.x-outer.x)/width,y:(inner.y-outer.y)/width)
                var up=CGPoint(x:along.y,y:-along.x);if up.y>0 { up=CGPoint(x:-up.x,y:-up.y) }
                func projection(_ p:CGPoint)->CGFloat { (p.x-outer.x)*up.x+(p.y-outer.y)*up.y }
                let open=((points.map(projection).max() ?? 0)-(points.map(projection).min() ?? 0))/width
                guard open>0.025 else { continue }
                let opening=min(1,max(0,(open-0.025)/0.095))
                let openness=opening*opening*(3-2*opening)
                let mascara=CGFloat(min(1.5,max(0,values.mascara/100)))*openness
                let lashes=CGFloat(min(1.5,max(0,values.lashes/100)))*openness
                let top=[0,15,14,13,12,11,10,9,8].map { points[$0] }
                let offsets: [CGFloat] = top.map { p in
                    guard let probe else { return width * 0.022 }
                    var best = width * 0.022, score = CGFloat.greatestFiniteMagnitude
                    for j in 0...6 {
                        let offset=width*(0.016+CGFloat(j)*0.006)
                        let candidate=CGPoint(x:(p.x+up.x*offset)/size.width,y:(p.y+up.y*offset)/size.height)
                        let cost=probe.brightness(candidate)+CGFloat(j)*0.008
                        if cost<score { score=cost;best=offset }
                    }
                    return best
                }
                let smoothed=offsets.indices.map { i -> CGFloat in
                    (offsets[max(0,i-1)]+offsets[i]*2+offsets[min(8,i+1)])/4
                }
                func lid(_ t:CGFloat)->CGPoint {
                    let f=min(7.999,max(0,t*8)),i=Int(f),fraction=f-CGFloat(i)
                    let offset=smoothed[i]+(smoothed[i+1]-smoothed[i])*fraction
                    return CGPoint(x:top[i].x+(top[i+1].x-top[i].x)*fraction+up.x*offset,y:top[i].y+(top[i+1].y-top[i].y)*fraction+up.y*offset)
                }
                if mascara>0 {
                    c.setLineCap(.round);c.setLineJoin(.round)
                    for i in 2..<32 {
                        let t=CGFloat(i)/40,taper=min(1,max(0,(0.80-t)/0.16))
                        c.setStrokeColor(UIColor(white:min(0.88,mascara*0.70)*taper,alpha:1).cgColor)
                        c.setLineWidth(width*(0.010+0.021*mascara)*taper)
                        c.beginPath();c.move(to:lid(t));c.addLine(to:lid(t+0.025));c.strokePath()
                    }
                    // Reinforce existing dark lashes above the lid, rather than painting
                    // a solid eyeshadow band. The source is always the unedited photograph.
                    if let probe {
                        for i in 2..<38 {
                            let t=CGFloat(i)/45,root=lid(t)
                            let light=probe.brightness(CGPoint(x:(root.x+up.x*width*0.24)/size.width,y:(root.y+up.y*width*0.24)/size.height))
                            for j in 1...7 {
                                let offset=width*CGFloat(j)*0.019
                                let p=CGPoint(x:root.x+up.x*offset,y:root.y+up.y*offset)
                                let dark=probe.brightness(CGPoint(x:p.x/size.width,y:p.y/size.height))
                                let contrast=min(1,max(0,(light-dark)/max(0.12,light)-0.13)*2.5)
                                guard contrast>0 else {continue}
                                c.setStrokeColor(UIColor(white:min(0.78,mascara*0.62)*contrast,alpha:1).cgColor)
                                c.setLineWidth(width*0.017)
                                c.beginPath();c.move(to:p);c.addLine(to:CGPoint(x:p.x+up.x*width*0.018,y:p.y+up.y*width*0.018));c.strokePath()
                            }
                        }
                    }
                }
                if lashes>0 {
                    // Deterministic taper/spacing keeps preview and export identical.
                    let contrast = (1...6).reduce(CGFloat(0)) { total,i in
                        guard let probe else {return total+0.5}
                        let p=lid(CGFloat(i)/8)
                        let skin=probe.brightness(CGPoint(x:(p.x+up.x*width*0.22)/size.width,y:(p.y+up.y*width*0.22)/size.height))
                        let root=probe.brightness(CGPoint(x:p.x/size.width,y:p.y/size.height))
                        return total+max(0,min(1,(skin-root)/max(0.12,skin)))
                    }/6
                    let density=0.65+0.35*min(1,contrast/0.45)
                    // Use normalized geometry, not preview pixels, for stable strand count.
                    let count=Int((26*density).rounded())
                    for i in 0..<count {
                        let t=0.035+CGFloat(i)/CGFloat(count-1)*0.77+sin(CGFloat(i)*4.13)*0.009,base=lid(t)
                        let shape=0.70+0.30*sin(CGFloat(i)*2.399+CGFloat(eyeIndex))
                        let taper=min(1,max(0.25,(0.94-t)/0.52))
                        let length=width*(0.06+0.21*min(1.25,lashes))*taper*shape
                        let fan=(t-0.78)*width*0.26*min(1.3,lashes)
                        let tip=CGPoint(x:base.x+up.x*length+along.x*fan,y:base.y+up.y*length+along.y*fan)
                        let bend1=CGPoint(x:base.x+up.x*length*0.48,y:base.y+up.y*length*0.48)
                        let bend2=CGPoint(x:base.x+up.x*length*0.94+along.x*fan*0.3,y:base.y+up.y*length*0.94+along.y*fan*0.3)
                        func curve(_ f:CGFloat)->CGPoint {
                            let a=1-f
                            return CGPoint(x:a*a*a*base.x+3*a*a*f*bend1.x+3*a*f*f*bend2.x+f*f*f*tip.x,
                                           y:a*a*a*base.y+3*a*a*f*bend1.y+3*a*f*f*bend2.y+f*f*f*tip.y)
                        }
                        c.setLineCap(.round)
                        for segment in 0..<12 {
                            let f=CGFloat(segment)/12, next=CGFloat(segment+1)/12
                            c.setStrokeColor(UIColor(white:min(0.93,lashes*0.83)*density*(1-0.65*f),alpha:1).cgColor)
                            c.setLineWidth(width*(0.007+0.009*min(1.3,lashes))*(1-f))
                            c.beginPath();c.move(to:curve(f));c.addLine(to:curve(next));c.strokePath()
                        }
                    }
                }
            }
        }
        guard let cg=image.cgImage else { return nil }
        var area=CIImage(cgImage:cg,options:[.colorSpace:NSNull()])
            .transformed(by:CGAffineTransform(scaleX:extent.width/size.width,y:extent.height/size.height))
            .transformed(by:CGAffineTransform(translationX:extent.minX,y:extent.minY))
            .applyingFilter("CIGaussianBlur",parameters:[kCIInputRadiusKey:max(0.15,face.bounds.width*extent.width*0.0007)])
            .cropped(to:extent)
        if let hair=face.hairMask?.fitted(to:extent,numeric:true) {
            let visible=hair.applyingFilter("CIColorInvert")
            area=area.applyingFilter("CIMultiplyCompositing",parameters:[kCIInputBackgroundImageKey:visible])
        }
        let aperture = UIGraphicsImageRenderer(size:size,format:format).image { r in
            let c=r.cgContext
            c.setFillColor(UIColor.white.cgColor);c.fill(CGRect(origin:.zero,size:size))
            c.setFillColor(UIColor.black.cgColor);c.setStrokeColor(UIColor.black.cgColor)
            c.setLineWidth(max(0.5,face.bounds.width*size.width*0.001));c.setLineJoin(.round)
            for eye in [face.leftEye,face.rightEye] where eye.count==16 {
                let pts=eye.map { CGPoint(x:$0.x*size.width,y:(1-$0.y)*size.height) }
                c.beginPath();c.move(to:pts[0]);for p in pts.dropFirst(){c.addLine(to:p)};c.closePath();c.drawPath(using:.fillStroke)
            }
        }
        let outside=CIImage(cgImage:aperture.cgImage!,options:[.colorSpace:NSNull()])
            .transformed(by:CGAffineTransform(scaleX:extent.width/size.width,y:extent.height/size.height))
            .transformed(by:CGAffineTransform(translationX:extent.minX,y:extent.minY))
        area=area.applyingFilter("CIMultiplyCompositing",parameters:[kCIInputBackgroundImageKey:outside])
        return area.cropped(to:extent)
    }
    private struct SourceProbe {
        let pixels: [UInt8]
        let width: Int
        let height: Int
        init(_ image: CIImage) {
            let factor=min(1,1536/max(image.extent.width,image.extent.height))
            width=max(1,Int(image.extent.width*factor));height=max(1,Int(image.extent.height*factor))
            let scaled=image.transformed(by:CGAffineTransform(translationX:-image.extent.minX,y:-image.extent.minY)).transformed(by:CGAffineTransform(scaleX:factor,y:factor))
            var bytes=[UInt8](repeating:0,count:width*height*4)
            CIContext(options:[.cacheIntermediates:false]).render(scaled,toBitmap:&bytes,rowBytes:width*4,bounds:CGRect(x:0,y:0,width:width,height:height),format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB))
            pixels=bytes
        }
        func brightness(_ p: CGPoint) -> CGFloat {
            let x=min(width-1,max(0,Int(p.x*CGFloat(width)))),y=min(height-1,max(0,Int((1-p.y)*CGFloat(height))))
            let i=(y*width+x)*4
            return (CGFloat(pixels[i])*0.2126+CGFloat(pixels[i+1])*0.7152+CGFloat(pixels[i+2])*0.0722)/255
        }
    }
}
