import SwiftUI
import AVFoundation
import Photos
import ImageIO
import CoreMotion
import Vision
import GoogleSignIn
import UniformTypeIdentifiers

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    var onFocus: (CGPoint) -> Void
    var onTrack: (CGRect) -> Void
    var objectBounds: CGRect?
    var faces: [AVMetadataFaceObject]
    var trackedID: Int?
    final class View: UIView {
        var onFocus: ((CGPoint) -> Void)?
        var onTrack: ((CGRect) -> Void)?
        var objectBounds: CGRect?
        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) {
            focusBox?.removeFromSuperview()
            let point = gesture.location(in: self)
            let size = max(50, min(bounds.width, bounds.height) * 0.2)
            let box = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
            onTrack?(preview.metadataOutputRectConverted(fromLayerRect: box))
        }
        private var focusBox: UIView?
        var faces: [AVMetadataFaceObject] = []
        var trackedID: Int?
        private var faceLayers: [CAShapeLayer] = []
        private let objectOutline = CAShapeLayer()
        private var lastObjectRect: CGRect?
        func renderFaces() {
            faceLayers.forEach { $0.removeFromSuperlayer() }
            faceLayers = []
            if let objectBounds {
                if objectOutline.superlayer == nil {
                    objectOutline.fillColor = UIColor.clear.cgColor
                    objectOutline.strokeColor = UIColor.systemYellow.cgColor
                    objectOutline.lineWidth = 0.75
                    layer.addSublayer(objectOutline)
                }
                let rect = preview.layerRectConverted(fromMetadataOutputRect: objectBounds)
                if rect != lastObjectRect {
                    let path = UIBezierPath(roundedRect: rect, cornerRadius: 3).cgPath
                    let previous = objectOutline.presentation()?.path ?? objectOutline.path
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    objectOutline.path = path
                    CATransaction.commit()
                    if let previous {
                        let animation = CABasicAnimation(keyPath: "path")
                        animation.fromValue = previous
                        animation.toValue = path
                        animation.duration = 0.07
                        animation.timingFunction = CAMediaTimingFunction(name: .linear)
                        objectOutline.add(animation, forKey: "trackingPosition")
                    }
                    lastObjectRect = rect
                }
            } else {
                objectOutline.removeAllAnimations()
                objectOutline.removeFromSuperlayer()
                objectOutline.path = nil
                lastObjectRect = nil
            }
            for face in faces {
                guard let transformed = preview.transformedMetadataObject(for: face) else { continue }
                let outline = CAShapeLayer()
                outline.path = UIBezierPath(roundedRect: transformed.bounds, cornerRadius: 6).cgPath
                outline.fillColor = UIColor.clear.cgColor
                outline.strokeColor = (face.faceID == trackedID ? UIColor.systemYellow : UIColor.white.withAlphaComponent(0.7)).cgColor
                outline.lineWidth = face.faceID == trackedID ? 1 : 0.6
                layer.addSublayer(outline)
                faceLayers.append(outline)
            }
        }
        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            let location = gesture.location(in: self)
            let devicePoint = preview.captureDevicePointConverted(fromLayerPoint: location)
            guard (0...1).contains(devicePoint.x), (0...1).contains(devicePoint.y) else { return }
            onFocus?(devicePoint)
            focusBox?.removeFromSuperview()
            let box = UIView(frame: CGRect(x: location.x - 32, y: location.y - 32, width: 64, height: 64))
            box.isUserInteractionEnabled = false
            box.layer.borderColor = UIColor.systemYellow.cgColor
            box.layer.borderWidth = 0.75
            box.layer.cornerRadius = 4
            addSubview(box)
            focusBox = box
            UIView.animate(withDuration: 0.3, delay: 1.2, options: []) {
                box.alpha = 0
            } completion: { _ in box.removeFromSuperview() }
        }
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        override func layoutSubviews() {
            super.layoutSubviews()
            if let connection = preview.connection, connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            renderFaces()
        }
    }
    func makeUIView(context: Context) -> View {
        let view = View()
        view.preview.session = session
        view.preview.videoGravity = .resizeAspect
        view.onFocus = onFocus
        view.onTrack = onTrack
        let single = UITapGestureRecognizer(target: view, action: #selector(View.tapped(_:)))
        let double = UITapGestureRecognizer(target: view, action: #selector(View.doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)
        view.addGestureRecognizer(single)
        view.addGestureRecognizer(double)
        return view
    }
    func updateUIView(_ uiView: View, context: Context) {
        uiView.onFocus = onFocus
        uiView.onTrack = onTrack
        uiView.objectBounds = objectBounds
        uiView.faces = faces
        uiView.trackedID = trackedID
        uiView.renderFaces()
    }
}

