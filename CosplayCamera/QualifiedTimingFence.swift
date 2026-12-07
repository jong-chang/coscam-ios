import Foundation
import Dispatch

struct QualifiedShotOwner: Equatable, Sendable {
    let id: UUID
    let epoch: QualifiedEpoch
    let photoID: Int64
    let generation: UUID
}

struct QualifiedFlashState: Equatable, Sendable {
    let connection: UUID
    let peripheralID: UUID
    // Missing firmware remains nil and an explicit evidence limitation. It must
    // never be assigned a plausible version string or treated as a wildcard.
    let firmwareRevision: String?
    let timingRevision: UUID
    let requestedPower: Int
    let appliedPower: Int
    let enabled: Bool
    let foreground: Bool
    let ready: Bool
}

struct QualifiedCommandPermit: Sendable {
    fileprivate let id: UUID
    let owner: QualifiedShotOwner
    let key: QualifiedCameraKey
    let cameraReadbackHost: Double
}

struct QualifiedTermination: Sendable {
    let owner: QualifiedShotOwner
    let commandConsumed: Bool
    let captureConsumed: Bool
    // Cancellation retires only future work. Caller must retain delegates,
    // original saving, and this photo's records after captureConsumed is true.
    var mustKeepAcquiredOriginal: Bool { captureConsumed }
}

struct QualifiedConfigurationLease: Equatable, Sendable {
    fileprivate let id: UUID
    let owner: QualifiedWorkOwner
}

enum QualifiedActionResult: Equatable, Sendable {
    case performed, early, duplicate, staleOwner, invalidated, expired
}

// Valid only during the synchronous performWork body on its camera queue.
// This is an already-checked ownership receipt, never a reusable authorization.
// Matching reads no fence state and cannot recursively acquire the fence lock.
final class QualifiedWorkAdmission {
    private let cameraQueue: DispatchQueue
    private let owner: QualifiedWorkOwner
    private let ancestor: QualifiedWorkOwner
    private let resource: AnyObject
    private var active = true
    fileprivate init(cameraQueue: DispatchQueue, owner: QualifiedWorkOwner,
                     ancestor: QualifiedWorkOwner, resource: AnyObject) {
        self.cameraQueue = cameraQueue; self.owner = owner
        self.ancestor = ancestor; self.resource = resource
    }
    fileprivate func invalidate() {
        dispatchPrecondition(condition: .onQueue(cameraQueue)); active = false
    }
    func matches(owner: QualifiedWorkOwner) -> Bool {
        dispatchPrecondition(condition: .onQueue(cameraQueue))
        return active && self.owner == owner
    }
    func matches(ancestor: QualifiedWorkOwner, resource: AnyObject) -> Bool {
        dispatchPrecondition(condition: .onQueue(cameraQueue))
        return active && self.ancestor == ancestor && self.resource === resource
    }
}

// Provides linearization for APP-OWNED invalidation and the final raw API calls.
// Does NOT make autonomous AVFoundation changes atomic with Bluetooth writes.
// App-owned configuration entries invalidate before their queued mutation.
// The empty registry does not authorize a qualified capture or command.
final class QualifiedTimingFence: @unchecked Sendable {
    private let cameraQueue: DispatchQueue
    private let lock = NSLock()
    private var epoch: QualifiedEpoch
    private struct Attempt: Hashable { let session: UUID; let photoID: Int64 }
    private struct Active {
        let owner: QualifiedShotOwner
        let plan: QualifiedShotPlan
        let flash: QualifiedFlashState
        var commandPermit: UUID?
        var commandConsumed = false
        var captureConsumed = false
    }
    private var active: Active?
    // Camera queue owns the hardware sequence. This lease remains present even
    // after its owner is invalidated, until that exact admitted operation exits.
    private var configuration: QualifiedConfigurationLease?
    // Keep across cancellation/completion. Never retry a committed photo ID.
    private var committed: Set<Attempt> = []
    private var workOwners: [QualifiedWorkKind: QualifiedWorkOwner] = [:]
    private var completedWork: Set<UUID> = []
    private var retired: [UUID: QualifiedTermination] = [:]

    init(cameraQueue: DispatchQueue, epoch: QualifiedEpoch) {
        self.cameraQueue = cameraQueue; self.epoch = epoch
    }
    var currentEpoch: QualifiedEpoch { lock.lock(); defer { lock.unlock() }; return epoch }

    private func receipt(_ a: Active) -> QualifiedTermination {
        .init(owner: a.owner, commandConsumed: a.commandConsumed, captureConsumed: a.captureConsumed)
    }
    // Event-entry call: BEFORE scheduling a task, delay, queue hop, or await.
    // Reflect its receipt only with matching UI ownership; never generic finish().
    @discardableResult func invalidate(to next: QualifiedEpoch) -> QualifiedTermination? {
        lock.lock(); defer { lock.unlock() }
        precondition(next != epoch, "An external change, including ABA, needs a new epoch")
        let prior = active.map(receipt)
        if let prior { retired[prior.owner.id] = prior }
        active = nil; epoch = next; workOwners.removeAll(); completedWork.removeAll()
        // Do not release an in-flight configuration owned by the old epoch.
        // Its exact queue turn must retire the lease, even after invalidation.
        return prior
    }
    func registerWork(_ owner: QualifiedWorkOwner) {
        lock.lock(); defer { lock.unlock() }
        guard owner.epoch == epoch else { return }
        workOwners[owner.kind] = owner
    }
    private func currentWork(_ owner: QualifiedWorkOwner) -> Bool {
        owner.epoch == epoch && workOwners[owner.kind] == owner && !completedWork.contains(owner.id) &&
        owner.ancestorIDs.allSatisfy { id in workOwners.values.contains { $0.id == id } }
    }
    func isCurrentWork(_ owner: QualifiedWorkOwner) -> Bool {
        lock.lock(); defer { lock.unlock() }; return currentWork(owner)
    }
    func completeWork(_ owner: QualifiedWorkOwner) {
        lock.lock(); defer { lock.unlock() }
        if currentWork(owner) { completedWork.insert(owner.id) }
    }
    // Read-only acknowledgement of this exact completion, not a new work
    // admission. Epoch/replacement invalidation cannot look like completion.
    func workCompletionRecorded(_ owner:QualifiedWorkOwner)->Bool {
        lock.lock();defer{lock.unlock()}
        return owner.epoch==epoch && workOwners[owner.kind]==owner && completedWork.contains(owner.id)
    }
    var configurationInFlight: Bool {
        lock.lock(); defer { lock.unlock() }; return configuration != nil
    }
    // Check immediately before qualified readback on the camera queue. Every
    // app-owned configuration mutation is serialized on this same queue.
    func canReadConfiguration(expectedEpoch: QualifiedEpoch) -> Bool {
        dispatchPrecondition(condition: .onQueue(cameraQueue))
        lock.lock(); defer { lock.unlock() }
        return epoch == expectedEpoch && configuration == nil
    }
    func beginConfiguration(_ owner: QualifiedWorkOwner) -> QualifiedConfigurationLease? {
        dispatchPrecondition(condition: .onQueue(cameraQueue))
        lock.lock(); defer { lock.unlock() }
        guard currentWork(owner), active == nil, configuration == nil else { return nil }
        let lease = QualifiedConfigurationLease(id: UUID(), owner: owner)
        configuration = lease
        return lease
    }
    @discardableResult func finishConfiguration(_ lease: QualifiedConfigurationLease) -> Bool {
        dispatchPrecondition(condition: .onQueue(cameraQueue))
        lock.lock(); defer { lock.unlock() }
        guard configuration == lease else { return false }
        configuration = nil
        return true
    }
    // start/stopRunning, device setters and completion registration can block.
    // They must never hold the cross-executor fence lock. Invalidation remains
    // responsive; an already admitted A can finish, then FIFO admits current B.
    // A's callbacks still need their original owner and cannot publish over B.
    @discardableResult func performConfiguration(_ owner: QualifiedWorkOwner, body: () -> Void) -> Bool {
        guard let lease = beginConfiguration(owner) else { return false }
        defer { _ = finishConfiguration(lease) }
        body()
        return true
    }

    // No app-owned camera mutation can interleave a raw action held by this fence.
    // Never call another fence method from body. Asynchronous device completion
    // callbacks must enqueue a fresh performWork turn with the original owner.
    @discardableResult func performWork(_ owner: QualifiedWorkOwner, body: () -> Void) -> Bool {
        dispatchPrecondition(condition: .onQueue(cameraQueue))
        lock.lock(); defer { lock.unlock() }
        guard currentWork(owner), active == nil, configuration == nil else { return false }
        body(); return true
    }

    // The photo child and its focus workflow must BOTH still be current. A
    // registered-but-completed ancestor remains an ancestry anchor elsewhere,
    // but cannot authorize this ordinary capture. No nested fence call in body.
    @discardableResult func performWork(_ owner: QualifiedWorkOwner,
        requiringAncestor ancestor: QualifiedWorkOwner, resource: AnyObject,
        body: (QualifiedWorkAdmission) -> Void) -> Bool {
        dispatchPrecondition(condition: .onQueue(cameraQueue))
        lock.lock(); defer { lock.unlock() }
        guard currentWork(owner), currentWork(ancestor), owner.ancestorIDs.contains(ancestor.id),
              active == nil, configuration == nil else { return false }
        let admission = QualifiedWorkAdmission(cameraQueue: cameraQueue, owner: owner,
            ancestor: ancestor, resource: resource)
        defer { admission.invalidate() }
        body(admission); return true
    }

    func arm(_ plan: QualifiedShotPlan, flash: QualifiedFlashState) -> QualifiedShotOwner? {
        dispatchPrecondition(condition: .onQueue(cameraQueue))
        lock.lock(); defer { lock.unlock() }
        let attempt = Attempt(session: plan.readback.epoch.session, photoID: plan.photoID)
        guard active == nil, configuration == nil, epoch == plan.readback.epoch, !committed.contains(attempt),
              plan.readback.admitted, flash.enabled, flash.foreground, flash.ready,
              flash.requestedPower == plan.readback.key.exact.requestedFlashPower,
              flash.appliedPower == plan.readback.key.exact.appliedFlashPower,
              flash.peripheralID == plan.readback.key.exact.flashPeripheralID,
              flash.firmwareRevision == plan.readback.key.exact.flashFirmwareRevision else { return nil }
        let owner = QualifiedShotOwner(id: plan.id, epoch: epoch, photoID: plan.photoID, generation: plan.generation)
        committed.insert(attempt)
        active = .init(owner: owner, plan: plan, flash: flash)
        return owner
    }

    func wasCommitted(photoID: Int64, session: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return committed.contains(.init(session: session, photoID: photoID))
    }
    func termination(of owner: QualifiedShotOwner) -> QualifiedTermination? {
        lock.lock(); defer { lock.unlock() }
        guard let receipt = retired[owner.id], receipt.owner == owner else { return nil }
        return receipt
    }

    private func matches(_ read: QualifiedReadback, _ a: Active, now: Double) -> Bool {
        read.admitted && read.key == a.plan.readback.key && read.epoch == a.owner.epoch &&
        read.preparationID == a.plan.readback.preparationID &&
        read.configurationBoundaryHost == a.plan.readback.configurationBoundaryHost &&
        read.preparationCompletedHost == a.plan.readback.preparationCompletedHost &&
        now.isFinite && read.host >= a.plan.readback.host && read.host <= now
    }

    // This is permission to ATTEMPT a main-actor send, not command consumption.
    // A queue check followed by main.async { emit() } without consumeCommand is unsafe.
    func commandPermit(owner: QualifiedShotOwner, readCurrent: () -> QualifiedReadback?,
                       clock: () -> Double) -> QualifiedCommandPermit? {
        dispatchPrecondition(condition: .onQueue(cameraQueue))
        lock.lock(); defer { lock.unlock() }
        guard configuration == nil, var a = active, a.owner == owner, epoch == owner.epoch,
              !a.commandConsumed else { return nil }
        let sampled = readCurrent(), now = clock()
        guard let read = sampled, matches(read, a, now: now), now >= a.plan.commandHost,
              now <= a.plan.commandHost+a.plan.profile.policy.maximumActionLateness else { return nil }
        let permit = QualifiedCommandPermit(id: UUID(), owner: owner, key: read.key, cameraReadbackHost: read.host)
        a.commandPermit = permit.id; active = a
        return permit
    }

    // Called INSIDE ExternalFlash immediately around radio.writeValue, with the
    // connection/revision/power/application read from that actor in this turn.
    // rawWrite must be synchronous, non-reentrant, and perform only the BLE API
    // write plus non-publishing timing marks. No @Published setter, await,
    // dispatch, logging callback, or fence call may occur inside it.
    @MainActor func consumeCommand(_ permit: QualifiedCommandPermit,
                                  actualFlash: QualifiedFlashState, clock: () -> Double,
                                  rawWrite: () -> Void) -> QualifiedActionResult {
        lock.lock(); defer { lock.unlock() }
        guard var a = active, a.owner == permit.owner, epoch == permit.owner.epoch else { return .staleOwner }
        guard configuration == nil else { return .invalidated }
        guard !a.commandConsumed else { return .duplicate }
        guard a.commandPermit == permit.id, permit.key == a.plan.readback.key,
              a.flash == actualFlash else { return .invalidated }
        let now = clock(), due = a.plan.commandHost
        guard now.isFinite else { return .expired }
        guard now >= due else { return .early }
        guard now <= due+a.plan.profile.policy.maximumActionLateness,
              now >= permit.cameraReadbackHost else { return .expired }
        a.commandConsumed = true; active = a
        rawWrite()
        return .performed
    }

    // Direct readback, key check, consumption, capturePhoto: the same queue turn.
    // The body must call output.capturePhoto directly, not enqueue a wrapper.
    func consumeCapture(owner: QualifiedShotOwner, readCurrent: () -> QualifiedReadback?,
                        clock: () -> Double, rawCapture: () -> Void) -> QualifiedActionResult {
        dispatchPrecondition(condition: .onQueue(cameraQueue))
        lock.lock(); defer { lock.unlock() }
        guard var a = active, a.owner == owner, epoch == owner.epoch else { return .staleOwner }
        guard configuration == nil else { return .invalidated }
        guard !a.captureConsumed else { return .duplicate }
        let sampled = readCurrent(), now = clock(), due = a.plan.captureHost
        guard let read = sampled, matches(read, a, now: now) else { return .invalidated }
        guard now >= due else { return .early }
        guard now <= due+a.plan.profile.policy.maximumActionLateness else { return .expired }
        a.captureConsumed = true; active = a
        rawCapture()
        return .performed
    }

    // No callback can retire B when it belongs to A. State retires before any
    // caller reflection, so synchronous @Published subscribers cannot lose B.
    func terminate(_ owner: QualifiedShotOwner) -> QualifiedTermination? {
        lock.lock(); defer { lock.unlock() }
        guard let a = active, a.owner == owner, epoch == owner.epoch else { return nil }
        let result = receipt(a)
        retired[owner.id] = result
        active = nil
        return result
    }
}

enum QualifiedWorkKind: Hashable, Sendable { case configuration, continuous, whiteBalanceSelection, shutter, flash, session, lens, framing, baseline, preset, controls, whiteBalance, preparation, manualExposure, capture }
struct QualifiedWorkOwner: Equatable, Sendable {
    let id: UUID
    let epoch: QualifiedEpoch
    let kind: QualifiedWorkKind
    let ancestorIDs: [UUID]
}

@MainActor final class QualifiedWorkOwnership {
    private var epoch: QualifiedEpoch
    private var owners: [QualifiedWorkKind: QualifiedWorkOwner] = [:]
    private var completed: Set<UUID> = []
    private var pending: [() -> Void] = []
    private var reflecting = false
    private var draining = false
    private var entering = false
    init(epoch: QualifiedEpoch) { self.epoch = epoch }
    var currentEpoch: QualifiedEpoch { epoch }
    var isReflecting: Bool { reflecting }
    private func serially(_ body: @escaping () -> Void) {
        if reflecting { pending.append { self.serially(body) }; return }
        reflecting = true
        body()
        reflecting = false
        drainPending()
    }
    private func drainPending() {
        guard !draining, !entering, !reflecting else { return }
        draining = true
        defer { draining = false }
        while !pending.isEmpty { pending.removeFirst()() }
    }
    // A synchronous CameraModel entry must defer its ENTIRE body, before any
    // guards or published writes. The replay runs outside the old reflection.
    // During replay, nested invalidate/begin remain synchronous; queued entries
    // drain afterwards, so old cleanup cannot overwrite the new operation.
    func deferEntryIfReflecting(_ entry: @escaping () -> Void) -> Bool {
        guard reflecting || entering else { return false }
        pending.append(entry)
        return true
    }
    // One synchronous CameraModel entry is a transaction. begin/invalidate
    // still return synchronously inside it; subscriber-originated entries wait
    // until its last publication. No actor suspension is allowed in this scope.
    func beginEntry() {
        precondition(!reflecting && !entering)
        entering = true
    }
    func endEntry() {
        precondition(entering && !reflecting)
        entering = false
        drainPending()
    }
    func afterEntry(_ body: @escaping () -> Void) {
        pending.append(body)
        drainPending()
    }
    private func current(_ owner: QualifiedWorkOwner) -> Bool {
        epoch == owner.epoch && owners[owner.kind] == owner && !completed.contains(owner.id) &&
        owner.ancestorIDs.allSatisfy { id in owners.values.contains { $0.id == id } }
    }
    func isCurrent(_ owner: QualifiedWorkOwner) -> Bool { current(owner) }
    func beginNow(_ kind: QualifiedWorkKind, expectedEpoch: QualifiedEpoch,
                  parent: QualifiedWorkOwner? = nil) -> QualifiedWorkOwner? {
        guard !reflecting, expectedEpoch == epoch else { return nil }
        if let parent, !current(parent) || parent.kind == kind { return nil }
        if let parent, let existing = owners[kind], parent.ancestorIDs.contains(existing.id) { return nil }
        let owner = QualifiedWorkOwner(id: UUID(), epoch: epoch, kind: kind,
            ancestorIDs: parent.map { $0.ancestorIDs + [$0.id] } ?? [])
        owners[kind] = owner
        return owner
    }
    // Capture expectedEpoch in the parent entry BEFORE every asynchronous step.
    // Children inherit it; they must never acquire a new epoch after resuming.
    func begin(_ kind: QualifiedWorkKind, expectedEpoch: QualifiedEpoch,
               parent: QualifiedWorkOwner? = nil, body: @escaping (QualifiedWorkOwner) -> Void) {
        serially {
            guard expectedEpoch == self.epoch else { return }
            if let parent, !self.current(parent) || parent.kind == kind { return }
            if let parent, let existing = self.owners[kind], parent.ancestorIDs.contains(existing.id) { return }
            let owner = QualifiedWorkOwner(id: UUID(), epoch: self.epoch, kind: kind,
                ancestorIDs: parent.map { $0.ancestorIDs + [$0.id] } ?? [])
            self.owners[kind] = owner; body(owner)
        }
    }
    func apply(_ owner: QualifiedWorkOwner, body: @escaping () -> Void) {
        serially { if self.current(owner) { body() } }
    }
    func reflect(body: @escaping () -> Void) { serially(body) }
    func complete(_ owner: QualifiedWorkOwner, body: @escaping () -> Void) {
        serially {
            guard self.current(owner) else { return }
            // Keep identity as an ancestry anchor for already-started children.
            // The completed parent itself can no longer apply/complete/start work.
            self.completed.insert(owner.id); body()
        }
    }
    func invalidate(to next: QualifiedEpoch, body: @escaping () -> Void) {
        serially {
            precondition(next != self.epoch)
            self.epoch = next; self.owners.removeAll(); self.completed.removeAll(); body()
        }
    }
}
