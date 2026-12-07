import Foundation
import Photos
import SwiftUI
import UIKit

private final class FavoritePhotoKitReply: @unchecked Sendable {
    private let lock = NSLock()
    private var problem: Error?
    private var accepted = Set<String>()
    func fail(_ error: Error) { lock.lock(); problem = error; lock.unlock() }
    func accept(_ ids: Set<String>) { lock.lock(); accepted = ids; lock.unlock() }
    func result() throws -> FavoriteAcceptedCommit {
        lock.lock(); defer { lock.unlock() }
        if let problem { throw problem }
        return FavoriteAcceptedCommit(ids: accepted)
    }
}

@MainActor final class StandardPhotoFavoritesBackend: NSObject, FavoriteLibraryBackend, PHPhotoLibraryChangeObserver {
    var changed: (() -> Void)?
    // PHAssets are immutable snapshots; retain fetched results for library
    // observation, then replace them and re-fetch on every external change.
    private var observedIDs = Set<String>()
    private var observedResult: PHFetchResult<PHAsset>?
    override init() { super.init(); PHPhotoLibrary.shared().register(self) }
    deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
    nonisolated private static func accessValue(_ value: PHAuthorizationStatus) -> FavoriteAccess {
        switch value {
        case .authorized: return .authorized
        case .limited: return .limited
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }
    var access: FavoriteAccess { Self.accessValue(PHPhotoLibrary.authorizationStatus(for: .readWrite)) }
    func requestAccess() async -> FavoriteAccess { Self.accessValue(await PHPhotoLibrary.requestAuthorization(for: .readWrite)) }
    func observeTargets(_ ids: Set<String>) {
        observedIDs = ids
        observedResult = ids.isEmpty || !access.canReadWrite ? nil : PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
    }
    func read(_ ids: Set<String>) -> [String: FavoriteAssetState] {
        guard access.canReadWrite, !ids.isEmpty else { return [:] }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
        if ids == observedIDs { observedResult = result }
        var records: [String: FavoriteAssetState] = [:]
        result.enumerateObjects { asset, _, _ in
            records[asset.localIdentifier] = FavoriteAssetState(id: asset.localIdentifier, favorite: asset.isFavorite, editable: asset.canPerform(.properties))
        }
        return records
    }
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let result = self.observedResult, let details = changeInstance.changeDetails(for: result) else { return }
            self.observedResult = details.fetchResultAfterChanges
            self.changed?()
        }
    }
    func change(_ ids: Set<String>, mutation: FavoriteMutation) async throws -> FavoriteAcceptedCommit {
        guard access.canReadWrite else { throw FavoriteProblem(text: "写真の変更許可がありません。") }
        let reply = FavoritePhotoKitReply()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<FavoriteAcceptedCommit, Error>) in
            PHPhotoLibrary.shared().performChanges {
                // Re-read exact targets INSIDE the change block. PhotoKit has no
                // conditional atomic CAS; a later cross-device race is still possible.
                guard Self.accessValue(PHPhotoLibrary.authorizationStatus(for: .readWrite)).canReadWrite else {
                    reply.fail(FavoriteProblem(text: "写真へのアクセスが変更されました。")); return
                }
                let result = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
                var assets: [String: PHAsset] = [:]
                result.enumerateObjects { asset, _, _ in assets[asset.localIdentifier] = asset }
                guard Set(assets.keys) == ids else {
                    reply.fail(FavoriteProblem(text: "対象写真を再確認できません。別の写真は変更しません。")); return
                }
                guard assets.values.allSatisfy({ $0.canPerform(.properties) }) else {
                    reply.fail(FavoriteProblem(text: "お気に入りを変更できない対象があります。変更を停止しました。")); return
                }
                switch mutation {
                case .set(let target, let expected):
                    guard expected.count == ids.count, assets.allSatisfy({ expected[$0.key] == $0.value.isFavorite }) else {
                        reply.fail(FavoriteProblem(text: "写真アプリ等でお気に入りが変わりました。最新表示を確認し、もう一度操作してください。")); return
                    }
                    for asset in assets.values where asset.isFavorite != target { PHAssetChangeRequest(for: asset).isFavorite = target }
                case .addOnly:
                    for asset in assets.values where !asset.isFavorite { PHAssetChangeRequest(for: asset).isFavorite = true }
                }
                reply.accept(ids)
            } completionHandler: { success, error in
                guard success else { continuation.resume(throwing: error ?? FavoriteProblem(text: "写真のお気に入りを変更できませんでした。対象は要確認として保持します。")); return }
                do { continuation.resume(returning: try reply.result()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
}

@MainActor final class PhotoFavorites: ObservableObject {
    static let shared = PhotoFavorites()
    @Published private(set) var favoriteIDs = Set<String>()
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var accessMessage = ""
    @Published private(set) var pendingCount = 0
    @Published private(set) var reviewCount = 0
    @Published private(set) var unavailableCount = 0
    @Published private(set) var uneditableCount = 0
    @Published private(set) var legacyCorrupt = false
    let coordinator: FavoriteCoordinator
    private let backend: StandardPhotoFavoritesBackend
    private var foregroundObserver: NSObjectProtocol?
    private var scopes: [String: Set<String>] = [:]
    private init() {
        backend = StandardPhotoFavoritesBackend()
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PhotosFavoriteMigration", isDirectory: true)
        coordinator = FavoriteCoordinator(backend: backend, persistence: FavoriteFilePersistence(directory: folder),
            legacyValue: { UserDefaults.standard.object(forKey: "camera.favoriteAssets") })
        coordinator.changed = { [weak self] in self?.publish() }
        backend.changed = { [weak self] in self?.coordinator.reload() }
        foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.coordinator.reload() }
        }
        publish()
    }
    private func publish() {
        favoriteIDs = coordinator.favoriteIDs; busy = coordinator.busy; message = coordinator.storageFailure ?? coordinator.message
        accessMessage = coordinator.accessMessage; pendingCount = coordinator.pendingCount; reviewCount = coordinator.reviewCount
        legacyCorrupt = coordinator.legacyCorrupt
        unavailableCount = coordinator.unavailableCount; uneditableCount = coordinator.uneditableCount
    }
    func observe(_ ids: Set<String>, scope: String) {
        scopes[scope] = ids; updateObservation()
    }
    func stopObserving(scope: String) { scopes.removeValue(forKey: scope); updateObservation() }
    private func updateObservation() {
        let ids = Set(scopes.values.flatMap { $0 })
        backend.observeTargets(ids); coordinator.observe(ids)
    }
    func refresh() { coordinator.reload() }
    func toggle(_ ids: Set<String>, target: Bool, expected: [String: Bool]) async { await coordinator.toggle(ids, target: target, expected: expected) }
    func migrate() async { await coordinator.migratePending() }
    func recheck() async { await coordinator.recheckReview() }
    func standardFavoriteIDs(in ids: [String]) async throws -> [String] { try await coordinator.standardFavoriteIDs(in: ids) }
}

struct PhotoFavoriteStatus: View {
    @ObservedObject private var favorites = PhotoFavorites.shared
    @State private var confirmingMigration = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !favorites.accessMessage.isEmpty { Text(favorites.accessMessage).font(.caption) }
            if !favorites.message.isEmpty { Text(favorites.message).font(.caption).accessibilityIdentifier("favorites.status") }
            if favorites.legacyCorrupt { Text("旧COSCAMのスター情報を読み込めません。保存情報は保持しています。").font(.caption).foregroundStyle(.orange) }
            if favorites.pendingCount > 0 || favorites.reviewCount > 0 || favorites.legacyCorrupt {
                Text("旧COSCAMの星：未移行\(favorites.pendingCount)件・要確認\(favorites.reviewCount)件。取得不可\(favorites.unavailableCount)・変更不可\(favorites.uneditableCount)。共有は写真アプリのお気に入りだけです。")
                    .font(.caption).accessibilityIdentifier("favorites.migrationCounts")
                HStack {
                    Button("未移行\(favorites.pendingCount)件を追加") { confirmingMigration = true }
                        .disabled(favorites.busy || (favorites.pendingCount == 0 && !favorites.legacyCorrupt))
                        .accessibilityIdentifier("favorites.migrate")
                    if favorites.reviewCount > 0 {
                        Button("要確認を再確認（追加なし）") { Task { await favorites.recheck() } }
                            .disabled(favorites.busy).accessibilityIdentifier("favorites.recheck")
                    }
                }.font(.caption)
            }
            if favorites.busy { ProgressView("写真のお気に入りを更新中…") }
        }
        .confirmationDialog("旧COSCAMの星を写真アプリのお気に入りへ追加", isPresented: $confirmingMigration, titleVisibility: .visible) {
            Button("対象を確認して追加") { Task { await favorites.migrate() } }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("旧スターの対象だけを標準のお気に入りへ追加します。既存のお気に入りと旧記録は消しません。iCloud写真を使っている場合は標準Photosの状態が同期対象です。取得できない写真は保留します。未確定の要確認は自動追加しません。")
        }
    }
}
