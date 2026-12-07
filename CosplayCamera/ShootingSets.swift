import SwiftUI
import AVFoundation
import Photos
import ImageIO
import CoreMotion
import Vision
import GoogleSignIn
import UniformTypeIdentifiers

struct ShootingSet: Codable, Identifiable {
    var id = UUID().uuidString
    var event: String
    var name: String
    var updated = Date()
    var assets: [String] = []
    var thumbnail: Data?
    var coverAsset: String?
    var socialContact: String?
}
final class ShootingSets: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    @Published var sets: [ShootingSet] = []
    @Published var selected = ""
    @Published var event = ""
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("shooting-sets.json")
    override init() {
        super.init()
        if let data = try? Data(contentsOf: file), let loaded = try? JSONDecoder().decode([ShootingSet].self, from: data) { sets = loaded }
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd"
        event = formatter.string(from: Date())
        selected = sets.filter { $0.event == event }.sorted { $0.updated > $1.updated }.first?.id ?? ""
        PHPhotoLibrary.shared().register(self)
    }
    deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
    func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in self?.reconcileLibrary() }
    }
    @MainActor func reconcileLibrary() {
        // Limited access is not evidence that a photo was deleted.
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        let ids = Set(sets.flatMap(\.assets))
        guard !ids.isEmpty else { return }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
        var present = Set<String>()
        fetched.enumerateObjects { asset, _, _ in present.insert(asset.localIdentifier) }
        let missing = ids.subtracting(present)
        guard !missing.isEmpty else { return }
        let previous = sets
        let previousSelection = selected
        var emptied = Set<String>()
        for index in sets.indices {
            let oldCount = sets[index].assets.count
            sets[index].assets.removeAll { missing.contains($0) }
            if oldCount != sets[index].assets.count {
                if sets[index].assets.isEmpty { emptied.insert(sets[index].id) }
                if sets[index].coverAsset.map(missing.contains) ?? true {
                    sets[index].coverAsset = nil
                    sets[index].thumbnail = nil
                }
            }
        }
        sets.removeAll { emptied.contains($0.id) }
        if emptied.contains(selected) { selected = "" }
        do { try persist() } catch { sets = previous; selected = previousSelection }
    }
    var current: ShootingSet? { sets.first { $0.id == selected } }
    func persist() throws { try JSONEncoder().encode(sets).write(to: file, options: .atomic) }
    @discardableResult func create() throws -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        let today = formatter.string(from: Date())
        let item = ShootingSet(event: today, name: "撮影\(sets.filter { $0.event == today }.count + 1)")
        sets.append(item)
        do { try persist() } catch { sets.removeLast(); throw error }
        event = today
        selected = item.id
        return item.id
    }
    func rename(_ id: String, to name: String, social: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = sets.firstIndex(where: { $0.id == id }) else { return }
        let previous = sets[index]
        sets[index].name = trimmed
        sets[index].socialContact = social.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try persist() } catch { sets[index] = previous; throw error }
    }
    func setCover(_ asset: String, image: UIImage, setID: String) throws {
        guard let index = sets.firstIndex(where: { $0.id == setID }), sets[index].assets.contains(asset) else { throw CocoaError(.fileNoSuchFile) }
        let old = sets[index]
        let size = CGSize(width: 160, height: 160)
        sets[index].thumbnail = UIGraphicsImageRenderer(size: size).image { _ in
            let scale = max(160 / image.size.width, 160 / image.size.height)
            let w = image.size.width * scale, h = image.size.height * scale
            image.draw(in: CGRect(x: (160-w)/2, y: (160-h)/2, width: w, height: h))
        }.jpegData(compressionQuality: 0.8)
        sets[index].coverAsset = asset
        do { try persist() } catch { sets[index] = old; throw error }
    }
    func record(_ asset: String, in id: String, image: UIImage?) throws {
        guard let index = sets.firstIndex(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        let old = sets[index]
        sets[index].assets.append(asset)
        sets[index].updated = Date()
        if let image, sets[index].coverAsset == nil {
            let size = CGSize(width: 160, height: 160)
            sets[index].thumbnail = UIGraphicsImageRenderer(size: size).image { _ in
                let scale = max(160 / image.size.width, 160 / image.size.height)
                let width = image.size.width * scale, height = image.size.height * scale
                image.draw(in: CGRect(x: (160-width)/2, y: (160-height)/2, width: width, height: height))
            }.jpegData(compressionQuality: 0.7)
        }
        do { try persist() } catch { sets[index] = old; throw error }
    }
}

// MARK: - Appearance-based reacquisition
