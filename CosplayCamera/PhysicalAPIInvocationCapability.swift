#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
import Foundation

// One delegated API authority, NOT a second cumulative counter ledger.
// Main issues it once; the existing camera executor consumes it synchronously.
// Lock order for product adapter: capability -> existing context -> observer.
// Cancellation must release context/observer locks before owner.revoke, never
// nest the reverse order. No closure may call MainActor or await while invoked.
final class PhysicalAPIInvocationCapability: @unchecked Sendable {
    struct Binding: Equatable, Sendable {
        let shot:PhysicalOwner.Shot, plan:PhysicalOwner.Plan, candidate:String
        let photoID:Int64, captureGeneration:UUID, physicalDeadline:Double
    }
    enum Outcome:String,Sendable {case returned,unknown}
    struct Fact:Sendable {
        let id:UUID, capabilityID:UUID, binding:Binding
        let authorizationCheckedHost:Double, requestHost:Double, returnedHost:Double?
        let outcome:Outcome
        // Unforgeable outside this file; the owner also checks the exact retained
        // result of its own capability, rather than trusting a caller's booleans.
        fileprivate init(id:UUID,capabilityID:UUID,binding:Binding,authorizationCheckedHost:Double,
                         requestHost:Double,returnedHost:Double?,outcome:Outcome) {
            self.id=id;self.capabilityID=capabilityID;self.binding=binding
            self.authorizationCheckedHost=authorizationCheckedHost;self.requestHost=requestHost
            self.returnedHost=returnedHost;self.outcome=outcome
        }
        func sameObservation(as other:Fact)->Bool {
            id==other.id && capabilityID==other.capabilityID && binding==other.binding &&
                authorizationCheckedHost.bitPattern==other.authorizationCheckedHost.bitPattern &&
                requestHost.bitPattern==other.requestHost.bitPattern &&
                returnedHost.map(\.bitPattern)==other.returnedHost.map(\.bitPattern) && outcome==other.outcome
        }
    }
    enum State:String,Sendable {case issued,revoked,refused,claimed,returned,unknown}
    struct Summary:Sendable {
        let id:UUID, state:State, ownerRevoked:Bool, claimObserved:Bool, factID:UUID?
    }
    let id=UUID(),binding:Binding
    private let issuer:PhysicalAPIIssuerKey
    private let lock=NSLock()
    private var state:State = .issued
    private var ownerRevoked=false
    private var fact:Fact?
    // Product registry owns construction via the MainActor owner only. Internal
    // initializer here is deliberately not an alternate public launch route.
    init(binding:Binding,issuer:PhysicalAPIIssuerKey) {self.binding=binding;self.issuer=issuer}
    var recordedFact:Fact? {lock.lock();defer {lock.unlock()};return fact}
    var claimObserved:Bool {lock.lock();defer {lock.unlock()};return state == .claimed || fact != nil}
    var summary:Summary {
        lock.lock();defer {lock.unlock()}
        return .init(id:id,state:state,ownerRevoked:ownerRevoked,claimObserved:state == .claimed || fact != nil,factID:fact?.id)
    }
    // If already claimed, cancellation cannot undo the irreversible admission.
    // It may invalidate future reuse, but the one API still runs and keeps data.
    func revoke() {
        lock.lock();defer {lock.unlock()};ownerRevoked=true
        if state == .issued {state = .revoked}
    }
    // `commitFinal` is the ACTUAL existing camera-queue context/fence/observer
    // admission, including fresh real readback and resampled clock. A true value
    // means acquisition pending is already marked. It is an adapter obligation,
    // not an optical assertion made by this pure reference.
    // No await/MainActor hop/main.sync is present between admission and sink.
    // After true there is deliberately no new cancelling/time guard before sink.
    func invoke(clock:()->Double,commitFinal:(Binding,Double)->Bool,sink:() throws -> Void) -> Fact? {
        lock.lock()
        guard state == .issued,!ownerRevoked else {lock.unlock();return nil}
        let checked=clock(),p=binding.plan
        guard checked.isFinite,checked>=p.boundary,checked-p.boundary<p.apiWindow,
              checked<binding.shot.intent.deadline-1,checked<binding.physicalDeadline,
              commitFinal(binding,checked) else {
            state = .refused;lock.unlock();return nil
        }
        state = .claimed
        let factID=UUID()
        lock.unlock()
        // This is the known synchronous API pre-call marker. A framework return
        // is not a proof of frame acquisition, save or physical illumination.
        let requested=clock()
        let result:Fact
        do {
            try sink()
            result = .init(id:factID,capabilityID:id,binding:binding,authorizationCheckedHost:checked,
                           requestHost:requested,returnedHost:clock(),outcome:.returned)
        } catch {
            result = .init(id:factID,capabilityID:id,binding:binding,authorizationCheckedHost:checked,
                           requestHost:requested,returnedHost:nil,outcome:.unknown)
        }
        lock.lock();fact=result;state = result.outcome == .returned ? .returned:.unknown;lock.unlock()
        return result
    }
}

#endif
