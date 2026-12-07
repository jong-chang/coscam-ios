import Foundation
import Dispatch

// Diagnostic only: never owns a capture, peer, tag, or write capability.
// A strict non-main timer helps distinguish timer firing from MainActor delay.
final class A2PhaseWakeProbe: @unchecked Sendable {
    struct Snapshot: Sendable {
        let deadlineHost: Double
        let scheduledHost: Double
        let firedHost: Double?
        let cancelled: Bool
    }
    private let lock=NSLock()
    private let deadlineHost:Double
    private let scheduledHost:Double
    private let now:@Sendable () -> Double
    private var firedHost:Double?
    private var cancelled=false
    private var timer:(any DispatchSourceTimer)?
    init?(deadlineHost:Double,now:@escaping @Sendable () -> Double) {
        let scheduled=now(),remaining=deadlineHost-scheduled
        guard deadlineHost.isFinite,scheduled.isFinite,remaining.isFinite,
              remaining>=0,remaining<=0.040 else {return nil}
        self.deadlineHost=deadlineHost;self.scheduledHost=scheduled;self.now=now
        let timer=DispatchSource.makeTimerSource(flags:.strict,queue:.global(qos:.userInteractive))
        self.timer=timer
        timer.setEventHandler { [weak self] in self?.fire() }
        let nanoseconds=Int(ceil(remaining*1_000_000_000))
        timer.schedule(deadline: .now() + .nanoseconds(nanoseconds), leeway: .nanoseconds(0))
        timer.activate()
    }
    private func fire() {
        let host=now()
        lock.lock()
        guard !cancelled,firedHost==nil else {lock.unlock();return}
        if host.isFinite {firedHost=host}
        let source=timer;timer=nil
        lock.unlock()
        source?.cancel()
    }
    func snapshot()->Snapshot {
        lock.lock();defer{lock.unlock()}
        return .init(deadlineHost:deadlineHost,scheduledHost:scheduledHost,firedHost:firedHost,cancelled:cancelled)
    }
    func cancel() {
        lock.lock();cancelled=true;let source=timer;timer=nil;lock.unlock()
        source?.cancel()
    }
    deinit {cancel()}
}
