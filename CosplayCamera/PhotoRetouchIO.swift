import UIKit
import Photos
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Persist only numeric filter parameters, never the source image or executable objects.
struct PhotoAutoFilter: Codable, Equatable {
    enum Value: Codable, Equatable {
        case number(Double), vector([Double]), color([Double])
        var object: Any {
            switch self {
            case .number(let n): return NSNumber(value: n)
            case .vector(let values): return CIVector(values: values.map { CGFloat($0) }, count: values.count)
            case .color(let v): return CIColor(red: v[0], green: v[1], blue: v[2], alpha: v[3])
            }
        }
        var valid: Bool {
            switch self {
            case .number(let n): return n.isFinite
            case .vector(let v): return !v.isEmpty && v.count <= 4 && v.allSatisfy(\.isFinite)
            case .color(let v): return v.count == 4 && v.allSatisfy(\.isFinite)
            }
        }
    }
    let name: String
    let parameters: [String: Value]
    // Core Image includes CIFaceBalance in its automatic enhancement chain for portraits.
    // Keep the chain intact, including order, when saving and reconstructing an adjustment.
    private static let allowed: Set<String> = ["CIFaceBalance", "CIVibrance", "CIToneCurve", "CIHighlightShadowAdjust", "CIColorControls", "CIExposureAdjust", "CIWhitePointAdjust", "CITemperatureAndTint", "CIGammaAdjust"]
    init(_ filter: CIFilter) throws {
        guard Self.allowed.contains(filter.name) else { throw CocoaError(.featureUnsupported) }
        name = filter.name
        var values: [String: Value] = [:]
        for key in filter.inputKeys where key != kCIInputImageKey {
            guard let value = filter.value(forKey: key) else { continue }
            if let number = value as? NSNumber { values[key] = .number(number.doubleValue) }
            else if let vector = value as? CIVector { values[key] = .vector((0..<vector.count).map { Double(vector.value(at: $0)) }) }
            else if let color = value as? CIColor { values[key] = .color([color.red, color.green, color.blue, color.alpha].map { Double($0) }) }
            else { throw CocoaError(.featureUnsupported) }
        }
        guard values.values.allSatisfy(\.valid) else { throw CocoaError(.coderInvalidValue) }
        parameters = values
    }
    func makeFilter() -> CIFilter? {
        guard Self.allowed.contains(name), let filter = CIFilter(name: name),
              parameters.allSatisfy({ filter.inputKeys.contains($0.key) && $0.key != kCIInputImageKey && $0.value.valid }) else { return nil }
        for (key, value) in parameters { filter.setValue(value.object, forKey: key) }
        return filter
    }
}

enum PhotoRetouchImages {
    static func image(for asset: PHAsset, maximumDimension: Double? = nil) async throws -> UIImage {
        let target: CGSize
        if let maximumDimension {
            let scale = min(1, maximumDimension / Double(max(1, max(asset.pixelWidth, asset.pixelHeight))))
            target = CGSize(width: Double(asset.pixelWidth) * scale, height: Double(asset.pixelHeight) * scale)
        } else { target = PHImageManagerMaximumSize }
        return try await withCheckedThrowingContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.resizeMode = maximumDimension == nil ? .none : .exact
            PHImageManager.default().requestImage(for: asset, targetSize: target, contentMode: .aspectFit, options: options) { image, info in
                guard (info?[PHImageResultIsDegradedKey] as? Bool) != true else { return }
                if let image { continuation.resume(returning: image) }
                else { continuation.resume(throwing: (info?[PHImageErrorKey] as? Error) ?? CocoaError(.fileReadUnknown)) }
            }
        }
    }
}

@MainActor enum PhotoAutoAnalysis {
    private static var cache: [String: [PhotoAutoFilter]] = [:]
    static func filters(for asset: PHAsset) async throws -> [PhotoAutoFilter] {
        let key = asset.localIdentifier + "-" + String(asset.modificationDate?.timeIntervalSince1970 ?? 0)
        if let cached = cache[key] { return cached }
        // Use one fixed analysis size for thumbnail, editor and full-resolution export.
        let image = try await PhotoRetouchImages.image(for: asset, maximumDimension: 1024)
        try Task.checkCancellation()
        let filters = try await PhotoRetouchRenderer.automaticFilters(image)
        try Task.checkCancellation()
        if cache.count >= 100 { cache.removeAll() }
        cache[key] = filters
        return filters
    }
}

@MainActor enum PhotoRetouchExport {
    static func write(_ asset: PHAsset, to folder: URL, name: String? = nil) async throws -> URL {
        let adjustment = PhotoRetouchStore.shared.adjustment(for: asset.localIdentifier)
        let crop = PhotoCrop.saved(for: asset.localIdentifier)
        guard let resource = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo }) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let originalName = (resource.originalFilename as NSString).lastPathComponent
        if adjustment.isOriginal && crop == nil {
            let ext = (originalName as NSString).pathExtension
            let filename = name.map { $0 + "." + (ext.isEmpty ? "jpg" : ext) } ?? originalName
            let url = folder.appendingPathComponent(filename)
            let options = PHAssetResourceRequestOptions(); options.isNetworkAccessAllowed = true
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume() }
                }
            }
            return url
        }
        var value = adjustment
        if value.automatic, value.autoFilters.isEmpty { value.autoFilters = try await PhotoAutoAnalysis.filters(for: asset) }
        let source = try await PhotoRetouchImages.image(for: asset)
        try Task.checkCancellation()
        let corrected = try await PhotoRetouchRenderer.render(source, adjustment: value)
        // Face coordinates and color corrections use the original frame; crop only afterward.
        let rendered = try crop?.apply(to: corrected, clockwiseQuarterTurns: value.rotationTurns) ?? corrected
        let filename = (name ?? (originalName as NSString).deletingPathExtension) + "-edited.jpg"
        let url = folder.appendingPathComponent(filename)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                autoreleasepool {
                    guard let cg = rendered.cgImage,
                          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                        continuation.resume(throwing: CocoaError(.fileWriteUnknown)); return
                    }
                    CGImageDestinationAddImage(destination, cg, [kCGImageDestinationLossyCompressionQuality: 0.95, kCGImagePropertyOrientation: 1] as CFDictionary)
                    guard CGImageDestinationFinalize(destination) else { continuation.resume(throwing: CocoaError(.fileWriteUnknown)); return }
                    continuation.resume()
                }
            }
        }
        return url
    }
}
