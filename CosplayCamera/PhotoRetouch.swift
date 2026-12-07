import SwiftUI
import Photos
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import OSLog
import Vision

struct PhotoAdjustment: Codable, Equatable {
    var automatic = false
    var autoFilters: [PhotoAutoFilter] = []
    var exposure = 0.0
    var contrast = 0.0
    var saturation = 0.0
    var warmth = 0.0
    var tint = 0.0
    var shadows = 0.0
    var highlights = 0.0
    // Optional storage preserves older adjustment files without migration.
    var noiseReductionAmount: Double? = nil
    var noiseReduction: Double {
        get { noiseReductionAmount ?? 0 }
        set { noiseReductionAmount = newValue == 0 ? nil : newValue }
    }
    var faces: [PhotoFaceEdit]? = nil
    var depth: PhotoDepthAdjustment? = nil
    var colorMatch: PhotoColorMatch? = nil
    var rotationQuarterTurns: Int? = nil
    var rotationTurns: Int { PhotoRotation.turns(rotationQuarterTurns ?? 0) }
    static let original = PhotoAdjustment()
    var isOriginal: Bool { self == .original }
    var normalized: Self {
        var value = self
        value.rotationQuarterTurns = rotationTurns == 0 ? nil : rotationTurns
        for control in RetouchControl.allCases {
            let number = value[keyPath: control.keyPath]
            value[keyPath: control.keyPath] = number.isFinite ? min(control.range.upperBound, max(control.range.lowerBound, number)) : 0
        }
        let edits = (value.faces ?? []).filter { $0.geometry.isValid }.map {
            PhotoFaceEdit(geometry: $0.geometry, values: $0.values.normalized)
        }.filter { !$0.values.isNeutral }
        value.faces = edits.isEmpty ? nil : edits
        value.depth = value.depth.flatMap { $0.normalized.amount > 0 ? $0.normalized : nil }
        if let match = value.colorMatch, !match.isValid || match.source != PhotoColorSignature(value) { value.colorMatch = nil }
        return value
    }
}

enum RetouchControl: String, CaseIterable, Identifiable {
    case exposure, contrast, saturation, warmth, tint, shadows, highlights, noiseReduction
    var id: String { rawValue }
    var title: String {
        switch self {
        case .exposure: return "明るさ"
        case .contrast: return "コントラスト"
        case .saturation: return "彩度"
        case .warmth: return "色温度"
        case .tint: return "色かぶり"
        case .shadows: return "シャドウ"
        case .highlights: return "ハイライト"
        case .noiseReduction: return "ノイズ低減"
        }
    }
    var symbol: String {
        switch self {
        case .exposure: return "sun.max"
        case .contrast: return "circle.lefthalf.filled"
        case .saturation: return "drop.halffull"
        case .warmth: return "thermometer.medium"
        case .tint: return "paintpalette"
        case .shadows: return "circle.bottomhalf.filled"
        case .highlights: return "circle.tophalf.filled"
        case .noiseReduction: return "aqi.medium"
        }
    }
    var range: ClosedRange<Double> { self == .exposure ? -2...2 : self == .noiseReduction ? 0...100 : -100...100 }
    var keyPath: WritableKeyPath<PhotoAdjustment, Double> {
        switch self {
        case .exposure: return \.exposure
        case .contrast: return \.contrast
        case .saturation: return \.saturation
        case .warmth: return \.warmth
        case .tint: return \.tint
        case .shadows: return \.shadows
        case .highlights: return \.highlights
        case .noiseReduction: return \.noiseReduction
        }
    }
    func label(_ value: Double) -> String {
        self == .exposure ? String(format: "%+.1f", value) : String(format: self == .noiseReduction ? "%.0f" : "%+.0f", value)
    }
}

enum RetouchPreset: String, CaseIterable, Identifiable {
    case original, vivid, soft, warm, cool, mono
    var id: String { rawValue }
    var title: String {
        switch self {
        case .original: return "元の色"
        case .vivid: return "鮮やか"
        case .soft: return "ソフト"
        case .warm: return "ウォーム"
        case .cool: return "クール"
        case .mono: return "モノクロ"
        }
    }
    var color: Color {
        switch self {
        case .original: return .gray
        case .vivid: return .pink
        case .soft: return .mint
        case .warm: return .orange
        case .cool: return .cyan
        case .mono: return .white
        }
    }
    var adjustment: PhotoAdjustment {
        switch self {
        case .original: return .original
        case .vivid: return .init(contrast: 18, saturation: 25)
        case .soft: return .init(exposure: 0.15, contrast: -14, saturation: -8, shadows: 18)
        case .warm: return .init(saturation: 8, warmth: 32)
        case .cool: return .init(contrast: 8, warmth: -30)
        case .mono: return .init(contrast: 16, saturation: -100)
        }
    }
}

/// Only editing instructions are saved. PHAssets and their RAW originals are never changed.
@MainActor final class PhotoRetouchStore: ObservableObject {
    static let shared = PhotoRetouchStore()
    @Published private(set) var edits: [String: PhotoAdjustment] = [:]
    private let file: URL
    private(set) var loadFailed = false
    init(file: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("photo-adjustments.json")) {
        self.file = file
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                let saved = try JSONDecoder().decode([String: PhotoAdjustment].self, from: Data(contentsOf: file))
                edits = saved.mapValues(\.normalized)
            } catch { loadFailed = true }
        }
    }
    func adjustment(for id: String) -> PhotoAdjustment { edits[id] ?? .original }
    func apply(_ adjustment: PhotoAdjustment, to ids: Set<String>) throws {
        guard !ids.isEmpty else { return }
        guard !loadFailed else { throw CocoaError(.fileReadCorruptFile) }
        var next = edits
        let value = adjustment.normalized
        for id in ids { next[id] = value.isOriginal ? nil : value }
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        edits = next
    }
    func apply(_ values: [String: PhotoAdjustment]) throws {
        guard !loadFailed else { throw CocoaError(.fileReadCorruptFile) }
        var next = edits
        for (id, adjustment) in values {
            let value = adjustment.normalized
            next[id] = value.isOriginal ? nil : value
        }
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        edits = next
    }
}

enum PhotoRetouchRenderer {
    private static let queue = DispatchQueue(label: "camera.photo-retouch", qos: .userInitiated)
    private static let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private static let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: linearSpace])
    static func orientedSource(_ image: UIImage) -> CIImage? {
        let source: CIImage
        if let cg = image.cgImage { source = CIImage(cgImage: cg) }
        else if let ci = image.ciImage { source = ci }
        else { return nil }
        let orientation: CGImagePropertyOrientation
        switch image.imageOrientation {
        case .up: orientation = .up
        case .down: orientation = .down
        case .left: orientation = .left
        case .right: orientation = .right
        case .upMirrored: orientation = .upMirrored
        case .downMirrored: orientation = .downMirrored
        case .leftMirrored: orientation = .leftMirrored
        case .rightMirrored: orientation = .rightMirrored
        @unknown default: orientation = .up
        }
        return source.oriented(orientation)
    }
    static func automaticFilters(_ image: UIImage) async throws -> [PhotoAutoFilter] {
        try await PhotoRenderWork.run(on: queue) { work in
            guard let source = orientedSource(image) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let filters = source.autoAdjustmentFilters(options: [.enhance: true, .redEye: false, .crop: false, .level: false])
            let saved = filters.compactMap { filter -> PhotoAutoFilter? in
                do { return try PhotoAutoFilter(filter) }
                catch {
                    Logger(subsystem: "jp.motoki.cosplaycamera", category: "retouch").error("Unsupported automatic filter: \(filter.name, privacy: .public)")
                    return nil
                }
            }
            try work.checkCancellation()
            if !filters.isEmpty && saved.isEmpty { throw CocoaError(.featureUnsupported) }
            return saved
        }
    }
    static func colorStage(_ source: CIImage, adjustment value: PhotoAdjustment) throws -> CIImage {
        var output = source
        // Process only the photo being edited; camera capture is untouched.
        // Denoise before tonal/face edits so newly drawn detail stays crisp.
        if value.noiseReduction > 0 {
            output = output.clampedToExtent().applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": 0.08 * value.noiseReduction / 100,
                "inputSharpness": 0.0]).cropped(to: source.extent)
        }
        if value.automatic {
            for spec in value.autoFilters {
                guard let filter = spec.makeFilter() else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                filter.setValue(output, forKey: kCIInputImageKey)
                guard let result = filter.outputImage else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                output = result
            }
        }
        if value.exposure != 0 {
            output = output.applyingFilter("CIExposureAdjust", parameters: ["inputEV": value.exposure])
        }
        if value.warmth != 0 || value.tint != 0 {
            output = output.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500 + value.warmth * 30, y: value.tint * 0.5),
                "inputTargetNeutral": CIVector(x: 6500, y: 0)])
        }
        if value.shadows != 0 || value.highlights != 0 {
            output = output.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputShadowAmount": value.shadows / 100,
                "inputHighlightAmount": 1 + value.highlights / 100])
        }
        if value.contrast != 0 || value.saturation != 0 {
            output = output.applyingFilter("CIColorControls", parameters: [
                "inputContrast": 1 + value.contrast / 200,
                "inputSaturation": 1 + value.saturation / 100])
        }
        if let match = value.colorMatch, match.isValid, match.source == PhotoColorSignature(value) {
            output = match.apply(to: output)
        }
        return output.cropped(to: source.extent)
    }
    static func linearSamples(_ image: UIImage, adjustment: PhotoAdjustment, size: CGSize) async throws -> PhotoLinearSamples {
        try await PhotoRenderWork.run(on: queue) { work in
            guard let source = orientedSource(image), size.width >= 64, size.height >= 64 else { throw CocoaError(.fileReadCorruptFile) }
            let ratio = source.extent.width / source.extent.height
            guard abs(ratio / (size.width / size.height) - 1) < 0.02 else { throw PhotoBatchColor.Skip.framing }
            let colored = try colorStage(source, adjustment: adjustment.normalized)
            let origin = colored.transformed(by: CGAffineTransform(translationX: -source.extent.minX, y: -source.extent.minY))
            let width = Int(size.width), height = Int(size.height)
            let scale = CGFloat(height) / source.extent.height
            let aspect = (CGFloat(width) / source.extent.width) / scale
            let output = origin.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey:scale,kCIInputAspectRatioKey:aspect])
            var pixels = [Float](repeating: 0, count: width * height * 4)
            context.render(output, toBitmap: &pixels, rowBytes: width * 16,
                           bounds: CGRect(x:0,y:0,width:width,height:height), format: .RGBAf, colorSpace: linearSpace)
            try work.checkCancellation()
            return PhotoLinearSamples(width: width, height: height, rgba: pixels)
        }
    }
    static func faceRegions(_ image: UIImage) async throws -> [CGRect] {
        try await PhotoRenderWork.run(on: queue) { work in
            guard let source = orientedSource(image) else { throw CocoaError(.fileReadCorruptFile) }
            let request = VNDetectFaceRectanglesRequest()
            #if targetEnvironment(simulator)
            request.usesCPUOnly = true
            #endif
            try VNImageRequestHandler(ciImage: source, options: [:]).perform([request])
            try work.checkCancellation()
            return (request.results ?? []).filter { $0.confidence >= 0.5 }.map {
                let r = $0.boundingBox
                return CGRect(x:r.minX,y:1-r.maxY,width:r.width,height:r.height)
            }
        }
    }
    static func render(_ image: UIImage, adjustment: PhotoAdjustment, maximumDimension: CGFloat? = nil) async throws -> UIImage {
        if adjustment.normalized.isOriginal { return image }
        return try await PhotoRenderWork.run(on: queue) { work in
            guard let source = orientedSource(image) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let value = adjustment.normalized
            var output = try colorStage(source, adjustment: value)
            try work.checkCancellation()
            if (value.faces ?? []).contains(where: { $0.values.mascara > 0 || $0.values.lashes > 0 }) {
                // New lash edits follow the same depth of field as the face.
                output = try PhotoFaceRenderer.apply(output, edits: value.faces ?? [], analysisSource: value.noiseReduction > 0 ? source : nil)
                try work.checkCancellation()
                output = try PhotoDepthRenderer.apply(output, adjustment: value.depth)
            } else {
                output = try PhotoDepthRenderer.apply(output, adjustment: value.depth)
                try work.checkCancellation()
                output = try PhotoFaceRenderer.apply(output, edits: value.faces ?? [], analysisSource: value.noiseReduction > 0 ? source : nil)
            }
            try work.checkCancellation()
            // Normalize EXIF once, edit in original coordinates, then rotate pixels.
            switch value.rotationTurns {
            case 1: output = output.oriented(.right)
            case 2: output = output.oriented(.down)
            case 3: output = output.oriented(.left)
            default: break
            }
            var renderExtent = output.extent
            // Denoise at source resolution; reduce only the final rendered preview.
            if let maximumDimension, maximumDimension > 0 {
                let scale = min(1, maximumDimension / max(renderExtent.width, renderExtent.height))
                if scale < 1 {
                    output = output.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey:scale, kCIInputAspectRatioKey:1])
                    renderExtent = output.extent.integral
                }
            }
            guard let cgImage = context.createCGImage(output, from: renderExtent, format: .RGBA8,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try work.checkCancellation()
            return UIImage(cgImage: cgImage)
        }
    }
}

/// Reuses the Photos image when only the adjustment changes, and ignores stale render results.
@MainActor final class RetouchedPhotoLoader: ObservableObject {
    @Published private(set) var image: UIImage? { didSet { onChange?() } }
    @Published private(set) var error = "" { didSet { onChange?() } }
    @Published private(set) var loading = false { didSet { onChange?() } }
    var onChange: (() -> Void)?
    private var request: PHImageRequestID?
    private var source: UIImage?
    private var assetID = ""
    private var asset: PHAsset?
    private var size = CGSize.zero
    private var fullResolutionNoise = false
    private var adjustment = PhotoAdjustment.original
    private var requestToken = UUID()
    private var renderToken = UUID()
    private var renderTask: Task<Void, Never>?
    private struct PreviewRequest { let token: UUID; let source: UIImage; let asset: PHAsset?; var adjustment: PhotoAdjustment; let maximumDimension: CGFloat? }
    private var pending: PreviewRequest?
    private var workerToken = UUID()
    func load(_ asset: PHAsset, size: CGSize, adjustment: PhotoAdjustment, fullResolutionNoise: Bool = false) {
        let needsOriginal = fullResolutionNoise && adjustment.noiseReduction > 0
        if assetID == asset.localIdentifier && self.size == size && self.fullResolutionNoise == needsOriginal {
            guard self.adjustment != adjustment || !error.isEmpty else { return }
            self.adjustment = adjustment
            render()
            return
        }
        let keepImage = assetID == asset.localIdentifier
        cancel()
        assetID = asset.localIdentifier; self.asset = asset; self.size = size; self.adjustment = adjustment; self.fullResolutionNoise = needsOriginal
        source = nil; if !keepImage { image = nil }; error = ""; loading = true
        let token = requestToken
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        request = PHImageManager.default().requestImage(for: asset, targetSize: needsOriginal ? PHImageManagerMaximumSize : size, contentMode: .aspectFit, options: options) { [weak self] image, info in
            guard (info?[PHImageResultIsDegradedKey] as? Bool) != true else { return }
            Task { @MainActor in
                guard let self, self.requestToken == token else { return }
                guard let image else { self.loading = false; self.error = "写真を読み込めませんでした"; return }
                self.source = image
                self.render()
            }
        }
    }
    private func render() {
        renderToken = UUID()
        guard let source else { return }
        error = ""
        if adjustment.isOriginal {
            pending = nil; image = source; loading = false; return
        }
        loading = true
        // At most one running preview and one pending (always latest) request.
        pending = PreviewRequest(token: renderToken, source: source, asset: asset, adjustment: adjustment, maximumDimension: fullResolutionNoise ? max(size.width, size.height) : nil)
        guard renderTask == nil else { return }
        let worker = workerToken
        renderTask = Task { @MainActor [weak self] in
            while let self, self.workerToken == worker, !Task.isCancelled {
                guard var item = self.pending else { self.renderTask = nil; return }
                self.pending = nil
                do {
                    try await Task.sleep(for: .milliseconds(25))
                    if self.pending != nil { continue }
                    if item.adjustment.automatic, item.adjustment.autoFilters.isEmpty, let asset = item.asset {
                        item.adjustment.autoFilters = try await PhotoAutoAnalysis.filters(for: asset)
                    }
                    try Task.checkCancellation()
                    let result = try await PhotoRetouchRenderer.render(item.source, adjustment: item.adjustment, maximumDimension: item.maximumDimension)
                    guard self.workerToken == worker, !Task.isCancelled else { return }
                    if self.renderToken == item.token { self.image = result; self.loading = false }
                } catch {
                    guard self.workerToken == worker, !Task.isCancelled else { return }
                    if self.renderToken == item.token { self.error = "補正を表示できませんでした"; self.loading = false }
                }
            }
        }
    }
    func cancel() {
        requestToken = UUID(); renderToken = UUID(); workerToken = UUID(); pending = nil
        renderTask?.cancel(); renderTask = nil
        if let request { PHImageManager.default().cancelImageRequest(request) }
        request = nil
        assetID = ""; source = nil; loading = false
    }
    deinit {
        renderTask?.cancel()
        if let request { PHImageManager.default().cancelImageRequest(request) }
    }
}

struct RetouchSelection: Identifiable {
    let id = UUID()
    let assets: [PHAsset]
}

private struct RetouchPresetThumbnail: View {
    let asset: PHAsset
    let preset: RetouchPreset
    var rotationTurns = 0
    @StateObject private var loader = RetouchedPhotoLoader()
    var body: some View {
        Group {
            if let image = loader.image { Image(uiImage: image).resizable().scaledToFill() }
            else { Color.white.opacity(0.12).overlay { Image(systemName: "photo").foregroundStyle(.secondary) } }
        }
        .frame(width: 54, height: 60).clipped()
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: asset.localIdentifier + ":" + String(rotationTurns)) {
            var value = preset.adjustment
            value.rotationQuarterTurns = rotationTurns == 0 ? nil : rotationTurns
            loader.load(asset, size: CGSize(width: 162, height: 180), adjustment: value)
        }
        .onDisappear { loader.cancel() }
        .accessibilityHidden(true)
    }
}

struct PhotoRetouchEditor: View {
    @Environment(\.scenePhase) private var scenePhase
    let assets: [PHAsset]
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = PhotoRetouchStore.shared
    @StateObject private var loader = RetouchedPhotoLoader()
    @State private var displayedID: String
    @State private var editPatch: PhotoEditPatch
    private var colorPatch: PhotoColorPatch {
        get { editPatch.color }
        nonmutating set { editPatch.color = newValue }
    }
    @State private var bases: [String: PhotoAdjustment]
    @State private var changedFaces: Set<String> = []
    @State private var changedDepths: Set<String> = []
    @State private var photoBatchMessage = ""
    @State private var choosingBatchBlur = false
    @State private var batchBlurAmount = 25.0
    @State private var faceEdits: [String: [PhotoFaceEdit]]
    @State private var faceSelection: RetouchSelection?
    @ObservedObject private var facePresets = PhotoFacePresetStore.shared
    @State private var faceBatchTask: Task<Void, Never>?
    @State private var faceBatchBusy = false
    @State private var faceBatchProgress = ""
    @State private var faceBatchMessage = ""
    @State private var control = RetouchControl.exposure
    @State private var presets = false
    @State private var choosingFacePreset = false
    @State private var depthSelection: RetouchSelection?
    @State private var depthEdits: [String: PhotoDepthAdjustment] = [:]
    @State private var before = false
    @State private var previewZoom: CGFloat = 1
    @State private var undo: [PhotoEditPatch] = []
    @State private var redo: [PhotoEditPatch] = []
    @State private var sliderStart: PhotoEditPatch?
    @State private var error = ""
    @State private var saving = false
    @State private var saveTask: Task<Void, Never>?
    init(assets: [PHAsset]) {
        self.assets = assets
        _displayedID = State(initialValue: assets.first?.localIdentifier ?? "")
        var initial = PhotoRetouchStore.shared.adjustment(for: assets.first?.localIdentifier ?? "")
        initial.faces = nil; initial.depth = nil
        initial.colorMatch = nil
        _editPatch = State(initialValue: PhotoEditPatch(color: PhotoColorPatch(value: initial)))
        _bases = State(initialValue: Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, PhotoRetouchStore.shared.adjustment(for: $0.localIdentifier)) }))
        _depthEdits = State(initialValue: Dictionary(uniqueKeysWithValues: assets.compactMap { asset in
            PhotoRetouchStore.shared.adjustment(for: asset.localIdentifier).depth.map { (asset.localIdentifier, $0) }
        }))
        _faceEdits = State(initialValue: Dictionary(uniqueKeysWithValues: assets.map {
            ($0.localIdentifier, PhotoRetouchStore.shared.adjustment(for: $0.localIdentifier).faces ?? [])
        }))
    }
    private var position: Int { (assets.firstIndex(where: { $0.localIdentifier == displayedID }) ?? 0) + 1 }
    private var current: PHAsset? { assets.first(where: { $0.localIdentifier == displayedID }) }
    private var draft: PhotoAdjustment { current.map { staged(for: $0) } ?? .original }
    private func staged(for asset: PHAsset) -> PhotoAdjustment {
        let id = asset.localIdentifier
        var value = editPatch.applying(to: bases[id] ?? .original, id: id)
        if changedFaces.contains(id) { value.faces = faceEdits[id] }
        if changedDepths.contains(id) { value.depth = depthEdits[id] }
        return value.normalized
    }
    private func refresh() {
        guard let current else { return }
        let scale = min(1, min(4096, 2048 * Double(previewZoom) * (PhotoCrop.saved(for: current.localIdentifier)?.zoom ?? 1)) / Double(max(current.pixelWidth, current.pixelHeight)))
        let value = before ? PhotoAdjustment.original : staged(for: current)
        loader.load(current, size: CGSize(width: Double(current.pixelWidth) * scale, height: Double(current.pixelHeight) * scale), adjustment: value, fullResolutionNoise: true)
    }
    private func finishSlider() {
        guard let start = sliderStart else { return }; sliderStart = nil
        if start != editPatch { undo.append(start); redo.removeAll() }; refresh()
    }
    private func change(_ value: PhotoAdjustment) {
        finishSlider(); before = false
        var next = colorPatch; next.replaceColor(with: value)
        commitColor(next)
    }
    private func commitColor(_ next: PhotoColorPatch) {
        before = false
        guard next != colorPatch else { return }
        undo.append(editPatch); redo.removeAll(); colorPatch = next; photoBatchMessage = ""
    }
    private func rotatePhotos() {
        finishSlider(); before = false
        undo.append(editPatch); redo.removeAll(); editPatch.rotateClockwise()
        photoBatchMessage = assets.count > 1 ? "全\(assets.count)枚を右に90度回転" : "右に90度回転"
    }
    private func resolvedColor(for asset: PHAsset, includeMatch: Bool) async throws -> PhotoAdjustment {
        var value = staged(for: asset)
        value.faces = nil; value.depth = nil
        if !includeMatch { value.colorMatch = nil }
        if value.automatic && value.autoFilters.isEmpty { value.autoFilters = try await PhotoAutoAnalysis.filters(for: asset) }
        return value.normalized
    }
    private func matchPhotos() {
        guard !faceBatchBusy, let reference = current else { return }
        finishSlider()
        faceBatchBusy = true; photoBatchMessage = ""; faceBatchProgress = "基準写真を読み込み中…"
        faceBatchTask = Task { @MainActor in
            defer { faceBatchBusy = false }
            do {
                let referenceValue = try await resolvedColor(for: reference, includeMatch: true)
                let image = try await PhotoRetouchImages.image(for: reference, maximumDimension: 1600)
                guard let extent = PhotoRetouchRenderer.orientedSource(image)?.extent else { throw CocoaError(.fileReadCorruptFile) }
                let scale = 384 / max(extent.width, extent.height)
                let size = CGSize(width: max(64, floor(extent.width * scale)), height: max(64, floor(extent.height * scale)))
                let referenceSamples = try await PhotoRetouchRenderer.linearSamples(image, adjustment: referenceValue, size: size)
                let referenceFaces = try await PhotoRetouchRenderer.faceRegions(image)
                var next = colorPatch
                var applied = 0, skipped: [String: Int] = [:]
                for (index, asset) in assets.enumerated() where asset.localIdentifier != reference.localIdentifier {
                    try Task.checkCancellation()
                    faceBatchProgress = "色・明るさ \(index + 1) / \(assets.count)"
                    do {
                        let value = try await resolvedColor(for: asset, includeMatch: false)
                        let source = try await PhotoRetouchImages.image(for: asset, maximumDimension: 1600)
                        let samples = try await PhotoRetouchRenderer.linearSamples(source, adjustment: value, size: size)
                        let faces = try await PhotoRetouchRenderer.faceRegions(source)
                        let match = try await PhotoBatchColor.analyze(reference: referenceSamples, source: samples, referenceID: reference.localIdentifier, signature: PhotoColorSignature(value), faceRegions: referenceFaces, sourceFaceRegions: faces)
                        next.matches[asset.localIdentifier] = match
                        next.matchedIDs.insert(asset.localIdentifier); applied += 1
                    } catch let skip as PhotoBatchColor.Skip { skipped[skip.rawValue, default: 0] += 1 }
                }
                try Task.checkCancellation()
                commitColor(next)
                let reasons = skipped.keys.sorted().map { "\($0)\(skipped[$0]!)枚" }.joined(separator: "・")
                photoBatchMessage = "基準写真に\(applied)枚を合わせました" + (reasons.isEmpty ? "" : "・変更なし：" + reasons)
                before = false; refresh()
            } catch is CancellationError { }
            catch { self.error = "写真の色を合わせられませんでした" }
        }
    }
    private func blurPhotos(amount: Double) {
        guard !faceBatchBusy else { return }
        finishSlider()
        faceBatchBusy = true; photoBatchMessage = ""; faceBatchProgress = "人物と背景を読み込み中…"
        faceBatchTask = Task { @MainActor in
            defer { faceBatchBusy = false }
            do {
                var next = depthEdits, touched = changedDepths, applied = 0
                for (index, asset) in assets.enumerated() {
                    try Task.checkCancellation()
                    faceBatchProgress = "背景ぼけ \(index + 1) / \(assets.count)"
                    if amount == 0 { next.removeValue(forKey: asset.localIdentifier); touched.insert(asset.localIdentifier); applied += 1; continue }
                    let image = try await PhotoRetouchImages.image(for: asset, maximumDimension: 1600)
                    if let value = try await PhotoDepthBatch.prepare(image: image, amount: amount) {
                        next[asset.localIdentifier] = value; touched.insert(asset.localIdentifier); applied += 1
                    }
                }
                try Task.checkCancellation()
                depthEdits = next; changedDepths = touched
                photoBatchMessage = "背景ぼけを\(applied)枚に適用" + (applied == assets.count ? "" : "・人物と背景を確認できない\(assets.count-applied)枚は変更なし")
                before = false; refresh()
            } catch is CancellationError { }
            catch { self.error = "背景ぼけを適用できませんでした" }
        }
    }
    private func applyFacePreset(_ preset: PhotoFaceValues) {
        guard !faceBatchBusy else { return }
        faceBatchBusy = true; faceBatchMessage = ""; photoBatchMessage = ""; faceBatchProgress = "顔を読み込み中…"
        faceBatchTask = Task { @MainActor in
            defer { faceBatchBusy = false }
            do {
                var next = faceEdits, touched = changedFaces
                var applied = 0
                for (index, asset) in assets.enumerated() {
                    try Task.checkCancellation()
                    faceBatchProgress = "顔加工 \(index + 1) / \(assets.count)"
                    let image = try await PhotoRetouchImages.image(for: asset, maximumDimension: 1600)
                    let edits = try await PhotoFaceBatch.edits(for: image, values: preset)
                    if !edits.isEmpty { next[asset.localIdentifier] = edits; touched.insert(asset.localIdentifier); applied += 1 }
                }
                try Task.checkCancellation()
                faceEdits = next; changedFaces = touched; before = false; refresh()
                faceBatchMessage = applied == assets.count ? "\(applied)枚の顔に適用" : "\(applied)枚に適用・顔が見つからない\(assets.count - applied)枚は変更なし"
            } catch is CancellationError { }
            catch { self.error = "顔加工を適用できませんでした" }
        }
    }
    private func save() {
        guard !saving else { return }
        saving = true
        finishSlider()
        saveTask = Task { @MainActor in
            defer { saving = false }
            do {
                var values: [String: PhotoAdjustment] = [:]
                for asset in assets {
                    try Task.checkCancellation()
                    var adjusted = staged(for: asset)
                    if adjusted.automatic && adjusted.autoFilters.isEmpty {
                        let previous = store.adjustment(for: asset.localIdentifier).autoFilters
                        if previous.isEmpty {
                            adjusted.autoFilters = try await PhotoAutoAnalysis.filters(for: asset)
                        } else {
                            adjusted.autoFilters = previous
                        }
                    }
                    values[asset.localIdentifier] = adjusted
                }
                try Task.checkCancellation()
                // No suspension between conflict checks and the atomic sidecar commit.
                for asset in assets {
                    guard store.adjustment(for: asset.localIdentifier) == bases[asset.localIdentifier],
                          let latest = PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier], options: nil).firstObject,
                          latest.modificationDate == asset.modificationDate else { throw CocoaError(.fileWriteFileExists) }
                }
                try store.apply(values)
                dismiss()
            } catch is CancellationError { }
            catch { self.error = "補正を保存できませんでした" }
        }
    }
    var body: some View {
        let sliderControl = control
        return NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    if let image = loader.image { ZoomablePhotoView(image: image, crop: PhotoRotation.displayedCrop(current.flatMap { PhotoCrop.saved(for: $0.localIdentifier) }, turns: before ? 0 : draft.rotationTurns), onZoomEnd: { previewZoom = $0 }).id(displayedID) }
                    else if loader.loading { ProgressView().tint(.white) }
                    if !loader.error.isEmpty { Text(loader.error).font(.footnote).foregroundStyle(.white) }
                }
                .overlay(alignment: .topLeading) {
                    Button { finishSlider(); before.toggle() } label: {
                        Text(before ? "元の写真" : "補正後").font(.caption.weight(.semibold))
                            .padding(.horizontal, 14).frame(minHeight: 44)
                            .background(.ultraThinMaterial, in: Capsule())
                    }.tint(before ? .white : .yellow).padding(12)
                        .accessibilityIdentifier("retouch.compare")
                }
                .overlay(alignment: .topTrailing) {
                    if loader.image != nil && loader.loading {
                        ProgressView().tint(.yellow).padding(14).background(.ultraThinMaterial, in: Circle())
                            .padding(12).accessibilityLabel("反映中").allowsHitTesting(false)
                    }
                }
                if assets.count > 1 {
                    HStack {
                        Button { if position > 1 { displayedID = assets[position - 2].localIdentifier } } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                            .disabled(position <= 1).accessibilityLabel("前の写真").accessibilityIdentifier("retouch.previous")
                        Spacer()
                        Text("\(position) / \(assets.count)").font(.caption.monospacedDigit()).accessibilityIdentifier("retouch.position")
                        Spacer()
                        Button { if position < assets.count { displayedID = assets[position].localIdentifier } } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                            .disabled(position >= assets.count).accessibilityLabel("次の写真").accessibilityIdentifier("retouch.next")
                    }.padding(.horizontal)
                }
                HStack(spacing: 6) {
                    Button {
                        finishSlider()
                        var next = colorPatch
                        next.value.automatic = !draft.automatic
                        next.automaticTouched = true; next.invalidateMatches(); commitColor(next)
                    } label: { Image(systemName: "wand.and.stars").frame(minWidth: 44, minHeight: 44) }
                        .tint(draft.automatic ? .yellow : .white)
                        .accessibilityLabel(draft.automatic ? "おまかせ補正を解除" : "おまかせ補正")
                        .accessibilityIdentifier("retouch.auto")
                    Button { presets = false } label: { Text("調整").frame(minHeight: 44) }
                        .tint(presets ? .secondary : .yellow).accessibilityIdentifier("retouch.adjustments")
                    Button { presets = true } label: { Text("フィルター").frame(minHeight: 44) }
                        .tint(presets ? .yellow : .secondary).accessibilityIdentifier("retouch.filters")
                    Spacer(minLength: 0)
                    Button {
                        if let current { depthSelection = RetouchSelection(assets: [current]) }
                    } label: { Image(systemName: "circle.dotted.circle").frame(width: 36, height: 44) }
                        .accessibilityLabel("背景ぼけ").accessibilityIdentifier("retouch.depth")
                    Menu {
                        Button("この写真の顔・肌・髪", systemImage: "face.smiling") {
                            if let current { faceSelection = RetouchSelection(assets: [current]) }
                        }
                        Button(assets.count > 1 ? "\(assets.count)枚に顔プリセットを適用" : "顔プリセットを選ぶ", systemImage: "sparkles") {
                            choosingFacePreset = true
                        }.accessibilityIdentifier("retouch.facePresets")
                    } label: { Image(systemName: "face.smiling").frame(width: 44, height: 44) }
                        .accessibilityLabel("顔・メイク").accessibilityIdentifier("retouch.face")
                    Button { change(.original) } label: { Text("リセット").lineLimit(1).frame(minWidth: 44, minHeight: 44) }
                        .accessibilityLabel("色補正をリセット").accessibilityIdentifier("retouch.reset")
                }.font(.subheadline).padding(.horizontal, 20).frame(height: 44)
                if presets {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(RetouchPreset.allCases) { preset in
                                Button { change(preset.adjustment) } label: {
                                    VStack(spacing: 7) {
                                        if let current {
                                            RetouchPresetThumbnail(asset: current, preset: preset, rotationTurns: before ? 0 : draft.rotationTurns)
                                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(PhotoColorSignature(draft) == PhotoColorSignature(preset.adjustment) ? .yellow : .clear, lineWidth: 2))
                                        }
                                        Text(preset.title).font(.caption2)
                                    }.foregroundStyle(PhotoColorSignature(draft) == PhotoColorSignature(preset.adjustment) ? .yellow : .white)
                                        .frame(minWidth: 54, minHeight: 78)
                                }.accessibilityIdentifier("retouch.preset." + preset.rawValue)
                            }
                        }.padding(.horizontal, 20)
                    }.frame(height: 122)
                } else {
                    VStack(spacing: 4) {
                        HStack {
                            Text(control.title).font(.caption)
                            Spacer()
                            Text(control.label(draft[keyPath: control.keyPath])).font(.caption.monospacedDigit())
                                .accessibilityIdentifier("retouch.value")
                        }
                        Slider(value: Binding(get: { draft[keyPath: sliderControl.keyPath] }, set: {
                            guard control == sliderControl else { return }
                            before = false; colorPatch.touch(sliderControl, number: $0); photoBatchMessage = ""
                        }), in: sliderControl.range) { editing in
                            guard control == sliderControl else { return }
                            if editing { sliderStart = editPatch }
                            else { finishSlider() }
                        }.id(sliderControl).tint(.yellow).accessibilityLabel(control.title).accessibilityIdentifier("retouch.slider")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 20) {
                                ForEach(RetouchControl.allCases) { item in
                                    Button { finishSlider(); control = item } label: {
                                        VStack(spacing: 4) {
                                            Image(systemName: item.symbol).font(.system(size: 19))
                                            Text(item.title).font(.system(size: 10))
                                        }.foregroundStyle(control == item ? .yellow : .white.opacity(0.7))
                                            .frame(minWidth: 44, minHeight: 52)
                                    }.accessibilityIdentifier("retouch.control." + item.rawValue)
                                }
                            }
                        }
                    }.padding(.horizontal, 20).frame(height: 122)
                }
                HStack {
                    Button(action: rotatePhotos) {
                        Label("90°回転", systemImage: "rotate.right").font(.subheadline).frame(minHeight: 44)
                    }.accessibilityLabel(assets.count > 1 ? "選択した\(assets.count)枚を右に90度回転" : "右に90度回転")
                        .accessibilityIdentifier("retouch.rotate")
                    if assets.count > 1 {
                    Spacer(minLength: 8)
                    Menu {
                        Button("表示中の写真に色・明るさを合わせる", systemImage: "photo.on.rectangle.angled", action: matchPhotos)
                            .accessibilityIdentifier("retouch.matchPhotos")
                        Button("背景ぼけをまとめて設定", systemImage: "circle.dotted.circle") { choosingBatchBlur = true }
                            .accessibilityIdentifier("retouch.batchBlur")
                    } label: {
                        Label("写真全体を一括補正", systemImage: "square.stack.3d.up")
                            .font(.subheadline).frame(minHeight: 44)
                    }.tint(.yellow).accessibilityIdentifier("retouch.photoBatch")
                    }
                }.padding(.horizontal, 20)
                Text(!photoBatchMessage.isEmpty ? photoBatchMessage : !faceBatchMessage.isEmpty ? faceBatchMessage : (assets.count > 1 ? "色の調整は全\(assets.count)枚・顔とぼけの個別編集は表示中の一枚" : "元写真は保持されます"))
                    .font(.caption2).foregroundStyle(.secondary).padding(.vertical, 8)
            }
            .disabled(saving || faceBatchBusy)
            .overlay { if saving { ProgressView("補正を保存中…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            .overlay { if faceBatchBusy { ProgressView(faceBatchProgress).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            .background(.black).preferredColorScheme(.dark)
            .navigationTitle(assets.count > 1 ? "\(assets.count)枚を補正" : "写真を補正")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { saveTask?.cancel(); faceBatchTask?.cancel(); dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("補正をキャンセル").accessibilityIdentifier("retouch.cancel")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        finishSlider()
                        guard let value = undo.popLast() else { return }
                        redo.append(editPatch); editPatch = value; photoBatchMessage = ""; before = false
                    } label: { Image(systemName: "arrow.uturn.backward") }
                        .disabled(undo.isEmpty || faceBatchBusy).accessibilityLabel("補正を元に戻す").accessibilityIdentifier("retouch.undo")
                    Button {
                        finishSlider()
                        guard let value = redo.popLast() else { return }
                        undo.append(editPatch); editPatch = value; photoBatchMessage = ""; before = false
                    } label: { Image(systemName: "arrow.uturn.forward") }
                        .disabled(redo.isEmpty || faceBatchBusy).accessibilityLabel("補正をやり直す").accessibilityIdentifier("retouch.redo")
                    Button(action: save) { Image(systemName: "checkmark").foregroundStyle(.yellow) }
                        .disabled(saving || faceBatchBusy || loader.image == nil || loader.loading || !loader.error.isEmpty)
                        .accessibilityLabel("補正を適用").accessibilityIdentifier("retouch.apply")
                }
            }
            .alert("補正を保存できませんでした", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
                Button("OK") { error = "" }
            }
            .sheet(isPresented: $choosingBatchBlur) {
                NavigationStack {
                    VStack(spacing: 24) {
                        Text("人物を残して、各写真の背景をぼかします。")
                        Text("強さ \(Int(batchBlurAmount))").monospacedDigit()
                        Slider(value: $batchBlurAmount, in: 0...50, step: 1).tint(.yellow)
                            .accessibilityLabel("背景ぼけの強さ")
                        Text("0で解除。人物と背景を確認できない写真は変更しません。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                    }.padding(24).navigationTitle("\(assets.count)枚の背景ぼけ")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) { Button("キャンセル") { choosingBatchBlur = false } }
                            ToolbarItem(placement: .topBarTrailing) { Button("適用") { choosingBatchBlur = false; blurPhotos(amount: batchBlurAmount) } }
                        }
                }.presentationDetents([.medium]).preferredColorScheme(.dark)
            }
            .sheet(isPresented: $choosingFacePreset) {
                PhotoFacePresetPicker(title: assets.count > 1 ? "\(assets.count)枚の顔に適用" : "顔プリセット", allowsStrengthAdjustment: true) { preset in applyFacePreset(preset.values) }
            }
            .onAppear(perform: refresh)
            .onChange(of: displayedID) { _, _ in refresh() }
            .onChange(of: editPatch) { _, _ in refresh() }
            .onChange(of: previewZoom) { _, _ in refresh() }
            .onChange(of: before) { _, _ in refresh() }
            .fullScreenCover(item: $depthSelection, onDismiss: refresh) { selection in
                if let asset = selection.assets.first {
                    PhotoDepthEditor(asset: asset, base: staged(for: asset), initial: depthEdits[asset.localIdentifier]) { depth in
                        depthEdits[asset.localIdentifier] = depth; changedDepths.insert(asset.localIdentifier)
                        photoBatchMessage = "この写真の背景ぼけを変更"; before = false
                    }
                }
            }
            .fullScreenCover(item: $faceSelection, onDismiss: refresh) { selection in
                if let asset = selection.assets.first {
                    PhotoFaceRetouchEditor(asset: asset, base: staged(for: asset), initial: faceEdits[asset.localIdentifier] ?? []) { edits in
                        faceEdits[asset.localIdentifier] = edits; changedFaces.insert(asset.localIdentifier)
                        photoBatchMessage = ""; faceBatchMessage = "この写真の顔加工を変更"; before = false
                    }
                }
            }
            .interactiveDismissDisabled(saving || faceBatchBusy)
            .onChange(of: scenePhase) { _, phase in if phase != .active { finishSlider() } else { refresh() } }
            .onDisappear { finishSlider(); saveTask?.cancel(); faceBatchTask?.cancel(); loader.cancel() }
        }
    }
}
