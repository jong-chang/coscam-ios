import Foundation

// Diagnostic facts only: no authority, retry, clock refresh or device access.
// Callback methods below only assign enum/scalar/value-struct observations.
// object(...) must be called AFTER the API/save/restore path or in its catch,
// never from a deadline callback or between Take and the camera API.
struct A2GroupNormalDispatchTrace: Sendable {
    enum Stage:String,Sendable {
        case preparation,clockPreparationQuality,readback,phaseTimer,phaseOrigin,phaseCameraReadback,phaseReadbackAge
        case phasePreview,phaseBoundary,phaseBand,phaseBoundaryOpportunity,phaseClocks,phaseClockObservationOrder,phaseCommonTarget,phaseTransport
        case takeReturned,apiTimer,apiOrigin,apiInvocation,captureCallbacks,originalAndPhotos
        case cameraRestore,registryRetirement,resultWrite,saveProof,radioRetirement,complete
    }
    var stage:Stage = .preparation
    var failedStage:Stage?,failureHost:Double?
    var firstFailure:A2GroupFreshRejection?
    var finalObservationBeginPreview:A2GroupPreviewCheckpointDiagnostic?
    var finalObservationInstallPreview:A2GroupPreviewCheckpointDiagnostic?
    var planningPreview:A2GroupPreviewCheckpointDiagnostic?
    var originalReadbackHost:Double?,phaseGuardStage:Stage?,phaseGuardHost:Double?,apiGuardHost:Double?
    var selectedQueryHost:Double?,selectedBoundaryHost:Double?,selectedTargetHost:Double?
    var phaseCameraCheckedHost:Double?
    var cameraConfirmationStartedHost:Double?
    var geometryVersion:A2GroupGeometryVersion?
    var boundaryOpportunity:A2GroupBoundaryOpportunity?
    var finalObservationRequested=false
    var finalObservationProof:A2GroupFinalObservationProof?
    // Exact input value copies retained before planner selection. No fitting
    // or encoding occurs here; later callbacks mutate a different COW value.
    var plannerInputPeers:[A2GroupTargetPlanner.Peer]?
    var plannerSnapshotCapturedHost:Double?
    var plannerInputLimits:A2GroupTargetPlanner.Limits?
    var clockQualityWaitStartedHost:Double?,clockQualityWaitDeadlineHost:Double?,clockQualityReservationSeconds:Double?
    var clockQualitySettingsExpiryHosts:[Double]?,clockQualitySettingsLastReturnedHosts:[Double]?
    var clockQualityOwnerIdleDeadlineHost:Double?,clockQualityPeers:[A2GroupTargetPlanner.Peer]?
    var clockQualityQueryHost:Double?,clockQualitySnapshotHost:Double?,clockQualityWaitReason:String?
    var clockQualityPolls=0
    var phaseFire:A2PhaseDeadlineExecutor.FireEvidence?,apiFire:A2PhaseDeadlineExecutor.FireEvidence?
    var phaseExecution:A2PhaseDeadlineExecutor.Evidence?,apiExecution:A2PhaseDeadlineExecutor.Evidence?

    mutating func phaseCheck(_ value:Stage,at host:Double) {
        stage=value;phaseGuardStage=value;phaseGuardHost=host
    }
    mutating func failed(at host:Double) {
        if failedStage==nil {failedStage=stage;failureHost=host}
    }
    mutating func rejected(_ value:A2GroupFreshRejection,at host:Double) {
        if firstFailure==nil {firstFailure=value}
        failed(at:host)
    }

    struct TakeFacts:Sendable {
        let observed:Bool,expectedCount:Int,transportPhase:String?,transportFailure:String?
        let requestedRoles:[Int],returnedRoles:[Int],ownerClaimedRoles:[Int]
        let unknownObserved:Bool,actualAPIEntered:Bool,actualAPIReturned:Bool
        var knownPartial:Bool {observed && !requestedRoles.isEmpty && requestedRoles.count<expectedCount}
        var disposition:String {
            guard observed else{return "unobserved"}
            if unknownObserved{return "unknown"}
            if requestedRoles.isEmpty && ownerClaimedRoles.isEmpty{return "noTake"}
            if knownPartial{return "partial"}
            if requestedRoles.count==expectedCount && returnedRoles.count==expectedCount{return "allReturned"}
            return "unresolved"
        }
    }
    func object(boundPlan:A2GroupExecutionPlan?,take:TakeFacts)->[String:Any] {
        let age=zip(phaseGuardHost,originalReadbackHost).map{($0.0-$0.1)*1000}
        let phase=zip(selectedBoundaryHost,phaseGuardHost).map{($0.0-$0.1)*1000}
        return ["schema":traceSchema,"stage":stage.rawValue,
            "geometryVersion":geometryVersion?.rawValue as Any? ?? NSNull(),
            "legacyPhasePlacementBandApplied":geometryVersion == nil,
            "gateBandAppliedAtFreeze":boundaryOpportunity != nil,
            "boundaryOpportunityPresent":boundaryOpportunity != nil,
            "plannedBoundaryHost":number(boundaryOpportunity?.boundaryHost),
            "plannedCycleIndex":boundaryOpportunity?.cycleIndex as Any? ?? NSNull(),
            "opportunityID":boundaryOpportunity?.opportunityID.uuidString as Any? ?? NSNull(),
            "failureStage":failedStage?.rawValue as Any? ?? NSNull(),"failureHost":number(failureHost),
            "firstFailure":rejectionObject(firstFailure),
            "finalObservationBeginPreview":rejectionObject(finalObservationBeginPreview),
            "finalObservationInstallPreview":rejectionObject(finalObservationInstallPreview),
            "planningPreview":rejectionObject(planningPreview),
            "originalReadbackHost":number(originalReadbackHost),"phaseGuardStage":phaseGuardStage?.rawValue as Any? ?? NSNull(),
            "finalObservationRequested":finalObservationRequested,
            "finalObservationProof":proofObject(finalObservationProof),
            "finalReadbackHost":number(finalObservationProof?.sampledHost),
            "finalReadbackSnapshotID":finalObservationProof?.snapshotID.uuidString as Any? ?? NSNull(),
            "finalReadbackMinusWakeMs":number(zip(finalObservationProof?.sampledHost,boundaryOpportunity?.wakeHost).map{($0.0-$0.1)*1000}),
            "finalReadbackDurationMs":number(zip(finalObservationProof?.completedHost,finalObservationProof?.observationStartHost).map{($0.0-$0.1)*1000}),
            "planningFinalReadbackAgeMs":number(zip(selectedQueryHost,finalObservationProof?.sampledHost).map{($0.0-$0.1)*1000}),
            "baselineForEveryCameraComparison":"original R0; never final R1",
            "postAllTakeReadbackAgeRequired":geometryVersion == .boundaryAnchoredFreshReadbackV3 ? false:true,
            "phaseGuardHost":number(phaseGuardHost),"phaseGuardReadbackAgeMs":number(age),"apiGuardHost":number(apiGuardHost),
            "planningCoordinate":geometryVersion == nil ? "callback entry; actual checked/wire times separate":"current host after camera and clock capture; fixed opportunity boundary; no optical precision claim",
            "phaseCameraCheckedHost":number(phaseCameraCheckedHost),
            "phasePreparationMs":number(zip(phaseCameraCheckedHost,cameraConfirmationStartedHost ?? selectedQueryHost).map{($0.0-$0.1)*1000}),
            "actualPlanningReadbackAgeMs":number(zip(selectedQueryHost,originalReadbackHost).map{($0.0-$0.1)*1000}),
            "prePlanningTotalMs":number(zip(selectedQueryHost,phaseFire?.operationStartHost).map{($0.0-$0.1)*1000}),
            "phaseActualCheckedReadbackAgeMs":number(zip(phaseCameraCheckedHost,originalReadbackHost).map{($0.0-$0.1)*1000}),
            "selectedQueryHost":number(selectedQueryHost),"selectedBoundaryHost":number(selectedBoundaryHost),"selectedTargetHost":number(selectedTargetHost),
            "phaseDelayAtLastGuardMs":number(phase),"phaseLowerMs":number(geometryVersion == nil ? A2PhaseBand.early.lowerSeconds*1000:nil),"phaseUpperMs":number(geometryVersion == nil ? A2PhaseBand.early.upperSeconds*1000:nil),
            "phaseMarginFromLowerMs":number(geometryVersion == nil ? phase.map{$0-A2PhaseBand.early.lowerSeconds*1000}:nil),
            "phaseMarginToUpperMs":number(geometryVersion == nil ? phase.map{A2PhaseBand.early.upperSeconds*1000-$0}:nil),
            "phaseTimer":timer(phaseExecution,fire:phaseFire),"apiTimer":timer(apiExecution,fire:apiFire),
            "commonPlan":boundPlan.map(planObject) as Any? ?? NSNull(),
            "takeDisposition":take.disposition,"takeFactsObserved":take.observed,"expectedCount":take.expectedCount,
            "actualRequestedRoles":take.requestedRoles,"actualReturnedRoles":take.returnedRoles,"ownerClaimedRoles":take.ownerClaimedRoles,
            "knownPartial":take.knownPartial,"unknownObserved":take.unknownObserved,
            "transportPhase":take.transportPhase as Any? ?? NSNull(),"transportFailure":take.transportFailure as Any? ?? NSNull(),
            "actualAPIEntered":take.actualAPIEntered,"actualAPIReturned":take.actualAPIReturned,
            "retryAuthorized":false,"scheduledReservationHorizonVerified":false,"opticalSynchronizationVerified":false]
    }
    private var traceSchema:String {
        switch geometryVersion {
        case nil:return "coscam-N-phase-dispatch-trace-v1"
        case .boundaryAnchoredV2:return "coscam-N-phase-dispatch-trace-v2"
        case .boundaryAnchoredFreshReadbackV3:return "coscam-N-phase-dispatch-trace-v3"
        }
    }
    private func proofObject(_ value:A2GroupFinalObservationProof?)->Any {
        guard let value,let data=try? JSONEncoder().encode(value),
              let object=try? JSONSerialization.jsonObject(with:data) else{return NSNull()}
        return object
    }
    private func rejectionObject<T:Encodable>(_ value:T?)->Any {
        guard let value else{return NSNull()}
        let encoder=JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity:"nonfinite:+infinity",negativeInfinity:"nonfinite:-infinity",nan:"nonfinite:nan")
        guard let data=try? encoder.encode(value),let object=try? JSONSerialization.jsonObject(with:data) else{return NSNull()}
        return object
    }
    private func zip(_ a:Double?,_ b:Double?)->(Double,Double)? {
        guard let a,let b,a.isFinite,b.isFinite else{return nil};return (a,b)
    }
    private func number(_ value:Double?)->Any {value.flatMap{$0.isFinite ? $0:nil} as Any? ?? NSNull()}
    private func timer(_ value:A2PhaseDeadlineExecutor.Evidence?,fire:A2PhaseDeadlineExecutor.FireEvidence?)->[String:Any] {
        ["disposition":value?.disposition.rawValue as Any? ?? NSNull(),
         "delivery":(value?.delivery ?? fire?.delivery)?.rawValue as Any? ?? NSNull(),
         "requestedDeadlineHost":number(value?.requestedDeadlineHost ?? fire?.requestedDeadlineHost),
         "scheduledHost":number(value?.scheduledHost ?? fire?.scheduledHost),
         "actualFireHost":number(value?.fireHost ?? fire?.fireHost),
         "operationStartHost":number(value?.operationStartHost ?? fire?.operationStartHost),
         "operationEndHost":number(value?.operationEndHost),"completedHost":number(value?.completedHost),
         "operationInvoked":value?.operationInvoked as Any? ?? NSNull(),
         "originCancelledAtCompletion":value?.originCancellationRequestedAtCompletion as Any? ?? NSNull(),
         "invalidClockReason":value?.invalidClockReason as Any? ?? NSNull()]
    }
    private func planObject(_ p:A2GroupExecutionPlan)->[String:Any] {
        ["planID":p.planID.uuidString,"selectionID":p.selectionID.uuidString,"ownerID":p.ownerID.uuidString,
         "runID":p.runID.uuidString,"cameraEpoch":p.cameraEpoch.uuidString,"photoID":p.photoID,"preparationEpoch":p.preparationEpoch,"candidate":p.candidate,
         "geometryVersion":p.geometryVersion?.rawValue as Any? ?? NSNull(),
         "finalReadbackHost":number(p.finalReadbackHost),
         "finalReadbackSnapshotID":p.finalReadbackSnapshotID?.uuidString as Any? ?? NSNull(),
         "finalObservationProof":proofObject(p.finalObservationProof),
            "opportunityID":p.opportunityID?.uuidString as Any? ?? NSNull(),
            "cycleIndex":p.cycleIndex as Any? ?? NSNull(),
            "originHost":number(p.originHost),"readbackHost":number(p.readbackHost),"boundaryHost":number(p.boundaryHost),
            "targetHost":number(p.targetHost),"framePeriod":number(p.framePeriod),
            "targetMinusBoundaryMs":number((p.targetHost-p.boundaryHost)*1000),
            "targetMinusPlanningMs":number((p.targetHost-p.originHost)*1000),
            "readbackToBoundaryMs":number((p.boundaryHost-p.readbackHost)*1000),
         "peers":p.peers.map{["role":$0.role,"deviceID":$0.deviceID.uuidString,"generation":$0.generation.uuidString,
                              "clockEpoch":$0.clockEpoch.uuidString,"targetTag":$0.targetTag] as [String:Any]}]
    }
}
