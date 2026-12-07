import Foundation

// Capture only bounded diagnostic facts. Never serialize localized descriptions,
// filenames, URLs, or an arbitrary userInfo dictionary. Not a retry/save policy.
struct PhotoSaveFailureEvidence: Codable, Equatable {
    struct ErrorNode: Codable, Equatable {
        let domain: String
        let code: Int
        let parentIndex: Int?
        let relation: String
    }
    let schema: String = "coscam-photos-save-failure-v1"
    let errors: [ErrorNode]
    let chainTruncated: Bool
    let cycleObserved: Bool
    let resourceBytes: Int
    let resourceType: String
    let isRAW: Bool
    let flashMetadataVerified: Bool

    private static let domains: Set<String> = ["PHPhotosErrorDomain", "NSCocoaErrorDomain", "NSPOSIXErrorDomain",
        "NSOSStatusErrorDomain", "NSURLErrorDomain", "PLPhotosErrorDomain", "CloudPhotoLibraryErrorDomain",
        "CKErrorDomain", "PAErrorDomain"]
    private static let imageTypes: Set<String> = ["com.adobe.raw-image", "public.camera-raw-image", "public.tiff",
        "public.jpeg", "public.heic", "public.heif", "public.png", "com.apple.proraw-image"]

    init(error: Error, resourceBytes: Int, detectedType: String?, isRAW: Bool, flashMetadataVerified: Bool) {
        self.resourceBytes = max(0, resourceBytes)
        resourceType = detectedType.map { Self.imageTypes.contains($0) ? $0 : "other" } ?? "unavailable"
        self.isRAW = isRAW; self.flashMetadataVerified = flashMetadataVerified
        var queue: [(NSError, Int?, String)] = [(error as NSError, nil, "root")]
        var nodes: [ErrorNode] = [], seen = Set<ObjectIdentifier>(), truncated = false, cycle = false
        while !queue.isEmpty && nodes.count < 4 {
            let (current, parent, relation) = queue.removeFirst()
            guard seen.insert(ObjectIdentifier(current)).inserted else { cycle = true; continue }
            let index = nodes.count
            nodes.append(.init(domain: Self.domains.contains(current.domain) ? current.domain : "other",
                code: current.code, parentIndex: parent, relation: relation))
            func append(_ error: NSError, _ relation: String) {
                guard nodes.count + queue.count < 4 else { truncated = true; return }
                queue.append((error, index, relation))
            }
            if let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError { append(underlying, "underlying") }
            if let multiple = current.userInfo[NSMultipleUnderlyingErrorsKey] as? [NSError] {
                for error in multiple.prefix(4) { append(error, "multiple") }
                if multiple.count > 4 { truncated = true }
            }
        }
        errors = nodes; chainTruncated = truncated || !queue.isEmpty; cycleObserved = cycle
    }

    // First failure wins. The diagnostic never replaces any captured original,
    // changes Photos permission, changes its resource options, or retries a save.
    func writeOnce(in folder: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= 4096 else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: folder.appendingPathComponent("photos-save-failure.json"), options: .withoutOverwriting)
    }
}
