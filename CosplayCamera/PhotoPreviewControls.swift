import SwiftUI
import Photos

/// Viewing magnification is temporary; it never changes the saved crop or the original photo.
struct ZoomablePhotoView: UIViewRepresentable {
    let image: UIImage
    var crop: PhotoCrop? = nil
    var onZoomEnd: ((CGFloat) -> Void)? = nil
    var onPoint: ((CGPoint) -> Void)? = nil
    func makeUIView(context: Context) -> PhotoZoomScrollView { PhotoZoomScrollView() }
    func updateUIView(_ view: PhotoZoomScrollView, context: Context) {
        view.zoomEnded = onZoomEnd
        view.pointSelected = onPoint
        view.setImage(image, ratio: crop.map { CGFloat($0.ratio) },
                      cropScale: CGFloat(crop?.zoom ?? 1),
                      cropOffset: CGPoint(x: crop?.x ?? 0, y: crop?.y ?? 0), preservingViewport: true)
    }
}

final class PhotoZoomScrollView: UIScrollView, UIScrollViewDelegate {
    var pointSelected: ((CGPoint) -> Void)?
    var zoomEnded: ((CGFloat) -> Void)?
    var zoomDidChange: ((Bool) -> Void)?
    private let canvas = UIView()
    private let imageView = UIImageView()
    private var viewport = CGSize.zero
    private var cropRatio: CGFloat?
    private var cropScale: CGFloat = 1
    private var cropOffset = CGPoint.zero
    private var layingOutImage = false

    init() {
        super.init(frame: .zero)
        backgroundColor = .black
        contentInsetAdjustmentBehavior = .never
        minimumZoomScale = 1
        maximumZoomScale = 6
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        bouncesZoom = true
        panGestureRecognizer.isEnabled = false
        delegate = self
        canvas.clipsToBounds = true
        canvas.addSubview(imageView)
        addSubview(canvas)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(selectPoint(_:)))
        singleTap.require(toFail: doubleTap)
        singleTap.cancelsTouchesInView = false
        addGestureRecognizer(singleTap)
        accessibilityIdentifier = "photo.preview.image"
        accessibilityLabel = "写真"
        accessibilityHint = "二本指で拡大・縮小。拡大中はドラッグで移動。ダブルタップで拡大・全体表示"
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setImage(_ image: UIImage?, ratio: CGFloat? = nil, cropScale: CGFloat = 1, cropOffset: CGPoint = .zero, preservingViewport: Bool = false) {
        guard imageView.image !== image || cropRatio != ratio || self.cropScale != cropScale || self.cropOffset != cropOffset else { return }
        let sameGeometry = imageView.image?.size == image?.size && cropRatio == ratio
            && self.cropScale == cropScale && self.cropOffset == cropOffset
        imageView.image = image
        // A comparison/render update replaces pixels, not the user's viewing position.
        if preservingViewport && sameGeometry { return }
        cropRatio = ratio
        self.cropScale = cropScale
        self.cropOffset = cropOffset
        layoutImage(preservingViewport: preservingViewport)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != viewport { layoutImage() }
    }

    private func layoutImage(preservingViewport: Bool = true) {
        guard !layingOutImage, bounds.width > 0, bounds.height > 0 else { return }
        layingOutImage = true
        defer { layingOutImage = false }
        let oldZoom = zoomScale
        let oldCenter = canvas.convert(CGPoint(x: contentOffset.x + viewport.width / 2,
                                              y: contentOffset.y + viewport.height / 2), from: self)
        let normalizedCenter = CGPoint(x: oldCenter.x / max(1, canvas.bounds.width),
                                       y: oldCenter.y / max(1, canvas.bounds.height))
        let restore = preservingViewport && viewport != .zero && canvas.bounds.width > 0
        viewport = bounds.size
        setZoomScale(1, animated: false)
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else { return }
        let ratio = cropRatio ?? image.size.width / image.size.height
        let width = min(bounds.width, bounds.height * ratio)
        let size = CGSize(width: width, height: width / ratio)
        canvas.frame = CGRect(origin: .zero, size: size)
        let scale = max(size.width / image.size.width, size.height / image.size.height) * (cropRatio == nil ? 1 : cropScale)
        let rendered = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        imageView.frame = CGRect(
            x: (size.width - rendered.width) / 2 + cropOffset.x * max(0, (rendered.width - size.width) / 2),
            y: (size.height - rendered.height) / 2 + cropOffset.y * max(0, (rendered.height - size.height) / 2),
            width: rendered.width, height: rendered.height)
        contentSize = size
        contentOffset = .zero
        centerImage()
        if restore {
            setZoomScale(oldZoom, animated: false)
            centerImage()
            let target = canvas.convert(CGPoint(x: normalizedCenter.x * canvas.bounds.width,
                                               y: normalizedCenter.y * canvas.bounds.height), to: self)
            contentOffset = CGPoint(x: min(max(0, target.x - bounds.width / 2), max(0, contentSize.width - bounds.width)),
                                    y: min(max(0, target.y - bounds.height / 2), max(0, contentSize.height - bounds.height)))
        }
    }

    private func centerImage() {
        canvas.center = CGPoint(x: max(contentSize.width, bounds.width) / 2, y: max(contentSize.height, bounds.height) / 2)
        accessibilityValue = String(format: "%.1f倍", zoomScale)
        let magnified = zoomScale > 1.01
        if panGestureRecognizer.isEnabled != magnified {
            panGestureRecognizer.isEnabled = magnified
            zoomDidChange?(magnified)
        }
    }

    func resetZoom() {
        setZoomScale(1, animated: false)
        contentOffset = .zero
        centerImage()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { zoomEnded?(scale) }

    @objc private func selectPoint(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: imageView)
        guard imageView.bounds.contains(point), canvas.bounds.contains(recognizer.location(in: canvas)),
              imageView.bounds.width > 0, imageView.bounds.height > 0 else { return }
        pointSelected?(CGPoint(x: point.x / imageView.bounds.width, y: 1 - point.y / imageView.bounds.height))
    }

    @objc private func toggleZoom(_ recognizer: UITapGestureRecognizer) {
        guard imageView.image != nil else { return }
        if zoomScale > 1.01 { setZoomScale(1, animated: true) }
        else {
            let point = recognizer.location(in: canvas)
            let size = CGSize(width: bounds.width / 3, height: bounds.height / 3)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }
}

private final class PhotoPreviewCell: UICollectionViewCell {
    let photoView = PhotoZoomScrollView()
    private let loading = UIActivityIndicatorView(style: .medium)
    private let errorLabel = UILabel()
    private let loader = RetouchedPhotoLoader()
    private var ratio: CGFloat?
    private var cropScale: CGFloat = 1
    private var cropOffset = CGPoint.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(photoView)
        loading.color = .white
        contentView.addSubview(loading)
        errorLabel.text = "写真を読み込めませんでした。通信状態を確認して開き直してください。"
        errorLabel.textColor = .white
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        errorLabel.font = .preferredFont(forTextStyle: .footnote)
        errorLabel.isHidden = true
        contentView.addSubview(errorLabel)
        loader.onChange = { [weak self] in self?.displayLoadedImage() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() {
        super.layoutSubviews()
        photoView.frame = contentView.bounds
        loading.center = CGPoint(x: bounds.midX, y: bounds.midY)
        errorLabel.frame = contentView.bounds.insetBy(dx: 30, dy: 30)
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        loader.cancel()
        photoView.setImage(nil)
        photoView.resetZoom()
    }
    private func displayLoadedImage() {
        photoView.setImage(loader.image, ratio: ratio, cropScale: cropScale, cropOffset: cropOffset)
        if loader.loading { loading.startAnimating() } else { loading.stopAnimating() }
        errorLabel.text = loader.error
        errorLabel.isHidden = loader.error.isEmpty
    }
    func configure(asset: PHAsset, ratio: Double?, adjustment: PhotoAdjustment) {
        cropScale = min(5, max(1, UserDefaults.standard.double(forKey: "camera.cropZoom." + asset.localIdentifier)))
        let offset = UserDefaults.standard.array(forKey: "camera.cropOffset." + asset.localIdentifier) as? [Double] ?? []
        let sourceOffset = offset.count == 2 ? CGPoint(x: offset[0], y: offset[1]) : .zero
        let crop = PhotoRotation.displayedCrop(ratio.map { PhotoCrop(ratio: $0, zoom: cropScale, x: sourceOffset.x, y: sourceOffset.y) }, turns: adjustment.rotationTurns)
        self.ratio = crop.map { CGFloat($0.ratio) }
        cropOffset = crop.map { CGPoint(x: $0.x, y: $0.y) } ?? .zero
        let scale = min(1, 4096 / CGFloat(max(1, max(asset.pixelWidth, asset.pixelHeight))))
        let target = CGSize(width: CGFloat(asset.pixelWidth) * scale, height: CGFloat(asset.pixelHeight) * scale)
        loader.load(asset, size: target, adjustment: adjustment)
        displayLoadedImage()
    }
}

private final class PhotoPagingCollectionView: UICollectionView {
    var sizeDidChange: (() -> Void)?
    private var previousSize = CGSize.zero
    override func layoutSubviews() {
        if bounds.size != previousSize {
            previousSize = bounds.size
            sizeDidChange?()
        }
        super.layoutSubviews()
    }
}

/// One full-width cell per photo. Page offsets always settle on an integer page.
struct PhotoPreviewPager: UIViewRepresentable {
    @ObservedObject private var retouch = PhotoRetouchStore.shared
    let assets: [PHAsset]
    @Binding var selection: String
    var cropRatio: (String) -> Double?

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        let view = PhotoPagingCollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .black
        view.contentInsetAdjustmentBehavior = .never
        view.isPagingEnabled = true
        view.decelerationRate = .fast
        view.showsHorizontalScrollIndicator = false
        view.panGestureRecognizer.maximumNumberOfTouches = 1
        view.register(PhotoPreviewCell.self, forCellWithReuseIdentifier: "photo")
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        view.accessibilityIdentifier = "photo.preview.pager"
        view.sizeDidChange = { [weak view, weak coordinator = context.coordinator] in
            guard let view, let coordinator, view.bounds.width > 0, view.bounds.height > 0 else { return }
            layout.itemSize = view.bounds.size
            layout.invalidateLayout()
            coordinator.showSelection(in: view)
        }
        return view
    }
    func updateUIView(_ view: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        let previous = coordinator.parent
        coordinator.parent = self
        if previous.assets.map(\.localIdentifier) != assets.map(\.localIdentifier) {
            view.reloadData()
            view.layoutIfNeeded()
            coordinator.showSelection(in: view)
        } else if coordinator.displayedSelection != selection {
            coordinator.showSelection(in: view)
        }
        for cell in view.visibleCells {
            guard let cell = cell as? PhotoPreviewCell, let index = view.indexPath(for: cell)?.item, assets.indices.contains(index) else { continue }
            let asset = assets[index]
            cell.configure(asset: asset, ratio: cropRatio(asset.localIdentifier), adjustment: retouch.adjustment(for: asset.localIdentifier))
        }
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
        var parent: PhotoPreviewPager
        var displayedSelection: String?
        init(_ parent: PhotoPreviewPager) { self.parent = parent }
        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { parent.assets.count }
        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "photo", for: indexPath) as! PhotoPreviewCell
            let asset = parent.assets[indexPath.item]
            cell.configure(asset: asset, ratio: parent.cropRatio(asset.localIdentifier), adjustment: parent.retouch.adjustment(for: asset.localIdentifier))
            // Only one one-finger scroll is enabled: the pager at 1x, the image when magnified.
            cell.photoView.zoomDidChange = { [weak collectionView] magnified in
                collectionView?.isScrollEnabled = !magnified
            }
            return cell
        }
        func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
            (cell as? PhotoPreviewCell)?.photoView.resetZoom()
        }
        func showSelection(in view: UICollectionView) {
            guard let index = parent.assets.firstIndex(where: { $0.localIdentifier == parent.selection }), view.bounds.width > 0 else { return }
            if displayedSelection != parent.selection {
                for cell in view.visibleCells { (cell as? PhotoPreviewCell)?.photoView.resetZoom() }
                view.isScrollEnabled = true
            }
            displayedSelection = parent.selection
            view.setContentOffset(CGPoint(x: CGFloat(index) * view.bounds.width, y: 0), animated: false)
        }
        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            guard scrollView.bounds.width > 0, !parent.assets.isEmpty else { return }
            let page = min(CGFloat(parent.assets.count - 1), max(0, (targetContentOffset.pointee.x / scrollView.bounds.width).rounded()))
            targetContentOffset.pointee = CGPoint(x: page * scrollView.bounds.width, y: 0)
        }
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { settle(scrollView) }
        }
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle(scrollView) }
        private func settle(_ scrollView: UIScrollView) {
            guard scrollView.bounds.width > 0, !parent.assets.isEmpty else { return }
            let page = min(parent.assets.count - 1, max(0, Int((scrollView.contentOffset.x / scrollView.bounds.width).rounded())))
            scrollView.setContentOffset(CGPoint(x: CGFloat(page) * scrollView.bounds.width, y: 0), animated: false)
            displayedSelection = parent.assets[page].localIdentifier
            parent.selection = parent.assets[page].localIdentifier
        }
    }
}
