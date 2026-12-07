import Foundation
import Dispatch

// One main-queue deadline delivers the final check and synchronous operation.
// The awaiting task receives the result afterwards; it must not send again.
// This helper owns no camera, peer, permit, phase-band or write authority.
enum A2PhaseDeadlineExecutor {
    enum Delivery: String, Codable, Sendable { case mainTimer, inlineDue }
    enum Disposition: String, Codable, Sendable {
        case executed, cancelledPending, rejectedInvalidClock
    }

    struct FireEvidence: Codable, Equatable, Sendable {
        let delivery: Delivery
        let requestedDeadlineHost: Double
        let scheduledHost: Double
        let relativeDelayNanoseconds: Int
        let fireHost: Double
        let operationStartHost: Double
        var firedBeforeDeadline: Bool { fireHost < requestedDeadlineHost }
        var operationStartedBeforeDeadline: Bool { operationStartHost < requestedDeadlineHost }
    }

    struct Evidence: Codable, Sendable {
        let disposition: Disposition
        let delivery: Delivery?
        let requestedDeadlineHost: Double?
        let scheduledHost: Double?
        let relativeDelayNanoseconds: Int?
        let requestedLeewayNanoseconds: Int
        let requestedStrictTimer: Bool
        let timerActivated: Bool
        let fireHost: Double?
        let operationStartHost: Double?
        let operationEndHost: Double?
        let completedHost: Double?
        let originCancellationRequestedAtCompletion: Bool
        let operationInvoked: Bool
        let invalidClockReason: String?
    }

    struct Execution<Value: Sendable>: Sendable {
        let value: Value
        let evidence: Evidence
    }

    // A cancellation-only flag may be shared across sequential phase waits and
    // their caller's surrounding guards. It never resets or grants authority.
    final class Token: @unchecked Sendable {
        private let lock = NSLock()
        private var cancellationRequested = false

        var isCancelled: Bool {
            lock.lock(); defer { lock.unlock() }
            return cancellationRequested
        }
        func cancel() {
            lock.lock(); defer { lock.unlock() }
            cancellationRequested = true
        }
    }

    // Each run has its own once-latch; reusing an uncancelled origin token for
    // epoch2 does not reuse epoch1's completed latch.
    private final class Latch: @unchecked Sendable {
        private enum Phase { case pending, executing, completed }
        enum Begin { case execute, cancel, ignore }
        private let lock = NSLock()
        private let token: Token
        private var phase: Phase = .pending
        init(token: Token) { self.token = token }
        var isPending: Bool {
            lock.lock(); defer { lock.unlock() }
            return phase == .pending
        }
        // true means cancellation owns the one pending completion. Once an
        // operation is executing, cancellation only sets the flag it can read.
        func cancelPending() -> Bool {
            lock.lock(); defer { lock.unlock() }
            token.cancel()
            guard phase == .pending else { return false }
            phase = .completed
            return true
        }
        func beginExecution() -> Begin {
            lock.lock(); defer { lock.unlock() }
            guard phase == .pending else { return .ignore }
            if token.isCancelled { phase = .completed; return .cancel }
            phase = .executing
            return .execute
        }
        func completeExecution() -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard phase == .executing else { return false }
            phase = .completed
            return true
        }
        func rejectPending() -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard phase == .pending else { return false }
            phase = .completed
            return true
        }
    }

    @MainActor private final class RunBox<Value: Sendable> {
        let token: Token
        let latch: Latch
        let deadlineHost: Double
        let now: @Sendable () -> Double
        let operation: @MainActor (Token, FireEvidence) -> Value
        let cancelled: @MainActor () -> Value
        private var continuation: CheckedContinuation<Execution<Value>, Never>?
        private var terminal: Execution<Value>?
        private var timer: (any DispatchSourceTimer)?
        private var scheduledHost: Double?
        private var relativeDelayNanoseconds: Int?
        private var delivery: Delivery?
        private var timerActivated = false
        private var fireHost: Double?
        private var operationStartHost: Double?
        private var operationEndHost: Double?
        private var operationInvoked = false
        private var invalidClockReason: String?

        init(token: Token, latch: Latch, deadlineHost: Double, now: @escaping @Sendable () -> Double,
             operation: @escaping @MainActor (Token, FireEvidence) -> Value,
             cancelled: @escaping @MainActor () -> Value) {
            self.token = token; self.latch = latch; self.deadlineHost = deadlineHost; self.now = now
            self.operation = operation; self.cancelled = cancelled
        }

        func install(_ continuation: CheckedContinuation<Execution<Value>, Never>) {
            // A cancellation completion queued before installation remains
            // recoverable here, without ever installing a second continuation.
            if let terminal { continuation.resume(returning: terminal) }
            else { self.continuation = continuation }
        }

        func arm() {
            dispatchPrecondition(condition: .onQueue(.main))
            guard latch.isPending else { return }
            if token.isCancelled {
                if latch.cancelPending() { completeClaimedCancellation() }
                return
            }
            let scheduled = now()
            scheduledHost = finite(scheduled)
            guard deadlineHost.isFinite, scheduled.isFinite else {
                rejectInvalidClock("nonfinite_deadline_or_schedule_clock"); return
            }
            let remaining = deadlineHost - scheduled
            guard remaining.isFinite else {
                rejectInvalidClock("nonfinite_relative_delay"); return
            }
            if remaining <= 0 {
                relativeDelayNanoseconds = 0
                fire(delivery: .inlineDue)
                return
            }
            // Round nanoseconds upward, not whole seconds. Guard the technical
            // Int conversion rather than silently wrapping a remote deadline.
            let nanoseconds = (remaining * 1_000_000_000).rounded(.up)
            guard nanoseconds.isFinite, nanoseconds >= 1, nanoseconds < Double(Int.max) else {
                rejectInvalidClock("unrepresentable_relative_nanoseconds"); return
            }
            let delay = Int(nanoseconds)
            relativeDelayNanoseconds = delay
            let source = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
            timer = source
            source.setEventHandler { [self] in
                dispatchPrecondition(condition: .onQueue(.main))
                MainActor.assumeIsolated { fire(delivery: .mainTimer) }
            }
            source.schedule(deadline: .now() + .nanoseconds(delay), repeating: .never,
                            leeway: .nanoseconds(0))
            // Every created source is activated synchronously before a main-
            // queue cancellation can release it. No suspend/resume balancing.
            source.activate()
            timerActivated = true
        }

        func fire(delivery: Delivery) {
            dispatchPrecondition(condition: .onQueue(.main))
            let fired = now()
            switch latch.beginExecution() {
            case .ignore: return
            case .cancel: completeClaimedCancellation(); return
            case .execute: break
            }
            self.delivery = delivery
            fireHost = finite(fired)
            clearTimer()
            let started = now()
            operationStartHost = finite(started)
            guard let scheduledHost, let relativeDelayNanoseconds,
                  fired.isFinite, started.isFinite else {
                invalidClockReason = "nonfinite_delivery_or_operation_clock"
                guard latch.completeExecution() else { return }
                publish(cancelled(), disposition: .rejectedInvalidClock)
                return
            }
            let evidence = FireEvidence(delivery: delivery, requestedDeadlineHost: deadlineHost,
                scheduledHost: scheduledHost, relativeDelayNanoseconds: relativeDelayNanoseconds,
                fireHost: fired, operationStartHost: started)
            operationInvoked = true
            // No Task hop or await is permitted between this entry and the
            // caller's final/per-role guards and synchronous write attempts.
            // GCD has no origin task: callers must read token.isCancelled.
            let value = operation(token, evidence)
            operationEndHost = finite(now())
            if operationEndHost == nil { invalidClockReason = "nonfinite_operation_end_clock" }
            guard latch.completeExecution() else { return }
            // Cancellation during execution cannot erase its actual result.
            publish(value, disposition: .executed)
        }

        func completeClaimedCancellation() {
            dispatchPrecondition(condition: .onQueue(.main))
            guard terminal == nil else { return }
            clearTimer()
            publish(cancelled(), disposition: .cancelledPending)
        }

        private func rejectInvalidClock(_ reason: String) {
            guard latch.rejectPending() else { return }
            invalidClockReason = reason
            clearTimer()
            publish(cancelled(), disposition: .rejectedInvalidClock)
        }

        private func clearTimer() {
            guard let source = timer else { return }
            timer = nil
            source.setEventHandler(handler: nil)
            source.cancel()
        }

        private func publish(_ value: Value, disposition: Disposition) {
            guard terminal == nil else { return }
            let completedHost = finite(now())
            if completedHost == nil && invalidClockReason == nil {
                invalidClockReason = "nonfinite_completion_clock"
            }
            let evidence = Evidence(disposition: disposition, delivery: delivery,
                requestedDeadlineHost: finite(deadlineHost), scheduledHost: scheduledHost,
                relativeDelayNanoseconds: relativeDelayNanoseconds,
                requestedLeewayNanoseconds: 0, requestedStrictTimer: timerActivated,
                timerActivated: timerActivated, fireHost: fireHost,
                operationStartHost: operationStartHost, operationEndHost: operationEndHost,
                completedHost: completedHost,
                originCancellationRequestedAtCompletion: token.isCancelled,
                operationInvoked: operationInvoked, invalidClockReason: invalidClockReason)
            let execution = Execution(value: value, evidence: evidence)
            terminal = execution
            let waiting = continuation
            continuation = nil
            waiting?.resume(returning: execution)
        }

        private func finite(_ host: Double) -> Double? { host.isFinite ? host : nil }
    }

    private static func enqueueCancellation<Value: Sendable>(_ box: RunBox<Value>) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { box.completeClaimedCancellation() }
        }
    }

    @MainActor static func run<Value: Sendable>(deadlineHost: Double, token: Token = Token(),
        now: @escaping @Sendable () -> Double,
        operation: @escaping @MainActor (Token, FireEvidence) -> Value,
        cancelled: @escaping @MainActor () -> Value) async -> Execution<Value> {
        let latch = Latch(token: token)
        let box = RunBox(token: token, latch: latch, deadlineHost: deadlineHost, now: now,
                         operation: operation, cancelled: cancelled)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.install(continuation)
                // This is still the origin task, unlike the GCD callback.
                if Task.isCancelled, latch.cancelPending() { enqueueCancellation(box) }
                box.arm()
            }
        } onCancel: {
            if latch.cancelPending() { enqueueCancellation(box) }
        }
    }
}
