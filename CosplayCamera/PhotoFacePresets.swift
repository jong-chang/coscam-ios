import SwiftUI
import Photos

struct PhotoFacePreset: Codable, Identifiable {
    var id = UUID().uuidString
    let name: String
    let values: PhotoFaceValues

    func scaled(by strength: Double) -> Self {
        .init(id: id, name: name, values: values.scaled(by: strength))
    }
}

@MainActor final class PhotoFacePresetStore: ObservableObject {
    static let shared = PhotoFacePresetStore()
    @Published private(set) var presets: [PhotoFacePreset] = []
    private(set) var loadFailed = false
    static var builtIns: [PhotoFacePreset] {
        PhotoFaceLook.allCases.map { .init(id: "builtin." + $0.rawValue, name: $0.title, values: $0.values) }
    }
    private let file: URL
    init(file: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("face-presets.json")) {
        self.file = file
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                let saved = try JSONDecoder().decode([PhotoFacePreset].self, from: Data(contentsOf: file))
                presets = saved.map { .init(id: $0.id, name: $0.name, values: $0.values.normalized) }
            } catch { loadFailed = true }
        }
    }
    func save(name: String, values: PhotoFaceValues) throws {
        // A failed read must not turn a user's existing presets into an empty file.
        guard !loadFailed else { throw CocoaError(.fileReadCorruptFile) }
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(30))
        var next = presets
        next.append(.init(name: trimmed.isEmpty ? "マイ設定 \(next.count + 1)" : trimmed, values: values.normalized))
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        presets = next
    }
}

/// A real list keeps all built-ins visible; nested native menus could clip the choices.
struct PhotoFacePresetPicker: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = PhotoFacePresetStore.shared
    @State private var strength = 100.0
    let title: String
    let allowsStrengthAdjustment: Bool
    let onSelect: (PhotoFacePreset) -> Void

    init(title: String = "顔プリセット", allowsStrengthAdjustment: Bool = false,
         onSelect: @escaping (PhotoFacePreset) -> Void) {
        self.title = title
        self.allowsStrengthAdjustment = allowsStrengthAdjustment
        self.onSelect = onSelect
    }

    var body: some View {
        NavigationStack {
            List {
                if allowsStrengthAdjustment {
                    Section {
                        VStack(spacing: 10) {
                            HStack {
                                Text("プリセットの強さ")
                                Spacer()
                                Text(String(format: "%.0f%%", strength)).monospacedDigit().foregroundStyle(.yellow)
                            }
                            Slider(value: $strength, in: 0...PhotoFaceValues.maximumStrength, step: 1)
                                .accessibilityLabel("プリセットの強さ")
                                .accessibilityValue(String(format: "%.0f%%", strength))
                                .accessibilityIdentifier("face.presets.strength")
                            HStack {
                                Text("0%")
                                Spacer()
                                Text("150%")
                            }.font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    } footer: {
                        Text("100%でプリセットの設定値をそのまま適用します。強さを調整してから選んでください。")
                    }
                }
                if !store.presets.isEmpty { myPresetsSection }
                Section("おすすめ") {
                    ForEach(PhotoFacePresetStore.builtIns) { preset in
                        presetButton(preset)
                    }
                }
                if store.presets.isEmpty { myPresetsSection }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly).accessibilityIdentifier("face.presets.close")
                }
            }
            .tint(.yellow).preferredColorScheme(.dark)
        }.presentationDetents([.large])
    }
    private var myPresetsSection: some View {
        Section("マイプリセット") {
            ForEach(store.presets) { preset in presetButton(preset) }
            if store.loadFailed {
                Text("保存したプリセットを読み込めませんでした").foregroundStyle(.secondary)
            } else if store.presets.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("調整に名前を付けて保存", systemImage: "square.and.arrow.down")
                        .foregroundStyle(.primary)
                    Text("顔編集画面でメイク・シワ・輪郭などを調整し、右上の下向き矢印から名前を付けて保存すると、ここから選べます。")
                    Text("「カスタム」の表示だけではプリセットとして保存されません。マイプリセットに追加するには名前を付けて保存してください。")
                }.font(.footnote).foregroundStyle(.secondary).padding(.vertical, 4)
                    .accessibilityIdentifier("face.presets.empty")
            }
        }
    }
    private func presetButton(_ preset: PhotoFacePreset) -> some View {
        Button {
            onSelect(allowsStrengthAdjustment ? preset.scaled(by: strength) : preset); dismiss()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "sparkles").foregroundStyle(.yellow)
                Text(preset.name).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.frame(minHeight: 40).contentShape(Rectangle())
        }
        .accessibilityIdentifier("face.look." + preset.id.replacingOccurrences(of: "builtin.", with: ""))
        .accessibilityLabel(preset.name)
    }
}

/// Only intensities and colors are reusable; landmarks must be measured for each photograph.
enum PhotoFaceBatch {
    static func supportedValues(_ values: PhotoFaceValues, for face: PhotoFaceGeometry) -> PhotoFaceValues {
        var applied = values.normalized
        for control in PhotoFaceControl.allCases where !control.supported(by: face) ||
            (control.isShape && !PhotoFaceRenderer.canReshape) {
            applied[keyPath: control.keyPath] = 0
        }
        return applied
    }
    static func edits(for image: UIImage, values: PhotoFaceValues) async throws -> [PhotoFaceEdit] {
        let faces = try await PhotoFaceAnalysis.detect(image).filter(\.isValid)
        return faces.map { face in
            PhotoFaceEdit(geometry: face, values: supportedValues(values, for: face))
        }
    }
}
