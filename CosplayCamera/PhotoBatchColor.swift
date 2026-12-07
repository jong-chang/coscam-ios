import Foundation
import CoreImage

/// A frozen reference look, valid only for the source color recipe it analyzed.
/// No face geometry, crop, or reference image is copied to another photograph.
struct PhotoColorMatch: Codable, Equatable {
    var version = 1
    let referenceID: String
    let red: Double
    let green: Double
    let blue: Double
    let source: PhotoColorSignature
    var isValid: Bool {
        version == 1 && [red, green, blue].allSatisfy { $0.isFinite && (0.25...4).contains($0) }
    }
    func apply(to image: CIImage) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: red, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: green, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: blue, w: 0)])
    }
}

struct PhotoColorSignature: Codable, Equatable {
    let automatic: Bool
    let filters: [PhotoAutoFilter]
    let controls: [Double]
    init(_ value: PhotoAdjustment) {
        automatic = value.automatic
        filters = value.automatic ? value.autoFilters : []
        controls = RetouchControl.allCases.map { value[keyPath: $0.keyPath] }
    }
}

/// Records intent, including setting a value equal to the first photo's value.
/// Untouched fields always come from each photo's own saved recipe.
struct PhotoColorPatch: Equatable {
    var value = PhotoAdjustment.original
    var controls: Set<RetouchControl> = []
    var automaticTouched = false
    var clearsMatch = false
    var matches: [String: PhotoColorMatch] = [:]
    var matchedIDs: Set<String> = []

    func applying(to base: PhotoAdjustment, id: String) -> PhotoAdjustment {
        var result = base
        for control in controls { result[keyPath: control.keyPath] = value[keyPath: control.keyPath] }
        if automaticTouched {
            result.automatic = value.automatic
            if !value.automatic { result.autoFilters = [] }
        }
        if clearsMatch { result.colorMatch = nil }
        if matchedIDs.contains(id) {
            if result.automatic, result.autoFilters.isEmpty, let match = matches[id] {
                result.autoFilters = match.source.filters
            }
            result.colorMatch = matches[id]
        }
        return result.normalized
    }
    mutating func touch(_ control: RetouchControl, number: Double) {
        controls.insert(control)
        value[keyPath: control.keyPath] = number
        invalidateMatches()
    }
    mutating func invalidateMatches() {
        clearsMatch = true; matches = [:]; matchedIDs = []
    }
    mutating func replaceColor(with recipe: PhotoAdjustment) {
        value = recipe; controls = Set(RetouchControl.allCases); automaticTouched = true
        invalidateMatches()
    }
}

struct PhotoLinearSamples {
    let width: Int
    let height: Int
    let rgba: [Float]
    init(width: Int, height: Int, rgba: [Float]) {
        self.width = width; self.height = height; self.rgba = rgba
    }
}

enum PhotoBatchColor {
    private static let queue = DispatchQueue(label: "camera.photo-color-match", qos: .userInitiated)
    static func analyze(reference: PhotoLinearSamples, source: PhotoLinearSamples,
                        referenceID: String, signature: PhotoColorSignature, faceRegions: [CGRect] = [], sourceFaceRegions: [CGRect] = []) async throws -> PhotoColorMatch {
        try await PhotoRenderWork.run(on: queue) { work in
            let result = try estimate(reference: reference, source: source, referenceID: referenceID, signature: signature, faceRegions: faceRegions, sourceFaceRegions: sourceFaceRegions)
            try work.checkCancellation()
            return result
        }
    }
    enum Skip: String, Error {
        case framing = "構図が異なる写真"
        case insufficient = "比較できる範囲が少ない写真"
        case mixed = "場所ごとに光が異なる写真"
        case excessive = "補正が大きすぎる写真"
        case highlights = "白飛びが増える写真"
        case smallFace = "顔が小さく確認できない写真"
    }
    private struct Patch {
        let x: Int
        let y: Int
        let a: [Double]
        let b: [Double]
        var ratio: [Double] { zip(a, b).map { log2($0 / $1) } }
        var referenceLuma: Double { log2(luma(a)) }
        var sourceLuma: Double { log2(luma(b)) }
    }
    private static func luma(_ rgb: [Double]) -> Double { rgb[0] * 0.2126 + rgb[1] * 0.7152 + rgb[2] * 0.0722 }
    private static func median(_ numbers: [Double]) -> Double {
        let v = numbers.sorted(); return v.isEmpty ? 0 : v[v.count / 2]
    }
    private static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        let ma = a.reduce(0,+) / Double(a.count), mb = b.reduce(0,+) / Double(b.count)
        var aa = 0.0, bb = 0.0, ab = 0.0
        for (x,y) in zip(a,b) { aa += pow(x-ma,2); bb += pow(y-mb,2); ab += (x-ma)*(y-mb) }
        return aa > 0 && bb > 0 ? ab / sqrt(aa*bb) : 0
    }
    private static func average(_ image: PhotoLinearSamples, x: Int, y: Int, radius: Int = 2) -> [Double]? {
        guard x >= radius, y >= radius, x + radius < image.width, y + radius < image.height else { return nil }
        var sum = [Double](repeating: 0, count: 3), ys: [Double] = []
        for yy in (y-radius)...(y+radius) {
            for xx in (x-radius)...(x+radius) {
                let i = (yy * image.width + xx) * 4
                let rgb = (0..<3).map { Double(image.rgba[i+$0]) }
                guard rgb.allSatisfy({ $0.isFinite && $0 > 0.006 && $0 < 0.82 }) else { return nil }
                for c in 0..<3 { sum[c] += rgb[c] }
                ys.append(luma(rgb))
            }
        }
        let n = Double(ys.count)
        sum = sum.map { $0 / n }
        let mean = luma(sum)
        let variation = sqrt(ys.reduce(0) { $0 + pow($1-mean,2) } / n) / mean
        return variation < 0.28 ? sum : nil
    }
    static func estimate(reference: PhotoLinearSamples, source: PhotoLinearSamples,
                         referenceID: String, signature: PhotoColorSignature, faceRegions: [CGRect] = [], sourceFaceRegions: [CGRect] = []) throws -> PhotoColorMatch {
        guard reference.width == source.width, reference.height == source.height,
              reference.width >= 64, reference.height >= 64,
              reference.rgba.count == reference.width * reference.height * 4,
              source.rgba.count == source.width * source.height * 4 else { throw Skip.framing }
        // Registration is bounded to a small translation. Larger movement is not
        // treated as a global white-balance change.
        var best: [Patch] = [], bestCorrelation = -1.0, shiftX = 0, shiftY = 0
        let shiftLimit = max(3, min(8, reference.width / 64))
        for dy in -shiftLimit...shiftLimit {
            for dx in -shiftLimit...shiftLimit {
                var patches: [Patch] = []
                for y in 0..<14 {
                    for x in 0..<14 {
                        let px = (x+1) * reference.width / 15, py = (y+1) * reference.height / 15
                        if let a = average(reference, x: px, y: py), let b = average(source, x: px+dx, y: py+dy) {
                            patches.append(.init(x:x,y:y,a:a,b:b))
                        }
                    }
                }
                guard patches.count >= 40 else { continue }
                let score = correlation(patches.map(\.referenceLuma), patches.map(\.sourceLuma))
                if score > bestCorrelation { bestCorrelation = score; best = patches; shiftX = dx; shiftY = dy }
            }
        }
        guard best.count >= 40 else { throw Skip.insufficient }
        guard bestCorrelation >= 0.90 else { throw Skip.framing }
        let spread = best.map(\.referenceLuma)
        guard (spread.max() ?? 0) - (spread.min() ?? 0) > 0.5 else { throw Skip.insufficient }
        let regions = Set(best.map { ($0.x < 7 ? 0 : 1) + ($0.y < 7 ? 0 : 2) })
        guard regions.count == 4 else { throw Skip.insufficient }
        let fit = best.filter { ($0.x + $0.y) % 2 == 0 }, held = best.filter { ($0.x + $0.y) % 2 != 0 }
        guard fit.count >= 20, held.count >= 20 else { throw Skip.insufficient }
        let logs = (0..<3).map { c in median(fit.map { $0.ratio[c] }) }
        let gains = logs.map { pow(2,$0) }
        let ev = median(fit.map { log2(luma($0.a) / luma($0.b)) })
        guard abs(ev) <= 1.0, logs.allSatisfy({ abs($0-ev) <= 0.50 }) else { throw Skip.excessive }
        let residuals = held.map { p in (0..<3).map { abs(p.ratio[$0]-logs[$0]) }.max() ?? 0 }
        guard median(residuals) < 0.055, residuals.sorted()[residuals.count * 9 / 10] < 0.14 else { throw Skip.mixed }
        for region in 0..<4 {
            let local = best.filter { ($0.x < 7 ? 0 : 1) + ($0.y < 7 ? 0 : 2) == region }
            guard local.count >= 6 else { throw Skip.insufficient }
            for c in 0..<3 { guard abs(median(local.map { $0.ratio[c] })-logs[c]) < 0.12 else { throw Skip.mixed } }
        }
        // A small face must not vanish into whole-frame outlier rejection.
        // Regions use top-left normalized coordinates; they never define skin color.
        let checks = faceRegions.map { ($0, false) } + sourceFaceRegions.map { ($0, true) }
        for (face, fromSource) in checks {
            let inner = face.insetBy(dx: face.width * 0.18, dy: face.height * 0.18)
            guard inner.width * Double(reference.width) >= 8, inner.height * Double(reference.height) >= 8 else { throw Skip.smallFace }
            var local: [[Double]] = []
            var positions: Set<Int> = []
            for y in 0..<7 {
                for x in 0..<7 {
                    let px = Int((inner.minX + inner.width * (Double(x)+0.5)/7) * Double(reference.width)) - (fromSource ? shiftX : 0)
                    let py = Int((inner.minY + inner.height * (Double(y)+0.5)/7) * Double(reference.height)) - (fromSource ? shiftY : 0)
                    guard positions.insert(py * reference.width + px).inserted else { continue }
                    if let a = average(reference, x:px, y:py, radius:1), let b = average(source, x:px+shiftX, y:py+shiftY, radius:1) {
                        local.append(zip(a,b).map { log2($0/$1) })
                    }
                }
            }
            guard local.count >= 12 else { throw Skip.insufficient }
            let errors = local.map { p in (0..<3).map { abs(p[$0]-logs[$0]) }.max() ?? 0 }.sorted()
            guard median(errors) < 0.08, errors[errors.count*9/10] < 0.15 else { throw Skip.mixed }
        }
        // Check held-out improvement and newly clipped pixels, rather than
        // silently clamping a large inferred cast and reporting success.
        let before = held.reduce(0) { s,p in s + p.ratio.reduce(0) { $0 + abs($1) } } / Double(held.count * 3)
        let after = held.reduce(0) { s,p in s + (0..<3).reduce(0) { $0 + abs(p.ratio[$1]-logs[$1]) } } / Double(held.count * 3)
        guard before < 0.035 || after < before * 0.6 else { throw Skip.mixed }
        var newClips = 0, pixels = 0
        for i in stride(from:0,to:source.rgba.count,by:4) {
            let rgb = (0..<3).map { Double(source.rgba[i+$0]) }
            guard rgb.allSatisfy(\.isFinite) else { throw Skip.insufficient }
            pixels += 1
            if rgb.max()! < 0.98 && (0..<3).contains(where: { rgb[$0]*gains[$0] > 1 }) { newClips += 1 }
        }
        guard Double(newClips) / Double(max(1,pixels)) <= 0.005 else { throw Skip.highlights }
        return .init(referenceID: referenceID, red:gains[0], green:gains[1], blue:gains[2], source:signature)
    }
}
