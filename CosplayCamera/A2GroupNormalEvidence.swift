import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import CryptoKit
import UIKit

final class A2GroupNormalPreviewSlot:@unchecked Sendable {
    private let lock=NSLock();private var value:A2GroupNormalPreviewClock?
    func install(_ value:A2GroupNormalPreviewClock) {lock.lock();self.value=value;lock.unlock()}
    func close() {lock.lock();value=nil;lock.unlock()}
    private func current()->A2GroupNormalPreviewClock? {lock.lock();defer{lock.unlock()};return value}
    func offer(_ sample:CMSampleBuffer,clock:CMClock?,callbackHost:Double) {current()?.offer(sample,clock:clock,callbackHost:callbackHost)}
    func dropped() {current()?.dropped()}
}

enum A2GroupPreviewStage:String,Sendable {
    case boundaryInstallation,finalObservationBegin,finalObservationInstall,planning
    case admission,generation,claim,postcommit,apiEligibility,apiClaim
}
struct A2GroupPreviewBinding:Equatable,Sendable {
    let issuerPortID:UUID
    let context:A2GroupCaptureContext
    let ownerID:UUID
    let r0SnapshotID:UUID
    let attemptID:UUID?
    let stage:A2GroupPreviewStage
}
struct A2GroupPreviewDiagnostic:Sendable {
    let requestedHost:Double,sampledHost:Double
    let frameCount:Int
    let latestPTS:Double?,latestCallbackHost:Double?,latestCompletedHost:Double?
    let failureLatch:String?,cadencePeriod:Double?
    let observerID:UUID,clockIdentity:String?
}
struct A2GroupPreviewRejection:Error,Sendable {
    enum GuardID:String,Sendable {
        case invalidRequestedHost,invalidSampledHost,sampledBeforeRequested,invalidBinding
        case failureLatched,clockUnavailable,cadenceUnavailable,snapshotInvalid,frozenInvalid
        case observerMismatch,clockMismatch,referenceRegression,periodMismatch,offGridFrame
        case invalidDecisionHost,decisionBeforeSample,decisionSnapshotInvalid,decisionCadenceExpired
        case bindingMismatch,alreadyConsumed
    }
    let guardID:GuardID
    let observation:A2GroupPreviewDiagnostic
    let decisionHost:Double?
    var requestedHost:Double {observation.requestedHost}
    var sampledHost:Double {observation.sampledHost}
}
// Immutable observation evidence. Only this preview file issues it, there is
// no decoding initializer, and the requesting stage consumes its claim once.
// This lock protects only the claim, never camera or preview state.
final class A2GroupLivePreviewObservation:@unchecked Sendable {
    let observationID:UUID,binding:A2GroupPreviewBinding
    let requestedHost:Double,sampledHost:Double
    let frozenObserverID:UUID,frozenClockIdentity:String,frozenReferencePTS:Double,frozenPeriod:Double
    let snapshot:A2FrameBoundarySnapshot,sampledPeriod:Double
    let diagnostic:A2GroupPreviewDiagnostic
    private let frozen:A2FrameBoundarySnapshot
    private let claimLock=NSLock()
    private var consumed=false
    fileprivate init(binding:A2GroupPreviewBinding,frozen:A2FrameBoundarySnapshot,
                     snapshot:A2FrameBoundarySnapshot,diagnostic:A2GroupPreviewDiagnostic) {
        observationID=UUID();self.binding=binding;self.frozen=frozen;self.snapshot=snapshot
        self.diagnostic=diagnostic;requestedHost=diagnostic.requestedHost;sampledHost=diagnostic.sampledHost
        frozenObserverID=frozen.observerID;frozenClockIdentity=frozen.clockIdentity
        frozenReferencePTS=frozen.referencePTS;frozenPeriod=frozen.period;sampledPeriod=snapshot.period
    }
    func decisionRejection(at host:Double,frozen expected:A2FrameBoundarySnapshot)->A2GroupPreviewRejection? {
        func reject(_ id:A2GroupPreviewRejection.GuardID)->A2GroupPreviewRejection {
            .init(guardID:id,observation:diagnostic,decisionHost:host)
        }
        guard host.isFinite else{return reject(.invalidDecisionHost)}
        guard host>=sampledHost else{return reject(.decisionBeforeSample)}
        guard expected==frozen else{return reject(.bindingMismatch)}
        guard snapshot.validForFreeze(at:host) else{return reject(.decisionSnapshotInvalid)}
        guard let last=snapshot.frames.last,host>=last.sourceCallbackHost,
              host-last.sourceCallbackHost<0.500 else{return reject(.decisionCadenceExpired)}
        guard snapshot.observerID==expected.observerID else{return reject(.observerMismatch)}
        guard snapshot.clockIdentity==expected.clockIdentity else{return reject(.clockMismatch)}
        guard snapshot.referencePTS>=expected.referencePTS else{return reject(.referenceRegression)}
        guard abs(snapshot.period-expected.period)<=max(0.001,expected.period*0.05) else{return reject(.periodMismatch)}
        guard snapshot.frames.allSatisfy({let cycles=($0.pts-expected.referencePTS)/expected.period
            return abs(cycles-cycles.rounded())*expected.period<=max(0.001,expected.period*0.05)
        }) else{return reject(.offGridFrame)}
        return nil
    }
    func validForDecision(at host:Double,frozen:A2FrameBoundarySnapshot)->Bool {
        decisionRejection(at:host,frozen:frozen)==nil
    }
    func consume(expected:A2GroupPreviewBinding,at host:Double,
                 frozen:A2FrameBoundarySnapshot)->Result<Void,A2GroupPreviewRejection> {
        guard expected==binding else{return .failure(.init(guardID:.bindingMismatch,observation:diagnostic,decisionHost:host))}
        if let rejection=decisionRejection(at:host,frozen:frozen) {return .failure(rejection)}
        claimLock.lock();defer{claimLock.unlock()}
        guard !consumed else{return .failure(.init(guardID:.alreadyConsumed,observation:diagnostic,decisionHost:host))}
        consumed=true;return .success(())
    }
}

// Actual preview timing/geometry completion only. Uses the existing six-frame
// cadence/snapshot arithmetic; it does not inspect brightness or claim a flash.
final class A2GroupNormalPreviewClock: @unchecked Sendable {
    private let lock=NSLock()
    private let id=UUID(),started:Double
    private var frames:[A2CompletedPreviewFrame]=[],cadence=FlashFrameCadence()
    private var clockIdentity:String?,failure:String?
    init(started:Double) {self.started=started}
    func dropped() {lock.lock();failure=failure ?? "previewDrop";lock.unlock()}
    func offer(_ sample:CMSampleBuffer,clock:CMClock?,callbackHost:Double) {
        guard let clock,let pts=CaptureTiming.photoTime(CMSampleBufferGetPresentationTimeStamp(sample),clock:clock),
              let pixel=CMSampleBufferGetImageBuffer(sample),CVPixelBufferGetPlaneCount(pixel)>0 else {
            lock.lock();if !frames.isEmpty {failure=failure ?? "previewNumericMetadataMissing"};lock.unlock();return
        }
        let width=CVPixelBufferGetWidthOfPlane(pixel,0),height=CVPixelBufferGetHeightOfPlane(pixel,0)
        let format=CVPixelBufferGetPixelFormatType(pixel),identity=String(describing:ObjectIdentifier(clock))
        let completed=CaptureTiming.now
        lock.lock();defer{lock.unlock()}
        guard failure==nil,pts>=started,callbackHost>=pts,completed>=callbackHost,width>=64,height>=64 else{return}
        if let old=clockIdentity,old != identity {failure="previewClockChanged";return}
        if let previous=frames.last {
            guard pts>previous.pts,callbackHost>previous.sourceCallbackHost,format==previous.pixelFormat,
                  width==previous.width,height==previous.height else {failure="previewIdentityOrOrder";return}
        }
        clockIdentity=identity
        frames.append(.init(pts:pts,sourceCallbackHost:callbackHost,completedHost:completed,pixelFormat:format,width:width,height:height))
        if frames.count>6 {frames.removeFirst()}
        cadence.add(pts:pts,arrival:callbackHost)
    }
    func snapshot(at host:Double)->A2FrameBoundarySnapshot? {
        lock.lock();defer{lock.unlock()};return snapshotLocked(at:host)
    }
    func snapshotObserved()->A2FrameBoundarySnapshot? {
        lock.lock();defer{lock.unlock()}
        let host=CaptureTiming.now
        return snapshotLocked(at:host)
    }
    func snapshotObservedResult()->Result<A2FrameBoundarySnapshot,A2GroupPreviewRejection> {
        lock.lock();defer{lock.unlock()}
        let host=CaptureTiming.now
        // A freeze/quality snapshot has no caller-sampled ordering bound.
        // Both host fields identify this single actual locked observation.
        let diagnostic=A2GroupPreviewDiagnostic(requestedHost:host,sampledHost:host,frameCount:frames.count,
            latestPTS:frames.last?.pts,latestCallbackHost:frames.last?.sourceCallbackHost,
            latestCompletedHost:frames.last?.completedHost,failureLatch:failure,
            cadencePeriod:cadence.stablePeriod(after:started,now:host),observerID:id,clockIdentity:clockIdentity)
        func reject(_ guardID:A2GroupPreviewRejection.GuardID)->Result<A2FrameBoundarySnapshot,A2GroupPreviewRejection> {
            .failure(.init(guardID:guardID,observation:diagnostic,decisionHost:nil))
        }
        guard host.isFinite else{return reject(.invalidSampledHost)}
        guard failure==nil else{return reject(.failureLatched)}
        guard clockIdentity != nil else{return reject(.clockUnavailable)}
        guard diagnostic.cadencePeriod != nil else{return reject(.cadenceUnavailable)}
        guard let snapshot=snapshotLocked(at:host) else{return reject(.snapshotInvalid)}
        return .success(snapshot)
    }
    func observeCurrent(_ frozen:A2FrameBoundarySnapshot,requestedHost:Double,
                        binding:A2GroupPreviewBinding)->Result<A2GroupLivePreviewObservation,A2GroupPreviewRejection> {
        lock.lock();defer{lock.unlock()}
        let host=CaptureTiming.now
        let diagnostic=A2GroupPreviewDiagnostic(requestedHost:requestedHost,sampledHost:host,frameCount:frames.count,
            latestPTS:frames.last?.pts,latestCallbackHost:frames.last?.sourceCallbackHost,
            latestCompletedHost:frames.last?.completedHost,failureLatch:failure,
            cadencePeriod:cadence.stablePeriod(after:started,now:host),observerID:id,clockIdentity:clockIdentity)
        func reject(_ guardID:A2GroupPreviewRejection.GuardID)->Result<A2GroupLivePreviewObservation,A2GroupPreviewRejection> {
            .failure(.init(guardID:guardID,observation:diagnostic,decisionHost:nil))
        }
        guard requestedHost.isFinite else{return reject(.invalidRequestedHost)}
        guard host.isFinite else{return reject(.invalidSampledHost)}
        guard host>=requestedHost else{return reject(.sampledBeforeRequested)}
        guard binding.context.valid else{return reject(.invalidBinding)}
        guard failure==nil else{return reject(.failureLatched)}
        guard clockIdentity != nil else{return reject(.clockUnavailable)}
        guard diagnostic.cadencePeriod != nil else{return reject(.cadenceUnavailable)}
        guard let fresh=snapshotLocked(at:host) else{return reject(.snapshotInvalid)}
        guard frozen.validForFreeze(at:frozen.sampledHost) else{return reject(.frozenInvalid)}
        guard fresh.observerID==frozen.observerID else{return reject(.observerMismatch)}
        guard fresh.clockIdentity==frozen.clockIdentity else{return reject(.clockMismatch)}
        guard fresh.referencePTS>=frozen.referencePTS else{return reject(.referenceRegression)}
        guard abs(fresh.period-frozen.period)<=max(0.001,frozen.period*0.05) else{return reject(.periodMismatch)}
        guard fresh.frames.allSatisfy({let cycles=($0.pts-frozen.referencePTS)/frozen.period
            return abs(cycles-cycles.rounded())*frozen.period<=max(0.001,frozen.period*0.05)
        }) else{return reject(.offGridFrame)}
        return .success(.init(binding:binding,frozen:frozen,snapshot:fresh,diagnostic:diagnostic))
    }
    private func snapshotLocked(at host:Double)->A2FrameBoundarySnapshot? {
        guard failure==nil,let identity=clockIdentity,let period=cadence.stablePeriod(after:started,now:host) else{return nil}
        let value=A2FrameBoundarySnapshot(observerID:id,sampledHost:host,startedHost:started,clockIdentity:identity,period:period,frames:frames)
        return value.validForFreeze(at:host) ? value:nil
    }
    func current(_ frozen:A2FrameBoundarySnapshot,at host:Double)->Bool {
        lock.lock();defer{lock.unlock()}
        guard let fresh=snapshotLocked(at:host),fresh.observerID==frozen.observerID,
              fresh.clockIdentity==frozen.clockIdentity,fresh.referencePTS>=frozen.referencePTS,
              abs(fresh.period-frozen.period)<=max(0.001,frozen.period*0.05) else{return false}
        return fresh.frames.allSatisfy{let cycles=($0.pts-frozen.referencePTS)/frozen.period;return abs(cycles-cycles.rounded())*frozen.period<=max(0.001,frozen.period*0.05)}
    }
}

struct A2GroupFreshRejection:Error,Codable,Sendable {
    let layer:String,guardID:String,outcome:String
    let numbers:[String:Double],flags:[String:Bool],labels:[String:String]
    init(layer:String,guardID:String,outcome:String="rejected",numbers:[String:Double]=[:],flags:[String:Bool]=[:],labels:[String:String]=[:]) {
        self.layer=String(layer.prefix(128));self.guardID=String(guardID.prefix(128));self.outcome=String(outcome.prefix(64))
        self.numbers=Dictionary(numbers.filter{$0.value.isFinite}.sorted{$0.key<$1.key}.prefix(32).map{(String($0.key.prefix(128)),$0.value)},uniquingKeysWith:{first,_ in first})
        self.flags=Dictionary(flags.sorted{$0.key<$1.key}.prefix(32).map{(String($0.key.prefix(128)),$0.value)},uniquingKeysWith:{first,_ in first})
        self.labels=Dictionary(labels.sorted{$0.key<$1.key}.prefix(32).map{(String($0.key.prefix(128)),String($0.value.prefix(256)))},uniquingKeysWith:{first,_ in first})
    }
    static func preview(_ value:A2GroupPreviewRejection,layer:String)->Self {
        let d=value.observation
        var numbers=["requestedHost":d.requestedHost,"sampledHost":d.sampledHost,"frameCount":Double(d.frameCount)]
        numbers["decisionHost"]=value.decisionHost;numbers["latestPTS"]=d.latestPTS
        numbers["latestCallbackHost"]=d.latestCallbackHost;numbers["latestCompletedHost"]=d.latestCompletedHost
        numbers["cadencePeriod"]=d.cadencePeriod
        var labels=["observerID":d.observerID.uuidString]
        labels["clockIdentity"]=d.clockIdentity;labels["failureLatch"]=d.failureLatch
        return .init(layer:layer,guardID:value.guardID.rawValue,numbers:numbers,labels:labels)
    }
    func reached(numbers:[String:Double],labels:[String:String]=[:])->Self {
        .init(layer:layer,guardID:guardID,outcome:outcome,numbers:self.numbers.merging(numbers,uniquingKeysWith:{_,new in new}),
            flags:flags,labels:self.labels.merging(labels,uniquingKeysWith:{_,new in new}))
    }
}
struct A2GroupFreshObservationV3:Sendable {
    let facts:A2GroupFreshFacts,preview:A2GroupLivePreviewObservation
    let cameraReturnedHost:Double,previewRequestedHost:Double
    let frozen:A2FrameBoundarySnapshot
    fileprivate init(facts:A2GroupFreshFacts,preview:A2GroupLivePreviewObservation,cameraReturnedHost:Double,previewRequestedHost:Double,frozen:A2FrameBoundarySnapshot) {
        self.facts=facts;self.preview=preview;self.cameraReturnedHost=cameraReturnedHost
        self.previewRequestedHost=previewRequestedHost;self.frozen=frozen
    }
}
struct A2GroupPreviewCheckpointDiagnostic:Codable,Sendable {
    let stage:String,requestedHost:Double,sampledHost:Double
    let decisionHost:Double?,observationID:UUID?
}
struct A2GroupFinalObservationSample:Sendable {
    let snapshotID:UUID,sampledHost:Double,state:A2BoundaryCameraState
}
// Runtime authority. A decoded proof cannot construct this object or install
// it in a port. Its only issuer is the once-only real camera observation below.
@MainActor final class A2GroupFinalObservation {
    let proof:A2GroupFinalObservationProof
    fileprivate let state:A2BoundaryCameraState
    private var boundPlanID:UUID?
    fileprivate init(proof:A2GroupFinalObservationProof,state:A2BoundaryCameraState) {self.proof=proof;self.state=state}
    func bindOnce(to plan:A2GroupExecutionPlan,ownerID:UUID)->Bool {
        guard boundPlanID==nil,proof.ownerID==ownerID,plan.geometryVersion == .boundaryAnchoredFreshReadbackV3,
              plan.finalObservationProof==proof,plan.finalReadbackSnapshotID==proof.snapshotID,
              plan.finalReadbackHost==proof.sampledHost else{return false}
        boundPlanID=plan.planID;return true
    }
    func isBound(to plan:A2GroupExecutionPlan,ownerID:UUID)->Bool {
        boundPlanID==plan.planID && proof.ownerID==ownerID && plan.finalObservationProof==proof &&
            plan.finalReadbackSnapshotID==proof.snapshotID && plan.finalReadbackHost==proof.sampledHost
    }
}

@MainActor final class A2GroupNormalCameraPort:A2GroupCaptureSafetyPort,A2GroupLegacyCameraPort {
    let context:A2GroupCaptureContext
    let evidenceReference:String
    weak var external:A2GroupExternalSession?
    private(set) var readback:A2GroupFinalCameraReadback?,cameraState:A2BoundaryCameraState?,cameraObservedHost:Double?
    private(set) var frozenPreview:A2FrameBoundarySnapshot?
    private(set) var boundBoundaryOpportunity:A2GroupBoundaryOpportunity?
    private(set) var preview:A2GroupNormalPreviewClock
    let requestCurrent:()->Bool,legacyClear:()->Bool,terminalClear:()->Bool,ownRegistryCurrent:()->Bool
    let retirementMutation:(()->Void)->Bool
    let actualCameraUnchanged:(A2BoundaryCameraState)->Bool
    private let actualCameraObservation:((A2BoundaryCameraState)->Result<A2BoundaryCameraState,A2GroupFreshRejection>)?
    private let finalObservationProducer:((A2BoundaryCameraState)->Result<A2GroupFinalObservationSample,A2GroupFreshRejection>)?
    private let previewIssuerPortID=UUID()
    private(set) var firstFailure:A2GroupFreshRejection?
    private(set) var finalObservationBeginPreview:A2GroupPreviewCheckpointDiagnostic?
    private(set) var finalObservationInstallPreview:A2GroupPreviewCheckpointDiagnostic?
    private var finalObservationReachedNumbers:[String:Double]=[:]
    private var finalObservationReachedLabels:[String:String]=[:]
    private enum FinalObservationState {
        case notAttempted,attempting(UUID,UUID,Double,A2GroupFinalCameraReadback,A2GroupBoundaryOpportunity)
        case installed(A2GroupFinalObservation),failed
    }
    private var finalObservationState:FinalObservationState = .notAttempted
    private var performingFinalObservation=false
    init(context:A2GroupCaptureContext,preview:A2GroupNormalPreviewClock,evidenceReference:String,
         requestCurrent:@escaping ()->Bool,legacyClear:@escaping ()->Bool,terminalClear:@escaping ()->Bool,
         ownRegistryCurrent:@escaping ()->Bool,
         retirementMutation:@escaping (()->Void)->Bool,
         actualCameraUnchanged:@escaping (A2BoundaryCameraState)->Bool,
         actualCameraObservation:((A2BoundaryCameraState)->Result<A2BoundaryCameraState,A2GroupFreshRejection>)?=nil,
         finalObservation:((A2BoundaryCameraState)->Result<A2GroupFinalObservationSample,A2GroupFreshRejection>)?=nil) {
        self.context=context;self.preview=preview;self.evidenceReference=evidenceReference
        self.requestCurrent=requestCurrent;self.legacyClear=legacyClear;self.terminalClear=terminalClear
        self.ownRegistryCurrent=ownRegistryCurrent
        self.retirementMutation=retirementMutation
        self.actualCameraUnchanged=actualCameraUnchanged
        self.actualCameraObservation=actualCameraObservation
        finalObservationProducer=finalObservation
    }
    func installPreviewBeforeFreeze(_ fresh:A2GroupNormalPreviewClock)->Bool {
        guard readback==nil,cameraState==nil,cameraObservedHost==nil,frozenPreview==nil,boundBoundaryOpportunity==nil else {return false}
        preview=fresh;return true
    }
    func installAnchorReadback(_ value:A2GroupFinalCameraReadback,state:A2BoundaryCameraState,frozenPreview frozen:A2FrameBoundarySnapshot)->Bool {
        guard readback==nil,cameraState==nil,cameraObservedHost==nil,self.frozenPreview==nil,boundBoundaryOpportunity==nil,
              value.context==context,value.host.isFinite,state.finite,frozen.validForFreeze(at:frozen.sampledHost) else{return false}
        readback=value;cameraState=state;cameraObservedHost=value.host;self.frozenPreview=frozen;return true
    }
    @discardableResult private func remember(_ value:A2GroupFreshRejection)->A2GroupFreshRejection {
        let enriched=A2GroupFreshRejection(layer:value.layer,guardID:value.guardID,outcome:value.outcome,
            numbers:finalObservationReachedNumbers.merging(value.numbers,uniquingKeysWith:{_,new in new}),flags:value.flags,
            labels:finalObservationReachedLabels.merging(value.labels,uniquingKeysWith:{_,new in new}))
        if firstFailure==nil {firstFailure=enriched};return enriched
    }
    @discardableResult private func rejected(_ guardID:String,layer:String,numbers:[String:Double]=[:],labels:[String:String]=[:])->A2GroupFreshRejection {
        var ids=labels;ids["runID"]=context.runID.uuidString;ids["cameraEpoch"]=context.cameraEpoch.uuidString
        return remember(.init(layer:layer,guardID:guardID,numbers:numbers,labels:ids))
    }
    func previewIssuerIdentity()->UUID? {previewIssuerPortID}
    private func previewBinding(stage:A2GroupPreviewStage,ownerID:UUID,attemptID:UUID?)->A2GroupPreviewBinding? {
        guard let readback else{return nil}
        return .init(issuerPortID:previewIssuerPortID,context:context,ownerID:ownerID,
            r0SnapshotID:readback.snapshotID,attemptID:attemptID,stage:stage)
    }
    private func observePreview(stage:A2GroupPreviewStage,ownerID:UUID,attemptID:UUID?,requestedHost:Double)->Result<A2GroupLivePreviewObservation,A2GroupFreshRejection> {
        guard let frozen=frozenPreview else{return .failure(rejected("frozenPreviewMissing",layer:stage.rawValue))}
        guard let binding=previewBinding(stage:stage,ownerID:ownerID,attemptID:attemptID) else {
            return .failure(rejected("anchorReadbackMissing",layer:stage.rawValue))
        }
        let result=preview.observeCurrent(frozen,requestedHost:requestedHost,binding:binding)
        switch result {
        case .success(let witness):
            recordPreviewCheckpoint(stage:stage,requestedHost:witness.requestedHost,sampledHost:witness.sampledHost,decisionHost:nil,observationID:witness.observationID)
            return .success(witness)
        case .failure(let failure):
            recordPreviewCheckpoint(stage:stage,requestedHost:failure.requestedHost,sampledHost:failure.sampledHost,decisionHost:nil,observationID:nil)
            return .failure(remember(.preview(failure,layer:stage.rawValue)))
        }
    }
    private func recordPreviewCheckpoint(stage:A2GroupPreviewStage,requestedHost:Double,sampledHost:Double,decisionHost:Double?,observationID:UUID?) {
        let prefix:String
        switch stage {
        case .finalObservationBegin:prefix="beginPreview"
        case .finalObservationInstall:prefix="installationPreview"
        default:return
        }
        let value=A2GroupPreviewCheckpointDiagnostic(stage:stage.rawValue,requestedHost:requestedHost,sampledHost:sampledHost,
            decisionHost:decisionHost,observationID:observationID)
        if stage == .finalObservationBegin {finalObservationBeginPreview=value}else{finalObservationInstallPreview=value}
        finalObservationReachedNumbers[prefix+"RequestedHost"]=requestedHost
        finalObservationReachedNumbers[prefix+"SampledHost"]=sampledHost
        finalObservationReachedNumbers[prefix+"DecisionHost"]=decisionHost
        finalObservationReachedLabels[prefix+"ObservationID"]=observationID?.uuidString
    }
    private func consumePreview(_ witness:A2GroupLivePreviewObservation,stage:A2GroupPreviewStage,ownerID:UUID,attemptID:UUID?,at host:Double)->Result<Void,A2GroupFreshRejection> {
        guard let frozen=frozenPreview,let binding=previewBinding(stage:stage,ownerID:ownerID,attemptID:attemptID) else {
            return .failure(rejected("previewBindingUnavailable",layer:stage.rawValue))
        }
        recordPreviewCheckpoint(stage:stage,requestedHost:witness.requestedHost,sampledHost:witness.sampledHost,decisionHost:host,observationID:witness.observationID)
        return witness.consume(expected:binding,at:host,frozen:frozen).mapError {remember(.preview($0,layer:stage.rawValue))}
    }
    func boundaryOpportunityIdentityMatches(_ value:A2GroupBoundaryOpportunity,readback:A2GroupFinalCameraReadback,at host:Double)->Bool {
        let layer="boundaryIdentity"
        guard boundBoundaryOpportunity==value else {rejected("installedOpportunityMismatch",layer:layer);return false}
        guard value.valid else {rejected("opportunityInvalid",layer:layer);return false}
        guard self.readback==readback else {rejected("installedReadbackMismatch",layer:layer);return false}
        guard readback.context==context else {rejected("readbackContextMismatch",layer:layer);return false}
        guard value.readbackSnapshotID==readback.snapshotID else {rejected("readbackSnapshotMismatch",layer:layer);return false}
        guard value.readbackHost==readback.host else {rejected("readbackHostMismatch",layer:layer);return false}
        guard cameraObservedHost==readback.host else {rejected("cameraObservedHostMismatch",layer:layer);return false}
        guard cameraState != nil else {rejected("baselineMissing",layer:layer);return false}
        if requestV3Rejection(at:host,layer:layer) != nil {return false}
        guard let frozen=frozenPreview else {rejected("frozenPreviewMissing",layer:layer);return false}
        guard value.matches(snapshot:frozen) else {rejected("frozenLineageMismatch",layer:layer);return false}
        return true
    }
    func finalObservationIdentityMatches(_ value:A2GroupFinalObservation,readback:A2GroupFinalCameraReadback,
                                         opportunity:A2GroupBoundaryOpportunity,ownerID:UUID,at host:Double)->Bool {
        let layer="finalObservationIdentity"
        guard case .installed(let installed)=finalObservationState else {rejected("notInstalled",layer:layer);return false}
        guard installed === value else {rejected("foreignObservationObject",layer:layer);return false}
        guard external?.coordinator.currentOwnerID==ownerID else {rejected("currentOwnerMismatch",layer:layer);return false}
        guard value.proof.ownerID==ownerID else {rejected("proofOwnerMismatch",layer:layer);return false}
        guard value.proof.r0SnapshotID==readback.snapshotID else {rejected("proofR0SnapshotMismatch",layer:layer);return false}
        guard value.proof.settingsEvidenceIDs==readback.settingsEvidenceIDs else {rejected("proofSettingsOrderMismatch",layer:layer);return false}
        guard value.proof.matches(opportunity:opportunity) else {rejected("proofOpportunityMismatch",layer:layer);return false}
        guard host>=value.proof.completedHost else {rejected("beforeObservationCompletion",layer:layer,numbers:["checkedHost":host,"completedHost":value.proof.completedHost]);return false}
        return boundaryOpportunityIdentityMatches(opportunity,readback:readback,at:host)
    }
    func beginFinalObservation(readback:A2GroupFinalCameraReadback,opportunity:A2GroupBoundaryOpportunity,ownerID:UUID,at host:Double)->UUID? {
        let layer="finalObservationBegin"
        guard case .notAttempted=finalObservationState else {rejected("attemptAlreadyConsumed",layer:layer);return nil}
        finalObservationState = .failed
        let id=UUID(),started=CaptureTiming.now
        finalObservationReachedNumbers=["finalObservationRequestedHost":host,"observationStartHost":started]
        finalObservationReachedLabels=["attemptID":id.uuidString,"r0SnapshotID":readback.snapshotID.uuidString,
            "opportunityID":opportunity.opportunityID.uuidString,"ownerID":ownerID.uuidString]
        guard finalObservationProducer != nil else {rejected("producerUnavailable",layer:layer);return nil}
        guard started.isFinite,host.isFinite,started>=host else {rejected("startHostOrdering",layer:layer,numbers:["requestedHost":host,"startedHost":started]);return nil}
        guard external?.coordinator.currentOwnerID==ownerID else {rejected("ownerMismatch",layer:layer);return nil}
        guard external?.selection.selectionID==context.selectionID else {rejected("selectionMismatch",layer:layer);return nil}
        guard external?.transport.finalObservationKnownZero==true else {rejected("knownZeroRequired",layer:layer);return nil}
        guard boundaryOpportunityIdentityMatches(opportunity,readback:readback,at:started) else {rejected("boundaryIdentity",layer:layer);return nil}
        guard opportunity.wakeHost<=started else {rejected("beforeWake",layer:layer,numbers:["startedHost":started,"wakeHost":opportunity.wakeHost]);return nil}
        let witness:A2GroupLivePreviewObservation
        switch observePreview(stage:.finalObservationBegin,ownerID:ownerID,attemptID:id,requestedHost:CaptureTiming.now) {
        case .failure:return nil
        case .success(let value):witness=value
        }
        let decision=CaptureTiming.now
        guard case .success=consumePreview(witness,stage:.finalObservationBegin,ownerID:ownerID,attemptID:id,at:decision) else{return nil}
        guard external?.coordinator.currentOwnerID==ownerID else {rejected("ownerChangedAfterPreview",layer:layer);return nil}
        guard external?.transport.finalObservationKnownZero==true else {rejected("knownZeroChangedAfterPreview",layer:layer);return nil}
        guard boundaryOpportunityIdentityMatches(opportunity,readback:readback,at:decision) else {rejected("boundaryIdentityAfterPreview",layer:layer);return nil}
        finalObservationState = .attempting(id,ownerID,started,readback,opportunity);return id
    }
    func performFinalObservation(attemptID:UUID)->A2GroupFinalObservation? {
        let layer="finalObservationPerform"
        guard !performingFinalObservation else {rejected("reentrantObservation",layer:layer);return nil}
        guard case .attempting(let pending,let ownerID,let started,let anchor,let opportunity)=finalObservationState else {rejected("attemptNotPending",layer:layer);return nil}
        guard pending==attemptID else {finalObservationState = .failed;rejected("attemptIDMismatch",layer:layer);return nil}
        guard let producer=finalObservationProducer else {finalObservationState = .failed;rejected("producerUnavailable",layer:layer);return nil}
        guard let baseline=cameraState else {finalObservationState = .failed;rejected("baselineMissing",layer:layer);return nil}
        performingFinalObservation=true;defer{performingFinalObservation=false}
        func stop(_ id:String,numbers:[String:Double]=[:])->A2GroupFinalObservation? {
            finalObservationState = .failed;rejected(id,layer:layer,numbers:numbers);return nil
        }
        guard external?.coordinator.currentOwnerID==ownerID else{return stop("ownerMismatch")}
        guard requestIsCurrent(context,at:CaptureTiming.now) else{return stop("requestNotCurrent")}
        let result=producer(baseline)
        // Sample immediately after the synchronous queue returns. OBS-B below
        // has its own timestamps and cannot relabel this completion.
        let completed=CaptureTiming.now
        finalObservationReachedNumbers["completedHost"]=completed
        let sample:A2GroupFinalObservationSample
        switch result {
        case .failure(let error):
            finalObservationState = .failed
            remember(error.reached(numbers:["observationStartHost":started,"completedHost":completed],
                labels:["attemptID":pending.uuidString,"r0SnapshotID":anchor.snapshotID.uuidString,"opportunityID":opportunity.opportunityID.uuidString]));return nil
        case .success(let value):sample=value
        }
        finalObservationReachedNumbers["r1SampledHost"]=sample.sampledHost
        finalObservationReachedLabels["r1SnapshotID"]=sample.snapshotID.uuidString
        let proof=A2GroupFinalObservationProof(attemptID:pending,snapshotID:sample.snapshotID,
            observationStartHost:started,sampledHost:sample.sampledHost,completedHost:completed,
            r0SnapshotID:anchor.snapshotID,opportunityID:opportunity.opportunityID,
            selectionID:context.selectionID,ownerID:ownerID,runID:context.runID,cameraEpoch:context.cameraEpoch,
            photoID:context.photoID,preparationEpoch:context.preparationEpoch,candidate:context.candidate,
            originalRequestHost:context.originalRequestHost,settingsEvidenceIDs:anchor.settingsEvidenceIDs)
        guard sample.snapshotID != anchor.snapshotID else{return stop("snapshotAliasesR0")}
        guard proof.matches(opportunity:opportunity) else{return stop("proofGeometryOrTiming",numbers:["startedHost":started,"sampledHost":sample.sampledHost,"completedHost":completed])}
        guard baseline.agrees(with:sample.state) else{return stop("cameraChangedFromR0")}
        guard external?.coordinator.currentOwnerID==ownerID else{return stop("ownerChangedAfterCamera")}
        guard readback==anchor else{return stop("anchorChanged")}
        guard boundaryOpportunityIdentityMatches(opportunity,readback:anchor,at:completed) else{return stop("boundaryIdentityAfterCamera")}
        let witness:A2GroupLivePreviewObservation
        switch observePreview(stage:.finalObservationInstall,ownerID:ownerID,attemptID:pending,requestedHost:CaptureTiming.now) {
        case .failure:finalObservationState = .failed;return nil
        case .success(let value):witness=value
        }
        let decision=CaptureTiming.now
        guard case .success=consumePreview(witness,stage:.finalObservationInstall,ownerID:ownerID,attemptID:pending,at:decision) else {finalObservationState = .failed;return nil}
        guard external?.coordinator.currentOwnerID==ownerID else{return stop("ownerChangedAfterPreview")}
        guard external?.transport.finalObservationKnownZero==true else{return stop("knownZeroChangedAfterPreview")}
        guard boundaryOpportunityIdentityMatches(opportunity,readback:anchor,at:decision) else{return stop("boundaryIdentityAfterPreview")}
        let value=A2GroupFinalObservation(proof:proof,state:sample.state)
        finalObservationState = .installed(value);return value
    }
    func confirmsFinalObservation(_ value:A2GroupFinalObservation,readback:A2GroupFinalCameraReadback,
                                  opportunity:A2GroupBoundaryOpportunity,ownerID:UUID,at host:Double)->Bool {
        guard case .installed(let installed)=finalObservationState,installed === value,
              external?.coordinator.currentOwnerID==ownerID,
              value.proof.ownerID==ownerID,value.proof.r0SnapshotID==readback.snapshotID,
              value.proof.settingsEvidenceIDs==readback.settingsEvidenceIDs,
              value.proof.matches(opportunity:opportunity),host>=value.proof.completedHost else{return false}
        return confirmsBoundaryOpportunity(opportunity,readback:readback,at:host)
    }
    private func requestV3Rejection(at host:Double,layer:String)->A2GroupFreshRejection? {
        guard host.isFinite else{return rejected("requestHostNotFinite",layer:layer)}
        guard requestCurrent() else{return rejected("requestCancelledOrReplaced",layer:layer,numbers:["checkedHost":host])}
        guard UIApplication.shared.applicationState == .active else{return rejected("applicationNotActive",layer:layer)}
        guard host>=context.originalRequestHost else{return rejected("beforeOriginalRequest",layer:layer,numbers:["checkedHost":host])}
        guard host<context.originalRequestHost+15 else{return rejected("originalRequestDeadline",layer:layer,numbers:["checkedHost":host])}
        return nil
    }
    func observePlanningPreview(finalObservation value:A2GroupFinalObservation,requestedHost:Double)->Result<A2GroupLivePreviewObservation,A2GroupFreshRejection> {
        guard let readback,let opportunity=boundBoundaryOpportunity,
              finalObservationIdentityMatches(value,readback:readback,opportunity:opportunity,ownerID:value.proof.ownerID,at:requestedHost) else {
            return .failure(rejected("finalObservationIdentity",layer:"planning"))
        }
        return observePreview(stage:.planning,ownerID:value.proof.ownerID,attemptID:value.proof.attemptID,requestedHost:requestedHost)
    }
    func consumePlanningPreview(_ witness:A2GroupLivePreviewObservation,finalObservation value:A2GroupFinalObservation,at host:Double)->Result<Void,A2GroupFreshRejection> {
        guard let readback,let opportunity=boundBoundaryOpportunity,
              finalObservationIdentityMatches(value,readback:readback,opportunity:opportunity,ownerID:value.proof.ownerID,at:host) else {
            return .failure(rejected("finalObservationIdentityAtDecision",layer:"planning"))
        }
        return consumePreview(witness,stage:.planning,ownerID:value.proof.ownerID,attemptID:value.proof.attemptID,at:host)
    }
    func freshFactsV3(_ value:A2GroupCaptureContext,ownerID:UUID,requestedHost:Double,stage:A2GroupPreviewStage)->Result<A2GroupFreshObservationV3,A2GroupFreshRejection> {
        let layer="freshV3."+stage.rawValue
        switch stage {
        case .admission,.generation,.claim,.postcommit,.apiEligibility,.apiClaim:break
        default:return .failure(rejected("freshStageUnsupported",layer:layer))
        }
        guard value==context else{return .failure(rejected("contextMismatch",layer:layer))}
        if let failure=requestV3Rejection(at:requestedHost,layer:layer) {return .failure(failure)}
        guard let state=cameraState else{return .failure(rejected("baselineMissing",layer:layer))}
        guard let producer=actualCameraObservation else{return .failure(rejected("actualObservationUnsupported",layer:layer))}
        let result=producer(state)
        let cameraReturnedHost=CaptureTiming.now
        let observed:A2BoundaryCameraState
        switch result {
        case .failure(let failure):return .failure(remember(failure.reached(numbers:["requestedHost":requestedHost,"cameraReturnedHost":cameraReturnedHost])))
        case .success(let value):observed=value
        }
        guard state.agrees(with:observed) else{return .failure(rejected("cameraChangedFromR0",layer:layer,numbers:["cameraReturnedHost":cameraReturnedHost]))}
        guard case .installed(let installed)=finalObservationState,installed.proof.ownerID==ownerID else {
            return .failure(rejected("installedObservationIdentity",layer:layer))
        }
        let previewRequestedHost=CaptureTiming.now
        let witness:A2GroupLivePreviewObservation
        switch observePreview(stage:stage,ownerID:ownerID,attemptID:installed.proof.attemptID,requestedHost:previewRequestedHost) {
        case .failure(let failure):return .failure(failure)
        case .success(let value):witness=value
        }
        let decisionHost=CaptureTiming.now
        let times=["requestedHost":requestedHost,"cameraReturnedHost":cameraReturnedHost,
            "previewRequestedHost":previewRequestedHost,"previewSampledHost":witness.sampledHost,"decisionHost":decisionHost]
        guard cameraReturnedHost.isFinite,previewRequestedHost.isFinite,decisionHost.isFinite,
              requestedHost<=cameraReturnedHost,cameraReturnedHost<=previewRequestedHost,
              previewRequestedHost<=witness.sampledHost,witness.sampledHost<=decisionHost else {
            return .failure(rejected("observationHostOrdering",layer:layer,numbers:times))
        }
        guard let frozen=frozenPreview else{return .failure(rejected("frozenPreviewMissing",layer:layer,numbers:times))}
        if let failure=witness.decisionRejection(at:decisionHost,frozen:frozen) {
            return .failure(remember(.preview(failure,layer:layer)))
        }
        if let failure=requestV3Rejection(at:decisionHost,layer:layer) {return .failure(failure)}
        guard let external else{return .failure(rejected("externalSessionMissing",layer:layer,numbers:times))}
        guard external.coordinator.currentOwnerID==ownerID else{return .failure(rejected("ownerMismatch",layer:layer,numbers:times))}
        guard ownRegistryCurrent() else{return .failure(rejected("registryNotCurrent",layer:layer,numbers:times))}
        guard legacyClear() else{return .failure(rejected("legacyCaptureWorkPresent",layer:layer,numbers:times))}
        let facts=A2GroupFreshFacts(ownerID:ownerID,selectionID:context.selectionID,runID:context.runID,cameraEpoch:context.cameraEpoch,
            photoID:context.photoID,preparationEpoch:context.preparationEpoch,checkedHost:decisionHost,
            readyRoles:external.selection.roleSet,peerBindings:external.bindings,clockEpochs:external.clockEpochs,
            cameraReady:true,previewReady:true,settingsReadbackVerified:true,restorationClear:true,registryClear:true,
            observationStartHost:requestedHost)
        return .success(.init(facts:facts,preview:witness,cameraReturnedHost:cameraReturnedHost,previewRequestedHost:previewRequestedHost,frozen:frozen))
    }
    func installBoundaryOpportunityObserved(_ value:A2GroupBoundaryOpportunity,at host:Double)->Bool {
        let layer="boundaryInstallation"
        guard boundBoundaryOpportunity==nil else {rejected("opportunityAlreadyInstalled",layer:layer);return false}
        guard value.valid else {rejected("opportunityInvalid",layer:layer);return false}
        guard let readback,readback.context==context else {rejected("anchorReadbackMissingOrContext",layer:layer);return false}
        guard value.readbackSnapshotID==readback.snapshotID,value.readbackHost==readback.host,
              cameraObservedHost==readback.host,cameraState != nil else {rejected("anchorIdentity",layer:layer);return false}
        guard host.isFinite,host>=readback.host,host<readback.host+0.040 else {rejected("anchorAgeBeforePreview",layer:layer,numbers:["requestedHost":host,"readbackHost":readback.host]);return false}
        if requestV3Rejection(at:host,layer:layer) != nil {return false}
        guard let frozen=frozenPreview,value.matches(snapshot:frozen) else {rejected("frozenOpportunityMismatch",layer:layer);return false}
        guard let ownerID=external?.coordinator.currentOwnerID else {rejected("ownerUnavailable",layer:layer);return false}
        let witness:A2GroupLivePreviewObservation
        switch observePreview(stage:.boundaryInstallation,ownerID:ownerID,attemptID:nil,requestedHost:host) {
        case .failure:return false
        case .success(let value):witness=value
        }
        let decision=CaptureTiming.now
        guard case .success=consumePreview(witness,stage:.boundaryInstallation,ownerID:ownerID,attemptID:nil,at:decision) else{return false}
        guard decision>=readback.host,decision<readback.host+0.040 else {rejected("anchorAgeAfterPreview",layer:layer,numbers:["decisionHost":decision,"readbackHost":readback.host]);return false}
        if requestV3Rejection(at:decision,layer:layer) != nil {return false}
        guard external?.coordinator.currentOwnerID==ownerID else {rejected("ownerChangedAfterPreview",layer:layer);return false}
        boundBoundaryOpportunity=value;return true
    }
    func installBoundaryOpportunity(_ value:A2GroupBoundaryOpportunity,at host:Double)->Bool {
        guard boundBoundaryOpportunity==nil,value.valid,let readback,readback.context==context,
              value.readbackSnapshotID==readback.snapshotID,value.readbackHost==readback.host,
              let observed=cameraObservedHost,observed==readback.host,cameraState != nil,
              host.isFinite,host>=readback.host,host<readback.host+0.040,requestIsCurrent(context,at:host),
              let frozen=frozenPreview,value.matches(snapshot:frozen),preview.current(frozen,at:host) else{return false}
        boundBoundaryOpportunity=value;return true
    }
    func confirmsBoundaryOpportunity(_ value:A2GroupBoundaryOpportunity,readback:A2GroupFinalCameraReadback,at host:Double)->Bool {
        // Coherent metadata/currentness only. Existing confirms/freshFacts do
        // the real camera-state check; do not add another camera-queue fence.
        guard boundBoundaryOpportunity==value,value.valid,self.readback==readback,readback.context==context,
              value.readbackSnapshotID==readback.snapshotID,value.readbackHost==readback.host,
              cameraObservedHost==readback.host,cameraState != nil,requestIsCurrent(context,at:host),
              let frozen=frozenPreview,value.matches(snapshot:frozen) else{return false}
        return preview.current(frozen,at:host)
    }
    func legacyCaptureWorkClear(at host:Double)->Bool {host.isFinite && legacyClear()}
    func performLegacyRadioRetirement(_ operation:()->Void)->Bool {retirementMutation(operation)}
    func groupCaptureWorkClear(runID:UUID,at host:Double)->Bool {runID==context.runID && host.isFinite && terminalClear()}
    func requestIsCurrent(_ value:A2GroupCaptureContext,at host:Double)->Bool {
        value==context && requestCurrent() && UIApplication.shared.applicationState == .active && host>=context.originalRequestHost && host<context.originalRequestHost+15
    }
    func confirms(_ value:A2GroupFinalCameraReadback,at host:Double)->Bool {
        guard readback==value,value.context==context,requestIsCurrent(context,at:host),
              let state=cameraState,let observed=cameraObservedHost,observed==value.host else{return false}
        return actualCameraUnchanged(state)
    }
    func freshFacts(_ value:A2GroupCaptureContext,ownerID:UUID,at host:Double)->A2GroupFreshFacts? {
        guard value==context,requestIsCurrent(value,at:host),let external,external.coordinator.currentOwnerID==ownerID,
              ownRegistryCurrent(),let state=cameraState,actualCameraUnchanged(state),let frozen=frozenPreview,preview.current(frozen,at:host) else{return nil}
        return .init(ownerID:ownerID,selectionID:context.selectionID,runID:context.runID,cameraEpoch:context.cameraEpoch,
            photoID:context.photoID,preparationEpoch:context.preparationEpoch,checkedHost:host,
            readyRoles:external.selection.roleSet,peerBindings:external.bindings,clockEpochs:external.clockEpochs,
            cameraReady:true,previewReady:true,settingsReadbackVerified:true,restorationClear:legacyClear(),registryClear:true)
    }
}

@MainActor final class A2GroupNormalRunFlags {
    var restored=false,registryRetired=false,APIEntered=false,completed=false
}
enum A2GroupNormalEvidenceIO {
    static func write(_ object:[String:Any],name:String,folder:URL)throws->String {
        let data=try JSONSerialization.data(withJSONObject:object,options:[.prettyPrinted,.sortedKeys])
        try data.write(to:folder.appendingPathComponent(name),options:.withoutOverwriting)
        return SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    }
    @MainActor static func receipts(_ value:A2GroupCaptureTransport)->[[String:Any]] {
        value.receipts.map{r in
            ["requestID":r.request.id.uuidString,"role":r.request.role,"deviceID":r.request.deviceID.uuidString,
             "generation":r.request.generation.uuidString,"clockEpoch":r.request.clockEpoch.uuidString,
             "command":String(describing:r.request.command),"payloadBase64":r.request.payload.base64EncodedString(),
             "generatedHost":r.request.generatedHost,"requestedHost":r.requestedHost as Any? ?? NSNull(),
             "returnedHost":r.returnedHost as Any? ?? NSNull(),"frameworkCallEntered":r.frameworkCallEntered,
             "result":r.result.rawValue,"reason":r.reason,"guardDetail":r.guardDetail as Any? ?? NSNull()]
        }
    }
}

