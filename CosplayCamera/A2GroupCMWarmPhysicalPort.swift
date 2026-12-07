import Foundation

// Metadata only. No observation ID, authority, positive cache or device access.
enum A2GroupWarmPhysicalDiagnosticStage:String,Sendable {case precheck,provider,mainPre,queue,mainPost,adapterPost,compatibility}
enum A2GroupWarmPhysicalDiagnosticClause:String,Sendable {
    case revoked,ownerKind,deviceIdentityEmpty,formatKeyEmpty,evidenceEmpty,evidenceTooLong,requestedNonFinite,requestedNegative
    case modelReleased,warmReleased,warmSessionMismatch
    case deviceAbsent,deviceNotSaved,formatNotSaved,sessionNotRunning,apertureNonFinite,apertureNonPositive,apertureNotEqualSaved
    case revokedAfterSample,sampleOwner,mainOwner,deviceIdentity,formatKey,sampledNonFinite,completedNonFinite,decisionNonFinite
    case requestedAfterSampled,sampledAfterCompleted,completedAfterDecision,sampleOwnerCurrent,sampleLegacyWork,sampleLegacyRegistry
    case mainOwnerCurrent,mainLegacyWork,mainLegacyRegistry,diagnosticUnavailable
}
enum A2GroupWarmPhysicalDiagnosticCheck:String,Sendable {
    case preNotRevoked,preOwnerConfiguration,preDeviceNonempty,preFormatNonempty,preEvidenceNonempty,preEvidenceLength,preRequestedFinite,preRequestedNonnegative
    case devicePresent,deviceSaved,formatSaved,sessionRunning,apertureFinite,aperturePositive,apertureEqualSaved,queueOwnerCurrent,queueRegistryClear
    case postNotRevoked,sampleOwnerEqual,mainOwnerEqual,deviceIdentityEqual,formatKeyEqual,sampledFinite,completedFinite,decisionFinite
    case requestedBeforeSampled,sampledBeforeCompleted,completedBeforeDecision,sampleOwnerCurrent,sampleLegacyWork,sampleLegacyRegistry,mainOwnerCurrent,mainLegacyWork,mainLegacyRegistry
}
struct A2GroupWarmPhysicalMainDiagnostic:Equatable,Sendable {
    // Exact source order: opticalTask, opticalActiveCapture, pendingRestoreIntent,
    // activeFlashCapture, normalCaptureCompletion. nil means short-circuited.
    let legacyTerms:[Bool?]
    let registryClear:Bool,ownerCurrent:Bool,logicalClear:Bool,restored:Bool,registryRetired:Bool
}
struct A2GroupWarmPhysicalDiagnosticFacts:Equatable,Sendable {
    var sampledHost:Double?
    var actualApertureBits:UInt32?,savedApertureBits:UInt32?
    var sampleDeviceIdentity:String?,sampleFormatKey:String?
    var mainBefore:A2GroupWarmPhysicalMainDiagnostic?,mainAfter:A2GroupWarmPhysicalMainDiagnostic?
    var checks:[A2GroupWarmPhysicalDiagnosticCheck:Bool]=[:]
    func merging(_ later:Self)->Self {
        var value=self
        if let x=later.sampledHost {value.sampledHost=x}
        if let x=later.actualApertureBits {value.actualApertureBits=x}
        if let x=later.savedApertureBits {value.savedApertureBits=x}
        if let x=later.sampleDeviceIdentity {value.sampleDeviceIdentity=x}
        if let x=later.sampleFormatKey {value.sampleFormatKey=x}
        if let x=later.mainBefore {value.mainBefore=x}
        if let x=later.mainAfter {value.mainAfter=x}
        value.checks.merge(later.checks,uniquingKeysWith:{_,new in new});return value
    }
}
struct A2GroupWarmPhysicalDiagnostic:Error,Equatable,Sendable {
    let stage:A2GroupWarmPhysicalDiagnosticStage,clause:A2GroupWarmPhysicalDiagnosticClause
    var facts:A2GroupWarmPhysicalDiagnosticFacts
    init(stage:A2GroupWarmPhysicalDiagnosticStage,clause:A2GroupWarmPhysicalDiagnosticClause,facts:A2GroupWarmPhysicalDiagnosticFacts = .init()) {
        self.stage=stage;self.clause=clause;self.facts=facts
    }
}
struct A2GroupWarmPhysicalObservationBinding:Equatable,Sendable {
    let physicalSessionID:UUID,selectionID:UUID,cameraOwnerID:UUID,cameraEpoch:QualifiedEpoch
    let deviceIdentity:String,formatKey:String
}
struct A2GroupWarmPhysicalObservationFailure:Error,Equatable,Sendable {
    let binding:A2GroupWarmPhysicalObservationBinding?,purpose:A2GroupWarmPhysicalSamplePurpose,requestedHost:Double
    let completedHost:Double?,decisionHost:Double?
    let diagnostic:A2GroupWarmPhysicalDiagnostic
    static func unavailable(at host:Double)->Self {
        .init(binding:nil,purpose:.preparation,requestedHost:host,completedHost:nil,decisionHost:nil,
            diagnostic:.init(stage:.compatibility,clause:.diagnosticUnavailable))
    }
    func matches(requestedHost:Double,physicalSessionID:UUID,selectionID:UUID,cameraOwnerID:UUID,cameraEpoch:QualifiedEpoch)->Bool {
        guard let binding,purpose == .preparation,self.requestedHost.bitPattern==requestedHost.bitPattern else{return false}
        return binding.physicalSessionID==physicalSessionID && binding.selectionID==selectionID &&
            binding.cameraOwnerID==cameraOwnerID && binding.cameraEpoch==cameraEpoch
    }
    // Invoked only in the existing CM terminal catch. No formatting/encoding
    // runs in the camera provider, adapter, or External admission decision.
    func addingTraceFields(to base:A2GroupFreshRejection)->A2GroupFreshRejection {
        var numbers=base.numbers,flags=base.flags,labels=base.labels
        labels["cameraLayer"]=diagnostic.stage.rawValue;labels["cameraClause"]=diagnostic.clause.rawValue
        labels["cameraPurpose"]=purpose == .preparation ? "preparation":"retirement"
        if let binding {
            labels["cameraEpochConfiguration"]=binding.cameraEpoch.configuration.uuidString
            labels["cameraEpochSession"]=binding.cameraEpoch.session.uuidString
            labels["cameraEpochDevice"]=binding.cameraEpoch.device.uuidString
            labels["cameraExpectedFormatKey"]=binding.formatKey
        }
        labels["cameraSampleFormatKey"]=diagnostic.facts.sampleFormatKey
        let hosts:[(String,Double?)]=[("requested",requestedHost),("sampled",diagnostic.facts.sampledHost),("completed",completedHost),("decision",decisionHost)]
        for (name,value) in hosts {
            guard let value else{continue}
            labels["camera."+name+"HostBits"]=String(value.bitPattern,radix:16)
            labels["camera."+name+"HostClass"]=value.isFinite ? "finite":(value.isNaN ? "nan":"infinite")
            if value.isFinite {numbers["camera."+name+"Host"]=value}
        }
        if let x=diagnostic.facts.actualApertureBits {numbers["camera.actualApertureBits"]=Double(x)}
        if let x=diagnostic.facts.savedApertureBits {numbers["camera.savedApertureBits"]=Double(x)}
        var reached:[String:Bool]=[:]
        for (key,value) in diagnostic.facts.checks {reached["camera."+key.rawValue]=value}
        let terms=["opticalTaskClear","opticalActiveCaptureClear","pendingRestoreIntentClear","activeFlashCaptureClear","normalCaptureCompletionClear"]
        for (prefix,main) in [("mainPre",diagnostic.facts.mainBefore),("mainPost",diagnostic.facts.mainAfter)] {
            guard let main else{continue}
            for (index,value) in main.legacyTerms.enumerated() where index<terms.count {
                if let value {reached["camera."+prefix+"."+terms[index]]=value}
            }
            reached["camera."+prefix+".registryClear"]=main.registryClear
            reached["camera."+prefix+".ownerCurrent"]=main.ownerCurrent
            reached["camera."+prefix+".logicalClear"]=main.logicalClear
            reached["camera."+prefix+".restored"]=main.restored
            reached["camera."+prefix+".registryRetired"]=main.registryRetired
        }
        // At most 54 reached booleans + original two flags. Keep the existing
        // 32-per-dictionary bound: overflow flags use explicitly named 0/1
        // numbers; absent keys alone mean not evaluated. Six numeric facts and
        // the original rejectedHost leave room for all remaining booleans.
        for (key,value) in reached.sorted(by:{$0.key<$1.key}) {
            if flags.count<32 {flags[key]=value}else{numbers[key+".bool"]=value ? 1:0}
        }
        if numbers.count>32 || flags.count>32 || labels.count>32 {labels["cameraDiagnosticOverflow"]="instrumentationDefect"}
        labels["cameraReachability"]="absent check/host = not reached; .bool numbers encode 0=false/1=true"
        return .init(layer:base.layer,guardID:base.guardID,outcome:base.outcome,numbers:numbers,flags:flags,labels:labels)
    }
}

// Proposed-only live CM adapter. The queue provider samples inside the real
// camera queue, before reading the same-turn camera facts.
struct A2GroupWarmPhysicalCameraSample:Equatable,Sendable {
    let sampledHost:Double,owner:QualifiedWorkOwner,deviceIdentity:String,formatKey:String
    let exclusiveCameraOwnerCurrent:Bool,legacyCameraWorkClear:Bool,legacyRegistryClear:Bool
    let logicalCaptureWorkClear:Bool,cameraRestored:Bool,captureRegistryRetired:Bool
    var diagnostic:A2GroupWarmPhysicalDiagnosticFacts = .init()
}
struct A2GroupWarmPhysicalMainState:Equatable,Sendable {
    let owner:QualifiedWorkOwner
    let exclusiveCameraOwnerCurrent:Bool,legacyCameraWorkClear:Bool,legacyRegistryClear:Bool
    let logicalCaptureWorkClear:Bool,cameraRestored:Bool,captureRegistryRetired:Bool
    var diagnostic:A2GroupWarmPhysicalMainDiagnostic? = nil
}
enum A2GroupWarmPhysicalSamplePurpose:Equatable,Sendable {case preparation,retirement}

@MainActor final class A2GroupCMWarmPhysicalPort:A2GroupWarmPhysicalCameraPort {
    let physicalSessionID:UUID,selectionID:UUID,physicalOwner:QualifiedWorkOwner
    let deviceIdentity:String,formatKey:String,evidenceReference:String
    var cameraOwnerID:UUID {physicalOwner.id}
    var cameraEpoch:QualifiedEpoch {physicalOwner.epoch}
    private let queueRead:()->Result<A2GroupWarmPhysicalCameraSample,A2GroupWarmPhysicalDiagnostic>
    private let retirementQueueRead:(()->Result<A2GroupWarmPhysicalCameraSample,A2GroupWarmPhysicalDiagnostic>)?
    private let currentMain:()->Result<A2GroupWarmPhysicalMainState,A2GroupWarmPhysicalDiagnostic>
    private let actualRetirementMutation:(()->Void)->Bool
    private let now:()->Double
    private(set) var revoked=false
    init(physicalSessionID:UUID,selectionID:UUID,physicalOwner:QualifiedWorkOwner,
         deviceIdentity:String,formatKey:String,evidenceReference:String,
         queueRead:@escaping ()->Result<A2GroupWarmPhysicalCameraSample,A2GroupWarmPhysicalDiagnostic>,
         retirementQueueRead:(()->Result<A2GroupWarmPhysicalCameraSample,A2GroupWarmPhysicalDiagnostic>)?=nil,
         currentMain:@escaping ()->Result<A2GroupWarmPhysicalMainState,A2GroupWarmPhysicalDiagnostic>,
         actualRetirementMutation:@escaping (()->Void)->Bool,now:@escaping ()->Double={CaptureTiming.now}) {
        self.physicalSessionID=physicalSessionID;self.selectionID=selectionID;self.physicalOwner=physicalOwner
        self.deviceIdentity=deviceIdentity;self.formatKey=formatKey;self.evidenceReference=evidenceReference
        self.queueRead=queueRead;self.retirementQueueRead=retirementQueueRead
        self.currentMain=currentMain;self.actualRetirementMutation=actualRetirementMutation;self.now=now
    }
    func revoke() {revoked=true}
    private struct Observed {
        let sample:A2GroupWarmPhysicalCameraSample,main:A2GroupWarmPhysicalMainState
        let requested:Double,completed:Double,decision:Double
    }
    private func observe(at requested:Double,purpose:A2GroupWarmPhysicalSamplePurpose,
        provider:()->Result<A2GroupWarmPhysicalCameraSample,A2GroupWarmPhysicalDiagnostic>)->Result<Observed,A2GroupWarmPhysicalObservationFailure> {
        var facts=A2GroupWarmPhysicalDiagnosticFacts()
        var completed:Double?,decision:Double?
        func check(_ value:Bool,_ key:A2GroupWarmPhysicalDiagnosticCheck)->Bool {facts.checks[key]=value;return value}
        func failure(_ stage:A2GroupWarmPhysicalDiagnosticStage,_ clause:A2GroupWarmPhysicalDiagnosticClause)->Result<Observed,A2GroupWarmPhysicalObservationFailure> {
            .failure(.init(binding:.init(physicalSessionID:physicalSessionID,selectionID:selectionID,cameraOwnerID:cameraOwnerID,
                cameraEpoch:cameraEpoch,deviceIdentity:deviceIdentity,formatKey:formatKey),purpose:purpose,requestedHost:requested,
                completedHost:completed,decisionHost:decision,diagnostic:.init(stage:stage,clause:clause,facts:facts)))
        }
        guard check(!revoked,.preNotRevoked) else{return failure(.precheck,.revoked)}
        guard check(physicalOwner.kind == .configuration,.preOwnerConfiguration) else{return failure(.precheck,.ownerKind)}
        guard check(!deviceIdentity.isEmpty,.preDeviceNonempty) else{return failure(.precheck,.deviceIdentityEmpty)}
        guard check(!formatKey.isEmpty,.preFormatNonempty) else{return failure(.precheck,.formatKeyEmpty)}
        guard check(!evidenceReference.isEmpty,.preEvidenceNonempty) else{return failure(.precheck,.evidenceEmpty)}
        guard check(evidenceReference.utf8.count<=1024,.preEvidenceLength) else{return failure(.precheck,.evidenceTooLong)}
        guard check(requested.isFinite,.preRequestedFinite) else{return failure(.precheck,.requestedNonFinite)}
        guard check(requested>=0,.preRequestedNonnegative) else{return failure(.precheck,.requestedNegative)}
        let result=provider()
        let returned=now();completed=returned // Original synchronous provider-return clock read.
        let sample:A2GroupWarmPhysicalCameraSample
        switch result {
        case .failure(let value):facts=facts.merging(value.facts);return failure(value.stage,value.clause)
        case .success(let value):
            sample=value;facts=facts.merging(value.diagnostic)
            // Immutable values already produced by the one provider read.
            facts.sampledHost=value.sampledHost;facts.sampleDeviceIdentity=value.deviceIdentity;facts.sampleFormatKey=value.formatKey
        }
        let main:A2GroupWarmPhysicalMainState
        switch currentMain() {
        case .failure(let value):facts=facts.merging(value.facts);return failure(value.stage,value.clause)
        case .success(let value):main=value;facts.mainAfter=value.diagnostic
        }
        let checked=now();decision=checked // Only after the second Main observation succeeds.
        guard check(!revoked,.postNotRevoked) else{return failure(.adapterPost,.revokedAfterSample)}
        guard check(sample.owner==physicalOwner,.sampleOwnerEqual) else{return failure(.adapterPost,.sampleOwner)}
        guard check(main.owner==physicalOwner,.mainOwnerEqual) else{return failure(.adapterPost,.mainOwner)}
        guard check(sample.deviceIdentity==deviceIdentity,.deviceIdentityEqual) else{return failure(.adapterPost,.deviceIdentity)}
        guard check(sample.formatKey==formatKey,.formatKeyEqual) else{return failure(.adapterPost,.formatKey)}
        guard check(sample.sampledHost.isFinite,.sampledFinite) else{return failure(.adapterPost,.sampledNonFinite)}
        guard check(returned.isFinite,.completedFinite) else{return failure(.adapterPost,.completedNonFinite)}
        guard check(checked.isFinite,.decisionFinite) else{return failure(.adapterPost,.decisionNonFinite)}
        guard check(requested<=sample.sampledHost,.requestedBeforeSampled) else{return failure(.adapterPost,.requestedAfterSampled)}
        guard check(sample.sampledHost<=returned,.sampledBeforeCompleted) else{return failure(.adapterPost,.sampledAfterCompleted)}
        guard check(returned<=checked,.completedBeforeDecision) else{return failure(.adapterPost,.completedAfterDecision)}
        guard check(sample.exclusiveCameraOwnerCurrent,.sampleOwnerCurrent) else{return failure(.adapterPost,.sampleOwnerCurrent)}
        guard check(sample.legacyCameraWorkClear,.sampleLegacyWork) else{return failure(.adapterPost,.sampleLegacyWork)}
        guard check(sample.legacyRegistryClear,.sampleLegacyRegistry) else{return failure(.adapterPost,.sampleLegacyRegistry)}
        guard check(main.exclusiveCameraOwnerCurrent,.mainOwnerCurrent) else{return failure(.adapterPost,.mainOwnerCurrent)}
        guard check(main.legacyCameraWorkClear,.mainLegacyWork) else{return failure(.adapterPost,.mainLegacyWork)}
        guard check(main.legacyRegistryClear,.mainLegacyRegistry) else{return failure(.adapterPost,.mainLegacyRegistry)}
        return .success(.init(sample:sample,main:main,requested:requested,completed:returned,decision:checked))
    }
    func observePhysicalOwnershipResult(at host:Double)->Result<A2GroupWarmPhysicalCameraObservation,A2GroupWarmPhysicalObservationFailure> {
        switch observe(at:host,purpose:.preparation,provider:queueRead) {
        case .failure(let value):return .failure(value)
        case .success(let value):
            return .success(.init(observationID:UUID(),physicalSessionID:physicalSessionID,selectionID:selectionID,
                cameraOwnerID:cameraOwnerID,cameraEpoch:cameraEpoch,deviceIdentity:deviceIdentity,formatKey:formatKey,
                requestedHost:value.requested,sampledHost:value.sample.sampledHost,completedHost:value.completed,decisionHost:value.decision,
                exclusiveCameraOwnerCurrent:value.sample.exclusiveCameraOwnerCurrent && value.main.exclusiveCameraOwnerCurrent,
                legacyCameraWorkClear:value.sample.legacyCameraWorkClear && value.main.legacyCameraWorkClear,
                legacyRegistryClear:value.sample.legacyRegistryClear && value.main.legacyRegistryClear))
        }
    }
    func observePhysicalOwnership(at host:Double)->A2GroupWarmPhysicalCameraObservation? {
        guard case .success(let value)=observePhysicalOwnershipResult(at:host) else{return nil};return value
    }
    func observePhysicalRetirement(at host:Double)->A2GroupWarmPhysicalCameraRetirement? {
        guard case .success(let value)=observe(at:host,purpose:.retirement,provider:retirementQueueRead ?? queueRead),
              value.sample.logicalCaptureWorkClear,value.sample.cameraRestored,value.sample.captureRegistryRetired,
              value.main.logicalCaptureWorkClear,value.main.cameraRestored,value.main.captureRegistryRetired else{return nil}
        return .init(observationID:UUID(),physicalSessionID:physicalSessionID,selectionID:selectionID,
            cameraOwnerID:cameraOwnerID,cameraEpoch:cameraEpoch,deviceIdentity:deviceIdentity,formatKey:formatKey,
            requestedHost:value.requested,sampledHost:value.sample.sampledHost,completedHost:value.completed,decisionHost:value.decision,
            logicalCaptureWorkClear:value.sample.logicalCaptureWorkClear && value.main.logicalCaptureWorkClear,
            cameraRestored:value.sample.cameraRestored && value.main.cameraRestored,
            captureRegistryRetired:value.sample.captureRegistryRetired && value.main.captureRegistryRetired)
    }
    func performLegacyRadioRetirement(_ operation:()->Void)->Bool {
        guard !revoked else{return false}
        guard case .success(let main)=currentMain(),main.owner==physicalOwner,
              main.exclusiveCameraOwnerCurrent,main.legacyCameraWorkClear,main.legacyRegistryClear else{return false}
        var invoked=false
        let result=actualRetirementMutation {
            guard !invoked,!self.revoked else{return}
            invoked=true;operation()
        }
        return result && invoked && !revoked
    }
}
