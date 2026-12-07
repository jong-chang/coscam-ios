import Foundation

// Engineering-only physical-session/logical-context bridge. There is no
// settings-evidence policy or API here that can enable firing in V17.
@MainActor final class A2GroupWarmKeeper {
    enum Phase:String {case readyForFirstPreparation,logicalActive,retiring,waitingForFreshNumeric,admissionIssued,stopped}
    let physicalSessionID:UUID,selection:A2GroupSelection,coordinator:A2GroupCoordinator
    let firingEnabled:Bool
    private(set) var phase:Phase = .readyForFirstPreparation
    private(set) var activeTransport:A2GroupCaptureTransport?
    private(set) var lastClosure:A2GroupWarmPhotoClosure?
    private(set) var pendingAdmission:A2GroupNextLogicalCaptureAdmission?
    init?(physicalSessionID:UUID,selection:A2GroupSelection,coordinator:A2GroupCoordinator) {
        guard coordinator.captureMode.retainsPhysicalSession,coordinator.warmPhysicalSessionID==physicalSessionID,coordinator.selection==selection,
              coordinator.currentOwnerID != nil,!coordinator.retirementHasUnknown,
              coordinator.phase == .readyForPlanning else{return nil}
        self.physicalSessionID=physicalSessionID;self.selection=selection;self.coordinator=coordinator
        switch coordinator.captureMode {case .cold:return nil;case .warmKeeperNonfiring:firingEnabled=false;case .warmSavedCaptureV1:firingEnabled=true}
    }
    func prepareFirstLogicalCapture(context:A2GroupCaptureContext,safety:any A2GroupCaptureSafetyPort)->A2GroupCaptureTransport? {
        guard phase == .readyForFirstPreparation,context.selectionID==selection.selectionID,
              let transport=coordinator.makeCaptureTransport(context:context,safety:safety) else{return nil}
        activeTransport=transport;phase = .logicalActive;return transport
    }
    @discardableResult func finishUnlitPreparation(camera:any A2GroupLegacyCameraPort,receiptSHA256:String)->Bool {
        guard phase == .logicalActive,let transport=activeTransport,
              let closure=transport.sealUnlitPreparationForTurnover(camera:camera,receiptSHA256:receiptSHA256) else{return false}
        lastClosure=closure;phase = .retiring;return reconcileTurnover()
    }
    @discardableResult func finishSavedPhotoForReuse(camera:any A2GroupLegacyCameraPort,receiptSHA256:String)->Bool {
        guard phase == .logicalActive,let transport=activeTransport,
              let closure=transport.sealSavedPhotoForWarmReuse(camera:camera,receiptSHA256:receiptSHA256) else{return false}
        lastClosure=closure;phase = .retiring;return reconcileTurnover()
    }
    // R28: warm saved logical capture refused at planning before any Take/API; the physical session is kept.
    @discardableResult func finishUnsentRefusalForReuse(camera:any A2GroupLegacyCameraPort,receiptSHA256:String)->Bool {
        guard phase == .logicalActive,firingEnabled,let transport=activeTransport,
              let closure=transport.sealUnsentRefusalForWarmReuse(camera:camera,receiptSHA256:receiptSHA256) else{return false}
        lastClosure=closure;phase = .retiring;return reconcileTurnover()
    }
    @discardableResult func reconcileTurnover()->Bool {
        guard phase == .retiring,let transport=activeTransport,let closure=lastClosure else{return false}
        if coordinator.retirementHasUnknown || transport.cancellationRequested {stop();return false}
        guard coordinator.retireLogicalCaptureForWarmReuse(transport,closure:closure) else{return false}
        activeTransport=nil;phase = .waitingForFreshNumeric;return true
    }
    func admitNextContextResult(_ context:A2GroupCaptureContext)->Result<A2GroupNextAdmissionIssue,A2GroupAdmissionRefusal> {
        let before=phase.rawValue
        guard phase == .waitingForFreshNumeric else {
            var facts=A2GroupAdmissionFacts();facts.label("keeperPhase",before)
            return .failure(.init(observation:.init(runID:context.runID,photoID:context.photoID,selectionID:context.selectionID,candidate:context.candidate,
                outcome:"refused",leaf:"keeperPhase",keeperPhaseBefore:before,keeperPhaseAfter:phase.rawValue,
                lifecycle:"unreached",coordinatorPhaseAfter:coordinator.phase.rawValue,coordinatorFailureAfter:coordinator.failure?.rawValue,
                process:nil,facts:facts,roles:[:],rootReads:[],originalRequestHost:.init(raw:context.originalRequestHost))))
        }
        switch coordinator.issueNextLogicalCaptureAdmissionResult(context:context) {
        case .failure(let error):return .failure(.init(observation:error.observation.withKeeper(before:before,after:phase.rawValue)))
        case .success(let issued):
            pendingAdmission=issued.admission;phase = .admissionIssued
            return .success(.init(admission:issued.admission,observation:issued.observation.withKeeper(before:before,after:phase.rawValue)))
        }
    }
    func admitNextContext(_ context:A2GroupCaptureContext)->A2GroupNextLogicalCaptureAdmission? {
        try? admitNextContextResult(context).get().admission
    }
    func prepareNextLogicalCapture(context:A2GroupCaptureContext,admission:A2GroupNextLogicalCaptureAdmission,
                                   safety:any A2GroupCaptureSafetyPort)->A2GroupCaptureTransport? {
        guard phase == .admissionIssued,pendingAdmission === admission,
              let transport=coordinator.prepareNextLogicalCapture(context:context,admission:admission,safety:safety) else{return nil}
        pendingAdmission=nil;activeTransport=transport;phase = .logicalActive;return transport
    }
    func stop() {
        guard phase != .stopped else{return}
        activeTransport?.cancel();activeTransport=nil;pendingAdmission=nil;phase = .stopped;coordinator.stop()
    }
}
