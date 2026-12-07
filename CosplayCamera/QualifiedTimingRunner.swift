import Foundation
import Dispatch

// The CameraModel adapter supplies concrete settings captured by these closures.
// No capture is allowed to rebuild settings or choose a different photo ID.
struct QualifiedTimingPorts: Sendable {
    let readCurrent: @Sendable () -> QualifiedReadback?
    let reference: @Sendable () -> QualifiedPreviewReference?
    let clock: @Sendable () -> Double
    let hostClockID: String
    let prepareCapture: @Sendable () -> Void
    let rawCapture: @Sendable () -> Void
    let sendCommand: @MainActor @Sendable (QualifiedCommandPermit) -> QualifiedActionResult
    let armed: @MainActor @Sendable (QualifiedShotPlan, QualifiedShotOwner) -> Void
    let terminated: @MainActor @Sendable (QualifiedTermination?, String) -> Void
    let existingPath: @MainActor @Sendable () -> Void
}

// Scheduling is one-way after arm(). Declined/expired/stale actions terminate
// this attempt, and NEVER call existingPath or silently acquire another photo.
final class QualifiedTimingRunner: @unchecked Sendable {
    private let queue: DispatchQueue
    private let fence: QualifiedTimingFence
    private let registry: QualifiedTimingRegistry
    private let ports: QualifiedTimingPorts
    private var timers: [DispatchSourceTimer] = [] // camera queue only
    private var owner: QualifiedShotOwner? // camera queue only
    private var started = false // camera queue only

    init(queue: DispatchQueue, fence: QualifiedTimingFence,
         registry: QualifiedTimingRegistry, ports: QualifiedTimingPorts) {
        precondition(!registry.isEmpty, "Branch to the exact fallback before constructing the runner")
        self.queue = queue; self.fence = fence; self.registry = registry; self.ports = ports
    }

    // Caller retains the runner until both capture lifecycle and saving finish.
    // entryEpoch was captured at the shutter/preparation entry before any await.
    @MainActor func start(entryEpoch: QualifiedEpoch, photoID: Int64, generation: UUID,
                          flash: QualifiedFlashState, manualDeltaMS: Double) {
        queue.async { [self] in
            guard !started else { return }; started = true
            guard fence.currentEpoch == entryEpoch else { decline("stale entry epoch"); return }
            guard !fence.wasCommitted(photoID: photoID, session: entryEpoch.session) else {
                decline("attempt already committed; retry/fallback prohibited"); return
            }
            guard fence.canReadConfiguration(expectedEpoch: entryEpoch),
                  let read = ports.readCurrent(), read.epoch == entryEpoch else {
                decline("actual configuration unavailable or unstable"); return
            }
            guard let profile = registry.matching(read.key) else {
                // This lookup did not arm anything. The exact legacy closure is
                // still eligible, provided the original entry remains current.
                DispatchQueue.main.async { [self] in
                    guard fence.currentEpoch == entryEpoch,
                          !fence.wasCommitted(photoID: photoID, session: entryEpoch.session) else {
                        ports.terminated(nil, "lookup became stale before fallback"); return
                    }
                    ports.existingPath()
                }
                return
            }
            guard let ref = ports.reference(),
                  let plan = QualifiedShotPlan.make(profile: profile, readback: read, reference: ref,
                    expectedEpoch: entryEpoch, photoID: photoID, generation: generation,
                    manualDeltaMS: manualDeltaMS, now: ports.clock(), hostClockID: ports.hostClockID),
                  let admitted = fence.arm(plan, flash: flash) else {
                decline("matched profile could not arm; no implicit retry"); return
            }
            owner = admitted
            // Arm metadata on main before installing timers. The bounded final
            // action checks reject delay here; no deadline is recomputed.
            DispatchQueue.main.async { [self] in
                guard fence.currentEpoch == entryEpoch else {
                    cancel(admitted, reason: "invalidated before timer installation"); return
                }
                ports.armed(plan, admitted)
                queue.async { [self] in install(plan, owner: admitted) }
            }
        }
    }

    private func decline(_ reason: String) {
        dispatchPrecondition(condition: .onQueue(queue))
        DispatchQueue.main.async { [ports] in ports.terminated(nil, reason) }
    }

    private func install(_ plan: QualifiedShotPlan, owner expected: QualifiedShotOwner) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard owner == expected, fence.currentEpoch == expected.epoch else {
            cancel(expected, reason: "stale installation"); return
        }
        schedule(at: plan.commandHost) { [self] in
            guard let permit = fence.commandPermit(owner: expected, readCurrent: ports.readCurrent, clock: ports.clock) else {
                cancel(expected, reason: "command readback, lease, or deadline rejected"); return
            }
            DispatchQueue.main.async { [self] in
                // ExternalFlash reads its actual current state and calls the
                // fence around radio.writeValue in this same MainActor turn.
                let result = ports.sendCommand(permit)
                guard result == .performed else {
                    cancel(expected, reason: "BLE action declined: \(result)"); return
                }
            }
        }
        schedule(at: plan.captureHost) { [self] in
            ports.prepareCapture()
            let result = fence.consumeCapture(owner: expected, readCurrent: ports.readCurrent,
                clock: ports.clock, rawCapture: ports.rawCapture)
            guard result == .performed else {
                cancel(expected, reason: "capture action declined: \(result)"); return
            }
            // Keep the lease through callbacks. Acquired data must survive a
            // subsequent interruption/cancel and still reach original saving.
        }
    }

    private func schedule(at deadline: Double, action: @escaping @Sendable () -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timers.append(timer)
        timer.setEventHandler { [ports] in
            let remaining = deadline-ports.clock()
            if remaining > 0 {
                timer.schedule(deadline: .now()+remaining, leeway: .nanoseconds(0)); return
            }
            timer.cancel(); timer.setEventHandler {}
            action()
        }
        timer.schedule(deadline: .now()+max(0,deadline-ports.clock()), leeway: .nanoseconds(0))
        timer.resume()
    }

    // Safe from either executor. The fence invalidates future raw calls
    // synchronously; queue cleanup is identity checked and cannot clear B.
    func cancel(_ expected: QualifiedShotOwner, reason: String) {
        let receipt = fence.terminate(expected) ?? fence.termination(of: expected)
        queue.async { [self] in
            guard owner == expected else { return }
            timers.forEach { $0.cancel(); $0.setEventHandler {} }; timers.removeAll()
            owner = nil
            DispatchQueue.main.async { [ports] in ports.terminated(receipt, reason) }
        }
    }
}
