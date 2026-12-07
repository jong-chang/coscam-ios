import Foundation

// A byte-for-byte cache of the same originals saved to Photos. This lets a
// development Mac retrieve a whole test without touching the photo library.
// Each manifest is committed after its file; an incomplete test stays partial.
actor FlashTestExports {
    struct Entry: Codable, Equatable {
        let shot: FlashTimingTestShot
        let file: String
    }
    struct Manifest: Codable {
        let batch: UUID
        let total: Int
        var entries: [Entry]
        var complete: Bool { entries.map(\.shot.index).sorted() == Array(1...total) }
    }
    let root: URL
    init(root: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FlashTestExports", isDirectory: true)) {
        self.root = root
    }
    func store(_ data: Data, shot: FlashTimingTestShot, fileExtension: String) throws -> [URL] {
        guard !data.isEmpty, (1...FlashTimingTestPlan.maximumShots).contains(shot.total),
              (1...shot.total).contains(shot.index), ["dng", "jpg", "jpeg", "heic", "heif"].contains(fileExtension) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let fm = FileManager.default
        let folder = root.appendingPathComponent(shot.batch.uuidString, isDirectory: true)
        let manifestURL = folder.appendingPathComponent("manifest.json")
        var manifest: Manifest
        if fm.fileExists(atPath: manifestURL.path) {
            manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
            guard manifest.batch == shot.batch, manifest.total == shot.total,
                  !manifest.entries.contains(where: { $0.shot.index == shot.index }) else { throw CocoaError(.fileWriteUnknown) }
        } else {
            guard shot.index == 1 else { throw CocoaError(.fileNoSuchFile) }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            manifest = Manifest(batch: shot.batch, total: shot.total, entries: [])
            // Originals remain in Photos. Only expire our own old export caches.
            let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? []
            for old in folders where old != folder && UUID(uuidString: old.lastPathComponent) != nil {
                if let created = try? old.resourceValues(forKeys: [.creationDateKey]).creationDate,
                   Date().timeIntervalSince(created) > 2 * 86400 { try? fm.removeItem(at: old) }
            }
        }
        let condition = shot.flashOffReference == true ? "OFF" : "ON"
        let filename = String(format: "%03d_%@", shot.index, condition) + "." + fileExtension
        let file = folder.appendingPathComponent(filename)
        try data.write(to: file, options: .atomic)
        manifest.entries.append(Entry(shot: shot, file: filename))
        manifest.entries.sort { $0.shot.index < $1.shot.index }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encoded = try encoder.encode(manifest)
        try encoded.write(to: manifestURL, options: .atomic)
        // Readers validate the count / indexes, rather than trusting a label.
        try encoded.write(to: root.appendingPathComponent("latest.json"), options: .atomic)
        return manifest.entries.map { folder.appendingPathComponent($0.file) }
    }
}
