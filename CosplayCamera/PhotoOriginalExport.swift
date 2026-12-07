#if DEBUG && COSCAM_INTERNAL_TOOLS
import SwiftUI
import Photos
import UniformTypeIdentifiers
import CryptoKit

// Explicit development export of already-saved COS CAM assets. This view does
// not construct CameraView, start a camera session, or connect to the flash.
// Ordinary launches do not read the request file or export any photographs.
struct PhotoOriginalExportRequest: Codable {
    let requestID: UUID
    let assetIDs: [String]

    func validate(ownedIDs: Set<String>) throws {
        guard (1...50).contains(assetIDs.count), Set(assetIDs).count == assetIDs.count,
              Set(assetIDs).isSubset(of: ownedIDs) else {
            throw ExportError.invalidRequest
        }
    }

    enum ExportError: LocalizedError {
        case invalidRequest, permission, missingPhoto, existingExport
        var errorDescription: String? {
            switch self {
            case .invalidRequest: return "取り出す写真の指定を確認できませんでした"
            case .permission: return "写真の読み取り許可が必要です"
            case .missingPhoto: return "指定した写真の原本を読み込めませんでした"
            case .existingExport: return "この取り出しは実行済みです"
            }
        }
    }
}

struct PhotoOriginalExportResult: Codable {
    struct Entry: Codable {
        let assetID: String
        let creationDate: Date?
        let file: String
        let bytes: Int
        let sha256: String
        let flash: FlashPhotoMetadata?
    }
    var requestID: UUID?
    var requestedCount = 0
    var state = "preparing"
    var entries: [Entry] = []
    var error: String?
}

struct PhotoOriginalExportView: View {
    static var requested: Bool { CameraDeveloperTools.arguments.contains("--cos-cam-export-originals") }
    @State private var started = false
    @State private var message = "撮影済みの写真を取り出しています"

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle").font(.largeTitle)
            Text(message).multilineTextAlignment(.center)
            Text("元写真は写真ライブラリに残ります。撮影と発光は行いません。")
                .font(.footnote).foregroundStyle(.secondary)
        }.padding().task {
            guard !started else { return }
            started = true
            await export()
        }
    }

    @MainActor private func export() async {
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let resultURL = documents.appendingPathComponent("photo-export-result.json")
        let root = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PhotoOriginalExports", isDirectory: true)
        var result = PhotoOriginalExportResult()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        var folder: URL?
        func persist() throws {
            let data = try encoder.encode(result)
            if let folder { try data.write(to: folder.appendingPathComponent("manifest.json"), options: .atomic) }
            try data.write(to: resultURL, options: .atomic)
        }
        do {
            let request = try JSONDecoder().decode(PhotoOriginalExportRequest.self,
                from: Data(contentsOf: documents.appendingPathComponent("photo-export-request.json")))
            result.requestID = request.requestID
            result.requestedCount = request.assetIDs.count
            let sets = try JSONDecoder().decode([ShootingSet].self,
                from: Data(contentsOf: documents.appendingPathComponent("shooting-sets.json")))
            try request.validate(ownedIDs: Set(sets.flatMap(\.assets)))
            let authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard authorization == .authorized || authorization == .limited else {
                throw PhotoOriginalExportRequest.ExportError.permission
            }
            let destination = root.appendingPathComponent(request.requestID.uuidString, isDirectory: true)
            guard !fm.fileExists(atPath: destination.path) else {
                throw PhotoOriginalExportRequest.ExportError.existingExport
            }
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            folder = destination
            result.state = "exporting"
            try persist()
            for (index, identifier) in request.assetIDs.enumerated() {
                try Task.checkCancellation()
                guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject,
                      asset.mediaType == .image else { throw PhotoOriginalExportRequest.ExportError.missingPhoto }
                let resources = PHAssetResource.assetResources(for: asset)
                    .filter { $0.type == .photo || $0.type == .alternatePhoto }
                guard let resource = resources.first(where: {
                    UTType($0.uniformTypeIdentifier)?.conforms(to: .rawImage) == true
                }) ?? resources.first(where: { $0.type == .photo }) else {
                    throw PhotoOriginalExportRequest.ExportError.missingPhoto
                }
                let ext = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension ?? "dat"
                guard ["dng", "jpg", "jpeg", "heic", "heif", "png"].contains(ext) else {
                    throw PhotoOriginalExportRequest.ExportError.missingPhoto
                }
                let filename = String(format: "%03d", index + 1) + "." + ext
                let file = destination.appendingPathComponent(filename)
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = true
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options) { error in
                        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                    }
                }
                let data = try Data(contentsOf: file, options: .mappedIfSafe)
                guard !data.isEmpty else { throw PhotoOriginalExportRequest.ExportError.missingPhoto }
                result.entries.append(.init(assetID: identifier, creationDate: asset.creationDate,
                    file: filename, bytes: data.count,
                    sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                    flash: FlashPhotoMetadata.read(from: data)))
                try persist()
                message = "原本を準備しました：\(result.entries.count) / \(request.assetIDs.count)枚"
            }
            result.state = "complete"
            try persist()
            message = "\(result.entries.count)枚の原本を取り出せます"
        } catch {
            result.state = "failed"
            result.error = error.localizedDescription
            try? persist()
            message = error.localizedDescription
        }
    }
}
#endif
