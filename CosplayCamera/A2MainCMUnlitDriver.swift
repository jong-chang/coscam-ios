#if COSCAM_A2_MAIN_CM_UNLIT_DRIVER
import Foundation
import SwiftUI
import UIKit
import Darwin

@MainActor final class A2MainCMUnlitDriver:ObservableObject {
    enum Stage:String {case idle,blocked,reserving,startingCamera,firstIssued,spacing,secondIssued,waitingClosure,finished,unresolved}
    @MainActor final class Wake {
        var task:Task<Void,Never>?
        private(set) var cancelled=false
        func cancel(){cancelled=true;task?.cancel();task=nil}
    }
    @MainActor struct Schedule {
        let now:()->Double
        let later:(@escaping @MainActor ()->Void)->Void
        let wake:(Double,@escaping @MainActor ()->Void)->Wake
        static var live:Self {
            .init(now:{CaptureTiming.now},later:{action in DispatchQueue.main.async{action()}},wake:{host,action in
                let token=Wake()
                token.task=Task { @MainActor [weak token] in
                    let delay=max(0,host-CaptureTiming.now)
                    guard delay.isFinite,delay<=A2MainCMUnlitPolicy.fixed.observationSeconds else{return}
                    do {try await Task.sleep(nanoseconds:UInt64(delay*1_000_000_000))}catch{return}
                    guard let token,!token.cancelled else{return};action()
                }
                return token
            })
        }
    }
    // One driver and one retained real camera/External pair per process. A
    // disappearing view cannot silently deallocate an unresolved physical root.
    static let shared=A2MainCMUnlitDriver()
    @Published private(set) var stage:Stage = .idle
    @Published private(set) var status="発光・撮影なしで2回の準備と終了を確認します"
    @Published private(set) var receiptPath:String?
    private let startup:A2MainCMUnlitStartup?,schedule:Schedule
    private var camera:CameraModel?,flash:ExternalFlash?
    private var reservation:A2MainCMUnlitReservation?,scope:NormalNWarmScope?
    private var firstCall:NormalNWarmCall?,secondCall:NormalNWarmCall?
    private var first:NormalNWarmQualifiedLogicalResult?,second:NormalNWarmQualifiedLogicalResult?
    private var physical:NormalNWarmPhysicalResult?
    private var firstSpent=false,secondSpent=false,stopSpent=false,firstInCall=false,secondInCall=false
    private var startSpent=false,cameraStartupCalled=false,pumpScheduled=false,cancelled=false,outcomeAttempted=false
    private var stopCorrelation:String?,firstDeadline:Double?,secondDeadline:Double?,physicalDeadline:Double?
    private var wake:Wake?,seenEvents=Set<UUID>(),eventNotes:[[String:Any]]=[]
    private var failures:[String]=[],failureStages=Set<String>()
    private var invocationCounts=["begin":0,"next":0,"stop":0]
    private var outcomeSHA:String?,lateReceiptAttempted=false
    private var outcomePhysicalResultID:UUID?
    private var selectingRequestedProfile=false
    init(startup:A2MainCMUnlitStartup?=nil,schedule:Schedule?=nil) {
        self.startup=startup ?? A2MainCMUnlitProcess.current;self.schedule=schedule ?? .live
    }
    @discardableResult func prepare(camera:CameraModel,flash:ExternalFlash)->Bool {
        if let bound=self.camera {return bound === camera && self.flash === flash}
        self.camera=camera;self.flash=flash
        guard let startup,startup.identity.protocolCandidate==A2GroupNormalCandidateIdentity.value,
              startup.identity.pid==getpid(),!startup.existingIntent else {
            stage = .blocked;status="既存の検証記録、または起動識別を確認してください。自動再開しません";return false
        }
        return true
    }
    var canStart:Bool {
        guard !startSpent,!selectingRequestedProfile,stage == .idle,let startup,!startup.existingIntent,
              let camera,let flash,UIApplication.shared.applicationState == .active,
              camera.normalNWarmUnlitRequestedConfigurationMatches,
              flash.nGroupConfigurationRejection==nil,
              case .group(let selection)=flash.nGroupRouteState,
              selection.expectedCount==A2MainCMUnlitPolicy.fixed.expectedPeerCount,
              !camera.shootingSets.selected.isEmpty,camera.shootingSets.current?.id==camera.shootingSets.selected else{return false}
        return true
    }
    var requestedConfigurationStatus:String {
        guard let camera,let flash else{return "カメラの起動前設定を確認中です"}
        if let reason=camera.normalNWarmUnlitSetupRequirement {return reason}
        if let reason=flash.nGroupConfigurationRejection {return reason}
        return camera.normalNWarmUnlitRequestedConfigurationMatches
            ? "要求設定：主1×・Bayer RAW・M1/30・ISO100・手動WB3200 K。実機の読戻しは開始後に確認します"
            : "開始前にM1/30・ISO100・1×の要求設定を選択してください。保存設定や絞りは変更しません"
    }
    var canSelectRequestedProfile:Bool {
        guard !startSpent,!cameraStartupCalled,!selectingRequestedProfile,stage == .idle,
              let camera,let startup,!startup.existingIntent,
              UIApplication.shared.applicationState == .active else{return false}
        return camera.normalNWarmUnlitSetupRequirement==nil
    }
    func selectRequestedProfile() {
        guard canSelectRequestedProfile,let camera else{return}
        selectingRequestedProfile=true;defer{selectingRequestedProfile=false}
        status=camera.stageNormalNWarmUnlitRequestedProfile()
            ? "起動前の要求設定を選びました。実機の対応・読戻しはまだ確認していません"
            : "要求設定を選べません。保存済み条件と起動前状態を確認してください"
    }
    func start() {
        guard canStart else{return};startSpent=true;stage = .reserving
        // The first action never shares the caller's reflection/entry turn.
        schedule.later{[weak self] in self?.reserveAndStartCamera()}
    }
    func cancel(reason:String) {
        guard startSpent,!outcomeAttempted else{return};cancelled=true;addFailure("cancel."+reason)
        enqueuePump()
    }
    func lifecycle(active:Bool) {
        if !active {cancel(reason:"sceneInactive")}else{inspect()}
    }
    func inspect(){enqueuePump()}
    private func addFailure(_ reason:String) {
        if !failures.contains(reason){failures.append(String(reason.prefix(256)))}
    }
    private func reserveAndStartCamera() {
        guard !cancelled else{stage = .unresolved;status="記録の予約前に停止しました。検証は開始していません";return}
        guard !outcomeAttempted,let startup,let camera,let flash,
              case .group(let selection)=flash.nGroupRouteState,
              camera.normalNWarmUnlitRequestedConfigurationMatches,
              flash.nGroupConfigurationRejection==nil,
              camera.shootingSets.current?.id==camera.shootingSets.selected else {
            addFailure("reservationPreconditions");stage = .unresolved;status="開始前の条件が一致しません。再発行しません";return
        }
        do {
            let parameters=["lens":camera.selectedLens.rawValue,"zoom":String(camera.zoom),"format":camera.photoFormat,
                "raw":camera.rawChoice,"mode":String(camera.exposureChoice),"shutter":String(camera.shutter),
                "ISO":String(camera.sensitivity),"requestedAperture":String(camera.aperture),
                "whiteBalance":String(camera.whiteBalanceTemperature),"whiteBalanceAuto":String(camera.whiteBalanceAuto)]
            let value=try A2MainCMUnlitReservation.reserve(startup:startup,selection:selection,
                setID:camera.shootingSets.selected,requestedCamera:parameters,at:schedule.now())
            reservation=value
            try value.consume() // Latched before camera startup or any CM unit call.
            guard !cancelled,UIApplication.shared.applicationState == .active else {
                addFailure("cancelAfterIntent");finishObservation();return
            }
            stage = .startingCamera
            guard !cancelled,UIApplication.shared.applicationState == .active else {
                addFailure("cancelAtCameraStartupPublication");finishObservation();return
            }
            cameraStartupCalled=true
            camera.start(using:flash) // Startup only, before the first unit verb.
            arm(min(value.intent.observationDeadlineHost,value.intent.reservedHost+value.intent.policy.requestSeconds))
            enqueuePump()
        }catch {
            addFailure("intentPersistence."+String(describing:error));stage = .unresolved
            status="開始記録を確認できません。部分記録を残し、再試行しません"
            if reservation != nil {enqueuePump()}
        }
    }
    private func enqueuePump() {
        guard !pumpScheduled else{return};pumpScheduled=true
        schedule.later{[weak self] in
            guard let self else{return};self.pumpScheduled=false;self.pump()
        }
    }
    private func arm(_ host:Double) {
        wake?.cancel();wake=nil
        guard let reservation,host.isFinite else{return}
        let deadline=min(host,reservation.intent.observationDeadlineHost,physicalDeadline ?? .infinity)
        if deadline<=schedule.now(){enqueuePump();return}
        wake=schedule.wake(deadline){[weak self] in self?.enqueuePump()}
    }
    private func pump() {
        guard let reservation,let camera,let flash else{return}
        if let scope {ingest(camera.normalNWarmUnlitEvents(in:scope))}
        if outcomeAttempted {observeLateCompletion();return}
        let host=schedule.now(),intent=reservation.intent
        let observationLimit=min(intent.observationDeadlineHost,physicalDeadline ?? .infinity)
        if let physical {
            if !physical.rootReleasedHost.isFinite || physical.rootReleasedHost>=observationLimit {
                addFailure("physicalReleaseAfterObservationDeadline")
            }
            finishObservation();return
        }
        if host>=observationLimit {
            addFailure("observationDeadline");requestStopIfOwned();finishObservation();return
        }
        if cancelled || !failures.isEmpty {
            if scope != nil {
                requestStopIfOwned();stage = .waitingClosure;status="追加準備を止め、同じ所有状態の終了を確認しています"
                if let scope {ingest(camera.normalNWarmUnlitEvents(in:scope))}
                if physical != nil {finishObservation()}else{arm(intent.observationDeadlineHost)}
            }else if !firstInCall && !secondInCall {finishObservation()}
            return
        }
        switch stage {
        case .startingCamera:
            let startupLimit=min(intent.observationDeadlineHost,intent.reservedHost+intent.policy.requestSeconds)
            guard host<startupLimit else{addFailure("cameraStartupDeadline");finishObservation();return}
            guard camera.normalNWarmUnlitEntryReadiness(using:flash)==nil else {
                arm(min(host+intent.policy.startupPollSeconds,startupLimit));return
            }
            issueFirst()
        case .firstIssued:
            if let first {
                guard let scope,let timing=camera.normalNWarmUnlitTiming(in:scope),timing.scopeID==scope.scopeID,
                      timing.physicalSessionID==first.physical.physicalSessionID,
                      timing.cameraOwnerID==first.physical.cameraOwnerID,timing.cameraEpoch==first.physical.cameraEpoch,
                      timing.ownerID==first.physical.ownerID,timing.physicalLeaseID==first.physical.physicalLeaseID else {
                    addFailure("liveTimingUnavailable");enqueuePump();return
                }
                physicalDeadline=timing.physicalDeadlineHost
                let earliest=max(timing.earliestNextHost,first.closureFinishedHost+intent.policy.spacingSeconds)
                guard earliest<min(timing.ownerIdleDeadlineHost,timing.physicalDeadlineHost,intent.observationDeadlineHost) else {
                    addFailure("noOriginalSuccessorWindow");enqueuePump();return
                }
                stage = .spacing;arm(earliest);enqueuePump()
            }else if host>=(firstDeadline ?? intent.observationDeadlineHost) {
                addFailure("firstQualificationDeadline");enqueuePump()
            }else{arm(firstDeadline ?? intent.observationDeadlineHost)}
        case .spacing:
            guard let scope,let first,let timing=camera.normalNWarmUnlitTiming(in:scope),
                  timing.cameraOwnerID==first.physical.cameraOwnerID,timing.cameraEpoch==first.physical.cameraEpoch,
                  timing.ownerID==first.physical.ownerID,timing.physicalLeaseID==first.physical.physicalLeaseID,
                  host<min(timing.ownerIdleDeadlineHost,timing.physicalDeadlineHost) else {
                addFailure("successorTimingExpired");enqueuePump();return
            }
            guard host>=max(timing.earliestNextHost,first.closureFinishedHost+intent.policy.spacingSeconds) else {
                arm(max(timing.earliestNextHost,first.closureFinishedHost+intent.policy.spacingSeconds));return
            }
            issueSecond(scope:scope,prior:first)
        case .secondIssued:
            if second != nil {requestStopIfOwned();stage = .waitingClosure;arm(intent.observationDeadlineHost);enqueuePump()}
            else if host>=(secondDeadline ?? intent.observationDeadlineHost) {addFailure("secondQualificationDeadline");enqueuePump()}
            else{arm(secondDeadline ?? intent.observationDeadlineHost)}
        case .waitingClosure:
            if physical != nil {finishObservation()}else{arm(intent.observationDeadlineHost)}
        default:break
        }
    }
    private func callback()->(NormalNWarmEvent)->Void {
        {[weak self] _ in self?.enqueuePump()} // Wake-up only; retained producer history is authoritative.
    }
    private func markInvocation(_ name:String,attempt:UUID)throws {
        guard let reservation else{throw A2MainCMUnlitStorageError.invalidIdentity}
        _=try reservation.write(name+"-invocation.json",object:["schema":"coscam-main-cm-unlit-invocation-v1",
            "verb":name,"attemptID":attempt.uuidString,"intentSHA256":reservation.receipt.sha256,
            "decisionHostBeforeCall":schedule.now(),"callOutcomeNotYetKnown":true])
    }
    private func issueFirst() {
        guard !firstSpent,!cancelled,let reservation,let camera,let flash else{return}
        guard UIApplication.shared.applicationState == .active else{cancel(reason:"inactiveBeforeBegin");return}
        firstSpent=true
        do {try markInvocation("begin",attempt:reservation.intent.firstAttemptID)}catch {
            addFailure("beginInvocationPersistence");finishObservation();return
        }
        guard !cancelled,UIApplication.shared.applicationState == .active else{cancel(reason:"inactiveAfterBeginMarker");return}
        firstInCall=true;invocationCounts["begin",default:0]+=1
        let decision=camera.beginNormalNWarmUnlit(using:flash,selection:reservation.intent.selection,
            attempt:reservation.intent.firstAttemptID,events:callback())
        firstInCall=false;stage = .firstIssued
        accept(decision,second:false)
        enqueuePump()
    }
    private func issueSecond(scope:NormalNWarmScope,prior:NormalNWarmQualifiedLogicalResult) {
        guard !secondSpent,!cancelled,let reservation,let camera else{return};secondSpent=true
        guard UIApplication.shared.applicationState == .active else{cancel(reason:"inactiveBeforeNext");return}
        do {try markInvocation("next",attempt:reservation.intent.secondAttemptID)}catch {
            addFailure("nextInvocationPersistence");enqueuePump();return
        }
        guard !cancelled,UIApplication.shared.applicationState == .active else{cancel(reason:"inactiveAfterNextMarker");return}
        secondInCall=true;invocationCounts["next",default:0]+=1
        let decision=camera.prepareNextNormalNWarmUnlit(in:scope,after:prior,attempt:reservation.intent.secondAttemptID,events:callback())
        secondInCall=false;stage = .secondIssued
        accept(decision,second:true)
        enqueuePump()
    }
    private func accept(_ decision:NormalNWarmEntryDecision,second isSecond:Bool) {
        guard let reservation else{return}
        let expected=isSecond ? reservation.intent.secondAttemptID:reservation.intent.firstAttemptID
        func bind(_ value:NormalNWarmScope,_ call:NormalNWarmCall)->Bool {
            guard call.attemptID==expected,value.selection==reservation.intent.selection,
                  call.requestHost.isFinite,call.requestHost>=reservation.intent.reservedHost,
                  call.requestHost<reservation.intent.observationDeadlineHost,
                  value.shootingSetID==reservation.intent.shootingSetID,
                  value.candidate==reservation.intent.code.protocolCandidate,
                  scope==nil || scope === value else{return false}
            scope=value
            if isSecond {secondCall=call;secondDeadline=min(call.requestHost+reservation.intent.policy.requestSeconds,reservation.intent.observationDeadlineHost)}
            else{firstCall=call;firstDeadline=min(call.requestHost+reservation.intent.policy.requestSeconds,reservation.intent.observationDeadlineHost)}
            return true
        }
        switch decision {
        case .accepted(let value,let call):
            if !bind(value,call) || call.runID==nil {addFailure("acceptedIdentityMismatch")}
        case .ownedRejected(let value,let call,let reason):
            if !bind(value,call){addFailure("ownedRejectionIdentityMismatch")}
            addFailure("ownedRejected."+reason)
        case .observing(let value,let call):
            if let value {if !bind(value,call){addFailure("observingIdentityMismatch")}}
            else if call.attemptID != expected {addFailure("observingAttemptMismatch")}
            addFailure("existingIssuanceObserved")
        case .notEntered(let call,let reason),.unresolved(let call,let reason):
            if call.attemptID != expected {addFailure("entryAttemptMismatch")};addFailure("entryUnresolved."+reason)
        case .rejected(let reason):addFailure("entryRejected."+reason)
        }
        if scope==nil,let actual=camera?.inspectNormalNWarmUnlitEntry() {
            // Read the actual retained decision once; never reissue begin or
            // reconstruct ownership from a caller-supplied UUID or disk JSON.
            switch actual {
            case .accepted(let value,let call),.ownedRejected(let value,let call,_):
                if call.attemptID==reservation.intent.firstAttemptID { _=bind(value,call) }
            case .observing(let value,let call):if let value,call.attemptID==expected {_=bind(value,call)}
            default:break
            }
        }
    }
    private func ingest(_ events:[NormalNWarmEvent]) {
        guard let scope,let reservation else{return}
        for event in events where seenEvents.insert(event.eventID).inserted {
            var note:[String:Any]=["eventID":event.eventID.uuidString,"observedByDriverHost":schedule.now()]
            switch event.value {
            case .logicalQualified(let result):
                note["kind"]="logicalQualified";note["runID"]=result.context.runID.uuidString
                let isFirst=result.call.attemptID==reservation.intent.firstAttemptID
                let call=isFirst ? firstCall:secondCall
                if (isFirst ? first != nil:second != nil) {addFailure("duplicateLogicalResult")}
                else if let call,validate(result,call:call,scope:scope) {
                    if isFirst {first=result;physicalDeadline=result.physical.physicalDeadlineHost}
                    else if let first,result.physical==first.physical,
                        result.context.runID != first.context.runID,result.context.photoID != first.context.photoID,
                        result.transportID != first.transportID,result.observerID != first.observerID,result.closureID != first.closureID {second=result}
                    else{addFailure("secondNotFreshSamePhysical")}
                }else{addFailure("logicalIdentityOrReceiptMismatch")}
            case .logicalFailed(let failure),.unresolved(let failure):
                note["kind"]="unresolved";note["stage"]=failure.stage;note["reason"]=failure.reason
                note["failureObservedHost"]=failure.observedHost.isFinite ? failure.observedHost as Any:"nonfinite"
                if let diagnostic=failure.qualificationDiagnostic {
                    let encoder=JSONEncoder()
                    encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity:"nonfinite:+infinity",negativeInfinity:"nonfinite:-infinity",nan:"nonfinite:nan")
                    if let data=try? encoder.encode(diagnostic),let object=try? JSONSerialization.jsonObject(with:data) {
                        note["qualificationDiagnostic"]=object
                    }else{note["qualificationDiagnosticEncoding"]="failed"}
                }
                if failure.scopeID != scope.scopeID {addFailure("failureScopeMismatch")}
                failureStages.insert(failure.stage);addFailure(failure.stage+"."+failure.reason)
            case .retirementObserved(let observation):
                note["kind"]="retirementObserved";note["sequence"]=observation.sequence
            case .physicalCompleted(let result):
                note["kind"]="physicalCompleted";note["resultID"]=result.resultID.uuidString
                guard result.scopeID==scope.scopeID,result.physicalSessionID==scope.physicalSessionID,
                      result.cameraOwnerID==scope.workflow.id,result.cameraEpoch==scope.workflow.epoch,
                      physical==nil || physical === result else{addFailure("physicalIdentityMismatch");eventNotes.append(note);continue}
                physical=result
                if result.stopRequestID != reservation.intent.stopRequestID {addFailure("physicalStopCauseWasNotThisRequest")}
            }
            eventNotes.append(note)
        }
    }
    private func verifyFile(_ url:URL,sha:String)->[String:Any]? {
        guard let bytes=A2MainCMUnlitIO.boundedRead(url,limit:1_048_576),A2MainCMUnlitHash.of(bytes)==sha,
              let object=(try? JSONSerialization.jsonObject(with:bytes)) as? [String:Any] else{return nil}
        return object
    }
    private func validate(_ result:NormalNWarmQualifiedLogicalResult,call:NormalNWarmCall,scope:NormalNWarmScope)->Bool {
        guard let reservation,result.call==call,call.runID==result.context.runID,
              result.context.selectionID==reservation.intent.selection.selectionID,
              result.context.candidate==reservation.intent.code.protocolCandidate,
              result.context.cameraEpoch==scope.workflow.epoch.configuration,
              result.physical.physicalSessionID==scope.physicalSessionID,result.physical.cameraOwnerID==scope.workflow.id,
              result.physical.cameraEpoch==scope.workflow.epoch,result.qualifiedHost<result.context.originalRequestHost+15,
              let raw=verifyFile(result.qualificationURL.deletingLastPathComponent().appendingPathComponent("unlit-preparation.json"),sha:result.rawReceiptSHA256),
              raw["runID"] as? String==result.context.runID.uuidString,(raw["TakeCount"] as? NSNumber)?.intValue==0,
              raw["physicalSessionID"] as? String==scope.physicalSessionID.uuidString,
              raw["cameraOwnerID"] as? String==scope.workflow.id.uuidString,
              (raw["photoID"] as? NSNumber)?.int64Value==result.context.photoID,
              raw["APIEntered"] as? Bool==false,raw["APIReturned"] as? Bool==false,
              raw["savedPhoto"] as? Bool==false,raw["firingEnabled"] as? Bool==false,
              raw["restored"] as? Bool==true,raw["captureRegistryRetired"] as? Bool==true,
              (raw["ownerClaimedRoles"] as? [Any])?.isEmpty==true,
              let qualified=verifyFile(result.qualificationURL,sha:result.qualificationSHA256),
              qualified["scopeID"] as? String==scope.scopeID.uuidString,
              qualified["attemptID"] as? String==call.attemptID.uuidString,
              qualified["callID"] as? String==call.callID.uuidString,
              qualified["runID"] as? String==result.context.runID.uuidString,
              qualified["closureID"] as? String==result.closureID.uuidString,
              qualified["rawReceiptSHA256"] as? String==result.rawReceiptSHA256 else{return false}
        return true
    }
    private func requestStopIfOwned() {
        guard !stopSpent,!firstInCall,!secondInCall,let scope,let camera,let reservation else{return}
        stopSpent=true
        let before=camera.normalNWarmUnlitRetirementObservations(in:scope)
        do {try markInvocation("stop",attempt:reservation.intent.stopRequestID)}catch {addFailure("stopInvocationPersistence")}
        invocationCounts["stop",default:0]+=1
        let decision=camera.stopNormalNWarmUnlit(in:scope,requestID:reservation.intent.stopRequestID,events:callback())
        switch decision {
        case .requested(let id):stopCorrelation=id==reservation.intent.stopRequestID ? "requestedExact":"wrongRequest";if id != reservation.intent.stopRequestID {addFailure("stopIDMismatch")}
        case .observing(let id):stopCorrelation=id==reservation.intent.stopRequestID ? "observingExact":id==nil ? "otherCauseAlreadyStopping":"observingForeignRequest";if id != reservation.intent.stopRequestID {addFailure("stopAlreadyOwnedByOtherCause")}
        case .completed(let result):physical=result;stopCorrelation="alreadyCompleted";if result.stopRequestID != reservation.intent.stopRequestID {addFailure("completedByOtherStopCause")}
        case .rejected(let reason):stopCorrelation="rejected";addFailure("typedStopRejected."+reason)
        }
        let after=camera.normalNWarmUnlitRetirementObservations(in:scope)
        eventNotes.append(["kind":"typedStopReturn","beforeObservationIDs":before.map{$0.observationID.uuidString},
            "afterObservationIDs":after.map{$0.observationID.uuidString},"correlation":stopCorrelation ?? "unknown"])
    }
    private func logicalObject(_ value:NormalNWarmQualifiedLogicalResult)->[String:Any] {
        ["resultID":value.resultID.uuidString,"attemptID":value.call.attemptID.uuidString,"callID":value.call.callID.uuidString,
         "runID":value.context.runID.uuidString,"photoID":value.context.photoID,"transportID":value.transportID.uuidString,
         "observerID":value.observerID.uuidString,"closureID":value.closureID.uuidString,"rawSHA256":value.rawReceiptSHA256,
         "qualificationSHA256":value.qualificationSHA256,"qualificationPath":value.qualificationURL.path,
         "requestHost":value.context.originalRequestHost,"closureFinishedHost":value.closureFinishedHost,"qualifiedHost":value.qualifiedHost,
         "physicalSessionID":value.physical.physicalSessionID.uuidString,"physicalOwnerID":value.physical.ownerID.uuidString,
         "physicalLeaseID":value.physical.physicalLeaseID.uuidString,"cameraOwnerID":value.physical.cameraOwnerID.uuidString,
         "cameraEpoch":["session":value.physical.cameraEpoch.session.uuidString,"device":value.physical.cameraEpoch.device.uuidString,"configuration":value.physical.cameraEpoch.configuration.uuidString],
         "clockEpochs":value.physical.clockEpochs.map(\.uuidString),"physicalDeadlineHost":value.physical.physicalDeadlineHost]
    }
    private func observations()->[[String:Any]] {
        guard let camera,let scope else{return []}
        return camera.normalNWarmUnlitRetirementObservations(in:scope).sorted{$0.sequence<$1.sequence}.map{value in
            var item:[String:Any]=["id":value.observationID.uuidString,"sequence":value.sequence,"host":value.observedHost,
                "physicalSessionID":value.physicalSessionID.uuidString,"cameraOwnerID":value.cameraOwnerID.uuidString]
            switch value.result {case .retired:item["kind"]="retired"
            case .pending(_,let reason):item["kind"]="pending";item["reason"]=reason
            case .blocked(let reason):item["kind"]="blocked";item["reason"]=reason}
            return item
        }
    }
    private func finishObservation() {
        guard !outcomeAttempted,let reservation else{return};outcomeAttempted=true;wake?.cancel();wake=nil
        if let camera,let scope {ingest(camera.normalNWarmUnlitEvents(in:scope))}
        var closed=false
        if let physical,let scope,physicalFilesMatch(physical,scope:scope) {
            closed=true
        }else if physical != nil {addFailure("physicalReceiptMismatch")}
        let success=closed && physical?.twoContextSucceeded==true && failures.isEmpty && !cancelled &&
            first != nil && second != nil && physical?.logicalResultIDs==[first!.resultID,second!.resultID] &&
            physical?.stopRequestID==reservation.intent.stopRequestID
        let history=observations()
        let disposition:String
        if closed {disposition=success ? "twoContextsClosed":"closedFailedUnit"}
        else if failureStages.contains("physical.receiptWriteFailed") {disposition="externalRetirementMayBeObserved_CMReceiptFailedRootHeld"}
        else if failureStages.contains(where:{$0.hasPrefix("postRelease")}) {disposition="postReleaseCompletionUnrecorded"}
        else if failureStages.contains("physical.ownerLost") {disposition="ownerLostPermanentStall"}
        else if history.contains(where:{$0["reason"] as? String=="warmPhysicalUnknownWrite"}) {disposition="unknownWritePermanentStall"}
        else {disposition=scope==nil ? "entryUnresolved":"closureObservationUnresolved"}
        var object:[String:Any]=["schema":"coscam-main-cm-unlit-unit-outcome-v1","intentSHA256":reservation.receipt.sha256,
            "policyDigest":reservation.intent.policyDigest,"protocolCandidate":reservation.intent.code.protocolCandidate,
            "codeImageLCUUID":reservation.intent.code.codeImageLCUUID,"unitSucceeded":success,"physicalCompletionVerified":closed,
            "disposition":disposition,"failures":failures,"cancelled":cancelled,"invocationCounts":invocationCounts,
            "cameraStartupCalled":cameraStartupCalled,"scopeID":scope?.scopeID.uuidString as Any? ?? NSNull(),
            "stopCorrelation":stopCorrelation as Any? ?? NSNull(),"observationDeadlineHost":reservation.intent.observationDeadlineHost,
            "drainedAfterObservationDeadline":schedule.now()>=reservation.intent.observationDeadlineHost,
            "physicalRootReleasedWithinObservationDeadline":physical.map{$0.rootReleasedHost<min(reservation.intent.observationDeadlineHost,physicalDeadline ?? .infinity)} as Any? ?? NSNull(),
            "recordedHost":schedule.now(),"events":eventNotes,"externalRetirementObservations":history,
            "noFiringRoute":true,"newUnitAllowed":false,"dispatchF1Qualified":false]
        object["logicalResults"]=[first,second].compactMap{$0}.map(logicalObject)
        if let physical {object["physicalResult"]=["id":physical.resultID.uuidString,"rawSHA256":physical.rawReceiptSHA256,
            "completionSHA256":physical.completionSHA256,"path":physical.completionURL.path,
            "workflowCompletionHost":physical.workflowCompletionHost,"rootReleasedHost":physical.rootReleasedHost,
            "twoContextSucceeded":physical.twoContextSucceeded,"stopRequestID":physical.stopRequestID?.uuidString as Any? ?? NSNull()] as [String:Any]}
        do {
            outcomeSHA=try reservation.write("unit-outcome.json",object:object)
            outcomePhysicalResultID=physical?.resultID
            receiptPath=reservation.startup.root.appendingPathComponent("unit-outcome.json").path
            if let camera,let scope {for event in camera.normalNWarmUnlitEvents(in:scope) {_=camera.acknowledgeNormalNWarmUnlitEvent(in:scope,eventID:event.eventID)}}
            stage=success ? .finished:.unresolved;status=success ? "2回の準備と所有状態の終了を確認しました（発光・撮影なし）":"結果を記録しました。未解決状態を保持し、自動再開しません"
        }catch {stage = .unresolved;status="結果記録を確認できません。同じ所有状態と部分記録を保持します"}
    }
    private func observeLateCompletion() {
        guard outcomeAttempted,!lateReceiptAttempted,let physical,physical.resultID != outcomePhysicalResultID,
              let reservation,let outcomeSHA else{return}
        lateReceiptAttempted=true
        guard let scope,physicalFilesMatch(physical,scope:scope) else{addFailure("latePhysicalReceiptMismatch");return}
        do {_=try reservation.write("late-physical-observation.json",object:["schema":"coscam-main-cm-unlit-late-observation-v1",
            "unitOutcomeSHA256":outcomeSHA,"physicalResultID":physical.resultID.uuidString,
            "physicalCompletionSHA256":physical.completionSHA256,"path":physical.completionURL.path,
            "unitWasNotRetried":true,"recordedHost":schedule.now()])}catch{addFailure("lateObservationWriteFailed")}
    }
    private func physicalFilesMatch(_ value:NormalNWarmPhysicalResult,scope:NormalNWarmScope)->Bool {
        guard value.scopeID==scope.scopeID,value.physicalSessionID==scope.physicalSessionID,
              value.cameraOwnerID==scope.workflow.id,value.cameraEpoch==scope.workflow.epoch,
              let completion=verifyFile(value.completionURL,sha:value.completionSHA256),
              completion["scopeID"] as? String==scope.scopeID.uuidString,
              completion["physicalSessionID"] as? String==scope.physicalSessionID.uuidString,
              completion["cameraOwnerID"] as? String==scope.workflow.id.uuidString,
              completion["twoContextSucceeded"] as? Bool==value.twoContextSucceeded,
              completion["rawReceiptSHA256"] as? String==value.rawReceiptSHA256,
              let references=completion["qualifiedLogicalResults"] as? [[String:Any]],
              references.map({$0["resultID"] as? String})==value.logicalResultIDs.map({Optional($0.uuidString)}),
              verifyFile(value.completionURL.deletingLastPathComponent().appendingPathComponent("physical-retirement.json"),sha:value.rawReceiptSHA256) != nil else{return false}
        if let stop=value.stopRequestID {return completion["stopRequestID"] as? String==stop.uuidString}
        return completion["stopRequestID"] is NSNull
    }
}
#endif
