import Foundation
import Dispatch

// Common operation ownership is created at the first CameraModel entry even
// with an empty timing registry. Qualified runners remain separately gated.
final class QualifiedCameraRuntime: @unchecked Sendable {
    let fence: QualifiedTimingFence
    @MainActor let ownership: QualifiedWorkOwnership
    @MainActor var runners: [UUID: QualifiedTimingRunner] = [:]
    @MainActor var shotOwners: [UUID: QualifiedShotOwner] = [:]
    @MainActor var cancelRecords: [UUID: @MainActor () -> Void] = [:]
    // Small identity tombstones reject late duplicate UI callbacks after the
    // runner/delegate closures are released. They contain no photo or closure.
    @MainActor var retiredPhotoEpochs: [UUID: QualifiedEpoch] = [:]
    @MainActor var commonPhotoEpochs: [UUID: QualifiedEpoch] = [:]
    @MainActor private(set) var intentRoot: QualifiedWorkOwner?
    @MainActor var invalidated: ((QualifiedTermination?) -> Void)?
    private let timingDiagnostics: TimingTrustDiagnostics?
    @MainActor init(queue: DispatchQueue, timingDiagnostics: TimingTrustDiagnostics? = nil) {
        let initial = QualifiedEpoch()
        self.timingDiagnostics = timingDiagnostics
        fence = .init(cameraQueue: queue, epoch: initial)
        ownership = .init(epoch: initial)
    }
    @MainActor @discardableResult func invalidate(session: Bool = false, device: Bool = false,
                                                 diagnosticReason: String? = "runtimeInvalidation") -> QualifiedEpoch {
        let next = fence.currentEpoch.next(sessionChanged: session, deviceChanged: device)
        let receipt = fence.invalidate(to: next)
        ownership.invalidate(to: next) { self.invalidated?(receipt) }
        if let receipt {
            cancelRecords[receipt.owner.generation]?()
            // Cancel only timers and this exact runner. Acquired photo maps are
            // owned by CameraModel's callbacks and are deliberately retained.
            runners[receipt.owner.generation]?.cancel(receipt.owner, reason: "configuration invalidated")
        }
        if let diagnosticReason { timingDiagnostics?.invalidate(reason: diagnosticReason) }
        return next
    }
    @MainActor func begin(_ kind: QualifiedWorkKind, parent: QualifiedWorkOwner?,
                          external: Bool) -> QualifiedWorkOwner? {
        // Synchronous result contract. Hook callers defer the whole entry while
        // reflecting. A missed gate returns nil WITHOUT invalidating or queuing
        // a later ghost owner; async callers enter on a fresh MainActor turn.
        guard !ownership.isReflecting else { return nil }
        if let parent, !ownership.isCurrent(parent) { return nil }
        let diagnosticReason: String? = [.capture, .shutter].contains(kind) ? nil : String(describing: kind)
        let epoch = external ? invalidate(device: kind == .framing || kind == .lens, diagnosticReason: diagnosticReason) : (parent?.epoch ?? fence.currentEpoch)
        var actualParent = parent
        if external {
            guard let root = ownership.beginNow(.configuration, expectedEpoch: epoch) else { return nil }
            fence.registerWork(root); intentRoot = root; actualParent = root
            // A configuration entry IS the root. A same-kind child would be
            // rejected by ownership.beginNow and strand its pending settings.
            if kind == .configuration { return root }
        }
        guard let result = ownership.beginNow(kind, expectedEpoch: epoch, parent: actualParent) else { return nil }
        fence.registerWork(result)
        if actualParent == nil { intentRoot = result }
        return result
    }
    // Notifications need a new root without inventing another external change.
    // Never enqueue a ghost owner or weaken the existing synchronous contract.
    @MainActor func recoveryRoot(expectedEpoch: QualifiedEpoch) -> QualifiedWorkOwner? {
        guard !ownership.isReflecting, fence.currentEpoch == expectedEpoch else { return nil }
        if let root=intentRoot,root.kind == .configuration,ownership.isCurrent(root) {return root}
        guard let root=ownership.beginNow(.configuration,expectedEpoch:expectedEpoch) else {return nil}
        fence.registerWork(root);intentRoot=root;return root
    }
    @MainActor func beginEntry() { ownership.beginEntry() }
    @MainActor func endEntry() { ownership.endEntry() }
    @MainActor func afterEntry(_ body: @escaping () -> Void) { ownership.afterEntry(body) }
    @MainActor func deferEntryIfReflecting(_ entry: @escaping () -> Void) -> Bool {
        ownership.deferEntryIfReflecting(entry)
    }
    @MainActor func apply(_ owner: QualifiedWorkOwner, complete: Bool, body: @escaping () -> Void) {
        if complete {
            ownership.complete(owner) { self.fence.completeWork(owner); body() }
        } else { ownership.apply(owner, body: body) }
    }
    // For terminal capture UI whose identity is checked by generation inside
    // body. Resource retirement is separate and precedes this reflection.
    @MainActor func reflect(body: @escaping () -> Void) { ownership.reflect(body: body) }
}

// Camera-queue-confined identity ledger. Small identity/duplicate tombstones
// survive delegate completion so a late callback cannot borrow another set/UI.
final class QualifiedPhotoIdentityLedger {
    enum CaptureKind:Equatable,Sendable { case ordinary,nGroup }
    struct Identity {
        let generation:UUID,setID:String,work:QualifiedWorkOwner?,captureKind:CaptureKind
        // At most the existing raw/processed resource pair for this registered
        // identity. No new identity, retry, Photos or camera authority is made.
        fileprivate var unresolvedOriginals:[Bool:Data]=[:]
    }
    enum UnresolvedOriginalRetention:String {case retained,alreadyRetained,missingIdentity,foreignIdentity,conflictingResource,emptyResource}

    private var identities: [Int64: Identity] = [:]
    private var invoked: Set<Int64> = []
    private var processed: Set<String> = []
    func register(_ photoID: Int64, generation: UUID, setID: String, work: QualifiedWorkOwner?,captureKind:CaptureKind = .ordinary) {
        precondition(identities[photoID] == nil)
        identities[photoID] = .init(generation:generation,setID:setID,work:work,captureKind:captureKind)
    }
    // Camera-queue-only strong retention, independent of current UI generation
    // or root lifetime. Existing nGroup tombstones are never reset or removed.
    func retainUnresolvedNGroupOriginal(_ data:Data,photoID:Int64,generation:UUID,raw:Bool)->UnresolvedOriginalRetention {
        guard !data.isEmpty else{return .emptyResource}
        guard var value=identities[photoID] else{return .missingIdentity}
        guard value.captureKind == .nGroup,value.generation==generation else{return .foreignIdentity}
        if let prior=value.unresolvedOriginals[raw] {return prior==data ? .alreadyRetained:.conflictingResource}
        value.unresolvedOriginals[raw]=data;identities[photoID]=value;return .retained
    }
    func identity(_ photoID: Int64) -> Identity? { identities[photoID] }
    func beginInvocation(_ photoID: Int64) -> Bool { invoked.insert(photoID).inserted }
    func beginProcessing(_ photoID: Int64, raw: Bool) -> Bool {
        processed.insert(String(photoID) + (raw ? ":raw" : ":processed")).inserted
    }
}
