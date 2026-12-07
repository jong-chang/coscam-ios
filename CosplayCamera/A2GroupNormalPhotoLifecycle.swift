import Foundation
import CryptoKit

// N-owned evidence is separate from legacy one/two-peer JSON. No tuple or
// secondary role is reused to encode a third device.
final class A2GroupNormalPhotoState: @unchecked Sendable {
    struct PreservationObservation:Encodable,Sendable {
        let availability:String
        let enqueueHost:A2GroupAdmissionNumber?,startHost:A2GroupAdmissionNumber?,endHost:A2GroupAdmissionNumber?
        let meaning="first canonical-N preservation job enqueue/start/end; diagnostic only, never save/owner authority"
        var object:[String:Any] {
            do {
                let data=try JSONEncoder().encode(self)
                return try JSONSerialization.jsonObject(with:data) as? [String:Any] ?? ["encoding":"unverified"]
            }catch {return ["encoding":"unverified"]}
        }
    }
    struct Snapshot:Sendable {
        let originalSHA256:String?,originalBytes:Int,assetID:String?,photosSaved:Bool
        let captureFinished:Bool,captureSuccess:Bool,pipelineFinished:Bool,pipelineSuccess:Bool
        let apiEntered:Bool,apiReturned:Bool,saveClaimed:Bool,error:String?
        let preservation:PreservationObservation
        var originalVerified:Bool {originalSHA256?.count==64 && originalBytes>0}
    }
    let context:A2GroupCaptureContext,folder:URL,captureGeneration:UUID
    private let lock=NSLock()
    private var originalSHA:String?,originalBytes=0,assetID:String?
    private var photosSaved=false,captureFinished=false,captureSuccess=false,pipelineFinished=false,pipelineSuccess=false
    private var apiEntered=false,apiReturned=false,saveClaimed=false,saveClaimUsed=false,processingObserved=false
    private var error:String?
    private var preservationEnqueueHost:Double?,preservationStartHost:Double?,preservationEndHost:Double?
    private var saveClaim:(@MainActor @Sendable ()->Bool)?
    private var terminalCallback:(@MainActor @Sendable ()->Void)?
    private var terminalCallbackDelivered=false
    // Readiness is not inferred from a timer. Exactly one actual capture AND
    // pipeline terminal schedules the captured callback on a later Main turn.
    @MainActor func bindTerminal(_ callback:@escaping @MainActor @Sendable ()->Void) {
        lock.lock()
        guard terminalCallback==nil,!terminalCallbackDelivered else{lock.unlock();return}
        terminalCallback=callback
        let action=takeTerminalCallbackLocked();lock.unlock()
        publishTerminal(action)
    }
    private func takeTerminalCallbackLocked()->(@MainActor @Sendable ()->Void)? {
        guard captureFinished,pipelineFinished,!terminalCallbackDelivered,let action=terminalCallback else{return nil}
        terminalCallbackDelivered=true;terminalCallback=nil;return action
    }
    private func publishTerminal(_ action:(@MainActor @Sendable ()->Void)?) {
        guard let action else{return}
        Task { @MainActor in action() }
    }
    init(context:A2GroupCaptureContext,folder:URL,captureGeneration:UUID) {self.context=context;self.folder=folder;self.captureGeneration=captureGeneration}
    @MainActor func bindSaveClaim(_ claim:@escaping @MainActor @Sendable ()->Bool) {
        lock.lock();defer{lock.unlock()};guard saveClaim==nil else{return};saveClaim=claim
    }
    func claimSaveRequest() async->Bool {
        let callback: (@MainActor @Sendable ()->Bool)? = claimCallback()
        guard let callback else{return false}
        let allowed=await callback()
        recordSaveClaim(allowed);return allowed
    }
    private func recordSaveClaim(_ allowed:Bool) {lock.lock();saveClaimed=allowed;lock.unlock()}
    private func claimCallback()->(@MainActor @Sendable ()->Bool)? {
        lock.lock();defer{lock.unlock()}
        guard !saveClaimUsed,let callback=saveClaim else{return nil}
        saveClaimUsed=true;return callback
    }
    func APIEntered() {lock.lock();apiEntered=true;lock.unlock()}
    func APIReturned() {lock.lock();apiReturned=true;lock.unlock()}
    func processingCallbackObserved(raw:Bool) {if raw {lock.lock();processingObserved=true;lock.unlock()}}
    // First-attempt diagnostic slots. No policy reads them and no IO occurs here.
    func recordPreservationEnqueued(at host:Double) {lock.lock();defer{lock.unlock()};if preservationEnqueueHost==nil {preservationEnqueueHost=host}}
    func recordPreservationStarted(at host:Double) {lock.lock();defer{lock.unlock()};if preservationStartHost==nil {preservationStartHost=host}}
    func recordPreservationEnded(at host:Double) {lock.lock();defer{lock.unlock()};if preservationEndHost==nil {preservationEndHost=host}}
    func preserveOriginal(_ data:Data,raw:Bool)->Bool {
        guard !data.isEmpty else {failed("N empty original resource");return false}
        guard raw else {
            // A format mismatch must not discard an acquired resource, and
            // must not masquerade as the required Bayer original/save proof.
            let unexpected=folder.appendingPathComponent("unexpected-processed-original.bin")
            do {
                if !FileManager.default.fileExists(atPath:unexpected.path) {try data.write(to:unexpected,options:.withoutOverwriting)}
                guard try Data(contentsOf:unexpected)==data else {throw CocoaError(.fileWriteUnknown)}
                failed("N expected Bayer RAW; unexpected processed resource retained locally")
            }catch {failed("N unexpected processed resource could not be preserved")}
            return false
        }
        let digest=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
        lock.lock()
        if let originalSHA {let same=originalSHA==digest && originalBytes==data.count;lock.unlock();return same}
        lock.unlock()
        do {
            let url=folder.appendingPathComponent("original-raw.dng")
            try data.write(to:url,options:.withoutOverwriting)
            let returned=try Data(contentsOf:url)
            guard returned==data else {failed("N original readback mismatch");return false}
            lock.lock();originalSHA=digest;originalBytes=data.count;lock.unlock();return true
        }catch {failed("N original preservation failed");return false}
    }
    func saved(assetID:String) {
        lock.lock();defer{lock.unlock()}
        if assetID.isEmpty {error=error ?? "N empty Photos asset ID";return}
        self.assetID=assetID;photosSaved=true
    }
    func captureCompleted(error:Error?) {
        lock.lock();captureFinished=true;captureSuccess=error==nil
        if error != nil {
            self.error=self.error ?? "N capture callback failed"
            if !processingObserved {pipelineFinished=true;pipelineSuccess=false}
        }
        let action=takeTerminalCallbackLocked();lock.unlock();publishTerminal(action)
    }
    func pipelineCompleted(success:Bool,message:String) {
        lock.lock();pipelineFinished=true;pipelineSuccess=success
        if !success {error=error ?? String(message.prefix(512))}
        let action=takeTerminalCallbackLocked();lock.unlock();publishTerminal(action)
    }
    func failed(_ message:String) {lock.lock();error=error ?? message;lock.unlock()}
    func snapshot()->Snapshot {
        lock.lock();defer{lock.unlock()}
        return .init(originalSHA256:originalSHA,originalBytes:originalBytes,assetID:assetID,photosSaved:photosSaved,
            captureFinished:captureFinished,captureSuccess:captureSuccess,pipelineFinished:pipelineFinished,pipelineSuccess:pipelineSuccess,
            apiEntered:apiEntered,apiReturned:apiReturned,saveClaimed:saveClaimed,error:error,
            preservation:.init(availability:preservationEnqueueHost==nil ? "notObserved":"scheduled",enqueueHost:preservationEnqueueHost.map(A2GroupAdmissionNumber.init),
                startHost:preservationStartHost.map(A2GroupAdmissionNumber.init),endHost:preservationEndHost.map(A2GroupAdmissionNumber.init)))
    }
}
final class A2GroupNormalPhotoRegistry: @unchecked Sendable {
    private let lock=NSLock()
    private var active:[Int64:A2GroupNormalPhotoState]=[:]
    var occupied:Bool {lock.lock();defer{lock.unlock()};return !active.isEmpty}
    func bind(_ photo:A2GroupNormalPhotoState)->Bool {
        lock.lock();defer{lock.unlock()};guard active.isEmpty,active[photo.context.photoID]==nil else{return false}
        active[photo.context.photoID]=photo;return true
    }
    func state(_ photoID:Int64)->A2GroupNormalPhotoState? {lock.lock();defer{lock.unlock()};return active[photoID]}
    func state(generation:UUID)->A2GroupNormalPhotoState? {lock.lock();defer{lock.unlock()};return active.values.first{$0.captureGeneration==generation}}
    func retire(_ photo:A2GroupNormalPhotoState,neverInvoked:Bool=false)->Bool {
        lock.lock();defer{lock.unlock()}
        guard active[photo.context.photoID] === photo else{return false}
        let s=photo.snapshot()
        guard neverInvoked ? !s.apiEntered: s.captureFinished && s.pipelineFinished else{return false}
        active.removeValue(forKey:photo.context.photoID);return true
    }
}
