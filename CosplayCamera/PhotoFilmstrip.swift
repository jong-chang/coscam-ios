import SwiftUI
import Photos

private final class PhotoFilmstripCell: UICollectionViewCell {
    private let imageView = UIImageView()
    private let checkmark = UIImageView()
    private let outline = UIView()
    private let favoriteBadge = UIImageView()
    private let coverBadge = UIImageView()
    private let loader = RetouchedPhotoLoader()

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        contentView.addSubview(imageView)
        outline.layer.cornerRadius = 4
        outline.layer.borderWidth = 2
        outline.isUserInteractionEnabled = false
        contentView.addSubview(outline)
        checkmark.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        checkmark.layer.cornerRadius = 10
        checkmark.contentMode = .scaleAspectFit
        contentView.addSubview(checkmark)
        for badge in [favoriteBadge, coverBadge] {
            badge.contentMode = .scaleAspectFit
            badge.tintColor = .systemYellow
            badge.backgroundColor = UIColor.black.withAlphaComponent(0.5)
            badge.layer.cornerRadius = 5
            contentView.addSubview(badge)
        }
        favoriteBadge.image = UIImage(systemName: "star.fill")
        coverBadge.image = UIImage(systemName: "photo.badge.checkmark")
        isAccessibilityElement = false
        contentView.isAccessibilityElement = true
        loader.onChange = { [weak self] in
            guard let self else { return }; self.imageView.image = self.loader.image
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = contentView.bounds
        outline.frame = contentView.bounds
        checkmark.frame = CGRect(x: bounds.width - 23, y: bounds.height - 23, width: 20, height: 20)
        favoriteBadge.frame = CGRect(x: 5, y: bounds.height - 27, width: 22, height: 22)
        coverBadge.frame = CGRect(x: bounds.width - 27, y: 5, width: 22, height: 22)
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        loader.cancel()
        imageView.image = nil
    }

    func configure(asset: PHAsset, index: Int, displayed: Bool, selecting: Bool, selected: Bool,
                   grid: Bool, favorite: Bool, cover: Bool, adjustment: PhotoAdjustment) {
        outline.layer.borderColor = (displayed ? UIColor.systemYellow : .clear).cgColor
        checkmark.isHidden = !selecting
        checkmark.image = UIImage(systemName: selected ? "checkmark.circle.fill" : "circle",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
                .applying(UIImage.SymbolConfiguration(paletteColors: [.white, .systemBlue])))
        favoriteBadge.isHidden = !favorite
        coverBadge.isHidden = !cover
        contentView.accessibilityIdentifier = "\(grid ? "gallery" : "photo").thumbnail.\(index)"
        contentView.accessibilityLabel = "\(index + 1)枚目の写真"
        contentView.accessibilityValue = selecting ? (selected ? "選択済み" : "未選択") :
            [displayed ? "表示中" : "", favorite ? "お気に入り" : "", cover ? "セットの表紙" : "", adjustment.isOriginal ? "" : "補正済み"].filter { !$0.isEmpty }.joined(separator: "、")
        contentView.accessibilityTraits = (selecting ? selected : displayed) ? [.button, .selected] : [.button]
        contentView.accessibilityHint = selecting ? "タップで選択を切り替え。指を置いてからなぞると連続選択。軽く払うとスクロール" : "この写真を表示"
        let targetSize = grid ? CGSize(width: 480, height: 500) : CGSize(width: 192, height: 256)
        loader.load(asset, size: targetSize, adjustment: adjustment)
    }
}

private final class PhotoFilmstripCollectionView: UICollectionView {
    var viewportDidChange: (() -> Void)?
    private var previousSize = CGSize.zero
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != previousSize {
            previousSize = bounds.size
            viewportDidChange?()
        }
    }
}

struct PhotoFilmstrip: View {
    let assets: [PHAsset]
    @Binding var displayedID: String
    let selecting: Bool
    @Binding var selectedIDs: Set<String>
    var favorites = Set<String>()
    var onFavorite: ((String) -> Void)?
    var body: some View {
        PhotoThumbnailCollection(assets: assets, displayedID: $displayedID,
            selecting: selecting, selectedIDs: $selectedIDs, favorites: favorites, onFavorite: onFavorite)
    }
}

/// Shared by the horizontal preview strip and vertical shooting-set grid.
/// A quick flick scrolls. A brief hold followed by a drag paints selection.
struct PhotoThumbnailCollection: UIViewRepresentable {
    @ObservedObject private var retouch = PhotoRetouchStore.shared
    @Environment(\.isEnabled) private var enabled
    let assets: [PHAsset]
    @Binding var displayedID: String
    let selecting: Bool
    @Binding var selectedIDs: Set<String>
    var grid = false
    var favorites = Set<String>()
    var coverID: String?
    var onOpen: ((String) -> Void)?
    var onFavorite: ((String) -> Void)?
    var onCover: ((String) -> Void)?
    var onSelect: ((String) -> Void)?
    var onDelete: ((String) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = grid ? .vertical : .horizontal
        layout.itemSize = grid ? CGSize(width: 100, height: 125) : CGSize(width: 48, height: 64)
        layout.minimumLineSpacing = grid ? 4 : 8
        layout.minimumInteritemSpacing = grid ? 4 : 0
        layout.sectionInset = grid ? UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4) : UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        let view = PhotoFilmstripCollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .black
        view.contentInsetAdjustmentBehavior = .never
        view.showsHorizontalScrollIndicator = false
        view.showsVerticalScrollIndicator = grid
        view.alwaysBounceVertical = grid
        view.isMultipleTouchEnabled = true
        view.allowsMultipleSelection = selecting
        view.register(PhotoFilmstripCell.self, forCellWithReuseIdentifier: "thumbnail")
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        view.accessibilityIdentifier = grid ? "gallery.grid" : "photo.filmstrip"
        context.coordinator.view = view
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.selectByDragging(_:)))
        press.minimumPressDuration = 0.18
        press.allowableMovement = 12
        press.numberOfTouchesRequired = 1
        press.cancelsTouchesInView = true
        press.delegate = context.coordinator
        press.isEnabled = selecting && enabled
        view.addGestureRecognizer(press)
        view.panGestureRecognizer.require(toFail: press)
        context.coordinator.selectionPress = press
        view.viewportDidChange = { [weak view, weak coordinator = context.coordinator] in
            guard let view, let coordinator else { return }
            coordinator.resize(in: view)
        }
        return view
    }
    func updateUIView(_ view: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        let previous = coordinator.parent
        let changedAssets = previous.assets.map(\.localIdentifier) != assets.map(\.localIdentifier)
        coordinator.parent = self
        if changedAssets || !selecting || !enabled { coordinator.endSweep() }
        coordinator.selectionPress?.isEnabled = selecting && enabled
        view.isUserInteractionEnabled = enabled
        view.allowsMultipleSelection = selecting
        if changedAssets {
            view.reloadData()
            view.layoutIfNeeded()
        }
        coordinator.synchronizeSelection(in: view)
        if changedAssets || previous.displayedID != displayedID {
            coordinator.showDisplayedPhoto(in: view)
        }
        coordinator.updateVisibleCells()
    }
    static func dismantleUIView(_ view: UICollectionView, coordinator: Coordinator) {
        coordinator.endSweep()
        view.delegate = nil
        view.dataSource = nil
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate, UIGestureRecognizerDelegate {
        var parent: PhotoThumbnailCollection
        weak var view: UICollectionView?
        private var selectingWithGesture = false
        weak var selectionPress: UILongPressGestureRecognizer?
        private var sweeping = false
        private var adding = true
        private var lastIndex: Int?
        private var fingerInViewport = CGPoint.zero
        private var scrollTimer: Timer?
        init(_ parent: PhotoThumbnailCollection) { self.parent = parent }
        deinit { scrollTimer?.invalidate() }

        func resize(in view: UICollectionView) {
            guard parent.grid else { showDisplayedPhoto(in: view); return }
            guard let layout = view.collectionViewLayout as? UICollectionViewFlowLayout,
                  view.bounds.width > 0 else { return }
            let available = view.bounds.width - layout.sectionInset.left - layout.sectionInset.right
            let columns = max(1, Int((available + 4) / 104))
            let size = CGSize(width: floor((available - CGFloat(columns - 1) * 4) / CGFloat(columns)), height: 125)
            if layout.itemSize != size { layout.itemSize = size; layout.invalidateLayout() }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let view else { return false }
            return parent.selecting && parent.enabled && !selectingWithGesture &&
                view.indexPathForItem(at: gestureRecognizer.location(in: view)) != nil
        }
        @objc func selectByDragging(_ recognizer: UILongPressGestureRecognizer) {
            guard let view else { return }
            let point = recognizer.location(in: view)
            fingerInViewport = CGPoint(x: point.x - view.contentOffset.x, y: point.y - view.contentOffset.y)
            switch recognizer.state {
            case .began:
                guard parent.selecting, parent.enabled, let path = view.indexPathForItem(at: point),
                      parent.assets.indices.contains(path.item) else { return }
                sweeping = true
                adding = !parent.selectedIDs.contains(parent.assets[path.item].localIdentifier)
                lastIndex = path.item
                paint(through: path.item)
                UISelectionFeedbackGenerator().selectionChanged()
                let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.scrollWhileSelecting() }
                scrollTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            case .changed:
                paintAtFinger()
            case .ended, .cancelled, .failed:
                endSweep()
            default: break
            }
        }
        func endSweep() {
            scrollTimer?.invalidate(); scrollTimer = nil
            sweeping = false; lastIndex = nil
        }
        private func paint(through index: Int) {
            guard sweeping, parent.assets.indices.contains(index) else { return }
            let start = lastIndex ?? index
            var ids = parent.selectedIDs
            for i in min(start, index)...max(start, index) {
                guard parent.assets.indices.contains(i) else { continue }
                let id = parent.assets[i].localIdentifier
                if adding { ids.insert(id) } else { ids.remove(id) }
            }
            lastIndex = index
            if ids != parent.selectedIDs { parent.selectedIDs = ids }
            if let view { synchronizeSelection(in: view) }
            updateVisibleCells()
        }
        private func paintAtFinger() {
            if parent.grid {
                guard sweeping, let view, fingerInViewport.x >= -24,
                      fingerInViewport.x <= view.bounds.width + 24 else { return }
                let point = CGPoint(x: view.contentOffset.x + min(max(fingerInViewport.x, 5), view.bounds.width - 5),
                    y: view.contentOffset.y + min(max(fingerInViewport.y, 5), view.bounds.height - 5))
                if let path = view.indexPathForItem(at: point) { paint(through: path.item) }
                return
            }
            guard sweeping, let view, fingerInViewport.y >= -24,
                  fingerInViewport.y <= view.bounds.height + 24 else { return }
            let x = view.contentOffset.x + min(max(fingerInViewport.x, 1), view.bounds.width - 1)
            let point = CGPoint(x: x, y: view.contentOffset.y + view.bounds.height / 2)
            let nearby = view.collectionViewLayout.layoutAttributesForElements(in: CGRect(x: x - 56, y: point.y - 32, width: 112, height: 64)) ?? []
            if let nearest = nearby.filter({ $0.representedElementCategory == .cell }).min(by: { abs($0.center.x - x) < abs($1.center.x - x) }) {
                paint(through: nearest.indexPath.item)
            }
        }
        private func scrollWhileSelecting() {
            guard sweeping, parent.selecting, parent.enabled, let view else { endSweep(); return }
            if parent.grid {
                guard fingerInViewport.x >= -24, fingerInViewport.x <= view.bounds.width + 24 else { return }
                let direction: CGFloat = fingerInViewport.y < 28 ? -1 : fingerInViewport.y > view.bounds.height - 28 ? 1 : 0
                guard direction != 0 else { return }
                let limit = max(0, view.contentSize.height - view.bounds.height)
                let y = min(max(view.contentOffset.y + direction * 3, 0), limit)
                guard y != view.contentOffset.y else { return }
                view.setContentOffset(CGPoint(x: view.contentOffset.x, y: y), animated: false)
                paintAtFinger()
                return
            }
            guard fingerInViewport.y >= -24, fingerInViewport.y <= view.bounds.height + 24 else { return }
            let edge: CGFloat = 28
            let direction: CGFloat = fingerInViewport.x < edge ? -1 : fingerInViewport.x > view.bounds.width - edge ? 1 : 0
            guard direction != 0 else { return }
            let limit = max(0, view.contentSize.width - view.bounds.width)
            let x = min(max(view.contentOffset.x + direction * 3, 0), limit)
            guard x != view.contentOffset.x else { return }
            view.setContentOffset(CGPoint(x: x, y: view.contentOffset.y), animated: false)
            paintAtFinger()
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { parent.assets.count }
        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "thumbnail", for: indexPath) as! PhotoFilmstripCell
            configure(cell, at: indexPath.item)
            return cell
        }
        private func configure(_ cell: PhotoFilmstripCell, at index: Int) {
            guard parent.assets.indices.contains(index) else { return }
            let asset = parent.assets[index]
            cell.configure(asset: asset, index: index, displayed: !parent.grid && asset.localIdentifier == parent.displayedID,
                selecting: parent.selecting, selected: parent.selectedIDs.contains(asset.localIdentifier),
                grid: parent.grid, favorite: parent.favorites.contains(asset.localIdentifier), cover: parent.coverID == asset.localIdentifier,
                adjustment: parent.retouch.adjustment(for: asset.localIdentifier))
        }
        func updateVisibleCells() {
            guard let view else { return }
            for path in view.indexPathsForVisibleItems {
                if let cell = view.cellForItem(at: path) as? PhotoFilmstripCell { configure(cell, at: path.item) }
            }
        }
        func synchronizeSelection(in view: UICollectionView) {
            let wanted = parent.selecting ? Set(parent.assets.enumerated().compactMap { index, asset in
                parent.selectedIDs.contains(asset.localIdentifier) ? IndexPath(item: index, section: 0) : nil
            }) : []
            let current = Set(view.indexPathsForSelectedItems ?? [])
            for path in current.subtracting(wanted) { view.deselectItem(at: path, animated: false) }
            for path in wanted.subtracting(current) { view.selectItem(at: path, animated: false, scrollPosition: []) }
        }
        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard !sweeping, parent.enabled else { return }
            guard parent.assets.indices.contains(indexPath.item) else { return }
            let id = parent.assets[indexPath.item].localIdentifier
            if parent.selecting {
                // UIKit already applied the gesture's add/remove decision. Do
                // not toggle it again, or native multi-selection gets inverted.
                parent.selectedIDs.insert(id)
            } else {
                collectionView.deselectItem(at: indexPath, animated: false)
                parent.displayedID = id
                parent.onOpen?(id)
            }
            updateVisibleCells()
        }
        func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
            guard !sweeping, parent.enabled else { return }
            guard parent.selecting, parent.assets.indices.contains(indexPath.item) else { return }
            parent.selectedIDs.remove(parent.assets[indexPath.item].localIdentifier)
            updateVisibleCells()
        }
        func collectionView(_ collectionView: UICollectionView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
            // The existing Select/Done mode keeps the strip stationary while
            // the gesture begins, and leaves ordinary photo browsing unchanged.
            parent.selecting && parent.enabled && !sweeping && parent.assets.indices.contains(indexPath.item)
        }
        func collectionView(_ collectionView: UICollectionView, didBeginMultipleSelectionInteractionAt indexPath: IndexPath) {
            selectingWithGesture = true
        }
        func collectionViewDidEndMultipleSelectionInteraction(_ collectionView: UICollectionView) {
            selectingWithGesture = false
        }
        func showDisplayedPhoto(in view: UICollectionView) {
            guard !parent.grid, !selectingWithGesture, !sweeping, view.bounds.width > 0,
                  let index = parent.assets.firstIndex(where: { $0.localIdentifier == parent.displayedID }) else { return }
            view.scrollToItem(at: IndexPath(item: index, section: 0), at: .centeredHorizontally, animated: false)
        }
        func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath,
                            point: CGPoint) -> UIContextMenuConfiguration? {
            guard parent.grid, parent.enabled, !parent.selecting, parent.assets.indices.contains(indexPath.item) else { return nil }
            let id = parent.assets[indexPath.item].localIdentifier
            return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
                guard let self, self.parent.enabled, !self.parent.selecting,
                      self.parent.assets.contains(where: { $0.localIdentifier == id }) else { return nil }
                let favorite = self.parent.favorites.contains(id)
                let favoriteAction = self.parent.onFavorite // Freeze the action with this menu's displayed snapshot.
                func action(_ title: String, _ image: String, destructive: Bool = false,
                            perform: @escaping (PhotoThumbnailCollection) -> Void) -> UIAction {
                    UIAction(title: title, image: UIImage(systemName: image), attributes: destructive ? .destructive : []) { [weak self] _ in
                        guard let self, self.parent.enabled,
                              self.parent.assets.contains(where: { $0.localIdentifier == id }) else { return }
                        perform(self.parent)
                    }
                }
                return UIMenu(children: [
                    action(favorite ? "お気に入りを解除" : "お気に入りにする", favorite ? "star.slash" : "star") { _ in favoriteAction?(id) },
                    action("セットの表紙にする", "photo.badge.checkmark") { $0.onCover?(id) },
                    action("選択", "checkmark.circle") { $0.onSelect?(id) },
                    action("この写真を削除", "trash", destructive: true) { $0.onDelete?(id) }
                ])
            }
        }
    }
}
