import SwiftUI
import Photos
import CoreImage
import CoreML
import Vision
import ImageIO
import UniformTypeIdentifiers

/// The estimated map is saved with the edit so reopening/export never changes its prediction.
struct PhotoDepthRaster: Codable, Equatable {
    let png: Data
    var image: CIImage? {
        guard png.count <= 4_194_304,
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
              (1...2048).contains(w), (1...2048).contains(h),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
    }
    func fitted(to extent: CGRect) -> CIImage? {
        guard let image else { return nil }
        return image.transformed(by: CGAffineTransform(scaleX: extent.width / image.extent.width, y: extent.height / image.extent.height))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY)).cropped(to: extent)
    }
}

struct PhotoDepthAdjustment: Codable, Equatable {
    var version = 1
    var model = "DepthAnythingV2SmallF16-cfef6f6"
    var depth: PhotoDepthRaster
    var person: PhotoDepthRaster
    var focus = 0.7 // Normalized inverse depth: far=0, near=1; never metres.
    var range = 0.12
    var amount = 0.0
    var protectPerson = true
    var subjectFocus: Double? = nil // Fixed face-plane reference; moving focus must release protection.
    // Missing in older edits: retain the original two-sided manual blur exactly.
    var backgroundOnly: Bool? = nil
    var normalized: Self {
        var value = self
        value.focus = focus.isFinite ? min(1, max(0, focus)) : 0.7
        value.range = range.isFinite ? min(0.5, max(0.02, range)) : 0.12
        value.amount = amount.isFinite ? min(100, max(0, amount)) : 0
        value.subjectFocus = subjectFocus.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        return value
    }
}

enum PhotoDepthAnalysis {
    enum AnalysisError: Error { case insufficientDepth }
    private static let queue = DispatchQueue(label: "camera.photo-depth-analysis", qos: .userInitiated)
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static var model: MLModel?
    static func prepare(_ image: UIImage) async throws -> PhotoDepthAdjustment {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                autoreleasepool {
                    do { continuation.resume(returning: try prepareNow(image)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        }
    }
    private static func prepareNow(_ image: UIImage) throws -> PhotoDepthAdjustment {
        guard let source = PhotoRetouchRenderer.orientedSource(image) else { throw CocoaError(.fileReadCorruptFile) }
        if model == nil {
            guard let url = Bundle.main.url(forResource: "DepthAnythingV2SmallF16", withExtension: "mlmodelc") else { throw CocoaError(.fileReadNoSuchFile) }
            let config = MLModelConfiguration()
            #if targetEnvironment(simulator)
            config.computeUnits = .cpuOnly
            #else
            config.computeUnits = .all
            #endif
            model = try MLModel(contentsOf: url, configuration: config)
        }
        guard let model, let shape = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint else { throw CocoaError(.featureUnsupported) }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, shape.pixelsWide, shape.pixelsHigh, kCVPixelFormatType_32BGRA,
                                        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw CocoaError(.coderInvalidValue) }
        let scaled = source.transformed(by: CGAffineTransform(scaleX: CGFloat(shape.pixelsWide) / source.extent.width,
                                                               y: CGFloat(shape.pixelsHigh) / source.extent.height))
        context.render(scaled, to: buffer, bounds: CGRect(x: 0, y: 0, width: shape.pixelsWide, height: shape.pixelsHigh), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": buffer]))
        guard let depthBuffer = output.featureValue(for: "depth")?.imageBufferValue else { throw CocoaError(.fileReadCorruptFile) }
        let raw = CIImage(cvPixelBuffer: depthBuffer, options: [.colorSpace: NSNull()])
        let width = Int(raw.extent.width), height = Int(raw.extent.height)
        var pixels = [Float](repeating: 0, count: width * height)
        context.render(raw, toBitmap: &pixels, rowBytes: width * 4, bounds: raw.extent, format: .Rf, colorSpace: nil)
        let sorted = pixels.filter(\.isFinite).sorted()
        guard sorted.count == pixels.count, !sorted.isEmpty else { throw CocoaError(.featureUnsupported) }
        let lo = sorted[sorted.count / 100], hi = sorted[min(sorted.count - 1, sorted.count * 99 / 100)]
        guard hi - lo > 0.0001 else { throw AnalysisError.insufficientDepth }
        // One fixed normalization for the photograph; no per-slider/per-export normalization.
        let normalized = raw.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: CGFloat(1 / (hi - lo)), y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: CGFloat(1 / (hi - lo)), y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: CGFloat(1 / (hi - lo)), y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: CGFloat(-lo / (hi - lo)), y: CGFloat(-lo / (hi - lo)), z: CGFloat(-lo / (hi - lo)), w: 0)])
        let depth = try encode(normalized)
        let segmentation = VNGeneratePersonSegmentationRequest()
        segmentation.qualityLevel = .accurate
        segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
        #if targetEnvironment(simulator)
        segmentation.usesCPUOnly = true
        #endif
        try VNImageRequestHandler(ciImage: source, options: [:]).perform([segmentation])
        guard let mask = segmentation.results?.first?.pixelBuffer else { throw CocoaError(.featureUnsupported) }
        let person = try encode(CIImage(cvPixelBuffer: mask, options: [.colorSpace: NSNull()]))
        var adjustment = PhotoDepthAdjustment(depth: depth, person: person)
        let faces = VNDetectFaceRectanglesRequest()
        #if targetEnvironment(simulator)
        faces.usesCPUOnly = true
        #endif
        try VNImageRequestHandler(ciImage: source, options: [:]).perform([faces])
        let face = faces.results?.max { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }
        let point = face.map { CGPoint(x: $0.boundingBox.midX, y: $0.boundingBox.midY) } ?? CGPoint(x: 0.5, y: 0.5)
        adjustment.focus = focus(in: adjustment, point: point)
        adjustment.subjectFocus = adjustment.focus
        return adjustment
    }
    static func encode(_ image: CIImage) throws -> PhotoDepthRaster {
        let size = image.extent
        let scale = min(1, 1024 / max(size.width, size.height))
        let reduced = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let width = Int(reduced.extent.width), height = Int(reduced.extent.height)
        var samples = [Float](repeating: 0, count: width * height)
        context.render(reduced, toBitmap: &samples, rowBytes: width * 4, bounds: reduced.extent, format: .Rf, colorSpace: nil)
        // A numerical map is not a photograph: Core Image's grayscale color conversion
        // would change the depth values. Encode the scalar samples directly as 16-bit PNG.
        let words = samples.map { UInt16((min(1, max(0, $0.isFinite ? $0 : 0)) * 65535).rounded()).bigEndian }
        let bytes = words.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16,
                               bytesPerRow: width * 2, space: CGColorSpaceCreateDeviceGray(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue).union(.byteOrder16Big),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw CocoaError(.fileWriteUnknown) }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, cg, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return PhotoDepthRaster(png: data as Data)
    }
    static func focus(in value: PhotoDepthAdjustment, point: CGPoint) -> Double {
        guard let image = value.depth.image else { return value.focus }
        let x = min(image.extent.width - 1, max(0, point.x * image.extent.width))
        let y = min(image.extent.height - 1, max(0, point.y * image.extent.height))
        let area = CGRect(x: floor(x) - 2, y: floor(y) - 2, width: 5, height: 5)
        var samples = [Float](repeating: 0, count: 25)
        context.render(image.clampedToExtent(), toBitmap: &samples, rowBytes: 20, bounds: area, format: .Rf, colorSpace: nil)
        let sorted = samples.filter(\.isFinite).sorted()
        return sorted.isEmpty ? value.focus : min(1, max(0, Double(sorted[sorted.count / 2])))
    }
}

enum PhotoDepthRenderer {
    private static func kernel(_ name: String) -> CIColorKernel? {
        guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib"), let data = try? Data(contentsOf: url) else { return nil }
        return try? CIColorKernel(functionName: name, fromMetalLibraryData: data)
    }
    private static let maskKernel = kernel("photoDepthMask")
    private static let backgroundMaskKernel = kernel("photoDepthBackgroundMask")
    private static let weightKernel = kernel("photoDepthWeight")
    private static let mergeKernel = kernel("photoDepthMerge")
    static func apply(_ image: CIImage, adjustment: PhotoDepthAdjustment?) throws -> CIImage {
        guard let adjustment, adjustment.amount > 0 else { return image }
        let value = adjustment.normalized, extent = image.extent
        let backgroundOnly = value.backgroundOnly == true
        let selectedMaskKernel = backgroundOnly ? backgroundMaskKernel : maskKernel
        guard value.version == 1, let depth = value.depth.fitted(to: extent), let person = value.person.fitted(to: extent),
              let selectedMaskKernel, let weightKernel, let mergeKernel,
              let amount = selectedMaskKernel.apply(extent: extent, arguments: [depth, person, value.focus, value.range, value.protectPerson ? 1.0 : 0.0, value.subjectFocus ?? value.focus]),
              let weighted = weightKernel.apply(extent: extent, arguments: [image, amount]) else { throw CocoaError(.fileReadCorruptFile) }
        // Normalized convolution excludes in-focus pixels from the background blur.
        // Four overlapping levels keep radius continuous instead of visible depth bands.
        var output = image
        for level in 1...4 {
            let radius = max(extent.width, extent.height) * 0.012 * value.amount / 100 * Double(level) / 4
            let blurred = weighted.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: extent)
            let coverage = amount.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: extent)
            guard let blended = mergeKernel.apply(extent: extent, arguments: [output, image, blurred, coverage, amount, Double(level)]) else { throw CocoaError(.featureUnsupported) }
            output = blended
        }
        return output
    }
}

struct PhotoDepthEditor: View {
    let asset: PHAsset
    let base: PhotoAdjustment
    let initial: PhotoDepthAdjustment?
    let onApply: (PhotoDepthAdjustment?) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var loader = RetouchedPhotoLoader()
    @State private var draft: PhotoDepthAdjustment?
    @State private var preparing = true
    @State private var failed = false
    @State private var before = false
    @State private var zoom: CGFloat = 1
    private func refresh() {
        var value = base; value.depth = before ? nil : draft
        let length = min(4096, 1600 * Double(zoom) * (PhotoCrop.saved(for: asset.localIdentifier)?.zoom ?? 1))
        let scale = min(1, length / Double(max(asset.pixelWidth, asset.pixelHeight)))
        loader.load(asset, size: CGSize(width: Double(asset.pixelWidth) * scale, height: Double(asset.pixelHeight) * scale), adjustment: value)
    }
    private func slider(_ title: String, key: WritableKeyPath<PhotoDepthAdjustment, Double>, range: ClosedRange<Double>, id: String) -> some View {
        VStack(spacing: 0) {
            HStack { Text(title); Spacer(); Text(String(format: "%.0f", (draft?[keyPath: key] ?? 0) * (key == \.amount ? 1 : 100))).monospacedDigit() }.font(.caption)
            Slider(value: Binding(get: { draft?[keyPath: key] ?? range.lowerBound }, set: {
                draft?[keyPath: key] = $0
                if key == \.focus { draft?.backgroundOnly = nil }
                before = false
            }), in: range)
                .accessibilityLabel(title).accessibilityIdentifier(id)
        }
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    if let image = loader.image {
                        ZoomablePhotoView(image: image, crop: PhotoRotation.displayedCrop(PhotoCrop.saved(for: asset.localIdentifier), turns: base.rotationTurns), onZoomEnd: { zoom = $0 }, onPoint: { point in
                            guard let value = draft, !preparing else { return }
                            draft?.focus = PhotoDepthAnalysis.focus(in: value, point: PhotoRotation.sourcePoint(point, turns: base.rotationTurns))
                            draft?.backgroundOnly = nil; before = false
                        })
                    }
                    if preparing { ProgressView("奥行きを読み込み中…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) }
                    if failed || !loader.error.isEmpty { Text(failed ? "奥行きを読み込めませんでした" : loader.error).font(.footnote).padding().background(.regularMaterial, in: Capsule()) }
                }
                .overlay(alignment: .topLeading) {
                    Button { before.toggle() } label: { Text(before ? "ぼけなし" : "補正後").font(.caption).padding(12).background(.ultraThinMaterial, in: Capsule()) }
                        .padding(10).accessibilityIdentifier("depth.compare")
                }
                VStack(spacing: 8) {
                    Text("ピントを残す場所をタップ").font(.caption).foregroundStyle(.secondary)
                    slider("ぼけの強さ", key: \.amount, range: 0...100, id: "depth.amount")
                    slider("ピント位置　遠い ↔ 近い", key: \.focus, range: 0...1, id: "depth.focus")
                    slider("ピント範囲", key: \.range, range: 0.02...0.5, id: "depth.range")
                    Toggle("人物を保護", isOn: Binding(get: { draft?.protectPerson ?? true }, set: { draft?.protectPerson = $0 })).font(.subheadline)
                    Text("元からぼけている部分を鮮明にする機能ではありません").font(.caption2).foregroundStyle(.secondary)
                }.padding(16).disabled(preparing || failed)
            }.background(.black).preferredColorScheme(.dark).tint(.yellow)
                .navigationTitle("背景ぼけ").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("キャンセル", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).accessibilityIdentifier("depth.cancel") }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("ぼけを解除", systemImage: "arrow.counterclockwise") { draft?.amount = 0; before = false }.labelStyle(.iconOnly).accessibilityIdentifier("depth.reset")
                        Button("適用", systemImage: "checkmark") { onApply((draft?.amount ?? 0) > 0 ? draft : nil); dismiss() }.labelStyle(.iconOnly)
                            .disabled(preparing || failed || loader.loading || !loader.error.isEmpty).accessibilityIdentifier("depth.apply")
                    }
                }
                .task {
                    draft = initial; refresh()
                    do {
                        if draft == nil {
                            let source = try await PhotoRetouchImages.image(for: asset, maximumDimension: 2048)
                            try Task.checkCancellation()
                            draft = try await PhotoDepthAnalysis.prepare(source)
                        }
                        try Task.checkCancellation(); preparing = false; refresh()
                    } catch is CancellationError { } catch { preparing = false; failed = true }
                }
                .onChange(of: draft) { _, _ in refresh() }
                .onChange(of: before) { _, _ in refresh() }
                .onChange(of: zoom) { _, _ in refresh() }
                .onDisappear { loader.cancel() }
        }
    }
}
