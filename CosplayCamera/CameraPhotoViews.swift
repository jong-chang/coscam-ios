import SwiftUI
import AVFoundation
import Photos
import ImageIO
import CoreMotion
import Vision
import GoogleSignIn
import UniformTypeIdentifiers

struct CameraDial: View {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let label: String
    var logarithmic = false
    @State private var previousAngle: Double?
    private var fraction: Double {
        if logarithmic { return log(value / bounds.lowerBound) / log(bounds.upperBound / bounds.lowerBound) }
        return (value - bounds.lowerBound) / (bounds.upperBound - bounds.lowerBound)
    }
    private func setFraction(_ fraction: Double) {
        let t = min(1, max(0, fraction))
        value = logarithmic ? bounds.lowerBound * pow(bounds.upperBound / bounds.lowerBound, t)
            : bounds.lowerBound + t * (bounds.upperBound - bounds.lowerBound)
    }
    var body: some View {
        GeometryReader { geometry in
            let center = CGPoint(x: geometry.size.width / 2, y: 94)
            let radius: CGFloat = 70
            ZStack {
                Canvas { context, size in
                    for tick in 0...40 {
                        let angle = Double.pi + Double(tick) / 40 * Double.pi
                        let major = tick % 5 == 0
                        let inner = radius - (major ? 17 : 8)
                        var path = Path()
                        path.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
                        path.addLine(to: CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius))
                        context.stroke(path, with: .color(Double(tick) / 40 <= fraction ? .yellow : .white.opacity(0.3)), lineWidth: major ? 2 : 1)
                    }
                    let angle = Double.pi + fraction * Double.pi
                    let point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)), with: .color(.yellow))
                }
                Text(label).font(.system(size: 20, weight: .bold, design: .monospaced)).foregroundStyle(.yellow)
                    .lineLimit(1).minimumScaleFactor(0.75).frame(width: 136)
                    .position(x: center.x, y: 77)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                let dx = gesture.location.x - center.x
                let dy = min(-0.01, gesture.location.y - center.y)
                let angle = atan2(dy, dx)
                if let previousAngle {
                    setFraction(fraction + (angle - previousAngle) / Double.pi)
                }
                previousAngle = angle
            }.onEnded { _ in previousAngle = nil })
        }.frame(height: 102)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityHint("円弧に沿ってドラッグして調整")
        .accessibilityAdjustableAction { direction in setFraction(fraction + (direction == .increment ? 0.025 : -0.025)) }
    }
}

struct DragControl: View {
    let title: String
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let sensitivity: Double
    let onTap: () -> Void
    @State private var origin: Double?
    var body: some View {
        Text(title)
            .font(.subheadline.monospacedDigit())
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(origin == nil ? Color.white.opacity(0.1) : Color.yellow.opacity(0.25), in: Capsule())
            .scaleEffect(origin == nil ? 1 : 1.10)
            .foregroundStyle(origin == nil ? Color.white : Color.yellow)
            .overlay(alignment: .top) {
                if origin != nil {
                    VStack(spacing: 8) {
                        Text(title).font(.title2.bold().monospacedDigit())
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                HStack(alignment: .center, spacing: 0) {
                                    ForEach(0..<21) { tick in
                                        Rectangle().fill(Color.white.opacity(0.65))
                                            .frame(width: 1, height: tick % 5 == 0 ? 18 : 9)
                                            .frame(maxWidth: .infinity)
                                    }
                                }
                                RoundedRectangle(cornerRadius: 2).fill(Color.yellow)
                                    .frame(width: 3, height: 25)
                                    .offset(x: max(0, min(g.size.width - 3, g.size.width * (value - bounds.lowerBound) / (bounds.upperBound - bounds.lowerBound))))
                            }
                        }.frame(height: 25)
                    }
                    .padding(14).frame(width: 170)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.15)))
                    .offset(y: -105)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                }
            }
            .animation(.easeOut(duration: 0.15), value: origin != nil)
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 8)
                .onChanged { gesture in
                    if origin == nil { origin = value }
                    value = min(max((origin ?? value) + Double(gesture.translation.width) * sensitivity, bounds.lowerBound), bounds.upperBound)
                }
                .onEnded { _ in origin = nil })
            .onTapGesture(perform: onTap)
            .accessibilityLabel(title)
            .accessibilityHint("左右にドラッグして調整。タップで目盛りを表示")
            .accessibilityAdjustableAction { direction in
                let step = (bounds.upperBound - bounds.lowerBound) / 20
                value = min(max(value + (direction == .increment ? step : -step), bounds.lowerBound), bounds.upperBound)
            }
    }
}

struct SetAssetImage: View {
    let asset: PHAsset
    var large = false
    var cropRatio: Double? = nil
    var adjustingCrop = false
    @State private var cropZoom: Double = 1
    @State private var zoomOrigin: Double?
    @State private var cropX: Double = 0
    @State private var cropY: Double = 0
    @State private var dragOrigin: CGSize?
    @StateObject private var loader = RetouchedPhotoLoader()
    @ObservedObject private var retouch = PhotoRetouchStore.shared
    private var image: UIImage? { loader.image }
    private var rotationTurns: Int { retouch.adjustment(for: asset.localIdentifier).rotationTurns }
    private func loadPhoto() {
        loader.load(asset, size: large ? CGSize(width: 2048, height: 2048) : CGSize(width: 320, height: 320),
            adjustment: retouch.adjustment(for: asset.localIdentifier))
    }
    var body: some View {
        Group {
            if let image {
                if let cropRatio, large {
                    GeometryReader { geometry in
                        let crop = PhotoRotation.displayedCrop(PhotoCrop(ratio: cropRatio, zoom: cropZoom, x: cropX, y: cropY), turns: rotationTurns)!
                        let width = min(geometry.size.width, geometry.size.height * crop.ratio)
                        let height = width / crop.ratio
                        let scale = max(width / image.size.width, height / image.size.height) * cropZoom
                        let renderedWidth = image.size.width * scale
                        let renderedHeight = image.size.height * scale
                        let travelX = max(0, (renderedWidth - width) / 2)
                        let travelY = max(0, (renderedHeight - height) / 2)
                        Image(uiImage: image).resizable()
                            .frame(width: renderedWidth, height: renderedHeight)
                            .offset(x: crop.x * travelX, y: crop.y * travelY)
                            .frame(width: width, height: height).clipped()
                            .overlay(Rectangle().stroke(adjustingCrop ? .yellow : .white.opacity(0.35), lineWidth: adjustingCrop ? 2 : 1))
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .ignore)
                            .accessibilityIdentifier("photo.crop.frame")
                            .accessibilityLabel("切り抜き領域")
                            .gesture(DragGesture().onChanged { gesture in
                                if dragOrigin == nil { dragOrigin = CGSize(width: crop.x, height: crop.y) }
                                let display = CGPoint(x: travelX > 0 ? min(1, max(-1, (dragOrigin?.width ?? 0) + gesture.translation.width / travelX)) : 0,
                                                      y: travelY > 0 ? min(1, max(-1, (dragOrigin?.height ?? 0) + gesture.translation.height / travelY)) : 0)
                                let source = PhotoRotation.sourceOffset(display, turns: rotationTurns)
                                cropX = source.x; cropY = source.y
                            }.onEnded { _ in
                                dragOrigin = nil
                                UserDefaults.standard.set([cropX, cropY], forKey: "camera.cropOffset." + asset.localIdentifier)
                            }, including: adjustingCrop ? .all : .none)
                            .simultaneousGesture(MagnificationGesture().onChanged { magnification in
                                guard adjustingCrop else { return }
                                if zoomOrigin == nil { zoomOrigin = cropZoom }
                                cropZoom = min(5, max(1, (zoomOrigin ?? 1) * magnification))
                            }.onEnded { _ in
                                zoomOrigin = nil
                                UserDefaults.standard.set(cropZoom, forKey: "camera.cropZoom." + asset.localIdentifier)
                            }, including: adjustingCrop ? .all : .none)
                            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                    }
                } else { Image(uiImage: image).resizable().aspectRatio(contentMode: large ? .fit : .fill) }
            }
            else if !loader.error.isEmpty { Image(systemName: "exclamationmark.triangle").accessibilityLabel(loader.error) }
            else { ProgressView() }
        }.onAppear {
            cropZoom = min(5, max(1, UserDefaults.standard.double(forKey: "camera.cropZoom." + asset.localIdentifier)))
            if let saved = UserDefaults.standard.array(forKey: "camera.cropOffset." + asset.localIdentifier) as? [Double], saved.count == 2 {
                cropX = saved[0]; cropY = saved[1]
            }
            loadPhoto()
        }.onChange(of: retouch.adjustment(for: asset.localIdentifier)) { _, _ in loadPhoto() }
        .onDisappear { loader.cancel() }
    }
}
struct PhotoDetailsSheet: View {
    let asset: PHAsset
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [(String, String)] = []
    @State private var flashRows: [(String, String)] = []
    @State private var flashRecorded = false
    @State private var timingRows: [(String, String)] = []
    @State private var message = "元写真の情報を読み込んでいます"
    var body: some View {
        NavigationStack {
            List {
                Section("元写真") {
                    ForEach(rows.indices, id: \.self) { index in
                        LabeledContent(rows[index].0, value: rows[index].1)
                    }
                    if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                }
                if message.isEmpty {
                    Section("外部フラッシュ") {
                        if flashRecorded {
                            ForEach(flashRows.indices, id: \.self) { index in
                                LabeledContent(flashRows[index].0, value: flashRows[index].1)
                            }
                            Text("撮影時の設定と命令の送信結果です。実際の発光や写真への光の入り方は確認できません。")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else { Text("この写真には記録されていません").foregroundStyle(.secondary) }
                    }
                    if CameraDeveloperTools.enabled && !timingRows.isEmpty {
                        Section("撮影タイミング（検証用）") {
                            ForEach(timingRows.indices, id: \.self) { index in
                                LabeledContent(timingRows[index].0, value: timingRows[index].1)
                            }
                            Text("写真の時刻はカメラが記録した値です。センサー全体の露光開始・終了や、実際に光った時刻を示すものではありません。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("写真の詳細").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } } }
            .task {
                guard let resource = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo }) else {
                    message = "元写真を読み込めませんでした"; return
                }
                rows = [("ファイル名", resource.originalFilename), ("画素数", "\(asset.pixelWidth) × \(asset.pixelHeight)")]
                if let date = asset.creationDate { rows.append(("撮影日時", date.formatted(date: .abbreviated, time: .standard))) }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoInfo-" + UUID().uuidString)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: folder) }
                    let url = folder.appendingPathComponent(resource.originalFilename)
                    let options = PHAssetResourceRequestOptions(); options.isNetworkAccessAllowed = true
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                        }
                    }
                    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                    if let bytes = attributes[.size] as? NSNumber {
                        rows.append(("容量", ByteCountFormatter.string(fromByteCount: bytes.int64Value, countStyle: .file)))
                    }
                    rows.append(("形式", url.pathExtension.uppercased()))
                    if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                       let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
                       let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] {
                        if let record = FlashPhotoMetadata.read(from: properties) {
                            flashRows = CameraDeveloperTools.enabled ? record.rows : record.rows.filter {
                                ["シャッター連動", "グループ・モード", "送信済み光量", "選択した光量", "命令の送信結果"].contains($0.0)
                            }
                            flashRecorded = true; timingRows = record.timingRows
                        }
                        if let f = exif[kCGImagePropertyExifFNumber as String] as? NSNumber { rows.append(("レンズ絞り", String(format: "F%.2f", f.doubleValue))) }
                        if let t = exif[kCGImagePropertyExifExposureTime as String] as? NSNumber, t.doubleValue > 0 {
                            rows.append(("シャッター速度", t.doubleValue < 1 ? String(format: "1/%.0f 秒", 1 / t.doubleValue) : String(format: "%.2f 秒", t.doubleValue)))
                        }
                        if let iso = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let value = iso.first { rows.append(("ISO", value.stringValue)) }
                        if let focal = exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? NSNumber { rows.append(("焦点距離（35mm換算）", "\(focal) mm")) }
                    }
                    message = ""
                } catch { message = "情報を読み込めませんでした。通信状態を確認して開き直してください。" }
            }
        }.presentationDetents([.medium, .large])
    }
}

struct SetPhotoPager: View {
    @ObservedObject private var retouch = PhotoRetouchStore.shared
    @State private var retouchSelection: RetouchSelection?
    @ObservedObject var store: ShootingSets
    let setID: String
    @State private var coverMessage = ""
    @State private var savingCover = false
    let originalAssets: [PHAsset]
    @Environment(\.dismiss) private var dismiss
    @State private var deletingPhotos = false
    @State private var deletionStage = "削除を準備しています"
    @State private var deletionError = ""
    @State private var preparingShare = false
    @State private var shareFiles: ShareFiles?
    @State private var shareError = ""
    @State private var selectingPhotos = false
    @State private var selectedPhotoIDs = Set<String>()
    private var assets: [PHAsset] {
        let ids = Set(store.sets.first(where: { $0.id == setID })?.assets ?? [])
        return originalAssets.filter { ids.contains($0.localIdentifier) }
    }
    let name: String
    let showsFilmstrip: Bool
    @State private var selection: String
    @State private var showingDetails = false
    @State private var adjustingCrop = false
    @State private var showingCropRatios = false
    @State private var cropChoices = UserDefaults.standard.dictionary(forKey: "camera.cropChoices") as? [String: String] ?? [:]
    @ObservedObject private var favoriteStore = PhotoFavorites.shared
    @State private var favoriteScope = UUID().uuidString
    private var favorites: Set<String> { favoriteStore.favoriteIDs }
    init(assets: [PHAsset], name: String, initial: String, store: ShootingSets, setID: String, showsFilmstrip: Bool = false) {
        self.store = store
        self.setID = setID
        self.originalAssets = PhotoAssetOrder.newestFirst(assets, captureOrder: store.sets.first(where: { $0.id == setID })?.assets ?? assets.map(\.localIdentifier))
        self.name = name
        self.showsFilmstrip = showsFilmstrip
        _selection = State(initialValue: initial)
    }
    private func deletePhotos(_ ids: Set<String>) {
        // Capture the selected IDs once; the system Photos dialog is the only confirmation.
        guard !deletingPhotos, !favoriteStore.busy, !ids.isEmpty else { return }
        deletingPhotos = true
        deletionError = ""
        deletionStage = "削除を準備しています"
        Task { @MainActor in
            defer { deletingPhotos = false }
            do {
                try await store.deletePhotos(ids, progress: { deletionStage = $0 })
                selectedPhotoIDs.subtract(ids)
                if selectedPhotoIDs.isEmpty { selectingPhotos = false }
            } catch {
                let failure = error as NSError
                let cancelled = (failure.domain == PHPhotosErrorDomain || failure.domain == NSCocoaErrorDomain)
                    && failure.code == CocoaError.userCancelled.rawValue
                if !cancelled { deletionError = error.localizedDescription }
            }
        }
    }
    private func sharePhoto() {
        guard !preparingShare, !deletingPhotos, !favoriteStore.busy,
              let asset = assets.first(where: { $0.localIdentifier == selection }) else { return }
        preparingShare = true
        shareError = ""
        Task { @MainActor in
            var destination: URL?
            defer { preparingShare = false }
            do {
                // Keep files available after the sheet closes for receiving extensions.
                let temporary = FileManager.default.temporaryDirectory
                let previous = (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: [.creationDateKey])) ?? []
                for folder in previous where folder.lastPathComponent.hasPrefix("Share-") {
                    if let created = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate,
                       Date().timeIntervalSince(created) > 86400 { try? FileManager.default.removeItem(at: folder) }
                }
                let folder = temporary.appendingPathComponent("Share-" + UUID().uuidString)
                destination = folder
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = try await PhotoRetouchExport.write(asset, to: folder)
                shareFiles = ShareFiles(urls: [url])
            } catch {
                if let destination { try? FileManager.default.removeItem(at: destination) }
                shareError = "写真を共有できませんでした"
            }
        }
    }
    private func chooseCover() {
        guard let asset = assets.first(where: { $0.localIdentifier == selection }) else { return }
        savingCover = true
        let chosenID = selection
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 320, height: 320), contentMode: .aspectFill, options: options) { image, info in
            if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
            DispatchQueue.main.async {
                savingCover = false
                guard let image else { coverMessage = "画像を読み込めませんでした"; return }
                do {
                    try store.setCover(chosenID, image: image, setID: setID)
                    coverMessage = "セットの表紙に設定しました"
                } catch { coverMessage = "表紙を保存できませんでした" }
            }
        }
    }
    private func ratio(for id: String) -> Double? {
        PhotoCrop.ratio(for: cropChoices[id])
    }
    private var position: Int { (assets.firstIndex { $0.localIdentifier == selection } ?? 0) + 1 }
    private var filmstripVisible: Bool { showsFilmstrip && !adjustingCrop && !assets.isEmpty }
    private var originalCropRatio: Double {
        guard let asset = assets.first(where: { $0.localIdentifier == selection }), asset.pixelHeight > 0 else { return 3.0 / 4 }
        let ratio = Double(asset.pixelWidth) / Double(asset.pixelHeight)
        return retouch.adjustment(for: selection).rotationTurns % 2 == 0 ? ratio : 1 / ratio
    }
    private var originalCropLabel: String {
        let choices: [(Double, String)] = [(3.0/4,"3:4"),(4.0/3,"4:3"),(1,"1:1"),(16.0/9,"16:9"),(9.0/16,"9:16")]
        return choices.first { abs($0.0 - originalCropRatio) < 0.0001 }?.1 ?? "元の比率"
    }
    private var cropLabel: String {
        let turns = retouch.adjustment(for: selection).rotationTurns
        let choice = PhotoRotation.cropChoice(cropChoices[selection] ?? "元の比率", turns: turns)
        return choice == "元の比率" ? originalCropLabel : choice
    }
    private var cropButton: some View {
        Button {
            adjustingCrop = false
            showingCropRatios = true
        } label: {
            Label(cropLabel, systemImage: "crop").font(.caption)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("切り取り比率 \(cropLabel)。元写真は保持")
        .accessibilityHint("上部で切り抜き比率を選択")
        .accessibilityIdentifier("photo.crop.ratio")
        .accessibilityValue(cropLabel)
    }
    private var cropRatioToolbar: some View {
        HStack(spacing: 4) {
            ForEach(["元の比率", "1:1", "4:5", "5:4", "16:9", "9:16"], id: \.self) { choice in
                let turns = retouch.adjustment(for: selection).rotationTurns
                let label = choice == "元の比率" ? originalCropLabel : choice
                let value: Double = PhotoCrop.ratio(for: choice) ?? originalCropRatio
                let selected = PhotoRotation.cropChoice(cropChoices[selection] ?? "元の比率", turns: turns) == choice
                Button {
                    cropChoices[selection] = PhotoRotation.cropChoice(choice, turns: turns)
                    UserDefaults.standard.set(cropChoices, forKey: "camera.cropChoices")
                } label: {
                    VStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .strokeBorder(lineWidth: selected ? 2 : 1)
                            .frame(width: min(30, 26 * value), height: min(26, 30 / value))
                            .frame(height: 28)
                        Text(label).font(.caption2).monospacedDigit().lineLimit(1)
                    }
                    .foregroundStyle(selected ? Color.yellow : Color.white.opacity(0.7))
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 64)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel((choice == "元の比率" ? "元の比率 " : "") + label + "に切り抜く")
                .accessibilityValue(selected ? "選択中" : "")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("photo.crop.choice." + (choice == "元の比率" ? "original" : choice))
            }
            Button { showingCropRatios = false } label: {
                Image(systemName: "checkmark").font(.body.weight(.semibold))
                    .foregroundStyle(.yellow)
                    .frame(width: 44, height: 64).contentShape(Rectangle())
            }
            .accessibilityLabel("切り抜き比率の選択を完了")
            .accessibilityIdentifier("photo.crop.done")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .background(.black)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("photo.crop.controls")
        .accessibilityValue(cropLabel)
    }
    private func toggleDisplayedFavorites(_ ids: Set<String>, displayed: Set<String>) {
        guard !deletingPhotos, !preparingShare, !favoriteStore.busy, !ids.isEmpty else { return }
        let target = !ids.isSubset(of: displayed)
        let expected = Dictionary(uniqueKeysWithValues: ids.map { ($0, displayed.contains($0)) })
        Task { await favoriteStore.toggle(ids, target: target, expected: expected) }
    }
    private var selectedPhotosAreFavorites: Bool {
        !selectedPhotoIDs.isEmpty && selectedPhotoIDs.isSubset(of: favorites)
    }
    private var filmstrip: some View {
        let displayedFavorites = favorites
        return VStack(spacing: 0) {
            PhotoFilmstrip(assets: assets, displayedID: $selection, selecting: selectingPhotos,
                selectedIDs: $selectedPhotoIDs, favorites: displayedFavorites,
                onFavorite: { toggleDisplayedFavorites([$0], displayed: displayedFavorites) })
                .frame(height: 80)
            if selectingPhotos {
                HStack(spacing: 12) {
                    Spacer(minLength: 8)
                    Button {
                        guard !selectedPhotoIDs.isEmpty else { return }
                        toggleDisplayedFavorites(selectedPhotoIDs, displayed: displayedFavorites)
                    } label: {
                        Label(selectedPhotosAreFavorites ? "お気に入りを解除" : "お気に入り",
                              systemImage: selectedPhotosAreFavorites ? "star.fill" : "star")
                            .foregroundStyle(selectedPhotosAreFavorites ? Color.yellow : .primary)
                            .frame(minHeight: 44)
                    }
                    .disabled(selectedPhotoIDs.isEmpty)
                    .accessibilityIdentifier("photo.favoriteSelected")
                    .accessibilityLabel(selectedPhotosAreFavorites ? "選んだ写真のお気に入りを解除" : "選んだ写真をお気に入りに追加")
                    .accessibilityValue(selectedPhotosAreFavorites ? "追加済み" :
                        (!selectedPhotoIDs.isDisjoint(with: favorites) ? "一部追加済み" : "未追加"))
                }.padding(.horizontal, 16)
            }
            HStack {
                if selectingPhotos {
                    Button(selectedPhotoIDs.count == assets.count ? "選択解除" : "すべて選択") {
                        selectedPhotoIDs = selectedPhotoIDs.count == assets.count ? [] : Set(assets.map(\.localIdentifier))
                    }.accessibilityIdentifier("photo.selectAll")
                    Spacer()
                } else { Spacer() }
                Button(selectingPhotos ? "完了" : "選択") {
                    showingCropRatios = false
                    selectingPhotos.toggle()
                    selectedPhotoIDs.removeAll()
                }.accessibilityIdentifier("photo.selectionMode")
            }.font(.subheadline).frame(minHeight: 44).padding(.horizontal, 16)
        }.background(.black)
    }
    var body: some View {
        let displayedFavorites = favorites
        return Group {
            if adjustingCrop, let asset = assets.first(where: { $0.localIdentifier == selection }) {
                SetAssetImage(asset: asset, large: true, cropRatio: ratio(for: selection), adjustingCrop: true)
            } else {
                PhotoPreviewPager(assets: assets, selection: $selection, cropRatio: { ratio(for: $0) })
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                if showingCropRatios { cropRatioToolbar }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    if filmstripVisible { filmstrip }
                }
            }
            .background(.black)
            .onAppear { favoriteStore.observe(Set(assets.map(\.localIdentifier)), scope: favoriteScope) }
            .onDisappear { favoriteStore.stopObserving(scope: favoriteScope) }
            .safeAreaInset(edge: .top) { PhotoFavoriteStatus().padding(.horizontal, 12) }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(showingCropRatios ? .hidden : .visible, for: .navigationBar)
            .alert("表紙", isPresented: Binding(get: { !coverMessage.isEmpty }, set: { if !$0 { coverMessage = "" } })) {
                Button("OK") { coverMessage = "" }
            } message: { Text(coverMessage) }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text(selectingPhotos ? "\(selectedPhotoIDs.count)枚を選択" : name)
                            .font(.headline).lineLimit(1)
                            .accessibilityIdentifier("photo.selectionTitle")
                        Text("\(position) / \(assets.count)").font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("photo.position")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if !selectingPhotos {
                        Button(action: sharePhoto) { Image(systemName: "square.and.arrow.up") }
                            .accessibilityLabel("この写真を共有")
                            .accessibilityIdentifier("photo.share")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if !selectingPhotos && !adjustingCrop {
                        Button {
                            if let asset = assets.first(where: { $0.localIdentifier == selection }) {
                                retouchSelection = RetouchSelection(assets: [asset])
                            }
                        } label: { Image(systemName: "slider.horizontal.3") }
                            .accessibilityLabel("写真を補正").accessibilityIdentifier("photo.retouch")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if !selectingPhotos && ratio(for: selection) != nil {
                        Button(adjustingCrop ? "完了" : "位置調整") { adjustingCrop.toggle() }
                            .accessibilityIdentifier("photo.crop.position")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if !selectingPhotos {
                        cropButton
                    }
                }
                // Keep deletion at the same trailing position in both modes.
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        deletePhotos(selectingPhotos ? selectedPhotoIDs : [selection])
                    } label: { Image(systemName: "trash") }
                        .disabled(selectingPhotos ? selectedPhotoIDs.isEmpty : assets.isEmpty)
                        .accessibilityLabel(selectingPhotos ? "選んだ\(selectedPhotoIDs.count)枚の写真を削除" : "この写真を削除")
                        .accessibilityIdentifier(selectingPhotos ? "photo.deleteSelected" : "photo.delete")
                }
            }
            .onChange(of: assets.map(\.localIdentifier)) { oldIDs, ids in
                selectedPhotoIDs.formIntersection(ids)
                if ids.isEmpty { dismiss() }
                else if !ids.contains(selection) {
                    let oldIndex = oldIDs.firstIndex(of: selection) ?? 0
                    selection = ids[min(oldIndex, ids.count - 1)]
                }
            }
            .alert("削除できませんでした", isPresented: Binding(get: { !deletionError.isEmpty }, set: { if !$0 { deletionError = "" } })) {
                Button("OK") { deletionError = "" }
            } message: { Text(deletionError) }
            .alert("共有できませんでした", isPresented: Binding(get: { !shareError.isEmpty }, set: { if !$0 { shareError = "" } })) {
                Button("OK") { shareError = "" }
            } message: { Text(shareError) }
            .fullScreenCover(item: $retouchSelection) { PhotoRetouchEditor(assets: $0.assets) }
            .sheet(item: $shareFiles) { files in PhotoShareSheet(urls: files.urls) }
            .sheet(isPresented: $showingDetails) {
                if let asset = assets.first(where: { $0.localIdentifier == selection }) { PhotoDetailsSheet(asset: asset) }
            }
            .overlay(alignment: .bottomLeading) {
                if !selectingPhotos { Button { showingDetails = true } label: {
                    Image(systemName: "info.circle").font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 48, height: 48)
                        .background(.black.opacity(0.35), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("写真の詳細")
                    .padding(.leading, 16).padding(.bottom, (filmstripVisible ? 140 : 16)) }
            }
            .overlay(alignment: .bottomTrailing) {
                if !selectingPhotos { Button {
                    toggleDisplayedFavorites([selection], displayed: displayedFavorites)
                } label: {
                    Image(systemName: favorites.contains(selection) ? "star.fill" : "star")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(favorites.contains(selection) ? .yellow : .white)
                        .frame(width: 48, height: 48)
                        .background(.black.opacity(0.35), in: Circle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(favorites.contains(selection) ? "お気に入りを解除" : "お気に入りに追加")
                    .padding(.trailing, 16).padding(.bottom, (filmstripVisible ? 140 : 16)) }
            }
            .disabled(deletingPhotos || preparingShare || favoriteStore.busy)
            .allowsHitTesting(!deletingPhotos && !preparingShare && !favoriteStore.busy)
            .interactiveDismissDisabled(deletingPhotos || preparingShare || favoriteStore.busy)
            .overlay {
                if deletingPhotos {
                    ProgressView(deletionStage).padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                if preparingShare {
                    ProgressView("共有を準備中…").padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
    }
}
struct ShootingSetGallery: View {
    @State private var retouchSelection: RetouchSelection?
    @ObservedObject var store: ShootingSets
    @Environment(\.dismiss) private var dismiss
    let set: ShootingSet
    @State private var selectingPhotos = false
    @State private var selectedPhotoIDs = Set<String>()
    @State private var displayedID = ""
    @State private var showingPhoto = false
    @State private var deletingPhotos = false
    @State private var deletionStage = "削除を準備しています"
    @State private var deletionError = ""
    @ObservedObject private var favoriteStore = PhotoFavorites.shared
    @State private var favoriteScope = UUID().uuidString
    private var favorites: Set<String> { favoriteStore.favoriteIDs }
    @State private var assets: [PHAsset] = []
    @State private var status = "写真を読み込んでいます"
    @State private var coverMessage = ""
    @State private var savingCover = false
    private var busy: Bool { deletingPhotos || savingCover || favoriteStore.busy }
    private var allSelectedAreFavorites: Bool {
        !selectedPhotoIDs.isEmpty && selectedPhotoIDs.isSubset(of: favorites)
    }
    private func toggleFavorites(_ ids: Set<String>, displayed: Set<String>) {
        guard !busy, !ids.isEmpty else { return }
        let target = !ids.isSubset(of: displayed)
        let expected = Dictionary(uniqueKeysWithValues: ids.map { ($0, displayed.contains($0)) })
        Task { await favoriteStore.toggle(ids, target: target, expected: expected) }
    }
    private func deletePhotos(_ ids: Set<String>) {
        // Keep the selection intact until the one system Photos confirmation succeeds.
        guard !busy, !ids.isEmpty else { return }
        deletingPhotos = true
        deletionError = ""
        deletionStage = "削除を準備しています"
        Task { @MainActor in
            defer { deletingPhotos = false }
            do {
                try await store.deletePhotos(ids, progress: { deletionStage = $0 })
                selectedPhotoIDs.subtract(ids)
                if selectedPhotoIDs.isEmpty { selectingPhotos = false }
            } catch {
                let failure = error as NSError
                let cancelled = (failure.domain == PHPhotosErrorDomain || failure.domain == NSCocoaErrorDomain)
                    && failure.code == CocoaError.userCancelled.rawValue
                if !cancelled { deletionError = error.localizedDescription }
            }
        }
    }
    private func chooseCover(_ asset: PHAsset) {
        guard !busy else { return }
        savingCover = true
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 320, height: 320), contentMode: .aspectFill, options: options) { image, info in
            if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
            DispatchQueue.main.async {
                savingCover = false
                guard let image else { coverMessage = "画像を読み込めませんでした"; return }
                do {
                    try store.setCover(asset.localIdentifier, image: image, setID: set.id)
                    coverMessage = "セットの表紙に設定しました"
                } catch { coverMessage = "表紙を保存できませんでした" }
            }
        }
    }
    var body: some View {
        let displayedFavorites = favorites
        return VStack(spacing: 0) {
            if let contact = store.sets.first(where: { $0.id == set.id })?.socialContact, !contact.isEmpty {
                Text(contact).font(.caption).textSelection(.enabled).padding(.horizontal)
            }
            if !status.isEmpty { Text(status).font(.caption).padding() }
            PhotoFavoriteStatus().padding(.horizontal, 12)
            PhotoThumbnailCollection(assets: assets, displayedID: $displayedID,
                selecting: selectingPhotos, selectedIDs: $selectedPhotoIDs,
                grid: true, favorites: favorites,
                coverID: store.sets.first(where: { $0.id == set.id })?.coverAsset,
                onOpen: { id in displayedID = id; showingPhoto = true },
                onFavorite: { toggleFavorites([$0], displayed: displayedFavorites) },
                onCover: { id in
                    if let asset = assets.first(where: { $0.localIdentifier == id }) { chooseCover(asset) }
                },
                onSelect: { id in selectedPhotoIDs = [id]; selectingPhotos = true },
                onDelete: { deletePhotos([$0]) })
        }
            .background(.black)
            .navigationTitle(set.name)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showingPhoto) {
                SetPhotoPager(assets: assets, name: set.name, initial: displayedID, store: store, setID: set.id)
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(selectingPhotos ? "\(selectedPhotoIDs.count)枚" : "\(set.name)・\(assets.count)枚")
                        .font(.headline).lineLimit(1)
                        .accessibilityLabel(selectingPhotos ? "\(selectedPhotoIDs.count)枚を選択" : "\(set.name)・\(assets.count)枚")
                        .accessibilityIdentifier("gallery.selectionTitle")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(selectingPhotos ? "完了" : "選択") {
                        selectingPhotos.toggle()
                        selectedPhotoIDs.removeAll()
                    }
                    .disabled(assets.isEmpty)
                    .accessibilityIdentifier("gallery.selectionMode")
                    if selectingPhotos {
                        Button {
                            retouchSelection = RetouchSelection(assets: assets.filter { selectedPhotoIDs.contains($0.localIdentifier) })
                        } label: { Image(systemName: "slider.horizontal.3") }
                        .disabled(selectedPhotoIDs.isEmpty)
                        .accessibilityLabel("選んだ写真を補正").accessibilityIdentifier("gallery.retouch")
                        Button {
                            toggleFavorites(selectedPhotoIDs, displayed: displayedFavorites)
                        } label: {
                            Image(systemName: allSelectedAreFavorites ? "star.fill" : "star")
                                .foregroundStyle(allSelectedAreFavorites ? .yellow : .primary)
                        }
                        .disabled(selectedPhotoIDs.isEmpty)
                        .accessibilityLabel(allSelectedAreFavorites ? "選んだ写真のお気に入りを解除" : "選んだ写真をお気に入りにする")
                        .accessibilityIdentifier("gallery.favoriteSelected")
                    }
                    Button {
                        if selectingPhotos { deletePhotos(selectedPhotoIDs) }
                        else { selectedPhotoIDs.removeAll(); selectingPhotos = true }
                    } label: { Image(systemName: "trash") }
                    .disabled(assets.isEmpty || (selectingPhotos && selectedPhotoIDs.isEmpty))
                    .accessibilityLabel(selectingPhotos ? "選んだ\(selectedPhotoIDs.count)枚の写真を削除" : "削除する写真を選択")
                    .accessibilityIdentifier("gallery.delete")
                }
            }
            .fullScreenCover(item: $retouchSelection) { PhotoRetouchEditor(assets: $0.assets) }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if selectingPhotos {
                    HStack {
                        Button(selectedPhotoIDs.count == assets.count ? "選択解除" : "すべて選択") {
                            if selectedPhotoIDs.count == assets.count { selectedPhotoIDs.removeAll() }
                            else { selectedPhotoIDs = Set(assets.map(\.localIdentifier)) }
                        }
                        .accessibilityIdentifier("gallery.selectAll")
                        Spacer()
                    }
                    .font(.subheadline).padding(.horizontal, 20).frame(height: 44)
                    .background(.bar)
                }
            }
            .onChange(of: store.sets.first(where: { $0.id == set.id })?.assets ?? []) { _, ids in
                if !store.sets.contains(where: { $0.id == set.id }) { dismiss() }
                assets.removeAll { !ids.contains($0.localIdentifier) }
                selectedPhotoIDs.formIntersection(ids)
                if assets.isEmpty { showingPhoto = false }
                favoriteStore.observe(Set(ids), scope: favoriteScope)
                if assets.isEmpty { status = "このセットには写真がありません" }
            }
            .alert("表紙", isPresented: Binding(get: { !coverMessage.isEmpty }, set: { if !$0 { coverMessage = "" } })) {
                Button("OK") { coverMessage = "" }
            } message: { Text(coverMessage) }
            .alert("削除できませんでした", isPresented: Binding(get: { !deletionError.isEmpty }, set: { if !$0 { deletionError = "" } })) {
                Button("OK") { deletionError = "" }
            } message: { Text(deletionError) }
            .disabled(busy)
            .navigationBarBackButtonHidden(busy)
            .interactiveDismissDisabled(busy)
            .overlay {
                if busy {
                    ProgressView(deletingPhotos ? deletionStage : favoriteStore.busy ? "写真のお気に入りを更新中…" : "表紙を保存中…").padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .onAppear { favoriteStore.observe(Set(store.sets.first(where: { $0.id == set.id })?.assets ?? []), scope: favoriteScope) }
            .onDisappear { favoriteStore.stopObserving(scope: favoriteScope) }
            .task {
                let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                guard !Task.isCancelled else { return }
                guard permission == .authorized || permission == .limited else {
                    status = "写真を表示するには、iPhoneの設定から写真へのアクセスを許可してください。"
                    return
                }
                let currentIDs = store.sets.first(where: { $0.id == set.id })?.assets ?? []
                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: currentIDs, options: nil)
                var found: [String: PHAsset] = [:]
                fetched.enumerateObjects { asset, _, _ in found[asset.localIdentifier] = asset }
                assets = PhotoAssetOrder.newestFirst(currentIDs.compactMap { found[$0] }, captureOrder: currentIDs)
                favoriteStore.observe(Set(currentIDs), scope: favoriteScope)
                status = assets.count == currentIDs.count ? "" : "一部の写真を表示できません。写真へのアクセス範囲、または写真が削除されていないか確認してください。"
                if currentIDs.isEmpty { status = "このセットにはまだ写真がありません" }
            }
    }
}

struct PhotoShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    @Environment(\.dismiss) private var dismiss
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            DispatchQueue.main.async { dismiss() }
        }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
struct ShareFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ShootingSetPicker: View {
    @ObservedObject private var favoriteStore = PhotoFavorites.shared
    @State private var favoriteScope = UUID().uuidString
    @ObservedObject var store: ShootingSets
    @Environment(\.dismiss) private var dismiss
    @State private var selectingSets = false
    @State private var deletingSet: ShootingSet?
    @State private var failure = ""
    @State private var renamingID = ""
    @State private var editedName = ""
    @State private var editedSocial = ""
    @State private var showingRename = false
    @State private var driveSet: ShootingSet?
    @State private var shareFiles: ShareFiles?
    @State private var preparingShare = false
    @State private var favoriteShareCount = 0
    private func shareFavorites(_ item: ShootingSet) {
        guard !preparingShare, !favoriteStore.busy else { return }
        let setIDs = item.assets
        preparingShare = true
        favoriteShareCount = 0
        failure = ""
        Task { @MainActor in
            var folder: URL?
            defer { preparingShare = false }
            do {
                let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                guard !Task.isCancelled else { return }
                guard permission == .authorized || permission == .limited else { throw CocoaError(.fileReadNoPermission) }
                let ids = try await favoriteStore.standardFavoriteIDs(in: setIDs)
                favoriteShareCount = ids.count
                guard !ids.isEmpty else { throw FavoriteProblem(text: "このセットの写真アプリのお気に入りは0件です。旧COSCAMの未移行スターは共有に含めません。") }
                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                guard fetched.count == ids.count else { throw FavoriteProblem(text: "共有確定後に対象写真へアクセスできなくなりました。") }
                var assets: [String: PHAsset] = [:]
                fetched.enumerateObjects { asset, _, _ in assets[asset.localIdentifier] = asset }
                // Keep successful exports while receiving extensions consume them.
                let temp = FileManager.default.temporaryDirectory
                let oldExports = (try? FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: [.creationDateKey])) ?? []
                for old in oldExports where old.lastPathComponent.hasPrefix("Share-") {
                    if let created = try? old.resourceValues(forKeys: [.creationDateKey]).creationDate,
                       Date().timeIntervalSince(created) > 86400 {
                        try? FileManager.default.removeItem(at: old)
                    }
                }
                let destination = FileManager.default.temporaryDirectory.appendingPathComponent("Share-" + UUID().uuidString)
                folder = destination
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                var urls: [URL] = []
                for (index, id) in ids.enumerated() {
                    guard let asset = assets[id] else { throw CocoaError(.fileReadUnknown) }
                    let url = try await PhotoRetouchExport.write(asset, to: destination, name: String(format: "%03d", index + 1))
                    urls.append(url)
                }
                shareFiles = ShareFiles(urls: urls)
            } catch {
                if let folder { try? FileManager.default.removeItem(at: folder) }
                failure = error.localizedDescription
            }
        }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("イベント", selection: $store.event) {
                        ForEach(Array(Set(store.sets.map(\.event) + [store.event])).sorted().reversed(), id: \.self) { event in
                            Text(event).tag(event)
                        }
                    }.pickerStyle(.menu)
                    Button("＋ 新しい人を撮る") {
                        do { try store.create(); dismiss() } catch { failure = "撮影セットを保存できませんでした" }
                    }.buttonStyle(.borderedProminent)
                    PhotoFavoriteStatus()
                    if preparingShare { ProgressView(favoriteShareCount > 0 ? "写真のお気に入り\(favoriteShareCount)枚を準備中…" : "写真のお気に入りを確認中…") }
                    if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))], spacing: 12) {
                        ForEach(store.sets.filter { $0.event == store.event }.sorted { $0.updated > $1.updated }) { item in
                            VStack(spacing: 4) {
                            NavigationLink {
                                ShootingSetGallery(store: store, set: item)
                            } label: {
                                VStack {
                                    Group {
                                        if let data = item.thumbnail, let image = UIImage(data: data) {
                                            Image(uiImage: image).resizable().scaledToFill()
                                        } else { Image(systemName: "person.crop.rectangle").font(.largeTitle) }
                                    }.frame(width: 100, height: 100).clipped()
                                        .background(.gray.opacity(0.2), in: RoundedRectangle(cornerRadius: 12))
                                    Text(item.name)
                                    Text("\(item.assets.count)枚").font(.caption)
                                }.foregroundStyle(item.id == store.selected ? .yellow : .primary)
                            }.buttonStyle(.plain)
                                .contextMenu {
                                    Button("このセットで撮影を続ける", systemImage: "camera") {
                                        store.selected = item.id
                                        dismiss()
                                    }
                                    Button("名前・SNSを編集", systemImage: "pencil") {
                                        renamingID = item.id
                                        editedName = item.name
                                        editedSocial = item.socialContact ?? ""
                                        showingRename = true
                                    }
                                    Button("写真のお気に入りを共有", systemImage: "square.and.arrow.up") { shareFavorites(item) }
                                        .disabled(preparingShare || favoriteStore.busy)
                                    Button("ドライブで送る", systemImage: "link") { driveSet = item }
                                    Divider()
                                    Button("セットと写真を削除", systemImage: "trash", role: .destructive) { deletingSet = item }
                                }
                            }
                        }
                    }
                }.padding()
            }.navigationTitle("撮影セット").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("閉じる") { dismiss() } }
                    ToolbarItem(placement: .topBarTrailing) { Button("選択") { selectingSets = true } }
                }
        }.preferredColorScheme(.dark)
            .disabled(preparingShare || favoriteStore.busy)
            .onAppear { favoriteStore.observe(Set(store.sets.flatMap(\.assets)), scope: favoriteScope) }
            .onDisappear { favoriteStore.stopObserving(scope: favoriteScope) }
            .sheet(isPresented: $selectingSets) { SetSelectionView(store: store, event: store.event) }
            .sheet(item: $deletingSet) { item in PhotoDeletionView(store: store, set: item, removeSet: true) }
            .sheet(item: $driveSet) { item in DriveShareView(set: item) }
            .sheet(item: $shareFiles) { files in
                VStack(spacing: 0) {
                    Text("お気に入り \(files.urls.count)枚を共有").font(.headline).padding()
                    PhotoShareSheet(urls: files.urls)
                }
            }
            .alert("名前・SNS", isPresented: $showingRename) {
                TextField("名前", text: $editedName)
                TextField("SNS名・@アカウント・URL", text: $editedSocial).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("保存") {
                    do { try store.rename(renamingID, to: editedName, social: editedSocial) }
                    catch { failure = "名前を保存できませんでした" }
                }
                Button("キャンセル", role: .cancel) {}
            }
    }
}
struct ShootingSetButton: View {
    @ObservedObject var store: ShootingSets
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(store.current.map { "\($0.name)・\($0.assets.count)枚" } ?? "今の撮影", systemImage: "person.crop.rectangle.stack")
                .font(.caption).padding(.horizontal, 10).frame(minHeight: 44)
                .background(.black.opacity(0.3), in: Capsule())
        }.buttonStyle(.plain).accessibilityLabel("撮影セットを切り替える")
    }
}
