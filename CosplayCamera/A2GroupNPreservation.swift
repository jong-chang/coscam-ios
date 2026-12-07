import Foundation
import AVFoundation
import UIKit

// Captured immutable photo/record input only. No model dictionaries, authority,
// generation mutation, Photos call or terminal publication belongs on this queue.
enum A2GroupNPreservation {
    struct Materialized:Sendable {
        let data:Data?
        let recordedFlash:Bool
    }
    enum Result:@unchecked Sendable {
        case noData
        case notPreserved
        case ready(data:Data,recordedFlash:Bool,image:UIImage?)
    }
    static func materialize(photo:AVCapturePhoto,record:FlashPhotoMetadata?)->Materialized {
        var photoData:Data?
        var recordedFlash=false
        if let record,let customizer=try? FlashPhotoCustomizer(photo:photo,record:record) {
            photoData=photo.fileDataRepresentation(with:customizer)
            if let photoData {recordedFlash=FlashPhotoMetadata.read(from:photoData)==record}
        }
        // A metadata failure must never discard the captured photo.
        if photoData==nil {photoData=photo.fileDataRepresentation()}
        return .init(data:photoData,recordedFlash:recordedFlash)
    }
    static func run(materialize:()->Materialized,group:A2GroupNormalPhotoState,raw:Bool)->Result {
        let value=materialize()
        guard let data=value.data else{return .noData}
        guard group.preserveOriginal(data,raw:raw) else{return .notPreserved}
        return .ready(data:data,recordedFlash:value.recordedFlash,image:UIImage(data:data))
    }
    static func schedule(cameraQueue:DispatchQueue,preservationQueue:DispatchQueue,
        group:A2GroupNormalPhotoState,raw:Bool,materialize:@escaping ()->Materialized,
        continuation:@escaping (Result)->Void) {
        dispatchPrecondition(condition:.onQueue(cameraQueue))
        group.recordPreservationEnqueued(at:CaptureTiming.now)
        // One model-owned SERIAL queue preserves the existing single sequential
        // AVCapturePhoto access. AVFoundation does not expressly guarantee this
        // off-delegate queue boundary; it is inherited, not a new API guarantee.
        // Strong captures retain the acquired resource through stop/root loss.
        preservationQueue.async {
            group.recordPreservationStarted(at:CaptureTiming.now)
            let result=run(materialize:materialize,group:group,raw:raw)
            group.recordPreservationEnded(at:CaptureTiming.now)
            cameraQueue.async {
                dispatchPrecondition(condition:.onQueue(cameraQueue))
                continuation(result)
            }
        }
    }
}

