import AVFoundation

// Let AVFoundation package the original RAW/processed image, thumbnail and
// auxiliary data. Only merge our comment into the existing metadata dictionary.
final class FlashPhotoCustomizer: NSObject, AVCapturePhotoFileDataRepresentationCustomizer {
    private let metadata: [String: Any]
    init(photo: AVCapturePhoto, record: FlashPhotoMetadata) throws {
        metadata = try record.adding(to: photo.metadata)
    }
    func replacementMetadata(for photo: AVCapturePhoto) -> [String: Any]? { metadata }
}
