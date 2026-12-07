#if DEBUG && COSCAM_INTERNAL_TOOLS
import SwiftUI
import Photos

struct ComparisonGallery: View {
    @Environment(\.dismiss) private var dismiss
    @State private var photos: [URL] = []
    @State private var status = ""
    @State private var saving = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if photos.isEmpty { Text("比較写真はまだありません").padding() }
                    ForEach(photos, id: \.self) { url in
                        VStack {
                            Text(url.deletingPathExtension().lastPathComponent).font(.headline)
                            if let image = UIImage(contentsOfFile: url.path) {
                                Image(uiImage: image).resizable().scaledToFit()
                            }
                        }
                    }
                    Text(status).font(.caption)
                    if !photos.isEmpty {
                        Button(saving ? "保存中…" : "この3枚を写真に保存") { save() }
                            .buttonStyle(.borderedProminent).disabled(saving)
                    }
                }.padding()
            }
            .navigationTitle("直近の比較写真")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { dismiss() } }
            .onAppear { load() }
        }.preferredColorScheme(.dark)
    }
    private func load() {
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folders = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Aperture-") }
            .sorted { ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
        for folder in folders {
            let images = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "jpg" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            if !images.isEmpty { photos = images; break }
        }
    }
    private func save() {
        saving = true
        Task { @MainActor in
            defer { saving = false }
            let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard permission == .authorized || permission == .limited else { status = "設定で写真への追加を許可してください"; return }
            do {
                let data = try photos.map { try Data(contentsOf: $0) }
                try await PHPhotoLibrary.shared().performChanges {
                    for item in data { PHAssetCreationRequest.forAsset().addResource(with: .photo, data: item, options: nil) }
                }
                status = "写真アプリに保存しました"
            } catch { status = "保存できませんでした。比較写真はアプリ内に残っています" }
        }
    }
}


#endif
