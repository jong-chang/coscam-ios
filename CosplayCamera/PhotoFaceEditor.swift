import SwiftUI
import Photos
import CoreImage

enum PhotoFaceLook: String, CaseIterable, Identifiable {
    case natural, doll, rosy, beauty, ulzzang, makeupKeep
    var id: String { rawValue }
    var title: String {
        switch self { case .natural: return "ナチュラル"; case .doll: return "ドール"; case .rosy: return "ロージー"; case .beauty: return "ビューティー"; case .ulzzang: return "オルチャン風"; case .makeupKeep: return "メイクキープ" }
    }
    // Styles are deliberately different, not a shared whitening/slimming recipe.
    // A saved custom preset keeps its own numeric values when built-ins evolve.
    var values: PhotoFaceValues {
        switch self {
        case .natural: return .init(skin: 20, skinBrightness: 5, hairShine: 7, mascara: 18)
        case .doll: return .init(eyes: 32, skin: 38, lips: 8, blush: 14, folds: 10, skinBrightness: 20, hairShine: 20, chinLength: -14, mascara: 60, lashes: 65)
        case .rosy: return .init(skin: 24, lips: 12, blush: 45, folds: 5, lipColor: .rose, blushColor: .rose, skinBrightness: 6, skinWarmth: 6, hairShine: 14, mascara: 26, lashes: 14)
        case .beauty: return .init(eyes: 12, contour: 14, skin: 46, lips: 0, blush: 8, folds: 12, lipColor: .rose, blushColor: .peach, skinBrightness: 7, hairShine: 21, jawWidth: -6, neckWrinkles: 12, mascara: 55, lashes: 22)
        case .ulzzang: return .init(eyes: 24, skin: 36, lips: 13, blush: 8, folds: 10, lipColor: .coral, blushColor: .peach, skinBrightness: 14, skinWarmth: -3, hairShine: 21, chinLength: -9, jawWidth: -14, neckWrinkles: 10, mascara: 50, lashes: 40)
        case .makeupKeep: return .init(skin: 16, hairShine: 11)
        }
    }
}

struct PhotoFaceRetouchEditor: View {
    @Environment(\.scenePhase) private var scenePhase
    let asset: PHAsset
    let base: PhotoAdjustment
    let initial: [PhotoFaceEdit]
    let onApply: ([PhotoFaceEdit]) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var loader = RetouchedPhotoLoader()
    @State private var edits: [PhotoFaceEdit] = []
    @State private var analyzedGeometry: [Int: PhotoFaceGeometry] = [:]
    @State private var selected = 0
    @State private var control = PhotoFaceControl.eyes
    @State private var category = PhotoFaceCategory.face
    @State private var before = false
    @State private var previewZoom: CGFloat = 1
    @State private var lookBase: PhotoFaceValues?
    @State private var lookName = ""
    @State private var lookStrength = 100.0
    @State private var adjustingLook = false
    @State private var analyzing = true
    @State private var message = ""
    @State private var portraits: [Int: UIImage] = [:]
    @State private var undo: [[PhotoFaceEdit]] = []
    @State private var redo: [[PhotoFaceEdit]] = []
    @State private var sliderStart: [PhotoFaceEdit]?
    @ObservedObject private var presetStore = PhotoFacePresetStore.shared
    @State private var namingPreset = false
    @State private var choosingPreset = false
    @State private var presetName = ""
    @State private var presetError = false
    private var index: Int? { edits.firstIndex { $0.id == selected } }
    private var active: PhotoFaceEdit? { index.map { edits[$0] } }
    private var editingGeometry: PhotoFaceGeometry? {
        guard let active else { return nil }
        return active.geometry.analysisVersion == 4 ? active.geometry : analyzedGeometry[selected] ?? active.geometry
    }
    private var presetLabel: String {
        if adjustingLook { return lookName }
        guard let active, !active.values.isNeutral else { return "未適用" }
        // Keep the applied recipe visible after reopening or selecting an individual control.
        let presets = PhotoFacePresetStore.builtIns + presetStore.presets
        return presets.first { preset in
            PhotoFaceBatch.supportedValues(preset.values, for: active.geometry) == active.values.normalized
        }?.name ?? "カスタム"
    }
    private var supported: Bool {
        guard let geometry = editingGeometry else { return false }
        if adjustingLook { return true }
        return control.supported(by: geometry) && (!control.isShape || PhotoFaceRenderer.canReshape)
    }
    private func refresh() {
        var value = base
        value.faces = before ? nil : edits
        let scale = min(1, min(4096, 1600 * Double(previewZoom) * (PhotoCrop.saved(for: asset.localIdentifier)?.zoom ?? 1)) / Double(max(1, max(asset.pixelWidth, asset.pixelHeight))))
        loader.load(asset, size: CGSize(width: Double(asset.pixelWidth) * scale, height: Double(asset.pixelHeight) * scale), adjustment: value.normalized)
    }
    private func finishSlider() {
        guard let start = sliderStart else { return }; sliderStart = nil
        if start != edits { undo.append(start); redo.removeAll() }; refresh()
    }
    private func update(_ values: PhotoFaceValues, record: Bool = true) {
        if record { finishSlider() }
        guard let index else { return }
        let value = values.normalized
        // Keep an old look untouched on open; adopt the new analysis only when edited.
        let updated = edits[index].changingValues(to: value, using: editingGeometry ?? edits[index].geometry)
        // Re-selecting a look while comparing the original must show the edited image,
        // even when its numeric values are unchanged. This is not an undoable edit.
        before = false
        guard updated != edits[index] else { return }
        if record { undo.append(edits); redo.removeAll() }
        edits[index] = updated
    }
    private func applyLook(_ look: PhotoFaceLook) {
        applyValues(look.values, name: look.title)
    }
    private func applyValues(_ values: PhotoFaceValues, name: String) {
        guard let geometry = editingGeometry else { return }
        let value = PhotoFaceBatch.supportedValues(values, for: geometry)
        lookBase = value; lookName = name; lookStrength = 100; adjustingLook = true
        update(value)
    }
    private func analyze() async {
        refresh()
        do {
            let source = try await PhotoRetouchImages.image(for: asset, maximumDimension: 1600)
            let detected = try await PhotoFaceAnalysis.detect(source).filter(\.isValid)
            try Task.checkCancellation()
            analyzedGeometry = Dictionary(uniqueKeysWithValues: detected.map { ($0.id, $0) })
            // Reuse saved geometry for modified faces; never copy another photo's coordinates.
            var unused = initial.filter { $0.geometry.isValid }
            edits = detected.map { face in
                if let match = unused.firstIndex(where: {
                    let overlap = $0.geometry.bounds.intersection(face.bounds)
                    return !overlap.isNull && overlap.width * overlap.height > face.bounds.width * face.bounds.height * 0.7
                }) {
                    let old = unused.remove(at: match)
                    // Reopening must not change an already saved look as models evolve.
                    return PhotoFaceEdit(geometry: old.values.isNeutral ? face : old.geometry.identified(face.id), values: old.values)
                }
                return PhotoFaceEdit(geometry: face)
            }
            // If detection cannot reproduce a previously edited face, keep its saved edits
            // so opening and saving this editor cannot silently erase them.
            if !unused.isEmpty {
                message = "保存した顔の位置を確認できませんでした。今回は変更せずに戻ってください。"
                edits = initial; analyzing = false; refresh(); return
            }
            selected = edits.first?.id ?? 0
            if let oriented = PhotoRetouchRenderer.orientedSource(source),
               let full = CIContext().createCGImage(oriented, from: oriented.extent) {
                for edit in edits {
                    let box = edit.geometry.bounds
                    let rect = CGRect(x: box.minX * CGFloat(full.width), y: (1 - box.maxY) * CGFloat(full.height),
                                      width: box.width * CGFloat(full.width), height: box.height * CGFloat(full.height))
                        .insetBy(dx: -box.width * CGFloat(full.width) * 0.12, dy: -box.height * CGFloat(full.height) * 0.12)
                        .intersection(CGRect(x: 0, y: 0, width: full.width, height: full.height))
                    if let crop = full.cropping(to: rect) { portraits[edit.id] = UIImage(cgImage: crop) }
                }
            }
            analyzing = false
            refresh()
        } catch is CancellationError { }
        catch { analyzing = false; message = "顔を読み込めませんでした" }
    }
    private var facePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(edits) { edit in
                    Button { finishSlider(); selected = edit.id; adjustingLook = false; lookBase = nil } label: {
                        VStack(spacing: 4) {
                            Group {
                                if let image = portraits[edit.id] { Image(uiImage: image).resizable().scaledToFill() }
                                else { Image(systemName: "person.crop.square").resizable().scaledToFit().padding(8) }
                            }.frame(width: 44, height: 44).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected == edit.id ? .yellow : .clear, lineWidth: 2))
                            Text("\(edit.id + 1)").font(.caption2.monospacedDigit())
                        }.foregroundStyle(selected == edit.id ? .yellow : .white)
                    }.accessibilityLabel("顔\(edit.id + 1)").accessibilityIdentifier("face.person.\(edit.id)")
                }
            }.padding(.horizontal, 20).padding(.vertical, 6)
        }.frame(height: 70)
    }
    private func hairSwitch(_ title: String, keyPath: WritableKeyPath<PhotoFaceValues, Bool>, id: String) -> some View {
        let selected = active?.values[keyPath: keyPath] ?? false
        return Button {
            guard var value = active?.values else { return }
            value[keyPath: keyPath].toggle(); adjustingLook = false; update(value)
        } label: {
            Label(title + "も含める", systemImage: selected ? "checkmark.circle.fill" : "circle")
                .font(.caption).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(selected ? .yellow : .white.opacity(0.7))
            .accessibilityValue(selected ? "オン" : "オフ").accessibilityIdentifier(id)
    }
    private var controls: some View {
        let sliderControl = control, sliderLook = adjustingLook, sliderFace = selected
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button { finishSlider(); choosingPreset = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                        Text("プリセット")
                        Spacer()
                        Text(presetLabel).font(.caption).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption)
                    }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }.tint(.white).accessibilityIdentifier("face.presets")
                Button { adjustingLook = false; lookBase = nil; update(PhotoFaceValues()) } label: {
                    Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44)
                }.accessibilityLabel("この顔の加工をリセット").accessibilityIdentifier("face.reset")
            }
            HStack {
                Text(adjustingLook ? "\(lookName)の強さ" : control.title).font(.caption)
                Spacer()
                Text(String(format: adjustingLook ? "%.0f%%" : "%+.0f", adjustingLook ? lookStrength : (active?.values[keyPath: control.keyPath] ?? 0))).font(.caption.monospacedDigit())
                    .accessibilityIdentifier("face.value")
            }
            Slider(value: Binding(get: {
                sliderLook ? lookStrength : (active?.values[keyPath: sliderControl.keyPath] ?? 0)
            }, set: {
                guard control == sliderControl, adjustingLook == sliderLook, selected == sliderFace else { return }
                if sliderLook, let lookBase {
                    lookStrength = $0; update(lookBase.scaled(by: $0), record: false)
                } else if var values = active?.values {
                    values[keyPath: sliderControl.keyPath] = $0; update(values, record: false)
                }
            }), in: sliderLook ? 0...PhotoFaceValues.maximumStrength : sliderControl.range) { editing in
                guard control == sliderControl, adjustingLook == sliderLook, selected == sliderFace else { return }
                if editing { sliderStart = edits }
                else { finishSlider() }
            }.id("\(sliderFace)-\(sliderControl.rawValue)-\(sliderLook)").tint(.yellow).disabled(!supported)
                .accessibilityLabel(adjustingLook ? "プリセットの強さ" : control.title)
                .accessibilityIdentifier(adjustingLook ? "face.lookStrength" : "face.slider")
            if !adjustingLook && (control == .lips || control == .blush) {
                HStack(spacing: 16) {
                    ForEach(FaceMakeupColor.allCases) { color in
                        Button {
                            guard var value = active?.values else { return }
                            if control == .lips { value.lipColor = color } else { value.blushColor = color }
                            update(value)
                        } label: {
                            Circle().fill(color.color).frame(width: 28, height: 28)
                                .overlay(Circle().stroke((control == .lips ? active?.values.lipColor : active?.values.blushColor) == color ? .white : .clear, lineWidth: 2))
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel(color.title).accessibilityIdentifier("face.color." + color.rawValue)
                    }
                }.frame(maxWidth: .infinity)
            }
            if !adjustingLook && control == .hairTint {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(PhotoHairColor.allCases) { color in
                            Button {
                                guard var value = active?.values else { return }
                                value.hairColor = color; value.hairTint = max(40, value.hairTint)
                                update(value)
                            } label: {
                                VStack(spacing: 3) {
                                    Circle().fill(color.color).frame(width: 26, height: 26)
                                        .overlay(Circle().stroke(active?.values.hairColor == color ? .white : .clear, lineWidth: 2))
                                    Text(color.title).font(.system(size: 9))
                                }.frame(minWidth: 44, minHeight: 48)
                            }.disabled(!supported).accessibilityLabel(color.title).accessibilityIdentifier("face.hairColor." + color.rawValue)
                        }
                    }
                }.frame(height: 50)
            }
            if category == .hair {
                HStack(spacing: 20) {
                    hairSwitch("眉", keyPath: \.hairIncludesBrows, id: "face.hairBrows")
                    hairSwitch("髭", keyPath: \.hairIncludesBeard, id: "face.hairBeard")
                }.frame(height: 44)
            }
            HStack(spacing: 6) {
                ForEach(PhotoFaceCategory.allCases) { item in
                    Button {
                        finishSlider(); category = item; adjustingLook = false
                        control = PhotoFaceControl.allCases.first { $0.category == item }!
                    } label: {
                        Text(item.title).font(.caption.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 36)
                            .background(category == item ? Color.white.opacity(0.16) : .clear, in: Capsule())
                    }.tint(category == item ? .yellow : .white.opacity(0.7)).accessibilityIdentifier("face.category." + item.rawValue)
                }
            }
            HStack(spacing: 0) {
                ForEach(PhotoFaceControl.allCases.filter { $0.category == category }) { item in
                    Button { finishSlider(); control = item; adjustingLook = false } label: {
                        VStack(spacing: 5) {
                            Image(systemName: item.symbol).font(.system(size: 20))
                            Text(item.title).font(.system(size: 10))
                        }.foregroundStyle(!adjustingLook && item == control ? .yellow : .white.opacity(0.7))
                            .frame(maxWidth: .infinity, minHeight: 52)
                    }.accessibilityIdentifier("face.control." + item.rawValue)
                }
            }
            Text(supported ? "元写真は保持されます" : (category == .hair ? "この人物の髪を確認できませんでした" : "この写真ではこの調整を使えません"))
                .font(.caption2).foregroundStyle(.secondary).padding(.bottom, 8)
        }.padding(.horizontal, 20)
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    if let image = loader.image { ZoomablePhotoView(image: image, crop: PhotoRotation.displayedCrop(PhotoCrop.saved(for: asset.localIdentifier), turns: base.rotationTurns), onZoomEnd: { previewZoom = $0 }).id(asset.localIdentifier) }
                    if analyzing { ProgressView("顔を読み込み中…").padding().background(.ultraThinMaterial, in: Capsule()) }
                    else if !loader.error.isEmpty { Text(loader.error).font(.footnote) }
                }
                .overlay(alignment: .topLeading) {
                    Button { finishSlider(); before.toggle() } label: {
                        Text(before ? "加工前" : "加工後").font(.caption.weight(.semibold))
                            .padding(.horizontal, 14).frame(minHeight: 44).background(.ultraThinMaterial, in: Capsule())
                    }.padding(12).tint(before ? .white : .yellow).accessibilityIdentifier("face.compare")
                }
                .overlay(alignment: .topTrailing) {
                    if !analyzing && loader.loading {
                        ProgressView().tint(.yellow).padding(14).background(.ultraThinMaterial, in: Circle())
                            .padding(12).accessibilityLabel("反映中").allowsHitTesting(false)
                    }
                }
                if !message.isEmpty {
                    Text(message).font(.footnote).padding(20)
                } else if !analyzing && edits.isEmpty {
                    Text("顔が見つかりませんでした").font(.subheadline).padding(24).accessibilityIdentifier("face.empty")
                } else if !edits.isEmpty {
                    if edits.count > 1 { facePicker }
                    controls
                }
            }
            .background(.black).preferredColorScheme(.dark)
            .navigationTitle("顔・肌・髪").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("顔加工をキャンセル").accessibilityIdentifier("face.cancel")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { presetName = ""; namingPreset = true } label: { Image(systemName: "square.and.arrow.down") }
                        .disabled(active == nil || analyzing || !message.isEmpty)
                        .accessibilityLabel("顔プリセットを保存").accessibilityIdentifier("face.savePreset")
                    Button {
                        finishSlider()
                        guard let previous = undo.popLast() else { return }
                        redo.append(edits); edits = previous; before = false; adjustingLook = false; lookBase = nil
                    } label: { Image(systemName: "arrow.uturn.backward") }
                        .disabled(undo.isEmpty).accessibilityLabel("顔加工を元に戻す").accessibilityIdentifier("face.undo")
                    Button {
                        finishSlider()
                        guard let next = redo.popLast() else { return }
                        undo.append(edits); edits = next; before = false; adjustingLook = false; lookBase = nil
                    } label: { Image(systemName: "arrow.uturn.forward") }
                        .disabled(redo.isEmpty).accessibilityLabel("顔加工をやり直す").accessibilityIdentifier("face.redo")
                    Button {
                        onApply(edits.filter { !$0.values.isNeutral }); dismiss()
                    } label: { Image(systemName: "checkmark").foregroundStyle(.yellow) }
                        .disabled(analyzing || edits.isEmpty || !message.isEmpty || loader.loading || loader.image == nil || !loader.error.isEmpty)
                        .accessibilityLabel("顔加工を確定").accessibilityIdentifier("face.apply")
                }
            }
            .sheet(isPresented: $choosingPreset) {
                PhotoFacePresetPicker { preset in applyValues(preset.values, name: preset.name) }
            }
            .task { await analyze() }
            .alert("顔プリセットを保存", isPresented: $namingPreset) {
                TextField("名前", text: $presetName)
                Button("キャンセル", role: .cancel) { }
                Button("保存") {
                    guard let active else { return }
                    do { try presetStore.save(name: presetName, values: active.values) }
                    catch { presetError = true }
                }
            }
            .alert("プリセットを保存できませんでした", isPresented: $presetError) { Button("OK") { } }
            .onChange(of: previewZoom) { _, _ in refresh() }
            .onChange(of: edits) { _, _ in refresh() }
            .onChange(of: before) { _, _ in refresh() }
            .onChange(of: scenePhase) { _, phase in if phase != .active { finishSlider() } else { refresh() } }
            .onAppear { if !analyzing { refresh() } }
            .onDisappear { finishSlider(); loader.cancel() }
        }
    }
}
