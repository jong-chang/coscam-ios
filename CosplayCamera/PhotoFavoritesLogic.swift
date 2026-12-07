import Foundation
import CryptoKit

enum FavoriteAccess: String, Codable { case notDetermined, authorized, limited, denied, restricted, unknown
    var canReadWrite: Bool { self == .authorized || self == .limited }
}
struct FavoriteAssetState: Equatable {
    let id: String
    let favorite: Bool
    let editable: Bool
}
enum FavoriteMutation {
    case set(Bool, expected: [String: Bool])
    case addOnly
}
struct FavoriteAcceptedCommit { let ids: Set<String> }
struct FavoriteProblem: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}
@MainActor protocol FavoriteLibraryBackend: AnyObject {
    var access: FavoriteAccess { get }
    func requestAccess() async -> FavoriteAccess
    func read(_ ids: Set<String>) -> [String: FavoriteAssetState]
    func change(_ ids: Set<String>, mutation: FavoriteMutation) async throws -> FavoriteAcceptedCommit
}

struct FavoriteMigrationLedger: Codable {
    var version = 1
    var legacyIDs = Set<String>()
    var imported = Set<String>()
    var alreadyFavorite = Set<String>()
    var userOverride = Set<String>()
    var inFlight: [String: String] = [:]
    var needsReview = Set<String>()
    var unresolved: [String: String] = [:]
    var backups: [String] = []
    var handled: Set<String> { imported.union(alreadyFavorite).union(userOverride).union(needsReview).union(inFlight.keys) }
    var pending: Set<String> { legacyIDs.subtracting(handled) }
}
protocol FavoriteLedgerPersistence: AnyObject {
    func load() throws -> FavoriteMigrationLedger
    func save(_ ledger: FavoriteMigrationLedger) throws
    func backup(_ raw: Any?) throws -> String
}
final class FavoriteFilePersistence: FavoriteLedgerPersistence {
    let directory: URL
    var ledgerURL: URL { directory.appendingPathComponent("migration-v1.json") }
    init(directory: URL) { self.directory = directory }
    func load() throws -> FavoriteMigrationLedger {
        guard FileManager.default.fileExists(atPath: ledgerURL.path) else { return FavoriteMigrationLedger() }
        let state = try JSONDecoder().decode(FavoriteMigrationLedger.self, from: Data(contentsOf: ledgerURL))
        guard state.version == 1 else { throw FavoriteProblem(text: "旧スターの保存情報を読み込めません。記録は保持しています。") }
        return state
    }
    func save(_ ledger: FavoriteMigrationLedger) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let bytes = try JSONEncoder().encode(ledger)
        try bytes.write(to: ledgerURL, options: .atomic)
    }
    func backup(_ raw: Any?) throws -> String {
        // Preserve the raw property's type, array order and duplicates. This is
        // a backup serialization, not the original UserDefaults domain bytes.
        let payload: [String: Any] = raw.map { ["key": "camera.favoriteAssets", "present": true, "value": $0] }
            ?? ["key": "camera.favoriteAssets", "present": false]
        let bytes = try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("legacy-" + hash + ".plist")
        if FileManager.default.fileExists(atPath: file.path) {
            guard try Data(contentsOf: file) == bytes else { throw FavoriteProblem(text: "旧スターの保存情報を確認できません。写真への変更を停止しました。") }
        } else { try bytes.write(to: file, options: .withoutOverwriting) }
        return file.lastPathComponent
    }
}

@MainActor final class FavoriteCoordinator {
    let backend: FavoriteLibraryBackend
    let persistence: FavoriteLedgerPersistence
    let legacyValue: () -> Any?
    private(set) var ledger = FavoriteMigrationLedger()
    private(set) var favoriteIDs = Set<String>()
    private(set) var observedIDs = Set<String>()
    private(set) var busy = false
    private(set) var message = ""
    private(set) var storageFailure: String?
    private(set) var legacyCorrupt = false
    var changed: (() -> Void)?
    init(backend: FavoriteLibraryBackend, persistence: FavoriteLedgerPersistence, legacyValue: @escaping () -> Any?) {
        self.backend = backend; self.persistence = persistence; self.legacyValue = legacyValue
        do {
            ledger = try persistence.load()
            // An interrupted intent is ambiguous. Never automatically re-add
            // even if an eventual read is false or the old key still contains it.
            ledger.needsReview.formUnion(ledger.inFlight.keys)
        } catch { storageFailure = "移行記録を読み込めません。上書きせず写真への変更を停止します。" }
        inspectLegacy()
    }
    private func parsedLegacy(_ raw: Any?) -> [String]? {
        guard let raw else { return [] }
        guard let values = raw as? [Any], values.allSatisfy({ $0 is String }) else { return nil }
        return values.compactMap { $0 as? String }
    }
    private func inspectLegacy() {
        guard let values = parsedLegacy(legacyValue()) else { legacyCorrupt = true; return }
        ledger.legacyIDs.formUnion(values)
    }
    var pendingCount: Int { ledger.pending.count }
    var unavailableCount: Int { ledger.pending.filter { ledger.unresolved[$0] == "unavailable" }.count }
    var uneditableCount: Int { ledger.pending.filter { ledger.unresolved[$0] == "uneditable" }.count }
    var reviewCount: Int { ledger.needsReview.union(ledger.inFlight.keys).count }
    var accessMessage: String {
        switch backend.access {
        case .limited: return "写真への限定アクセス中です。表示できない旧スターは保留して残します。"
        case .denied: return "写真へのアクセスが未許可です。設定で許可してから再確認してください。"
        case .restricted: return "写真へのアクセスが制限されています。"
        case .notDetermined: return "写真へのアクセスは未確認です。"
        case .unknown: return "写真へのアクセス状態を確認できません。"
        case .authorized: return ""
        }
    }
    func observe(_ ids: Set<String>) { observedIDs = ids; reload() }
    func reload() {
        let records = backend.access.canReadWrite ? backend.read(observedIDs) : [:]
        favoriteIDs = Set(records.values.filter(\.favorite).map(\.id))
        changed?()
    }
    func authorization() async throws {
        let access = backend.access == .notDetermined ? await backend.requestAccess() : backend.access
        guard access.canReadWrite else { reload(); throw FavoriteProblem(text: accessMessage) }
    }
    private func persist() throws {
        do { try persistence.save(ledger) }
        catch {
            storageFailure = "移行・操作記録を保存できません。追加の変更を停止しました。旧スターと事前記録は保持します。"
            throw FavoriteProblem(text: storageFailure!)
        }
    }
    private func backupLegacy() throws {
        guard storageFailure == nil else { throw FavoriteProblem(text: storageFailure!) }
        let raw = legacyValue()
        let name: String
        do { name = try persistence.backup(raw) }
        catch { storageFailure = "旧スターをバックアップできません。写真への変更を停止しました。"; throw FavoriteProblem(text: storageFailure!) }
        if !ledger.backups.contains(name) { ledger.backups.append(name) }
        if let values = parsedLegacy(raw) { ledger.legacyIDs.formUnion(values) }
        else { legacyCorrupt = true }
        try persist()
    }
    private func beginIntent(_ ids: Set<String>, operation: String) throws {
        for id in ids { ledger.inFlight[id] = operation }
        try persist() // Durable BEFORE requesting any PhotoKit mutation.
    }
    private func accept(_ ids: Set<String>, migration: Bool) throws {
        for id in ids {
            ledger.inFlight.removeValue(forKey: id)
            ledger.needsReview.remove(id); ledger.unresolved.removeValue(forKey: id)
        }
        if migration { ledger.imported.formUnion(ids) } else { ledger.userOverride.formUnion(ids) }
        try persist() // Accepted commit IDs, not a post-commit favorite re-read.
    }
    private func uncertain(_ ids: Set<String>, reason: String) {
        ledger.needsReview.formUnion(ids)
        for id in ids { ledger.unresolved[id] = reason }
        try? persist() // A failed save sets a visible storageFailure and stops writes.
    }
    func toggle(_ selected: Set<String>, target: Bool, expected: [String: Bool]) async {
        guard !busy, !selected.isEmpty else { return }
        let ids = selected // Frozen exact targets, never a cached global star set.
        busy = true; message = "写真のお気に入りを更新しています…"; changed?()
        defer { busy = false; reload() }
        var intent = false
        do {
            try await authorization(); try backupLegacy()
            let records = backend.read(ids)
            guard records.count == ids.count else { throw FavoriteProblem(text: "選択写真の一部にアクセスできません。別の写真は変更しません。") }
            guard records.values.allSatisfy(\.editable) else { throw FavoriteProblem(text: "選択写真にお気に入りを変更できないものがあります。写真アプリで確認してください。") }
            guard Set(expected.keys) == ids, records.allSatisfy({ expected[$0.key] == $0.value.favorite }) else {
                throw FavoriteProblem(text: "表示後に写真のお気に入りが変わりました。最新表示を確認してから操作してください。")
            }
            try beginIntent(ids, operation: target ? "user-set-true" : "user-set-false"); intent = true
            let accepted = try await backend.change(ids, mutation: .set(target, expected: expected))
            guard accepted.ids == ids else { throw FavoriteProblem(text: "お気に入りの変更完了を確認できません。要確認として保持します。") }
            try accept(accepted.ids, migration: false)
            message = "選択した\(ids.count)枚の写真のお気に入りを更新しました。"
        } catch {
            if intent && storageFailure == nil { uncertain(ids, reason: error.localizedDescription) }
            message = storageFailure ?? error.localizedDescription
        }
    }
    func migratePending() async {
        guard !busy else { return }
        busy = true; message = "旧COSCAMの星を確認しています…"; changed?()
        defer { busy = false; reload() }
        do {
            try await authorization(); try backupLegacy()
            guard !legacyCorrupt else { throw FavoriteProblem(text: "旧COSCAMのスター情報を読み込めません。保存情報を保持し、移行を停止しました。") }
            let targets = ledger.pending
            let records = backend.read(targets)
            var changes = Set<String>()
            for id in targets {
                guard let asset = records[id] else { ledger.unresolved[id] = "unavailable"; continue }
                if asset.favorite {
                    ledger.alreadyFavorite.insert(id); ledger.unresolved.removeValue(forKey: id)
                } else if asset.editable { changes.insert(id) }
                else { ledger.unresolved[id] = "uneditable" }
            }
            try persist()
            var acceptedCount = 0
            if !changes.isEmpty {
                message = "旧スター\(changes.count)件を写真のお気に入りへ追加しています…"; changed?()
                try beginIntent(changes, operation: "legacy-add-only")
                do {
                    let accepted = try await backend.change(changes, mutation: .addOnly)
                    guard accepted.ids == changes else { throw FavoriteProblem(text: "旧スターの追加完了を確認できません") }
                    try accept(accepted.ids, migration: true); acceptedCount = accepted.ids.count
                } catch {
                    if storageFailure == nil { uncertain(changes, reason: error.localizedDescription) }
                    if storageFailure != nil { throw error }
                }
            }
            message = "追加完了\(acceptedCount)件・未移行\(pendingCount)件（取得不可\(unavailableCount)・変更不可\(uneditableCount)）・要確認\(reviewCount)件。既存のお気に入りと旧スターは保持しています。"
        } catch { message = storageFailure ?? error.localizedDescription }
    }
    func recheckReview() async {
        guard !busy else { return }
        busy = true; message = "要確認の旧スターを再確認しています（追加はしません）…"; changed?()
        defer { busy = false; reload() }
        do {
            try await authorization(); try backupLegacy()
            let records = backend.read(ledger.needsReview.union(ledger.inFlight.keys))
            for asset in records.values where asset.favorite {
                ledger.alreadyFavorite.insert(asset.id); ledger.needsReview.remove(asset.id)
                ledger.inFlight.removeValue(forKey: asset.id); ledger.unresolved.removeValue(forKey: asset.id)
            }
            try persist()
            message = "要確認\(reviewCount)件を保持。追加済みか確認できない写真は自動追加しません。必要な写真は通常の星ボタンで選んで変更してください。"
        } catch { message = storageFailure ?? error.localizedDescription }
    }
    func standardFavoriteIDs(in orderedIDs: [String]) async throws -> [String] {
        guard !busy else { throw FavoriteProblem(text: "お気に入り更新の完了を待ってから共有してください。") }
        try await authorization()
        guard !busy else { throw FavoriteProblem(text: "お気に入り更新が始まりました。完了を待ってから共有してください。") }
        let records = backend.read(Set(orderedIDs))
        guard records.count == Set(orderedIDs).count else { throw FavoriteProblem(text: "セットの一部の写真を確認できません。アクセス範囲を確認してください。旧スターだけの写真は共有対象に加えません。") }
        var seen = Set<String>()
        return orderedIDs.filter { seen.insert($0).inserted && records[$0]?.favorite == true }
    }
}
