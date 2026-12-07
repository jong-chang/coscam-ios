#if DEBUG && COSCAM_INTERNAL_TOOLS
import SwiftUI
import Photos

/// Read-only validation for explicitly supplied photos. Ordinary launches never enter this view.
struct PhotoFaceValidation: View {
    @State private var message = "顔加工を確認しています"
    var body: some View {
        Text(message).padding().task {
            let fm = FileManager.default
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let folder = docs.appendingPathComponent("FaceValidation", isDirectory: true)
            var report: [String: Any] = ["kernel": PhotoFaceRenderer.kernelDiagnostic, "state": "running", "engine": "MediaPipe 0.10.21", "started": Date().timeIntervalSince1970]
            func save() {
                try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("result.json"), options: .atomic)
            }
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                save()
                let ids = try JSONDecoder().decode([String].self, from: Data(contentsOf: docs.appendingPathComponent("face-validation-request.json")))
                let sets = try JSONDecoder().decode([ShootingSet].self, from: Data(contentsOf: docs.appendingPathComponent("shooting-sets.json")))
                guard ids.count == 3, Set(ids).isSubset(of: Set(sets.flatMap(\.assets))) else { throw CocoaError(.fileReadNoPermission) }
                var results: [[String: Any]] = []
                for (index, id) in ids.enumerated() {
                    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { throw CocoaError(.fileReadNoSuchFile) }
                    let original = try await PhotoRetouchImages.image(for: asset, maximumDimension: 1600)
                    try original.pngData()!.write(to: folder.appendingPathComponent("\(index)-original.png"))
                    let analysisStart = Date()
                    let faces = try await PhotoFaceAnalysis.detect(original)
                    var entry: [String: Any] = ["index": index, "count": faces.count, "width": asset.pixelWidth, "height": asset.pixelHeight]
                    entry["analysisSeconds"] = Date().timeIntervalSince(analysisStart)
                    entry["versions"] = faces.map { $0.analysisVersion ?? 0 }
                    entry["maskBytes"] = faces.map { $0.skinMask?.png.count ?? 0 }
                    if let mask = faces.first?.skinMask { try mask.png.write(to: folder.appendingPathComponent("\(index)-skin-mask.png")) }
                    try JSONEncoder().encode(faces).write(to: folder.appendingPathComponent("\(index)-faces.json"))
                    if !faces.isEmpty {
                        for control in PhotoFaceControl.allCases {
                            var values = PhotoFaceValues(); values[keyPath: control.keyPath] = 100
                            let edited = try await PhotoRetouchRenderer.render(original, adjustment: .init(faces: faces.map { .init(geometry: $0, values: values) }))
                            try edited.pngData()!.write(to: folder.appendingPathComponent("\(index)-\(control.rawValue).png"))
                        }
                        for look in PhotoFaceLook.allCases {
                            let values = try await PhotoFaceBatch.edits(for: original, values: look.values)
                            let preview = try await PhotoRetouchRenderer.render(original, adjustment: .init(faces: values))
                            try preview.pngData()!.write(to: folder.appendingPathComponent("\(index)-\(look.rawValue).png"))
                        }
                        let preset = try await PhotoFaceBatch.edits(for: original, values: PhotoFaceLook.doll.values)
                        let edited = try await PhotoRetouchRenderer.render(original, adjustment: .init(faces: preset))
                        try edited.pngData()!.write(to: folder.appendingPathComponent("\(index)-doll.png"))
                        let cropped = try PhotoCrop(ratio: 1, zoom: 1.5, x: 0.3, y: -0.2).apply(to: edited)
                        try cropped.pngData()!.write(to: folder.appendingPathComponent("\(index)-crop.png"))
                        entry["rendered"] = true
                    }
                    results.append(entry); report["photos"] = results; save()
                }
                report["state"] = "complete"; save(); message = "確認が完了しました"
            } catch {
                report["state"] = "failed"; report["error"] = error.localizedDescription; save(); message = "確認を停止しました"
            }
        }
    }
}
#endif
