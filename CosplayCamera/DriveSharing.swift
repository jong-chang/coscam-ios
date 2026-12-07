import SwiftUI
import Photos
import GoogleSignIn
import CryptoKit
import UniformTypeIdentifiers

private struct DriveFailure: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

@MainActor final class DriveSharing: ObservableObject {
    @Published var message = ""
    @Published var busy = false
    @Published var link: URL?
    private let scope = "https://www.googleapis.com/auth/drive.file"
    private var account = ""
    private var state: [String: String] = [:]
    private var stateURL: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("drive-links.json") }
    init() { if let data = try? Data(contentsOf: stateURL), let saved = try? JSONDecoder().decode([String: String].self, from: data) { state = saved } }
    private func remember(_ key: String, _ value: String) throws {
        var next = state; next[account + ":" + key] = value
        try JSONEncoder().encode(next).write(to: stateURL, options: .atomic); state = next
    }
    private func stored(_ key: String) -> String? { state[account + ":" + key] }
    private func presenter() throws -> UIViewController {
        guard var vc = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive })?.windows.first(where: \.isKeyWindow)?.rootViewController else { throw DriveFailure(text: "ログイン画面を開けませんでした") }
        while let next = vc.presentedViewController { vc = next }; return vc
    }
    private func login() async throws {
        var user = GIDSignIn.sharedInstance.currentUser
        if user == nil { user = try? await GIDSignIn.sharedInstance.restorePreviousSignIn() }
        if user == nil { user = try await GIDSignIn.sharedInstance.signIn(withPresenting: presenter(), hint: nil, additionalScopes: [scope]).user }
        guard var user else { throw DriveFailure(text: "Googleにログインしてください") }
        if !(user.grantedScopes ?? []).contains(scope) { user = try await user.addScopes([scope], presenting: presenter()).user }
        guard (user.grantedScopes ?? []).contains(scope), let id = user.userID else { throw DriveFailure(text: "Googleドライブへのアクセス許可が必要です") }
        account = id
    }
    private func request(_ url: URL, method: String = "GET", json: [String: Any]? = nil) async throws -> URLRequest {
        guard let user = GIDSignIn.sharedInstance.currentUser else { throw DriveFailure(text: "Googleにログインしてください") }
        let fresh = try await user.refreshTokensIfNeeded()
        var req = URLRequest(url: url); req.httpMethod = method
        req.setValue("Bearer " + fresh.accessToken.tokenString, forHTTPHeaderField: "Authorization")
        if let json { req.httpBody = try JSONSerialization.data(withJSONObject: json); req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return req
    }
    private func api(_ path: String, method: String = "GET", json: [String: Any]? = nil) async throws -> [String: Any] {
        let req = try await request(URL(string: "https://www.googleapis.com/drive/v3/" + path)!, method: method, json: json)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw DriveFailure(text: "Googleから応答がありません") }
        guard (200..<300).contains(http.statusCode) else { throw DriveFailure(text: "ドライブへの処理に失敗しました（\(http.statusCode)）。接続先とアクセス許可を確認して再試行してください。") }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
    // Reserve and persist the server ID before creating anything, so retries reuse it.
    private func reservedID(_ key: String) async throws -> String {
        if let id = stored(key) { return id }
        let result = try await api("files/generateIds?count=1&space=drive&type=files")
        guard let id = (result["ids"] as? [String])?.first else { throw DriveFailure(text: "保存先を準備できませんでした") }
        try remember(key, id); return id
    }
    private func exists(_ id: String) async throws -> Bool {
        let req = try await request(URL(string: "https://www.googleapis.com/drive/v3/files/\(id)?fields=id,trashed")!)
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return false }
        guard status == 200 else { throw DriveFailure(text: "保存済みデータを確認できませんでした。再試行してください。") }
        let info = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if info?["trashed"] as? Bool == true { throw DriveFailure(text: "保存先がドライブのゴミ箱にあります。復元してから再試行してください。") }
        return true
    }
    private func folder(key: String, name: String, parent: String?) async throws -> String {
        let id = try await reservedID(key)
        if try await !exists(id) {
            var body: [String: Any] = ["id": id, "name": name, "mimeType": "application/vnd.google-apps.folder"]
            if let parent { body["parents"] = [parent] }
            _ = try await api("files?fields=id", method: "POST", json: body)
        }
        return id
    }
    func send(_ set: ShootingSet) async {
        guard !busy else { return }; busy = true; link = nil
        defer { busy = false }
        do {
            let ids = try await PhotoFavorites.shared.standardFavoriteIDs(in: set.assets)
            guard !ids.isEmpty else { throw DriveFailure(text: "このセットの写真アプリのお気に入りは0件です。旧COSCAMの未移行スターは送信に含めません。") }
            message = "写真のお気に入り\(ids.count)枚を確定し、Googleに接続しています"; try await login()
            let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard permission == .authorized || permission == .limited else { throw DriveFailure(text: "写真へのアクセスを許可してください") }
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            guard fetched.count == ids.count else { throw DriveFailure(text: "お気に入りの一部を読み込めません。写真へのアクセス許可を確認してください。") }
            var assets: [String: PHAsset] = [:]; fetched.enumerateObjects { a, _, _ in assets[a.localIdentifier] = a }
            let root = try await folder(key: "root", name: "COS CAM", parent: nil)
            let destination = try await folder(key: "set:" + set.id, name: set.event + " " + set.name, parent: root)
            for (index, assetID) in ids.enumerated() {
                message = "お気に入りを保存中 \(index + 1)/\(ids.count)"
                let hash = SHA256.hash(data: Data(assetID.utf8)).map { String(format: "%02x", $0) }.joined()
                let fileID = try await reservedID("photo:" + set.id + ":" + hash)
                if try await exists(fileID) { continue }
                guard let asset = assets[assetID], let resource = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo }) else { throw DriveFailure(text: "元写真を読み込めませんでした") }
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Drive-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: temp) }
                let options = PHAssetResourceRequestOptions(); options.isNetworkAccessAllowed = true
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    PHAssetResourceManager.default().writeData(for: resource, toFile: temp, options: options) { e in
                        if let e { c.resume(throwing: e) } else { c.resume() }
                    }
                }
                let meta: [String: Any] = ["id": fileID, "name": resource.originalFilename, "parents": [destination], "mimeType": UTType(resource.uniformTypeIdentifier)?.preferredMIMEType ?? "application/octet-stream"]
                let start = try await request(URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable")!, method: "POST", json: meta)
                let (_, response) = try await URLSession.shared.data(for: start)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), let location = http.value(forHTTPHeaderField: "Location"), let uploadURL = URL(string: location), uploadURL.scheme == "https", uploadURL.host == "www.googleapis.com" else { throw DriveFailure(text: "写真のアップロードを開始できませんでした") }
                var upload = try await request(uploadURL, method: "PUT"); upload.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                let (_, result) = try await URLSession.shared.upload(for: upload, fromFile: temp)
                guard let code = (result as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { throw DriveFailure(text: "写真のアップロードが中断されました。再試行すると未送信分を続けられます。") }
            }
            message = "共有リンクを準備しています"
            let permissions = try await api("files/\(destination)/permissions?fields=permissions(id,type,role)")
            if !((permissions["permissions"] as? [[String: Any]]) ?? []).contains(where: { $0["type"] as? String == "anyone" }) {
                _ = try await api("files/\(destination)/permissions", method: "POST", json: ["type": "anyone", "role": "reader", "allowFileDiscovery": false])
            }
            let info = try await api("files/\(destination)?fields=webViewLink")
            guard let value = info["webViewLink"] as? String, let url = URL(string: value) else { throw DriveFailure(text: "共有リンクを取得できませんでした") }
            link = url; message = "お気に入り\(ids.count)枚を確認しました"
        } catch { message = error.localizedDescription }
    }
}

struct DriveShareView: View {
    let set: ShootingSet
    @StateObject private var drive = DriveSharing()
    @ObservedObject private var favorites = PhotoFavorites.shared
    @State private var favoriteScope = UUID().uuidString
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section(set.name) {
                    Text("マイドライブの「COS CAM」に、撮影日とセット名のフォルダを作ります。写真アプリのお気に入りだけを追加し、同じセットは同じリンクを使います。")
                    PhotoFavoriteStatus()
                    Text("リンクを知っている人が閲覧・ダウンロードできます。以前渡した写真は、お気に入りを解除してもドライブに残ります。").font(.footnote).foregroundStyle(.secondary)
                    Button(drive.busy ? "処理中" : "Googleに接続してドライブで送る") { Task { await drive.send(set) } }.disabled(drive.busy || favorites.busy)
                    if drive.busy { ProgressView() }
                    if !drive.message.isEmpty { Text(drive.message) }
                    if let link = drive.link {
                        ShareLink(item: link) { Label("リンクを送る", systemImage: "square.and.arrow.up") }
                        Button("リンクをコピー") { UIPasteboard.general.url = link }
                        Link("ドライブで確認", destination: link)
                    }
                }
            }.navigationTitle("ドライブで送る").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("閉じる") { dismiss() }.disabled(drive.busy) }
        }.interactiveDismissDisabled(drive.busy || favorites.busy)
            .onDisappear { favorites.stopObserving(scope: favoriteScope) }
            .onAppear { favorites.observe(Set(set.assets), scope: favoriteScope) }
    }
}
