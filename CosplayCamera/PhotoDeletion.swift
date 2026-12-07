import SwiftUI
import Photos

@MainActor
private enum PhotoDeletionRequest {
    static var pending = false
}

@MainActor
private final class PhotoDeletionReply {
    var continuation: CheckedContinuation<Void, Error>?
    init(_ continuation: CheckedContinuation<Void, Error>) { self.continuation = continuation }
    func finish(_ error: Error?) {
        guard let continuation else { return }
        self.continuation = nil
        if let error { continuation.resume(throwing: error) }
        else { continuation.resume() }
    }
}

extension ShootingSets {
    @MainActor private static func removeFromPhotoLibrary(_ assets: [PHAsset], progress: @escaping @MainActor (String) -> Void) async throws {
        guard !PhotoDeletionRequest.pending else {
            throw NSError(domain: "PhotoDeletion", code: 5, userInfo: [NSLocalizedDescriptionKey: "前の削除依頼の応答がまだありません。追加の削除は送信していません。標準の「写真」で削除してから戻ってください。"])
        }
        PhotoDeletionRequest.pending = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let reply = PhotoDeletionReply(continuation)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(20))
                reply.finish(NSError(domain: "PhotoDeletion", code: 4, userInfo: [NSLocalizedDescriptionKey: "iPhoneから削除の応答がありません。削除完了は確認できていません。画面を閉じて標準の「写真」で削除できます。依頼自体は取り消せないため、遅れて確認画面が出る場合があります。"] ))
            }
            PHPhotoLibrary.shared().performChanges({
                NSLog("COS CAM deletion: change block entered (%ld photos)", assets.count)
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
                NSLog("COS CAM deletion: delete request created")
                Task { @MainActor in progress("iPhoneの削除許可・完了を待っています") }
            }, completionHandler: { success, error in
                NSLog("COS CAM deletion: completed success=%d error=%@", success, String(describing: error))
                Task { @MainActor in
                    PhotoDeletionRequest.pending = false
                    reply.finish(success ? nil : (error ?? CocoaError(.userCancelled)))
                }
            })
        }
    }
    @MainActor func deletePhotos(_ ids: Set<String>, removingSet setID: String? = nil, progress: @escaping @MainActor (String) -> Void = { _ in }) async throws {
        progress("写真へのアクセスを確認しています")
        let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard permission == .authorized || permission == .limited else { throw CocoaError(.fileReadNoPermission) }
        progress("削除する写真を確認しています")
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
        // Do not discard registrations when limited access prevents deleting some photos.
        guard fetched.count == ids.count else { throw NSError(domain: "PhotoDeletion", code: 1, userInfo: [NSLocalizedDescriptionKey: "一部の写真にアクセスできません。写真へのアクセスを許可してから再試行してください。すでに削除した写真がある場合も、セットの登録内容を確認してください。"]) }
        if !ids.isEmpty {
            var assets: [PHAsset] = []
            fetched.enumerateObjects { asset, _, _ in assets.append(asset) }
            guard assets.allSatisfy({ $0.canPerform(.delete) }) else {
                throw NSError(domain: "PhotoDeletion", code: 3, userInfo: [NSLocalizedDescriptionKey: "削除できない写真が含まれています。写真アプリで状態を確認してください。"])
            }
            progress("写真ライブラリに削除を依頼しています")
            try await Self.removeFromPhotoLibrary(assets, progress: progress)
        }
        progress("撮影セットを更新しています")
        var emptiedSets = Set<String>()
        for index in sets.indices {
            let old = sets[index].assets
            sets[index].assets.removeAll { ids.contains($0) }
            if old != sets[index].assets {
                if sets[index].assets.isEmpty { emptiedSets.insert(sets[index].id) }
                if sets[index].coverAsset.map({ ids.contains($0) }) ?? true {
                    sets[index].coverAsset = nil; sets[index].thumbnail = nil
                }
            }
        }
        if let setID { emptiedSets.insert(setID) }
        sets.removeAll { emptiedSets.contains($0.id) }
        if emptiedSets.contains(selected) { selected = "" }
        // Standard Photos deletion already removes the asset's favorite state.
        // Keep the legacy key read-only so inaccessible/pending migration IDs
        // and its raw ordered backup cannot be silently discarded.
        var crops = UserDefaults.standard.dictionary(forKey: "camera.cropChoices") as? [String: String] ?? [:]
        for id in ids {
            crops.removeValue(forKey: id)
            UserDefaults.standard.removeObject(forKey: "camera.cropOffset." + id)
            UserDefaults.standard.removeObject(forKey: "camera.cropZoom." + id)
        }
        UserDefaults.standard.set(crops, forKey: "camera.cropChoices")
        do { try persist() } catch {
            throw NSError(domain: "PhotoDeletion", code: 2, userInfo: [NSLocalizedDescriptionKey: "写真の削除は完了しましたが、セットの記録を保存できませんでした。"])
        }
    }
}

struct PhotoDeletionView: View {
    @ObservedObject var store: ShootingSets
    let set: ShootingSet
    var singleID: String? = nil
    var selectedIDs: Set<String>? = nil
    var removeSet = false
    @Environment(\.dismiss) private var dismiss
    @State private var picked = Set<String>()
    @State private var assets: [PHAsset] = []
    @State private var confirming = false
    @State private var busy = false
    @State private var deletionStage = "削除を準備しています"
    @State private var message = ""
    private var targets: Set<String> { removeSet ? Set(set.assets) : picked }
    private func deleteSelected() {
        let ids = targets; busy = true
        Task { @MainActor in
            do { try await store.deletePhotos(ids, removingSet: removeSet ? set.id : nil, progress: { deletionStage = $0 }); dismiss() }
            catch { message = error.localizedDescription }
            busy = false
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(removeSet ? "このセットと中の写真を削除します。" : (singleID != nil ? "この写真を削除します。" : (selectedIDs != nil ? "選んだ写真を確認してください。" : "削除する写真を選んでください。")))
                    Text("iPhoneの「写真」からも削除されます。iCloud写真を使用している場合は同期先にも反映されます。最後の一枚を削除するとセットも消えます。Googleドライブに共有済みの写真は残ります。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !message.isEmpty { Text(message).foregroundStyle(.red) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))]) {
                        ForEach(assets, id: \.localIdentifier) { asset in
                            Button {
                                if picked.contains(asset.localIdentifier) { picked.remove(asset.localIdentifier) }
                                else { picked.insert(asset.localIdentifier) }
                            } label: {
                                SetAssetImage(asset: asset).frame(height: 120).clipped().contentShape(Rectangle())
                                    .overlay(alignment: .bottomTrailing) {
                                        Image(systemName: targets.contains(asset.localIdentifier) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(.white, .blue).font(.title2).padding(6)
                                    }
                            }.buttonStyle(.plain).disabled(removeSet || singleID != nil || busy)
                        }
                    }
                }.padding()
            }
            .navigationTitle(removeSet ? "セットを削除" : (singleID != nil ? "この写真を削除" : "選択削除"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .topBarTrailing) {
                    if !removeSet && singleID == nil { Button("すべて選択") { picked = Set(assets.map(\.localIdentifier)) }.disabled(busy) }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button(role: .destructive) { deleteSelected() } label: { Label("\(targets.count)枚を削除", systemImage: "trash") }
                        .labelStyle(.titleAndIcon)
                        .disabled(busy || (!removeSet && targets.isEmpty))
                        .accessibilityIdentifier("photo.confirmDelete")
                }
            }
            .overlay { if busy { ProgressView(deletionStage).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            .task {
                let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                guard permission == .authorized || permission == .limited else { message = "写真へのアクセスを許可してください"; return }
                let ids = singleID.map { [$0] } ?? set.assets.filter { selectedIDs?.contains($0) ?? true }
                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                var found: [String: PHAsset] = [:]; fetched.enumerateObjects { asset, _, _ in found[asset.localIdentifier] = asset }
                assets = PhotoAssetOrder.newestFirst(ids.compactMap { found[$0] }, captureOrder: ids)
                if let singleID { picked = [singleID] }
                else if selectedIDs != nil { picked = Set(assets.map(\.localIdentifier)) }
                if assets.count != ids.count { message = "一部の写真を読み込めません。アクセス許可を確認してください。" }
            }
        }.interactiveDismissDisabled(busy)
    }
}

struct LastPhotoReview: View {
    @ObservedObject var camera: CameraModel
    @ObservedObject var store: ShootingSets
    @Environment(\.dismiss) private var dismiss
    @State private var assets: [PHAsset] = []
    @State private var reviewSetID: String?
    @State private var initialID = ""
    @State private var status = "写真を読み込んでいます"
    var body: some View {
        NavigationStack {
            Group {
                if !assets.isEmpty, let setID = reviewSetID {
                    SetPhotoPager(assets: assets, name: "撮った写真", initial: initialID, store: store, setID: setID, showsFilmstrip: true)
                } else {
                    VStack {
                        if let image = camera.lastPhoto { ZoomablePhotoView(image: image) }
                        Text(status).font(.caption)
                    }
                }
            }.toolbar { ToolbarItem(placement: .topBarLeading) { Button("閉じる") { dismiss() } } }
        }.preferredColorScheme(.dark)
            .task {
                let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                guard permission == .authorized || permission == .limited else { status = "写真へのアクセスを許可すると、お気に入りと削除が使えます"; return }
                let lastSet = store.sets.first { $0.id == camera.lastSetID && !$0.assets.isEmpty }
                guard let set = lastSet ?? store.current.flatMap({ $0.assets.isEmpty ? nil : $0 }) ?? store.sets.filter({ !$0.assets.isEmpty }).max(by: { $0.updated < $1.updated }) else {
                    status = "保存した写真はまだありません"; return
                }
                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: set.assets, options: nil)
                var found: [String: PHAsset] = [:]
                fetched.enumerateObjects { asset, _, _ in found[asset.localIdentifier] = asset }
                assets = PhotoAssetOrder.newestFirst(set.assets.compactMap { found[$0] }, captureOrder: set.assets)
                reviewSetID = set.id
                initialID = assets.contains(where: { $0.localIdentifier == camera.lastAssetID }) ? camera.lastAssetID! : (assets.first?.localIdentifier ?? "")
                if assets.isEmpty { status = "写真を読み込めませんでした。写真へのアクセスを確認してください" }
            }
            .onChange(of: store.sets.flatMap(\.assets)) { _, ids in
                if let id = camera.lastAssetID, !ids.contains(id) {
                    camera.lastAssetID = nil; camera.lastSetID = nil; camera.lastPhoto = nil
                }
            }
    }
}

extension ShootingSets {
    @MainActor func mergeSets(_ ids: Set<String>, into destination: String) throws {
        guard ids.count > 1, ids.contains(destination), let index = sets.firstIndex(where: { $0.id == destination }) else { return }
        let old = sets
        var seen = Set(sets[index].assets)
        for source in sets where ids.contains(source.id) && source.id != destination {
            for id in source.assets where seen.insert(id).inserted { sets[index].assets.append(id) }
        }
        sets[index].updated = Date()
        sets.removeAll { ids.contains($0.id) && $0.id != destination }
        do { try persist() } catch { sets = old; throw error }
        if ids.contains(selected) { selected = destination }
    }
    @MainActor func deleteSets(_ ids: Set<String>, progress: @escaping @MainActor (String) -> Void = { _ in }) async throws {
        let targets = sets.filter { ids.contains($0.id) }
        let photos = Set(targets.flatMap(\.assets))
        try await deletePhotos(photos, progress: progress)
        sets.removeAll { ids.contains($0.id) }
        if ids.contains(selected) { selected = "" }
        try persist()
    }
}

struct SetSelectionView: View {
    @ObservedObject var store: ShootingSets
    let event: String
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<String>()
    @State private var destination = ""
    @State private var confirmDelete = false
    @State private var confirmMerge = false
    @State private var busy = false
    @State private var deletionStage = "削除を準備しています"
    @State private var message = ""
    private var items: [ShootingSet] { store.sets.filter { $0.event == event }.sorted { $0.updated > $1.updated } }
    private var chosen: [ShootingSet] { items.filter { selected.contains($0.id) } }
    private var photoCount: Int { Set(chosen.flatMap(\.assets)).count }
    private func deleteSelectedSets() {
        let ids = selected; busy = true
        Task { @MainActor in
            do { try await store.deleteSets(ids, progress: { deletionStage = $0 }); dismiss() }
            catch { message = error.localizedDescription }
            busy = false
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(items) { item in
                        Button {
                            if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
                            if !selected.contains(destination) { destination = chosen.first?.id ?? "" }
                        } label: {
                            HStack {
                                if let data = item.thumbnail, let image = UIImage(data: data) {
                                    Image(uiImage: image).resizable().scaledToFill().frame(width: 50, height: 50).clipped()
                                }
                                VStack(alignment: .leading) { Text(item.name); Text("\(item.assets.count)枚").font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(selected.contains(item.id) ? .yellow : .secondary)
                            }
                        }.buttonStyle(.plain).disabled(busy)
                    }
                } header: { Text("\(selected.count)セット・\(photoCount)枚を選択") }
                if chosen.count > 1 {
                    Section("一つにまとめる") {
                        Picker("残すセット", selection: $destination) {
                            ForEach(chosen) { Text($0.name).tag($0.id) }
                        }.disabled(busy)
                        Text("選んだセットに写真をまとめます。名前・SNS・表紙は残すセットの設定を使います。ドライブの既存フォルダは移動・削除しません。共有するときは残すセットのリンクを使います。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("選んだセットをまとめる") { confirmMerge = true }.disabled(busy || destination.isEmpty)
                    }
                }
                Section {
                    Text("まとめて削除すると、iPhoneの「写真」からも削除されます。共有済みのドライブの写真は残ります。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("選んだセットと写真を削除", role: .destructive) { deleteSelectedSets() }.disabled(busy || selected.isEmpty)
                }
                if !message.isEmpty { Text(message).foregroundStyle(.red) }
            }.navigationTitle("セットを選択").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() }.disabled(busy) }
                    ToolbarItem(placement: .topBarTrailing) { Button("すべて選択") { selected = Set(items.map(\.id)); destination = items.first?.id ?? "" }.disabled(busy) }
                }
                .confirmationDialog("\(selected.count)セットを「\(chosen.first(where: { $0.id == destination })?.name ?? "")」にまとめますか？", isPresented: $confirmMerge, titleVisibility: .visible) {
                    Button("まとめる") {
                        do { try store.mergeSets(selected, into: destination); dismiss() }
                        catch { message = "セットを保存できませんでした" }
                    }
                }
                .overlay { if busy { ProgressView(deletionStage).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        }.interactiveDismissDisabled(busy)
    }
}
