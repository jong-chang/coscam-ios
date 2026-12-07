import SwiftUI
import CoreBluetooth

// Interoperability facts: Godox Flash GATT profile (FFF0/FEC0), Psub/PWOK,
// local-2017 clock messages and CRC-8/MAXIM frames. Independent COS CAM client;
// no third-party implementation is incorporated. XPro II S authentication was
// observed on hardware; iPhone Test emission was confirmed by the user.
// The shutter link is not hardware exposure synchronization.
// BEGIN A2_NO_PHOTO_UI_LATCH
// UI bookkeeping only: no wire/API authority, no owner resurrection. The real
// adapter must independently prove closed/disconnected before calling finish.
struct A2NoPhotoUILatch {
    struct Binding: Equatable {
        let runID: UUID, sessionID: UUID, tokenID: UUID
        let candidate: String
    }
    enum Phase: String { case idle, closing, blocked, finished }
    private(set) var phase: Phase = .idle
    private(set) var binding: Binding?
    private(set) var terminalReceiptHash: String?
    mutating func begin(_ value: Binding) -> Bool {
        guard !value.candidate.isEmpty, binding != value,
              phase == .idle || phase == .finished else { return false }
        binding=value; terminalReceiptHash=nil; phase = .closing; return true
    }
    @discardableResult mutating func block(_ value: Binding, terminalPersistenceFailed: Bool = false) -> Bool {
        guard binding == value, phase == .closing || phase == .blocked ||
            (phase == .finished && terminalPersistenceFailed) else { return false }
        if terminalPersistenceFailed { terminalReceiptHash=nil }
        phase = .blocked; return true
    }
    func canFinish(_ value: Binding, physicalClose: Bool, configurationCleared: Bool,
                   profileRetired: Bool) -> Bool {
        binding == value && (phase == .closing || phase == .blocked) &&
            physicalClose && configurationCleared && profileRetired
    }
    mutating func finish(_ value: Binding, physicalClose: Bool, configurationCleared: Bool,
                         profileRetired: Bool, durableReceiptHash: String) -> Bool {
        guard canFinish(value, physicalClose:physicalClose, configurationCleared:configurationCleared,
                        profileRetired:profileRetired),
              durableReceiptHash.utf8.count == 64,
              durableReceiptHash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
        terminalReceiptHash=durableReceiptHash; phase = .finished; return true
    }
}
// END A2_NO_PHOTO_UI_LATCH

// BEGIN A2_NO_PHOTO_RECOVERY_SCOPE
// Latest positively issued physical deferral only. Retiring bookkeeping here
// grants no Take/API/camera authority and never clears a foreign run's state.
struct A2NoPhotoRecoveryScope {
    struct Obstruction: Equatable {let binding:A2NoPhotoUILatch.Binding;let reason:String}
    private(set) var acceptedRunID:UUID?
    private(set) var latest:A2NoPhotoUILatch.Binding?
    private(set) var obstruction:Obstruction?
    mutating func adoptAcceptedRun(_ runID:UUID) {
        if acceptedRunID != runID {latest=nil;obstruction=nil}
        acceptedRunID=runID
    }
    // Called only after actual current context/shot/owner issued this token.
    mutating func issued(_ binding:A2NoPhotoUILatch.Binding) {
        acceptedRunID=binding.runID;latest=binding;obstruction=nil
    }
    func matches(_ binding:A2NoPhotoUILatch.Binding)->Bool {
        acceptedRunID == binding.runID && latest == binding
    }
    @discardableResult mutating func obstruct(_ binding:A2NoPhotoUILatch.Binding,reason:String)->Bool {
        guard matches(binding),!reason.isEmpty else {return false}
        obstruction = .init(binding:binding,reason:reason);return true
    }
    @discardableResult mutating func retire(_ binding:A2NoPhotoUILatch.Binding,durableUIReceiptHash:String)->Bool {
        guard matches(binding),durableUIReceiptHash.utf8.count == 64,
              durableUIReceiptHash.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}) else {return false}
        latest=nil;obstruction=nil;return true
    }
}
// END A2_NO_PHOTO_RECOVERY_SCOPE

enum FlashWire {
    static func authenticate(code: String, now: Date = Date(), random: Int = Int.random(in: 1...98)) -> Data? {
        guard code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }), (1...98).contains(random) else { return nil }
        let suffix = Int64(now.timeIntervalSince1970) % 10000
        return Data("\(1000000 - Int64(random * 10000) - suffix),Psub,\(code)".utf8)
    }
    static func clock(_ command: String, now: Date = Date()) -> Data {
        let epoch = Calendar.current.date(from: DateComponents(year: 2017, month: 1, day: 1))!
        return Data("\(Int64(now.timeIntervalSince(epoch) * 1000)),\(command)".utf8)
    }
    static func checksum(_ bytes: [UInt8]) -> UInt8 {
        bytes.reduce(UInt8(0)) { accumulator, byte in
            var value = accumulator ^ byte
            for _ in 0..<8 { value = value & 1 == 0 ? value >> 1 : (value >> 1) ^ 0x8C }
            return value
        }
    }
    static func frame(_ bytes: [UInt8]) -> Data { Data(bytes + [checksum(bytes)]) }
    static func manual(stops: Int) -> Data? {
        guard (0...8).contains(stops) else { return nil }
        // A = 0x0A, Manual = 1; output byte is ten units per stop below full.
        return frame([0xF0, 0xA1, 7, 0x0A, 1, UInt8(stops * 10), 0, 0, 0, 0])
    }
    static let ordinaryFlash = frame([0xF0, 0xA0, 10, 0xFF, 0, 0, 0, 0, 10, 10, 50, 0, 0])
}

#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
// Constructed only in this real controller after fresh exact link checks. It
// is neither a historical disconnect witness nor a camera/clock-quality proof.
struct A2RetainedPairLinkObservation {
    let authority:ObjectIdentifier,session:UUID,primaryGeneration:UUID,secondaryGeneration:UUID
    let primaryOrigin:Double,secondaryOrigin:Double,physicalDeadline:Double,checkedHost:Double
    fileprivate init(authority:A2OrdinaryWriteAuthority,primaryGeneration:UUID,secondaryGeneration:UUID,
        primaryOrigin:Double,secondaryOrigin:Double,physicalDeadline:Double,at host:Double) {
        self.authority=ObjectIdentifier(authority);session=authority.session
        self.primaryGeneration=primaryGeneration;self.secondaryGeneration=secondaryGeneration
        self.primaryOrigin=primaryOrigin;self.secondaryOrigin=secondaryOrigin
        self.physicalDeadline=physicalDeadline;checkedHost=host
    }
}
#endif

// R3: runtime provenance for an attempt rejected before its physical claim.
// This says nothing about global closure. No decoding/factory is exposed.
@MainActor final class A2GroupWarmPreclaimRejection:Error,LocalizedError {
    enum GuardID:String,Sendable {
        case cancelled,existingGroup,candidateInvalid,routeUnavailable,notNSelection,physicalSessionMismatch,selectionMismatch
        case configurationRejected,cameraObservationUnavailable,cameraObservationIncomplete,cameraRequestedHostMismatch
        case cameraDeadline,cameraOwnerMismatch,cameraEpochMismatch,cameraPhysicalMismatch,cameraSelectionMismatch,legacyCameraBusy
    }
    let evidenceID=UUID(),attemptID:UUID,physicalSessionID:UUID,cameraOwnerID:UUID,selectionID:UUID
    let cameraEpoch:QualifiedEpoch,candidate:String,rejectedHost:Double,guardID:GuardID
    let cameraObservationFailure:A2GroupWarmPhysicalObservationFailure?
    let cameraObservationDiagnosticMissingOrMismatched:Bool
    fileprivate weak var issuer:ExternalFlash?
    fileprivate let activityEpoch:UUID,underlying:A2GroupExternalError
    fileprivate var consumed=false
    fileprivate init(issuer:ExternalFlash,activityEpoch:UUID,attemptID:UUID,physicalSessionID:UUID,
        cameraOwnerID:UUID,cameraEpoch:QualifiedEpoch,selectionID:UUID,candidate:String,rejectedHost:Double,
        guardID:GuardID,underlying:A2GroupExternalError,cameraObservationFailure:A2GroupWarmPhysicalObservationFailure?,
        cameraObservationDiagnosticMissingOrMismatched:Bool) {
        self.issuer=issuer;self.activityEpoch=activityEpoch;self.attemptID=attemptID;self.physicalSessionID=physicalSessionID
        self.cameraOwnerID=cameraOwnerID;self.cameraEpoch=cameraEpoch;self.selectionID=selectionID
        self.candidate=candidate;self.rejectedHost=rejectedHost;self.guardID=guardID;self.underlying=underlying
        self.cameraObservationFailure=cameraObservationFailure
        self.cameraObservationDiagnosticMissingOrMismatched=cameraObservationDiagnosticMissingOrMismatched
    }
    nonisolated var errorDescription:String? {
        if guardID == .cameraObservationUnavailable {return "カメラの準備状態を確認できませんでした。撮影せずに停止しました"}
        return underlying.errorDescription
    }
}
@MainActor final class A2GroupWarmPreclaimConflictObservation {
    let observationID=UUID(),rejectionID:UUID,observedHost:Double,legacyWorkObservationID:UUID
    fileprivate weak var issuer:ExternalFlash?
    fileprivate let activityEpoch:UUID
    fileprivate init(issuer:ExternalFlash,activityEpoch:UUID,rejectionID:UUID,observedHost:Double,legacyWorkObservationID:UUID) {
        self.issuer=issuer;self.activityEpoch=activityEpoch;self.rejectionID=rejectionID
        self.observedHost=observedHost;self.legacyWorkObservationID=legacyWorkObservationID
    }
}
private struct A2GroupLegacyExternalWorkObservation {
    let observationID=UUID(),observedHost:Double
}

final class ExternalFlash: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    struct Device: Identifiable { let id: UUID; let name: String; let strength: Int }
    @Published private(set) var devices: [Device] = []
    @Published private(set) var status = "未接続"
    @Published private(set) var scanning = false
    @Published private(set) var connecting = false
    @Published private(set) var connected = false
    @Published private(set) var applying = false
    @Published private(set) var coolingDown = false
    @Published private(set) var appliedStops: Int?
    @Published var stops: Int = {
        let stored = UserDefaults.standard.object(forKey: "flash.powerStops") as? Int ?? 7
        return (0...8).contains(stored) ? stored : 7
    }() {
        didSet { if (0...8).contains(stops) { UserDefaults.standard.set(stops, forKey: "flash.powerStops") }; if stops != oldValue { foregroundSelectionChanged?(.stops(stops)); qualifiedTimingInvalidation?() } }
    }
    @Published var code = "000000"
    @Published var captureEnabled = UserDefaults.standard.object(forKey: "flash.captureEnabled") as? Bool ?? false {
        didSet {
            if captureEnabled != oldValue { clearArmedA2PhaseComparison(); invalidateArmedA2EmissionComparison() }
            UserDefaults.standard.set(captureEnabled, forKey: "flash.captureEnabled")
            foregroundSelectionChanged?(.enabled(captureEnabled))
            if !captureEnabled { cancelCapture() }
        }
    }
    @Published var fixedProfileEnabled = UserDefaults.standard.object(forKey: "flash.fixedProfileEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(fixedProfileEnabled, forKey: "flash.fixedProfileEnabled")
            if fixedProfileEnabled != oldValue { foregroundSelectionChanged?(.fixed(fixedProfileEnabled)) }
            cancelCapture()
        }
    }
    @Published var opticalSyncEnabled = UserDefaults.standard.object(forKey: "flash.opticalSyncEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(opticalSyncEnabled, forKey: "flash.opticalSyncEnabled"); if opticalSyncEnabled != oldValue { foregroundSelectionChanged?(.optical(opticalSyncEnabled)) }; cancelCapture() }
    }
    private(set) var timingAdjustmentRevision = UUID()
    @Published var timingAdjustmentEnabled = UserDefaults.standard.bool(forKey: "flash.timingAdjustmentEnabled") {
        didSet {
            UserDefaults.standard.set(timingAdjustmentEnabled, forKey: "flash.timingAdjustmentEnabled")
            timingAdjustmentRevision = UUID(); cancelCapture()
        }
    }
    @Published var timingCorrectionMilliseconds: Double = {
        let stored = UserDefaults.standard.double(forKey: "flash.timingCorrectionMilliseconds")
        return stored.isFinite && FlashUserTimingPlan.range.contains(stored) ? stored : 0
    }() {
        didSet {
            if timingCorrectionMilliseconds.isFinite, FlashUserTimingPlan.range.contains(timingCorrectionMilliseconds) {
                UserDefaults.standard.set(timingCorrectionMilliseconds, forKey: "flash.timingCorrectionMilliseconds")
            }
            timingAdjustmentRevision = UUID(); cancelCapture()
        }
    }
    @Published var captureWithoutDetection = UserDefaults.standard.bool(forKey: "flash.captureWithoutDetection") {
        didSet { UserDefaults.standard.set(captureWithoutDetection, forKey: "flash.captureWithoutDetection"); timingAdjustmentRevision = UUID(); cancelCapture() }
    }
    @Published var saveUnlitPhotos = UserDefaults.standard.object(forKey: "flash.saveUnlitPhotos") as? Bool ?? true {
        didSet { UserDefaults.standard.set(saveUnlitPhotos, forKey: "flash.saveUnlitPhotos"); if saveUnlitPhotos != oldValue { qualifiedTimingInvalidation?() } }
    }
    var independentCaptureEnabled: Bool { captureWithoutDetection || timingAdjustmentEnabled || !saveUnlitPhotos }
    func resetTimingAdjustment() { timingAdjustmentEnabled = false; timingCorrectionMilliseconds = 0 }
    @Published var captureDelayMilliseconds = 0.0
    @Published var captureAnchor: FlashCaptureAnchor = .preparation
    @Published private(set) var awaitingCapture = false
    private var captureRequest: FlashCaptureRequest?
    private var capturePhotoRecord: FlashPhotoRecord?
    private var captureWork: DispatchWorkItem?
    private var captureExpiry: DispatchWorkItem?
    private weak var timedCapture: (any FlashCaptureCancellation)?
    private var timedFlash: (gate: FlashTimedCapture, record: FlashPhotoRecord)?
    private let logQueue = DispatchQueue(label: "flash.diagnostics")
    @Published private(set) var rememberedName = UserDefaults.standard.string(forKey: "flash.triggerName")
    private var rememberedID: UUID? {
        UserDefaults.standard.string(forKey: "flash.triggerID").flatMap(UUID.init(uuidString:))
    }
    // The ordinary A2 target is independent of the remembered legacy trigger.
    // Selection stores identity only; it never connects or changes flash settings.
    @Published private(set) var ordinaryA2Selected = UserDefaults.standard.bool(forKey: "flash.a2.selected")
    @Published private(set) var ordinaryA2DeviceID = UserDefaults.standard.string(forKey: "flash.a2.deviceID").flatMap(UUID.init(uuidString:))
    @Published private(set) var ordinaryA2Name = UserDefaults.standard.string(forKey: "flash.a2.deviceName")
    @Published private(set) var ordinaryA2Busy = false
    // Capture admission remains closed while a known no-photo recovery is
    // blocked. A passive close wait must not trap Settings navigation.
    var ordinaryA2PresentationBusy: Bool {
        if nGroupBusy {return true}
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        return ordinaryA2Busy && activeNoPhotoLatchPhase != .blocked && activeNoPhotoObstruction == nil
#else
        return ordinaryA2Busy
#endif
    }
    @Published private(set) var ordinaryA2SecondaryDeviceID = UserDefaults.standard.string(forKey: "flash.a2.secondaryDeviceID").flatMap(UUID.init(uuidString:))
    @Published private(set) var ordinaryA2SecondaryName = UserDefaults.standard.string(forKey: "flash.a2.secondaryDeviceName")
    private var a2SecondaryPeer: A2DualPeer?
    // Explicit N route uses its own preference key and never mutates the
    // historical one/two-light selection. Invalid group records do not fall back.
    @Published private(set) var nGroupBusy=false
    private var nGroupRegistry:A2GroupOwnershipRegistry?
    private var nGroupSession:A2GroupExternalSession?
    private var nGroupCoordinator:A2GroupCoordinator?
    private var nGroupTransport:A2GroupCaptureTransport?
    // R23v2 review-1 SF-5: read-only, for the per-Take diagnostics of a cold Take that failed
    // inside beginNGroup. Grants nothing.
    var r23DiagnosticTransport:A2GroupCaptureTransport? {nGroupTransport}
    var r23DiagnosticCoordinator:A2GroupCoordinator? {nGroupCoordinator}
    private var nGroupLegacyContract:A2GroupExternalLegacyContract?
    private var nGroupCameraRetirement:(any A2GroupLegacyCameraPort)?
    private var nGroupRunID:UUID?,nGroupSelected:A2GroupSelection?
    private var nGroupCancelled=false
    private var nGroupCandidate:String?
    private var nGroupRetirementTicket:A2GroupRadioRetirementTicket?
    private var nGroupRetirementPersist:((A2GroupRadioRetirementBinding)->String?)?
    private var nGroupRetirementClosed:((A2GroupRadioRetirementBinding,String)->Void)?
    private var nGroupRetirementBlocked:((A2GroupRadioRetirementBinding,String)->Void)?
    private var nGroupRetirementBlockedDelivered=false
    // V17 physical keeper is separate from every immutable logical session.
    // No production CM physical-owner provider is wired by this bridge.
    private var nGroupWarmPhysicalID:UUID?
    private var nGroupWarmCameraOwnerID:UUID?
    private var nGroupWarmCameraEpoch:QualifiedEpoch?
    private var nGroupWarmCamera:(any A2GroupWarmPhysicalCameraPort)?
    private var nGroupWarmContract:A2GroupWarmPhysicalContract?
    private var nGroupWarmSession:A2GroupWarmExternalSession?
    private var nGroupWarmLastRetirement:[String:Any]?
    private var nGroupWarmReconcileScheduled:UUID?
    private var nGroupWarmRetiredCallback:((UUID)->Void)?
    private var nGroupWarmRetirementObservedCallback:((A2GroupWarmRetirementObservation)->Void)?
    private var nGroupWarmRetirementHistory:[A2GroupWarmRetirementObservation]=[]
    private var nGroupActivityEpoch=UUID(),nGroupLatestPreclaimRejectionID:UUID?
    private var nPrimaryConnectRequestGeneration:UUID?
    private var nPrimaryDidConnectGeneration:UUID?
    private var nLegacyPrimaryWitnesses:[A2GroupLegacyPrimaryWitness]=[]
    private var nLegacyRetirementObstruction:String?
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    private var nLegacyPairWitnesses:[A2ClosingPairWitness]=[]
    private var nLegacyAuthorities:[A2OrdinaryWriteAuthority]=[]
#endif
    @MainActor var nGroupRouteState:A2GroupNormalRouteState {
        switch A2GroupSelectionStore().load() {
        case .invalid:return .invalid("多灯の選択記録を確認できません。選択し直してください。")
        case .group(let e):
            guard e.enabled else{return .legacy}
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            guard continuousOwnerTrialEnabled else{return .invalid("この版では多灯の同期経路を利用できません")}
            guard e.selection.expectedCount>=3 else{return .invalid("多灯を使う場合は3台を選択してください。1〜2台は従来の選択へ戻してください")}
            guard e.selection.expectedCount==3 else{return .invalid("この版で実機確認する多灯は3台です。4台以上は未検証です")}
            return .group(e.selection)
#else
            return .invalid("この版では多灯の同期経路を利用できません")
#endif
        case .disabled,.legacy:return .legacy
        }
    }
    // Explicit N or a malformed new record suppresses legacy auto-connect and
    // capture entries even before the first N shutter has set busy.
    private var nLegacyConnectionAllowed:Bool {
        MainActor.assumeIsolated {if case .legacy=nGroupRouteState {return true};return false}
    }
    @MainActor var nGroupConfigurationRejection:String? {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        guard continuousOwnerTrialEnabled else{return "この版では多灯の同期経路を利用できません"}
        if !captureEnabled {return "外部フラッシュをONにしてください"}
        if !fixedProfileEnabled || !opticalSyncEnabled {return "外部フラッシュの固定設定と光学同期をONにしてください"}
        if stops != 7 {return "この版の多灯撮影は光量M1/128にしてください"}
        // Legacy independent-photo options do not select the N common-plan
        // path or N original/save capability. Live setters still invalidate work.
        return nil
#else
        return "この版では多灯の同期経路を利用できません"
#endif
    }
    @MainActor func nGroupRequestCurrent(runID:UUID,selection:A2GroupSelection)->Bool {
        guard nGroupBusy,!nGroupCancelled,nGroupRunID==runID,nGroupSelected==selection,
              nGroupConfigurationRejection==nil,UIApplication.shared.applicationState == .active,
              case .group(let current)=nGroupRouteState else{return false}
        return current==selection
    }
    @MainActor func nWarmPhysicalCurrent(physicalSessionID:UUID,selection:A2GroupSelection,at host:Double)->Bool {
        nWarmPhysicalCurrentTerms(physicalSessionID:physicalSessionID,selection:selection,at:host).leaf == "passed"
    }
    // Same evaluation and source short-circuit order. The returned terms are
    // descriptive values; no stored observation is an authority input.
    @MainActor func nWarmPhysicalCurrentTerms(physicalSessionID:UUID,selection:A2GroupSelection,at host:Double)->A2GroupWarmPhysicalCurrentTerms {
        var reached:[String:Bool]=[:]
        func check(_ value:Bool,_ name:String)->Bool {reached[name]=value;return value}
        func result(_ leaf:String)->A2GroupWarmPhysicalCurrentTerms {.init(requestedHost:host,leaf:leaf,reached:reached)}
        guard check(host.isFinite,"hostFinite") else{return result("hostFinite")}
        guard check(host>=0,"hostNonnegative") else{return result("hostNonnegative")}
        guard check(nGroupBusy,"groupBusy") else{return result("groupBusy")}
        guard check(!nGroupCancelled,"notCancelled") else{return result("notCancelled")}
        guard check(nGroupWarmPhysicalID==physicalSessionID,"physicalSession") else{return result("physicalSession")}
        guard check(nGroupRunID==nil,"logicalRunClear") else{return result("logicalRunClear")}
        guard check(nGroupSelected==selection,"selection") else{return result("selection")}
        guard check(nGroupConfigurationRejection==nil,"configuration") else{return result("configuration")}
        guard check(UIApplication.shared.applicationState == .active,"foreground") else{return result("foreground")}
        guard case .group(let selected)=nGroupRouteState else {reached["groupRoute"]=false;return result("groupRoute")}
        reached["groupRoute"]=true
        guard check(selected==selection,"routeSelection") else{return result("routeSelection")}
        return result("passed")
    }
    // The stored claim survives inconsistent presentation flags until actual
    // retirement clears it. Busy is deliberately not a proxy for no claim.
    @MainActor func nGroupWarmPhysicalClaimMatches(_ id:UUID)->Bool {nGroupWarmPhysicalID==id}
    @MainActor func nLegacyRetirementObservation(at host:Double)->A2GroupLegacyExternalObservation {
        let referencesClear=radio==nil && a2SecondaryPeer==nil && !a2OfficialTransport.active &&
            a2OrdinaryWriteAuthority==nil && a2OrdinarySessionID==nil && a2OrdinaryShot==nil &&
            a2OrdinarySession==nil && a2UserConfiguration==nil && a2OrdinaryDualRunBinding==nil &&
            a2OpticalCapture==nil && a2OrdinaryProfileLease.active==nil &&
            controlQueue.isEmpty && !controlInFlight && !applying && !awaitingCapture &&
            a2InitialTimeWork==nil && a2LowPowerTimeout==nil && ordinaryA2Discovery==nil
        let localClear=captureRequest==nil && capturePhotoRecord==nil && captureWork==nil &&
            captureExpiry==nil && timedCapture==nil && timedFlash==nil &&
            a2PhaseComparison.active==nil && a2EmissionComparison.active==nil && !a2ClockDiagnosticBusy
        let primaryClear=nLegacyPrimaryWitnesses.allSatisfy(\.observedDisconnected)
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        let pairClear=nLegacyPairWitnesses.allSatisfy(\.pairedDisconnected)
        let authoritiesClear=nLegacyAuthorities.allSatisfy { authority in
            if authority.continuousResearchScope != nil {
                return A2OrdinaryWriteAuthority.continuousColdReadiness(primary:authority.primaryID,secondary:authority.secondaryID)
            }
            let e=authority.evidence
            return authority.phase == .closed && e["writersQuiet"] as? Bool == true &&
                e["accountingIntegrity"] as? Bool == true && e["unknownObservations"] as? Int == 0
        }
        let pairCount=nLegacyPairWitnesses.count
#else
        let pairClear=true,authoritiesClear=true,pairCount=0
#endif
        let obstruction:String?
        if let value=nLegacyRetirementObstruction {obstruction=value}
        else if !referencesClear {obstruction="legacyWriterReferencesNotRetired"}
        else if !localClear {obstruction="legacyCaptureWorkNotRetired"}
        else if !authoritiesClear {obstruction="legacyAuthorityClosureUnverified"}
        else if !primaryClear || !pairClear {obstruction="ownedLegacyDisconnectionPending"}
        else {obstruction=nil}
        return .init(observationID:UUID(),observedHost:host,writerReferencesClear:referencesClear,localCaptureClear:localClear,
            primaryRetirementCount:nLegacyPrimaryWitnesses.count,pairRetirementCount:pairCount,
            allOwnedLinksObservedDisconnected:primaryClear && pairClear,allPriorAuthoritiesKnownClosed:authoritiesClear,
            obstruction:obstruction)
    }
    @MainActor var nGroupCurrentEvidence:[String:Any] {
        if let value=nGroupWarmSession {return value.evidence}
        if let physicalID=nGroupWarmPhysicalID {
            return ["schema":"coscam-N-warm-physical-preparation-v17","physicalSessionID":physicalID.uuidString,
                "expectedCount":nGroupSelected?.expectedCount as Any? ?? NSNull(),"busy":nGroupBusy,
                "cancelled":nGroupCancelled,"coordinatorPhase":nGroupCoordinator?.phase.rawValue as Any? ?? NSNull(),
                "firingEnabled":false,"settingsPolicyClosed":false]
        }
        if let value=nGroupSession {return value.evidence}
        let observation=nLegacyRetirementObservation(at:CaptureTiming.now)
        return ["schema":"coscam-N-external-preparation-v1","runID":nGroupRunID?.uuidString as Any? ?? NSNull(),
            "expectedCount":nGroupSelected?.expectedCount as Any? ?? NSNull(),"busy":nGroupBusy,"cancelled":nGroupCancelled,
            "coordinatorPhase":nGroupCoordinator?.phase.rawValue as Any? ?? NSNull(),
            "coordinatorFailure":nGroupCoordinator?.failure?.rawValue as Any? ?? NSNull(),
            "transportPhase":nGroupTransport?.phase.rawValue as Any? ?? NSNull(),
            "transportFailure":nGroupTransport?.failure as Any? ?? NSNull(),
            "legacyRetirementComplete":observation.complete,"legacyRetirementObstruction":observation.obstruction as Any? ?? NSNull(),
            "reservationHorizonVerified":false]
    }
    // Explicit clock-only entry. CM must eventually provide a genuine physical
    // owner port; a per-photo port or a synthesized positive Bool is insufficient.
    // No settings, Take, camera, or save API is called by this preparation.
    @MainActor private func nRejectWarmPreclaim(_ id:A2GroupWarmPreclaimRejection.GuardID,
        underlying:A2GroupExternalError,attemptID:UUID,physicalSessionID:UUID,candidate:String,
        camera:any A2GroupWarmPhysicalCameraPort,cameraFailure:A2GroupWarmPhysicalObservationFailure?=nil,
        observationRequestedHost:Double?=nil)->A2GroupWarmPreclaimRejection {
        // Same identity getters, order and rejection-clock position as before.
        let cameraOwnerID=camera.cameraOwnerID
        let cameraEpoch=camera.cameraEpoch
        let selectionID=camera.selectionID
        let rejectedHost=CaptureTiming.now
        let matchedFailure:A2GroupWarmPhysicalObservationFailure?
        let missingOrMismatched:Bool
        if id == .cameraObservationUnavailable {
            if let cameraFailure,let requested=observationRequestedHost,
               cameraFailure.matches(requestedHost:requested,physicalSessionID:physicalSessionID,
                    selectionID:selectionID,cameraOwnerID:cameraOwnerID,cameraEpoch:cameraEpoch) {
                matchedFailure=cameraFailure;missingOrMismatched=false
            }else{matchedFailure=nil;missingOrMismatched=true}
        }else{matchedFailure=nil;missingOrMismatched=false}
        let value=A2GroupWarmPreclaimRejection(issuer:self,activityEpoch:nGroupActivityEpoch,attemptID:attemptID,
            physicalSessionID:physicalSessionID,cameraOwnerID:cameraOwnerID,cameraEpoch:cameraEpoch,
            selectionID:selectionID,candidate:candidate,rejectedHost:rejectedHost,guardID:id,underlying:underlying,
            cameraObservationFailure:matchedFailure,cameraObservationDiagnosticMissingOrMismatched:missingOrMismatched)
        nGroupLatestPreclaimRejectionID=value.evidenceID;return value
    }
    // Flat ordinary-authority evidence is produced by the real retained
    // ledger. Missing accounting is unknown, never a clean idle assumption.
    @MainActor private func nLegacyOrdinaryAuthorityEvidenceClosed(_ e:[String:Any])->Bool {
        guard e["schema"] as? String == "coscam-ordinary-write-authority-v2",
              e["phase"] as? String == "closed",e["accountingIntegrity"] as? Bool == true,
              e["unknownObservations"] as? Int == 0,e["writersQuiet"] as? Bool == true,
              let peers=e["peers"] as? [[String:Any]],peers.count==2,
              Set(peers.compactMap{$0["role"] as? String})==Set(["primary","secondary"]),
              let requestTotal=e["requestTotal"] as? Int,requestTotal>=0 else{return false}
        let commands=Set(["sync","initialTime","time","mode","power","take"])
        func sum(_ values:[Int])->Int? {
            var result=0
            for n in values {guard n>=0 else{return nil};let (next,overflow)=result.addingReportingOverflow(n);guard !overflow else{return nil};result=next}
            return result
        }
        var requestedTotals:[Int]=[]
        for peer in peers {
            guard let bound=peer["bound"] as? Bool else{return false}
            if !bound {requestedTotals.append(0);continue}
            guard let generated=peer["generated"] as? [String:Int],Set(generated.keys)==commands,
                  let requested=peer["requested"] as? [String:Int],Set(requested.keys)==commands,
                  let returned=peer["returned"] as? [String:Int],Set(returned.keys)==commands,
                  commands.allSatisfy({requested[$0]==returned[$0]}),
                  let generatedTotal=sum(Array(generated.values)),let requestedTotal=sum(Array(requested.values)),
                  sum(Array(returned.values)) != nil,
                  let discarded=peer["discardedBeforeRequest"] as? Int,discarded>=0,
                  peer["unknown"] as? Int == 0,peer["rejectedGeneratedCapabilities"] as? Int == 0,
                  let accounted=sum([requestedTotal,discarded]),generatedTotal==accounted else{return false}
            requestedTotals.append(requestedTotal)
        }
        return sum(requestedTotals)==requestTotal
    }
    @MainActor private func nLegacyAuthorityWorkClosed(_ authority:A2OrdinaryWriteAuthority)->Bool {
        let value=authority.evidence
        if value["schema"] as? String == "coscam-ordinary-write-authority-v2" {
            return authority.phase == .closed && nLegacyOrdinaryAuthorityEvidenceClosed(value)
        }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        // This genuine pure getter proves the narrow stopped-idle owner has
        // no logical work, unknown/control I/O, ticket or pending API fact.
        // It does not require or assert radio disconnection.
        if authority.continuousResearchScope != nil {return authority.continuousStoppedIdlePairCanRelease}
#endif
        return false
    }
    @MainActor private func nLegacyRetiredAuthorityEvidenceClosed()->Bool {
        guard let value=a2RetiredOrdinaryWriteEvidence else{return true}
        if nLegacyOrdinaryAuthorityEvidenceClosed(value) {return true}
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if value["schema"] as? String == "coscam-continuous-write-authority-v1",
           let owner=value["continuousOwner"] as? [String:Any],let session=owner["sessionID"] as? String,
           let authority=nLegacyAuthorities.first(where:{$0.session.uuidString==session}) {
            return nLegacyAuthorityWorkClosed(authority)
        }
#endif
        return false
    }
    // Shared by actual first-claim admission and preclaim cleanup. An idle
    // connected primary/clock is permitted; pending work and authority are not.
    // There is no release, disconnect, write, or retirement observation here.
    @MainActor private func nLegacyExternalWorkClear()->Bool {
        guard a2OpticalCapture==nil,a2OrdinaryShot==nil,
              a2UserConfiguration==nil,a2OrdinaryProfileLease.active==nil,!awaitingCapture,!applying,
              !controlInFlight,captureRequest==nil,captureWork==nil,captureExpiry==nil,
              !ordinaryA2Busy,!a2ClockDiagnosticBusy,!connecting,!scanning,
              a2OrdinaryWriteAuthority==nil,a2OrdinarySessionID==nil,a2OrdinarySession==nil,a2OrdinaryDualRunBinding==nil,
              a2SecondaryPeer==nil,capturePhotoRecord==nil,timedCapture==nil,timedFlash==nil,
              a2PhaseComparison.active==nil,a2EmissionComparison.active==nil,controlQueue.isEmpty,
              a2InitialTimeWork==nil,a2LowPowerTimeout==nil,ordinaryA2Discovery==nil,
              !a2OfficialTransport.hasPendingWrite,a2OfficialTransport.activeOrdinaryPermit==nil,
              nLegacyRetirementObstruction==nil,nLegacyRetiredAuthorityEvidenceClosed() else{return false}
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        guard nLegacyAuthorities.allSatisfy({nLegacyAuthorityWorkClosed($0)}) else{return false}
#endif
        return true
    }
    // Independent work observation; no preclaim path touched the idle link.
    // This does not assert legacy radio retirement or disconnection.
    @MainActor private func nWarmPreclaimConflictsClear()->A2GroupLegacyExternalWorkObservation? {
        guard !nGroupBusy,!nGroupCancelled,nGroupCoordinator==nil,nGroupSession==nil,nGroupTransport==nil,
              nGroupLegacyContract==nil,nGroupCameraRetirement==nil,nGroupRunID==nil,nGroupSelected==nil,
              nGroupCandidate==nil,nGroupRetirementTicket==nil,nGroupRetirementPersist==nil,
              nGroupRetirementClosed==nil,nGroupRetirementBlocked==nil,!nGroupRetirementBlockedDelivered,
              nGroupWarmPhysicalID==nil,nGroupWarmCameraOwnerID==nil,nGroupWarmCamera==nil,
              nGroupWarmContract==nil,nGroupWarmSession==nil,nGroupWarmReconcileScheduled==nil,
              nGroupWarmRetiredCallback==nil,
              nGroupRegistry?.owners.values.allSatisfy({ owner in
                  [.retired,.replaced].contains(owner.phase) && owner.intent==nil && owner.pendingCount==0 && !owner.hasUnknown
              }) ?? true,nLegacyExternalWorkClear() else{return nil}
        let host=CaptureTiming.now;guard host.isFinite,host>=0 else{return nil}
        return .init(observedHost:host)
    }
    @MainActor private func nWarmPreclaimMatches(_ value:A2GroupWarmPreclaimRejection,
        attemptID:UUID,physicalSessionID:UUID,cameraOwnerID:UUID,cameraEpoch:QualifiedEpoch,
        selectionID:UUID,candidate:String)->Bool {
        value.issuer === self && value.activityEpoch==nGroupActivityEpoch &&
            nGroupLatestPreclaimRejectionID==value.evidenceID && value.attemptID==attemptID &&
            value.physicalSessionID==physicalSessionID && value.cameraOwnerID==cameraOwnerID &&
            value.cameraEpoch==cameraEpoch && value.selectionID==selectionID && value.candidate==candidate &&
            value.rejectedHost.isFinite && value.rejectedHost>=0
    }
    @MainActor func nObserveWarmPreclaimConflict(_ value:A2GroupWarmPreclaimRejection)->A2GroupWarmPreclaimConflictObservation? {
        guard value.issuer === self,!value.consumed,value.activityEpoch==nGroupActivityEpoch,
              nGroupLatestPreclaimRejectionID==value.evidenceID,let legacy=nWarmPreclaimConflictsClear() else{return nil}
        let host=CaptureTiming.now
        guard host.isFinite,host>=value.rejectedHost,host>=legacy.observedHost else{return nil}
        return .init(issuer:self,activityEpoch:nGroupActivityEpoch,rejectionID:value.evidenceID,
            observedHost:host,legacyWorkObservationID:legacy.observationID)
    }
    @MainActor func nConsumeWarmPreclaimRejection(_ value:A2GroupWarmPreclaimRejection,
        observation:A2GroupWarmPreclaimConflictObservation,attemptID:UUID,physicalSessionID:UUID,
        cameraOwnerID:UUID,cameraEpoch:QualifiedEpoch,selectionID:UUID,candidate:String)->Bool {
        guard !value.consumed,nWarmPreclaimMatches(value,attemptID:attemptID,physicalSessionID:physicalSessionID,
                cameraOwnerID:cameraOwnerID,cameraEpoch:cameraEpoch,selectionID:selectionID,candidate:candidate),
              observation.issuer === self,observation.activityEpoch==nGroupActivityEpoch,
              observation.rejectionID==value.evidenceID,observation.observedHost>=value.rejectedHost,
              let fresh=nWarmPreclaimConflictsClear(),fresh.observedHost>=observation.observedHost else{return false}
        value.consumed=true;return true
    }
    @MainActor func nWarmPreclaimClosureCurrent(_ value:A2GroupWarmPreclaimRejection,attemptID:UUID,
        physicalSessionID:UUID,cameraOwnerID:UUID,cameraEpoch:QualifiedEpoch,selectionID:UUID,candidate:String)->Bool {
        value.consumed && nWarmPreclaimMatches(value,attemptID:attemptID,physicalSessionID:physicalSessionID,
            cameraOwnerID:cameraOwnerID,cameraEpoch:cameraEpoch,selectionID:selectionID,candidate:candidate) &&
            nWarmPreclaimConflictsClear() != nil
    }
    @MainActor func beginNGroupWarmKeeper(physicalSessionID:UUID,attemptID:UUID=UUID(),
        candidate:String="coscam-N-warm-keeper-unlit-v17",camera:any A2GroupWarmPhysicalCameraPort,
        mode:A2GroupCaptureMode = .warmKeeperNonfiring,
        onRetired:((UUID)->Void)?=nil,
        onRetirementObserved:((A2GroupWarmRetirementObservation)->Void)?=nil) async throws -> A2GroupWarmExternalSession {
        @MainActor func reject(_ id:A2GroupWarmPreclaimRejection.GuardID,_ error:A2GroupExternalError,
            cameraFailure:A2GroupWarmPhysicalObservationFailure?=nil,requestedHost:Double?=nil)->A2GroupWarmPreclaimRejection {
            nRejectWarmPreclaim(id,underlying:error,attemptID:attemptID,physicalSessionID:physicalSessionID,candidate:candidate,
                camera:camera,cameraFailure:cameraFailure,observationRequestedHost:requestedHost)
        }
        switch mode {
        case .cold:throw reject(.configurationRejected,.legacyCameraBusy)
        case .warmKeeperNonfiring,.warmSavedCaptureV1:break
        }
        if Task.isCancelled {throw reject(.cancelled,.cancelled)}
        guard !nGroupBusy,nGroupCoordinator==nil,nGroupSession==nil,nGroupWarmPhysicalID==nil else {throw reject(.existingGroup,.existingGroup)}
        guard !candidate.isEmpty,candidate.utf8.count<=128 else{throw reject(.candidateInvalid,.invalidSelection)}
        guard case .group(let selected)=nGroupRouteState else{throw reject(.routeUnavailable,.invalidSelection)}
        guard selected.expectedCount>2 else{throw reject(.notNSelection,.invalidSelection)}
        guard camera.physicalSessionID==physicalSessionID else{throw reject(.physicalSessionMismatch,.invalidSelection)}
        guard camera.selectionID==selected.selectionID else{throw reject(.selectionMismatch,.invalidSelection)}
        let requested=CaptureTiming.now
        let preparationDeadline=requested+15
        guard nGroupConfigurationRejection==nil else{throw reject(.configurationRejected,.legacyCameraBusy)}
        let observed:A2GroupWarmPhysicalCameraObservation
        switch camera.observePhysicalOwnershipResult(at:requested) {
        case .success(let value):observed=value
        case .failure(let value):
            // Immediate value copy on this same synchronous MainActor stack;
            // no await, reobserve, mutable slot or new diagnostic identity.
            throw reject(.cameraObservationUnavailable,.legacyCameraBusy,cameraFailure:value,requestedHost:requested)
        }
        guard observed.complete else{throw reject(.cameraObservationIncomplete,.legacyCameraBusy)}
        guard observed.requestedHost==requested else{throw reject(.cameraRequestedHostMismatch,.legacyCameraBusy)}
        guard observed.decisionHost<preparationDeadline else{throw reject(.cameraDeadline,.legacyCameraBusy)}
        guard observed.cameraOwnerID==camera.cameraOwnerID else{throw reject(.cameraOwnerMismatch,.legacyCameraBusy)}
        guard observed.cameraEpoch==camera.cameraEpoch else{throw reject(.cameraEpochMismatch,.legacyCameraBusy)}
        guard observed.physicalSessionID==physicalSessionID else{throw reject(.cameraPhysicalMismatch,.legacyCameraBusy)}
        guard observed.selectionID==selected.selectionID else{throw reject(.cameraSelectionMismatch,.legacyCameraBusy)}
        guard nLegacyExternalWorkClear() else {throw reject(.legacyCameraBusy,.legacyCameraBusy)}
        if Task.isCancelled {throw reject(.cancelled,.cancelled)}
        nGroupActivityEpoch=UUID();nGroupLatestPreclaimRejectionID=nil
        nGroupBusy=true;nGroupWarmPhysicalID=physicalSessionID;nGroupSelected=selected;nGroupCancelled=false
        nGroupCandidate=candidate;nGroupWarmCamera=camera;nGroupWarmCameraOwnerID=observed.cameraOwnerID
        nGroupWarmCameraEpoch=observed.cameraEpoch
        nGroupWarmRetiredCallback=onRetired
        nGroupWarmRetirementObservedCallback=onRetirementObserved
        nGroupWarmRetirementHistory=[]
        nGroupWarmLastRetirement=nil
        status=mode == .warmSavedCaptureV1 ? "\(selected.expectedCount)灯の撮影用継続接続を準備中":"\(selected.expectedCount)灯の継続接続を発光なしで準備中"
        reconnectOnResume=false
        do {
            var retirementCalls=0
            guard camera.performLegacyRadioRetirement({
                retirementCalls+=1
                if retirementCalls==1 {release(invalidateCapture:false)}
            }),retirementCalls==1 else {throw A2GroupExternalError.legacyCameraBusy}
            while !nLegacyRetirementObservation(at:CaptureTiming.now).complete {
                try nCheckWarmPreparationCurrent(physicalSessionID:physicalSessionID,selection:selected,
                    camera:camera,cameraOwnerID:observed.cameraOwnerID,deadline:preparationDeadline)
                if nLegacyRetirementObstruction != nil {throw A2GroupExternalError.legacyRetirementUnverified}
                try await Task.sleep(for:.milliseconds(10))
            }
            try nCheckWarmPreparationCurrent(physicalSessionID:physicalSessionID,selection:selected,
                camera:camera,cameraOwnerID:observed.cameraOwnerID,deadline:preparationDeadline)
            if nGroupRegistry==nil {nGroupRegistry=try A2GroupOwnershipRegistry()}
            guard let registry=nGroupRegistry else {throw A2GroupExternalError.groupClockUnavailable}
            let contract=A2GroupWarmPhysicalContract(flash:self,camera:camera,physicalSessionID:physicalSessionID,
                selection:selected,cameraOwnerID:observed.cameraOwnerID)
            let coordinator=A2GroupCoordinator(store:A2GroupSelectionStore(),registry:registry,factory:A2GroupLiveLaneFactory(),
                legacyRetirement:contract,now:{CaptureTiming.now},automaticIdlePause:true,captureMode:mode,
                warmPhysicalSessionID:physicalSessionID)
            nGroupWarmContract=contract;nGroupCoordinator=coordinator
            nObserveWarmCoordinator(coordinator,physicalSessionID:physicalSessionID)
            try coordinator.startCapturePreparation(candidate:candidate)
            while coordinator.phase != .readyForPlanning {
                try nCheckWarmPreparationCurrent(physicalSessionID:physicalSessionID,selection:selected,
                    camera:camera,cameraOwnerID:observed.cameraOwnerID,deadline:preparationDeadline)
                guard ![.failed,.stopped,.quarantined,.paused].contains(coordinator.phase) else {throw A2GroupExternalError.groupClockUnavailable}
                try await Task.sleep(for:.milliseconds(5))
            }
            try nCheckWarmPreparationCurrent(physicalSessionID:physicalSessionID,selection:selected,
                camera:camera,cameraOwnerID:observed.cameraOwnerID,deadline:preparationDeadline)
            guard let snapshot=coordinator.planningSnapshot() else {throw A2GroupExternalError.groupClockUnavailable}
            let value=A2GroupWarmExternalSession(physicalSessionID:physicalSessionID,selection:selected,candidate:candidate,
                coordinator:coordinator,initialPlanningSnapshot:snapshot,retirement:contract)
            nGroupWarmSession=value
            switch mode {
            case .cold:break
            case .warmKeeperNonfiring:status="\(selected.expectedCount)灯の継続接続を確認（発光なし）"
            case .warmSavedCaptureV1:status="\(selected.expectedCount)灯の撮影用継続接続を確認"
            }
            return value
        }catch {
            _=stopNGroupWarmKeeper(physicalSessionID:physicalSessionID)
            status=(error as? LocalizedError)?.errorDescription ?? "継続接続の準備を停止しました"
            throw error
        }
    }
    @MainActor private func nCheckWarmPreparationCurrent(physicalSessionID:UUID,selection:A2GroupSelection,
        camera:any A2GroupWarmPhysicalCameraPort,cameraOwnerID:UUID,deadline:Double) throws {
        if Task.isCancelled || nGroupCancelled {throw A2GroupExternalError.cancelled}
        let host=CaptureTiming.now
        guard host<deadline else {throw A2GroupExternalError.deadline}
        guard nWarmPhysicalCurrent(physicalSessionID:physicalSessionID,selection:selection,at:host),
              camera.physicalSessionID==physicalSessionID,camera.selectionID==selection.selectionID,
              let observed=camera.observePhysicalOwnership(at:host),observed.complete,observed.requestedHost==host,
              observed.decisionHost<deadline,
              nWarmPhysicalCurrent(physicalSessionID:physicalSessionID,selection:selection,at:observed.decisionHost),
              observed.physicalSessionID==physicalSessionID,observed.selectionID==selection.selectionID,
              observed.cameraOwnerID==cameraOwnerID,observed.cameraOwnerID==camera.cameraOwnerID,
              observed.cameraEpoch==camera.cameraEpoch else {throw A2GroupExternalError.requestChanged}
    }
    @MainActor var nGroupWarmRetirementEvidence:[String:Any]? {nGroupWarmLastRetirement}
    // No reconciliation, queue read, callback or state transition in this getter.
    @MainActor var nGroupWarmRetirementObservations:[A2GroupWarmRetirementObservation] {nGroupWarmRetirementHistory}
    @MainActor private func nRecordWarmRetirementResult(_ result:A2GroupWarmPhysicalRetirementResult,
        physicalSessionID:UUID,selectionID:UUID,cameraOwnerID:UUID,cameraEpoch:QualifiedEpoch)->A2GroupWarmPhysicalRetirementResult {
        let observation=A2GroupWarmRetirementObservation(observationID:UUID(),sequence:nGroupWarmRetirementHistory.count+1,
            physicalSessionID:physicalSessionID,selectionID:selectionID,cameraOwnerID:cameraOwnerID,
            cameraEpoch:cameraEpoch,observedHost:CaptureTiming.now,result:result)
        nGroupWarmRetirementHistory.append(observation)
        // Store before any callback. Async notification cannot re-enter the
        // effectful reconcile halfway through its actual retirement transition.
        if let callback=nGroupWarmRetirementObservedCallback {
            Task { @MainActor in callback(observation) }
        }
        return result
    }
    @MainActor private func nObserveWarmCoordinator(_ coordinator:A2GroupCoordinator,physicalSessionID:UUID) {
        guard nGroupCoordinator === coordinator,nGroupWarmPhysicalID==physicalSessionID else{return}
        coordinator.onChanged={ [weak self,weak coordinator] in
            guard let self,let coordinator,self.nGroupCoordinator === coordinator,
                  self.nGroupWarmPhysicalID==physicalSessionID,
                  [.stopping,.stopped,.failed,.quarantined].contains(coordinator.phase) else{return}
            let identity=coordinator.retirementIdentity
            guard self.nGroupWarmReconcileScheduled != identity else{return}
            self.nGroupWarmReconcileScheduled=identity
            Task { @MainActor [weak self,weak coordinator] in
                guard let self else{return}
                defer {if self.nGroupWarmReconcileScheduled==identity {self.nGroupWarmReconcileScheduled=nil}}
                guard let coordinator,self.nGroupCoordinator === coordinator,
                      self.nGroupWarmPhysicalID==physicalSessionID,
                      [.stopping,.stopped,.failed,.quarantined].contains(coordinator.phase) else{return}
                self.nGroupCancelled=true
                _=self.reconcileNGroupWarmKeeperRetirement(physicalSessionID:physicalSessionID)
            }
        }
    }
    @MainActor @discardableResult func stopNGroupWarmKeeper(physicalSessionID:UUID)->A2GroupWarmPhysicalRetirementResult {
        guard nGroupWarmPhysicalID==physicalSessionID,nGroupBusy else {return .blocked("foreignWarmPhysicalSession")}
        nGroupCancelled=true
        if let coordinator=nGroupCoordinator {
            nObserveWarmCoordinator(coordinator,physicalSessionID:physicalSessionID)
            coordinator.stop()
        }
        return reconcileNGroupWarmKeeperRetirement(physicalSessionID:physicalSessionID)
    }
    @MainActor func reconcileNGroupWarmKeeperRetirement(physicalSessionID:UUID)->A2GroupWarmPhysicalRetirementResult {
        guard nGroupWarmPhysicalID==physicalSessionID,nGroupBusy,let selected=nGroupSelected,let camera=nGroupWarmCamera,
              let cameraOwnerID=nGroupWarmCameraOwnerID,let cameraEpoch=nGroupWarmCameraEpoch else {
            return .blocked("foreignWarmPhysicalSession")
        }
        // Capture immutable lineage before reconciliation can clear the claim
        // and invoke onRetired, which can release the CM root synchronously.
        let selectionID=selected.selectionID
        @MainActor func recordedResult(_ result:A2GroupWarmPhysicalRetirementResult)->A2GroupWarmPhysicalRetirementResult {
            nRecordWarmRetirementResult(result,physicalSessionID:physicalSessionID,selectionID:selectionID,
                cameraOwnerID:cameraOwnerID,cameraEpoch:cameraEpoch)
        }
        guard nGroupCancelled else {return recordedResult(.pending(physicalSessionID,"warmPhysicalStopNotRequested"))}
        nGroupCoordinator?.reconcileRadioRetirement()
        var neverStarted:A2GroupWarmNeverStartedRetirementObservation?
        if let coordinator=nGroupCoordinator {
            guard !coordinator.retirementHasUnknown else {return recordedResult(.blocked("warmPhysicalUnknownWrite"))}
            guard !coordinator.retirementPendingWork else {return recordedResult(.pending(physicalSessionID,"warmPhysicalPendingWork"))}
            if let observed=coordinator.warmNeverStartedRetirementObservation() {
                guard observed.coordinatorID==coordinator.retirementIdentity,observed.physicalSessionID==physicalSessionID,
                      observed.selectionID.map({$0==selected.selectionID}) ?? true else {
                    return recordedResult(.blocked("foreignWarmNeverStartedObservation"))
                }
                neverStarted=observed
            }else {
                guard nGroupWarmContract?.retired==true,[.stopped,.failed].contains(coordinator.phase) else {
                    return recordedResult(.pending(physicalSessionID,"warmPhysicalDisconnectionPending"))
                }
            }
        }
        let host=CaptureTiming.now
        guard neverStarted.map({host >= $0.observedHost}) ?? true else {return recordedResult(.pending(physicalSessionID,"warmPhysicalRetirementHostOrdering"))}
        guard let terminal=camera.observePhysicalRetirement(at:host),terminal.complete,terminal.requestedHost==host,
              terminal.physicalSessionID==physicalSessionID,terminal.selectionID==selected.selectionID,
              terminal.cameraOwnerID==nGroupWarmCameraOwnerID,terminal.cameraOwnerID==camera.cameraOwnerID,
              terminal.cameraEpoch==camera.cameraEpoch else {return recordedResult(.pending(physicalSessionID,"warmPhysicalCameraTerminalUnverified"))}
        let legacy=nLegacyRetirementObservation(at:terminal.decisionHost)
        guard legacy.complete else {return recordedResult(.pending(physicalSessionID,legacy.obstruction ?? "legacyRetirementUnverified"))}
        guard nGroupRunID==nil,nGroupSession==nil,nGroupTransport==nil else {return recordedResult(.blocked("mixedColdWarmPhysicalState"))}
        nGroupWarmLastRetirement=["schema":"coscam-N-warm-physical-retired-v17","physicalSessionID":physicalSessionID.uuidString,
            "selectionID":selected.selectionID.uuidString,"requestedHost":terminal.requestedHost,
            "sampledHost":terminal.sampledHost,"completedHost":terminal.completedHost,"decisionHost":terminal.decisionHost,
            "cameraObservationID":terminal.observationID.uuidString,
            "cameraOwnerID":terminal.cameraOwnerID.uuidString,"legacyObservationID":legacy.observationID.uuidString,
            "exactNDisconnectionCount":nGroupWarmContract?.disconnections.count ?? 0,"firingEnabled":false,
            "knownNeverStarted":neverStarted != nil,"neverStartedObservedHost":neverStarted?.observedHost as Any? ?? NSNull(),
            "coordinatorID":nGroupCoordinator?.retirementIdentity.uuidString as Any? ?? NSNull()]
        nGroupCoordinator?.onChanged=nil
        nGroupWarmReconcileScheduled=nil
        let retiredCallback=nGroupWarmRetiredCallback;nGroupWarmRetiredCallback=nil
        nGroupWarmSession=nil;nGroupWarmContract=nil;nGroupWarmCamera=nil;nGroupWarmCameraOwnerID=nil;nGroupWarmCameraEpoch=nil;nGroupWarmPhysicalID=nil
        nGroupCoordinator=nil;nGroupSelected=nil;nGroupCandidate=nil;nGroupCancelled=false;nGroupBusy=false
        let result=recordedResult(.retired(physicalSessionID))
        nGroupWarmRetirementObservedCallback=nil
        retiredCallback?(physicalSessionID)
        return result
    }
    @MainActor func beginNGroup(context:A2GroupCaptureContext,safety:any A2GroupCaptureSafetyPort,
                               cameraRetirement:any A2GroupLegacyCameraPort,
                               power:A2GroupPowerLevel,fireDelayMs:UInt32=0,roleFireDelayMs:[UInt32]?=nil) async throws -> A2GroupExternalSession {
        guard !nGroupBusy,nGroupCoordinator==nil,nGroupSession==nil else {throw A2GroupExternalError.existingGroup}
        guard context.valid,case .group(let selected)=nGroupRouteState,
              selected.selectionID==context.selectionID,selected.expectedCount>2 else {throw A2GroupExternalError.invalidSelection}
        let host=CaptureTiming.now
        guard host>=context.originalRequestHost,host<context.originalRequestHost+15,
              nGroupConfigurationRejection==nil,
              cameraRetirement.legacyCaptureWorkClear(at:host),a2OpticalCapture==nil,
              a2OrdinaryShot==nil,a2UserConfiguration==nil,a2OrdinaryProfileLease.active==nil,
              !awaitingCapture,!applying,!controlInFlight,captureRequest==nil,
              captureWork==nil,captureExpiry==nil,!ordinaryA2Busy,!a2ClockDiagnosticBusy else {throw A2GroupExternalError.legacyCameraBusy}
        nGroupActivityEpoch=UUID();nGroupLatestPreclaimRejectionID=nil
        nGroupBusy=true;nGroupRunID=context.runID;nGroupSelected=selected;nGroupCancelled=false;nGroupCandidate=context.candidate
        nGroupCameraRetirement=cameraRetirement
        status="\(selected.expectedCount)灯の接続を準備中"
        // Existing release closes the genuine legacy ledger and retains exact
        // disconnect witnesses. A new UUID/delegate removal is not the proof.
        reconnectOnResume=false
        var retirementCalls=0
        guard cameraRetirement.performLegacyRadioRetirement({
            retirementCalls+=1
            if retirementCalls==1 {release(invalidateCapture:false)}
        }),retirementCalls==1 else {throw A2GroupExternalError.legacyCameraBusy}
        do {
            while !nLegacyRetirementObservation(at:CaptureTiming.now).complete {
                try nCheckPreparationCurrent(context,selection:selected,camera:cameraRetirement)
                if nLegacyRetirementObstruction != nil {throw A2GroupExternalError.legacyRetirementUnverified}
                try await Task.sleep(for:.milliseconds(10))
            }
            try nCheckPreparationCurrent(context,selection:selected,camera:cameraRetirement)
            if nGroupRegistry==nil {nGroupRegistry=try A2GroupOwnershipRegistry()}
            guard let registry=nGroupRegistry else {throw A2GroupExternalError.groupClockUnavailable}
            let retirement=A2GroupExternalLegacyContract(flash:self,camera:cameraRetirement,selection:selected,runID:context.runID)
            let coordinator=A2GroupCoordinator(store:A2GroupSelectionStore(),registry:registry,factory:A2GroupLiveLaneFactory(),
                legacyRetirement:retirement,now:{CaptureTiming.now},automaticIdlePause:true)
            nGroupLegacyContract=retirement;nGroupCoordinator=coordinator
            try coordinator.startCapturePreparation(candidate:context.candidate)
            while coordinator.phase != .readyForPlanning {
                try nCheckPreparationCurrent(context,selection:selected,camera:cameraRetirement)
                guard ![.failed,.stopped,.quarantined,.paused].contains(coordinator.phase) else {throw A2GroupExternalError.groupClockUnavailable}
                try await Task.sleep(for:.milliseconds(5))
            }
            guard let snapshot=coordinator.planningSnapshot(),
                  let transport=coordinator.makeCaptureTransport(context:context,safety:safety) else {throw A2GroupExternalError.groupClockUnavailable}
            nGroupTransport=transport
            guard transport.prepareSettings(power:power,fireDelayMs:fireDelayMs,roleFireDelayMs:roleFireDelayMs) else {throw A2GroupExternalError.settingsUnacknowledged}
            while transport.phase == .settings {
                try nCheckPreparationCurrent(context,selection:selected,camera:cameraRetirement)
                transport.processSettings()
                try await Task.sleep(for:.milliseconds(2))
            }
            guard transport.settingsReady else {throw A2GroupExternalError.settingsUnacknowledged}
            let session=A2GroupExternalSession(context:context,selection:selected,coordinator:coordinator,
                transport:transport,initialPlanningSnapshot:snapshot,retirement:retirement)
            nGroupSession=session;status="\(selected.expectedCount)灯の撮影設定を確認"
            return session
        }catch {
            nGroupTransport?.cancel();nGroupCoordinator?.stop()
            // Root must restore/retire its real camera acquisition before
            // finishNGroup may release the UI/exclusive selection state.
            status=(error as? LocalizedError)?.errorDescription ?? "多灯の準備を停止しました"
            throw error
        }
    }
    @MainActor private func nCheckPreparationCurrent(_ context:A2GroupCaptureContext,selection:A2GroupSelection,
                                                    camera:any A2GroupLegacyCameraPort) throws {
        if Task.isCancelled || nGroupCancelled {throw A2GroupExternalError.cancelled}
        guard nGroupRequestCurrent(runID:context.runID,selection:selection),
              camera.legacyCaptureWorkClear(at:CaptureTiming.now) else {throw A2GroupExternalError.requestChanged}
        guard CaptureTiming.now<context.originalRequestHost+15 else {throw A2GroupExternalError.deadline}
    }
    @MainActor func cancelNGroup(runID:UUID?=nil) {
        if let physicalID=nGroupWarmPhysicalID {
            guard runID==nil else{return}
            _=stopNGroupWarmKeeper(physicalSessionID:physicalID);return
        }
        guard nGroupBusy,runID==nil || nGroupRunID==runID else{return}
        nGroupCancelled=true;nGroupTransport?.cancel();nGroupCoordinator?.stop()
    }
    @MainActor func finishNGroup(runID:UUID,savedPhotoProof:A2GroupSaveProof?=nil,
        persistTerminal:@escaping(A2GroupRadioRetirementBinding)->String?,
        onRetired:@escaping(A2GroupRadioRetirementBinding,String)->Void,
        onBlocked:@escaping(A2GroupRadioRetirementBinding,String)->Void)->A2GroupRadioRetirementResult {
        guard nGroupBusy,nGroupRunID==runID,let camera=nGroupCameraRetirement,
              let selected=nGroupSelected,let candidate=nGroupCandidate else{return .blocked("foreignNGroupRetirement")}
        if nGroupRetirementTicket != nil {return reconcileNGroupRadioRetirement(deliver:false)}
        // No N coordinator means no owned N changed callback to await. Preserve
        // the legacy obstruction explicitly instead of promising auto-recovery.
        if nGroupCoordinator==nil,!nLegacyRetirementObservation(at:CaptureTiming.now).complete {
            return .blocked("legacyRadioRetirementUnobservedWithoutNCoordinator")
        }
        guard camera.groupCaptureWorkClear(runID:runID,at:CaptureTiming.now) else{return .blocked("NGroupCameraTerminalUnverified")}
        let transport=nGroupTransport
        let unknown=transport?.hasUnknownWrites == true || nGroupCoordinator?.retirementHasUnknown == true
        let savedComplete:Bool
        if let proof=savedPhotoProof,let transport,let plan=transport.plan {
            savedComplete=proof.complete && proof.runID==runID && proof.planID==plan.planID &&
                proof.photoID==plan.photoID && proof.candidate==candidate && transport.phase == .finished
        }else {savedComplete=false}
        let empty=(transport?.requestedRoles.isEmpty ?? true) && (transport?.returnedRoles.isEmpty ?? true) &&
            (transport?.ownerClaimedRoles.isEmpty ?? true)
        // Actual camera terminal is the source of these restoration facts.
        // The transport still proves zero claims/requests/API and no unknowns.
        let knownUnsent = !unknown && empty && (transport.map {
            $0.closeUnsentAfterRestoration(runID:runID,cameraRestored:true,captureRegistryRetired:true)
        } ?? true)
        guard let kind=A2GroupRadioRetirementTicket.photoKind(requested:transport?.requestedRoles ?? [],
            returned:transport?.returnedRoles ?? [],claimed:transport?.ownerClaimedRoles ?? [],
            expected:selected.roleSet,hasUnknown:unknown,savedComplete:savedComplete,knownUnsent:knownUnsent) else {
            return .blocked("NGroupPhotoOrZeroTakeTerminalUnverified")
        }
        let binding=A2GroupRadioRetirementBinding(runID:runID,selectionID:selected.selectionID,candidate:candidate,
            coordinatorID:nGroupCoordinator?.retirementIdentity,ownerID:nGroupCoordinator?.currentOwnerID,kind:kind)
        nGroupRetirementTicket=A2GroupRadioRetirementTicket(binding:binding)
        nGroupRetirementPersist=persistTerminal;nGroupRetirementClosed=onRetired
        nGroupRetirementBlocked=onBlocked;nGroupRetirementBlockedDelivered=false
        if let coordinator=nGroupCoordinator {
            coordinator.onChanged={ [weak self,weak coordinator] in
                // Defer delivery until the initiating synchronous call has
                // returned and CM has installed its exact pending binding.
                Task { @MainActor [weak self,weak coordinator] in
                    guard let self,let coordinator,self.nGroupCoordinator === coordinator else{return}
                    _=self.reconcileNGroupRadioRetirement(deliver:true)
                }
            }
        }
        nGroupTransport?.cancel();nGroupCoordinator?.stop()
        return reconcileNGroupRadioRetirement(deliver:false)
    }
    @MainActor private func reconcileNGroupRadioRetirement(deliver:Bool)->A2GroupRadioRetirementResult {
        guard let ticket=nGroupRetirementTicket,let camera=nGroupCameraRetirement,
              let runID=nGroupRunID,let selected=nGroupSelected,let candidate=nGroupCandidate else {
            return .blocked("missingNGroupRetirement")
        }
        nGroupCoordinator?.reconcileRadioRetirement()
        let observed=A2GroupRadioRetirementBinding(runID:runID,selectionID:selected.selectionID,candidate:candidate,
            coordinatorID:nGroupCoordinator?.retirementIdentity,ownerID:nGroupCoordinator?.currentOwnerID,kind:ticket.binding.kind)
        let unknown=nGroupTransport?.hasUnknownWrites == true || nGroupCoordinator?.retirementHasUnknown == true
        let retired:Bool
        if let coordinator=nGroupCoordinator {
            retired=nGroupLegacyContract?.retired==true && [.stopped,.failed].contains(coordinator.phase)
        }else {retired=nLegacyRetirementObservation(at:CaptureTiming.now).complete}
        let result=ticket.reconcile(observed:observed,hasUnknown:unknown,
            cameraClosed:camera.groupCaptureWorkClear(runID:runID,at:CaptureTiming.now),
            pendingWork:nGroupCoordinator?.retirementPendingWork == true,actualRadiosRetired:retired,
            persist:{[weak self] in self?.nGroupRetirementPersist?(ticket.binding)})
        switch result {
        case .retired(let binding,let hash):
            let callback=nGroupRetirementClosed
            nGroupCoordinator?.onChanged=nil
            nGroupSession=nil;nGroupCoordinator=nil;nGroupTransport=nil;nGroupLegacyContract=nil
            nGroupCameraRetirement=nil;nGroupRunID=nil;nGroupSelected=nil;nGroupCancelled=false;nGroupCandidate=nil
            nGroupRetirementTicket=nil;nGroupRetirementPersist=nil;nGroupRetirementClosed=nil
            nGroupRetirementBlocked=nil;nGroupRetirementBlockedDelivered=false;nGroupBusy=false
            status="未接続"
            if deliver {callback?(binding,hash)}
        case .pending:
            status=ticket.binding.kind == .savedPhoto ? "写真は保存済みです。フラッシュ接続の終了を待っています":"撮影は中止済みです。フラッシュ接続の終了を待っています"
        case .blocked(let reason):
            status="接続終了を照合できません（\(reason)）。写真・ログを保持し、追加撮影を停止しています"
            if deliver,!nGroupRetirementBlockedDelivered {
                nGroupRetirementBlockedDelivered=true;nGroupRetirementBlocked?(ticket.binding,reason)
            }
        }
        return result
    }

    // AR isolated research candidate: a bounded pair owns callbacks, not a shot.
    // One second after verified finalization is an experiment schedule, not
    // a recharge measurement. The original 15s/512 limits remain authoritative.
#if COSCAM_A2_BOUNDED_SESSION_TRIAL || COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    private let a2OrdinaryTrialSpacingSeconds: Double? = 1.0
#else
    private let a2OrdinaryTrialSpacingSeconds: Double? = nil
#endif
    var boundedOrdinarySessionTrialEnabled: Bool { a2OrdinaryTrialSpacingSeconds != nil }
    @MainActor var verificationPresetSessionActive: Bool { nGroupBusy || a2OrdinarySessionID != nil || a2UserConfiguration != nil }
    private var a2OrdinarySessionID: UUID?
    private var a2OrdinaryWriteAuthority: A2OrdinaryWriteAuthority?
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    static var continuousCandidateIdentity:String {A2ContinuousCandidateIdentity.value}
    var continuousOwnerTrialEnabled:Bool {true}
    private var a2ContinuousIdleWork:DispatchWorkItem?
    private var a2ContinuousIdleTimerID:UUID?
    private var a2NoPhotoUILatch=A2NoPhotoUILatch()
    private var a2NoPhotoRecoveryScope=A2NoPhotoRecoveryScope()
    private var activeNoPhotoObstruction:A2NoPhotoRecoveryScope.Obstruction? {
        guard let value=a2NoPhotoRecoveryScope.obstruction,a2NoPhotoRecoveryScope.matches(value.binding) else {return nil}
        return value
    }
    private var activeNoPhotoLatchPhase:A2NoPhotoUILatch.Phase? {
        guard let binding=a2NoPhotoUILatch.binding,a2NoPhotoRecoveryScope.matches(binding) else {return nil}
        return a2NoPhotoUILatch.phase
    }
    private func rejectNoPhotoProfileTerminal(runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral,reason:String) {
        let binding=noPhotoUIBinding(runID:runID,token:token)
        guard a2NoPhotoRecoveryScope.obstruct(binding,reason:reason) else {return}
        _=a2NoPhotoUILatch.block(binding,terminalPersistenceFailed:true)
        ordinaryA2Busy=true;objectWillChange.send()
    }
    func continuousRejectKnownNoPhotoProfileTerminal(runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral,reason:String) {
        rejectNoPhotoProfileTerminal(runID:runID,token:token,reason:reason)
    }
    func continuousNoPhotoObstructionEvidence(runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral)->[String:Any]? {
        let binding=noPhotoUIBinding(runID:runID,token:token)
        guard a2NoPhotoRecoveryScope.matches(binding),let value=activeNoPhotoObstruction,value.binding == binding else {return nil}
        return ["runID":binding.runID.uuidString,"sessionID":binding.sessionID.uuidString,
            "tokenID":binding.tokenID.uuidString,"candidate":binding.candidate,"reason":value.reason]
    }
    @discardableResult func continuousAcknowledgeNoPhotoUICommit(runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral,
        durableUIReceiptHash:String)->Bool {
        let binding=noPhotoUIBinding(runID:runID,token:token)
        guard a2NoPhotoRecoveryScope.matches(binding),a2NoPhotoUILatch.binding == binding,
              a2NoPhotoUILatch.phase == .finished else {return false}
        return a2NoPhotoRecoveryScope.retire(binding,durableUIReceiptHash:durableUIReceiptHash)
    }
    private func noPhotoUIBinding(runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral)->A2NoPhotoUILatch.Binding {
        .init(runID:runID,sessionID:token.sessionID,tokenID:token.id,candidate:Self.continuousCandidateIdentity)
    }
    var ordinaryA2NoPhotoRecoveryMessage:String? {
        if activeNoPhotoObstruction != nil {
            return "前の撮影の終了状態を照合できません。写真・ログを保持し、COSCAMを完全に終了して開き直してください"
        }
        guard activeNoPhotoLatchPhase == .blocked else {return nil}
        return "前の撮影の接続終了・保存履歴を確認中です。設定画面は閉じられます"
    }
    private func cancelContinuousIdleTimer() {
        a2ContinuousIdleTimerID=nil
        a2ContinuousIdleWork?.cancel();a2ContinuousIdleWork=nil
    }
    private func armContinuousIdleTimer(_ authority:A2OrdinaryWriteAuthority) {
        cancelContinuousIdleTimer()
        guard a2OrdinaryWriteAuthority===authority,let deadline=authority.continuousIdleDeadline else {return}
        let token=UUID();a2ContinuousIdleTimerID=token
        scheduleContinuousIdleTimer(authority,deadline:deadline,token:token,earlyRearmsRemaining:1)
    }
    private func scheduleContinuousIdleTimer(_ authority:A2OrdinaryWriteAuthority,deadline:Double,token:UUID,
        earlyRearmsRemaining:Int) {
        guard a2ContinuousIdleTimerID==token,a2OrdinaryWriteAuthority===authority else {return}
        let now=CaptureTiming.now,remaining=deadline-now
        guard deadline.isFinite,now.isFinite,remaining.isFinite else {
            authority.close(reason:"invalidIdleTimerClock",at:now);release(invalidateCapture:false);return
        }
        // Positive minimum avoids a zero-delay loop at Double/DispatchTime
        // rounding boundaries. This changes scheduling only, never the owner's
        // absolute deadline or any budget. There is at most ONE early rearm.
        let delay=max(0.001,remaining)
        let work=DispatchWorkItem { [weak self,weak authority] in
            guard let self,let authority,self.a2ContinuousIdleTimerID==token,
                  self.a2OrdinaryWriteAuthority===authority else {return}
            self.a2ContinuousIdleWork=nil
            let fired=CaptureTiming.now
            authority.continuousTick(at:fired)
            // Numeric processing or another terminal observation may already
            // have closed/quarantined the owner before this callback. Terminal
            // state clears the local link even though its idle deadline is nil.
            if !authority.continuousLeaseLive {self.release(invalidateCapture:false);return}
            if authority.continuousClockOnlyParked,authority.continuousIdleDeadline != deadline {
                // One transition to the ORIGINAL physical deadline; no new idle
                // interval or maintenance quota, no transport/clock bootstrap.
                self.armContinuousIdleTimer(authority);return
            }
            guard authority.continuousIdleDeadline==deadline else {
                // A real new intent must have invalidated this token first.
                // A still-live same-token inconsistency cannot silently retain
                // a link, create a new deadline, or mutate global camera work.
                authority.close(reason:"idleTimerLiveDeadlineMismatch",at:fired)
                self.release(invalidateCapture:false);return
            }
            if fired.isFinite,fired<deadline,earlyRearmsRemaining>0 {
                self.scheduleContinuousIdleTimer(authority,deadline:deadline,token:token,
                    earlyRearmsRemaining:earlyRearmsRemaining-1)
            } else {
                // A second early/no-progress callback or inconsistent clock is
                // terminal local cleanup, never an unbounded timer retry or a
                // new lease. No photo, write, Sync, or reconnect is attempted.
                authority.close(reason:"idleTimerEarlyRearmExhausted",at:fired)
                self.release(invalidateCapture:false)
            }
        }
        a2ContinuousIdleWork=work
        DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:work)
    }
    func continuousIntentDeadline(runID:UUID)->Double? {a2OrdinaryWriteAuthority?.continuousIntentDeadline(runID:runID)}
    func continuousSpacingReady(runID:UUID,at host:Double)->Bool {a2OrdinaryWriteAuthority?.continuousSpacingReady(runID:runID,at:host) == true}
    func bindContinuousPreparedShot(runID:UUID,proof:A2ContinuousPreparationProof)->Bool {
        dispatchPrecondition(condition:.onQueue(.main))
        guard proof.runID==runID,a2UserConfiguration?.runID==runID,
              let authority=a2OrdinaryWriteAuthority,let peer=a2SecondaryPeer,
              a2OrdinaryPairIdentityCurrent else {return false}
        if let radio {drainA2OfficialTransport(radio)}
        peer.continuousDrainOnce()
        guard let primary=a2OfficialTransport.numericAdoptionSnapshot,let secondary=peer.continuousNumericSnapshot,
              let shot=authority.sealContinuousBootstrap(primary:primary,secondary:secondary,
                primaryACK:a2LowPower.ready(connection:connectionGeneration),secondaryACK:peer.continuousSettingsAcknowledged,
                proof:proof,at:CaptureTiming.now),
              let p=authority.continuousRoleProjection(.primary),let s=authority.continuousRoleProjection(.secondary),
              a2OfficialTransport.markContinuousOwnerGoverned(sessionID:shot.sessionID,generation:connectionGeneration),
              peer.continuousEnableOwnerGovernance(),a2OfficialTransport.installContinuousProjection(p),
              peer.installContinuousProjection(s),a2OfficialTransport.beginOrdinaryShot(shot.primaryPermit,at:CaptureTiming.now),
              peer.beginOrdinaryShot(shot.secondaryPermit,at:CaptureTiming.now) else {return false}
        a2OrdinaryShot=shot;return true
    }
    private func continuousAuthority(runID:UUID)->A2OrdinaryWriteAuthority? {
        if let current=a2OrdinaryWriteAuthority,current.continuousOwnsRun(runID) {return current}
        return A2OrdinaryWriteAuthority.continuousAuthority(runID:runID)
    }
    func continuousAPIFactStatus(runID:UUID)->A2ContinuousAPIFactStatus {continuousAuthority(runID:runID)?.continuousAPIFactStatus(runID:runID) ?? .notIssued}
    func continuousReceiveAPIFact(_ fact:PhysicalAPIInvocationCapability.Fact) {A2OrdinaryWriteAuthority.continuousReceiveRetainedAPIFact(fact)}
    func prepareContinuousFinish(runID:UUID,proof:A2ContinuousCompletionProof)->A2ContinuousFinishDraft? {continuousAuthority(runID:runID)?.prepareContinuousFinish(runID:runID,proof:proof)}
    func commitContinuousFinish(_ draft:A2ContinuousFinishDraft,proof:A2ContinuousCompletionProof)->A2ContinuousFinishResult {
        guard let authority=continuousAuthority(runID:proof.runID) else {return .init(photoSucceeded:proof.outcome.verified,leaseEligible:false,knownClosed:false,pendingAPIFact:false,reason:"ownerRetiredBeforeCompletion")}
        let result=authority.commitContinuousFinish(draft,proof:proof)
        if a2OrdinaryWriteAuthority===authority,let shot=a2OrdinaryShot,shot.runID==proof.runID {
            _=a2OfficialTransport.finishOrdinaryShot(shot.primaryPermit,success:result.photoSucceeded)
            _=a2SecondaryPeer?.finishOrdinaryShot(shot.secondaryPermit,success:result.photoSucceeded)
        }
        if result.knownClosed {
            if a2OrdinaryWriteAuthority===authority {release()}
            else {authority.continuousReevaluateClosedIfWritersRetired()}
        }
        if result.leaseEligible {
            a2OpticalCapture=nil;a2OrdinaryShot=nil;a2UserConfiguration=nil;a2OrdinaryDualRunBinding=nil;ordinaryA2Busy=false
            armContinuousIdleTimer(authority)
        }
        return result
    }
    func continuousRejectUnentered(runID:UUID,proof:A2ContinuousUnenteredProof)->Bool {
        dispatchPrecondition(condition:.onQueue(.main))
        guard let authority=continuousAuthority(runID:runID) else {return false}
        guard authority.continuousRejectUnentered(runID:runID,proof:proof) else {
            // A partial/nonmatching accepted intent must not keep writers alive.
            // A historical proof must never tear down another current intent.
            if a2OrdinaryWriteAuthority===authority,authority.continuousHasPendingIntent(runID:runID) {
                authority.close(reason:"unenteredIntentProofRejected",at:CaptureTiming.now);release(invalidateCapture:false)
            } else {authority.continuousReevaluateClosedIfWritersRetired()}
            return false
        }
        guard a2OrdinaryWriteAuthority===authority else {
            authority.continuousReevaluateClosedIfWritersRetired();return true
        }
        if authority.continuousColdUnenteredClaimRetired {
            // Retire only fields allocated by this never-entered cold begin;
            // no shared connection, camera, registry, or foreign busy is cleared.
            a2RetiredOrdinaryWriteEvidence=authority.evidence
            a2OrdinaryWriteAuthority=nil;a2OrdinarySessionID=nil
            if a2OrdinaryDualRunBinding?.runID==runID {a2OrdinaryDualRunBinding=nil}
            a2ReusingOrdinarySession=false
        } else if authority.continuousIdleDeadline != nil,a2OrdinaryPairIdentityCurrent {
            // Only the exact run-local state is retired. The actual camera did
            // not enter this intent; its new readiness is checked next time.
            if a2OrdinaryDualRunBinding?.runID==runID {a2OrdinaryDualRunBinding=nil}
            if a2UserConfiguration?.runID==runID {a2UserConfiguration=nil;ordinaryA2Busy=false}
            a2ReusingOrdinarySession=false
            armContinuousIdleTimer(authority)
        } else {release(invalidateCapture:false)} // Closed/expired or lost local pair: no camera mutation or resurrection.
        return true
    }
    func continuousAbortBeforeRole(runID:UUID,proof:A2ContinuousAbortProof)->Bool {
        guard let authority=continuousAuthority(runID:runID) else {return false}
        guard authority.continuousAbortBeforeRole(runID:runID,proof:proof) else {
            // Cleanup failure cannot leave active physical writers until the
            // long lease timer. Close without clearing risk or photo facts;
            // release preserves an already-started acquisition and callbacks.
            authority.close(reason:"continuousAbortProofRejected",at:CaptureTiming.now)
            if a2OrdinaryWriteAuthority===authority {release()}
            else {authority.continuousReevaluateClosedIfWritersRetired()}
            return false
        }
        if authority.continuousLeaseLive {
            a2OpticalCapture=nil;a2OrdinaryShot=nil;a2UserConfiguration=nil;a2OrdinaryDualRunBinding=nil;ordinaryA2Busy=false
            armContinuousIdleTimer(authority)
        } else if a2OrdinaryWriteAuthority===authority {
            // The positive abort proof already joined restored camera state,
            // zero current-intent Take/API and durable receipts. Retire radio
            // writers/witnesses without invalidating that same cleanup owner.
            release(invalidateCapture:false)
        }
        else {authority.continuousReevaluateClosedIfWritersRetired()}
        return true
    }
    func continuousNoPhotoCloseDeferral(_ context: A2OpticalCapture,
        workflowOwner: QualifiedWorkOwner, at host: Double) -> PhysicalOwner.NoPhotoCloseDeferral? {
        dispatchPrecondition(condition:.onQueue(.main))
        guard a2UserConfiguration?.runID == context.runID, a2OpticalCapture === context,
              let shot=a2OrdinaryShot, shot.runID == context.runID,
              a2OrdinaryPairIdentityCurrent, let peer=a2SecondaryPeer,
              !controlInFlight, controlQueue.isEmpty, !applying, !awaitingCapture,
              a2LowPower.ready(connection:connectionGeneration), peer.continuousSettingsAcknowledged,
              a2OfficialTransport.activeOrdinaryPermit == shot.primaryPermit,
              peer.activeOrdinaryPermit == shot.secondaryPermit,
              a2OfficialTransport.statistics.takeWrites == shot.baseline.primaryPermits,
              a2OrdinaryPrimaryRequests == shot.baseline.primaryRequests,
              peer.cumulativeTakePermitCount == shot.baseline.secondaryPermits,
              peer.cumulativeTakeRequestCount == shot.baseline.secondaryRequests,
              context.cancelledBeforeAPI, !context.acquisitionStarted, !context.acquisitionPending,
              context.savedAssetID == nil, !context.takeSent, context.takeWriteRequestedHost == nil,
              let dual=context.dualTakeEvidence, dual.devices.count == 2,
              dual.originHost == nil, dual.targetHost == nil, dual.sentCount == 0,
              dual.devices.allSatisfy({ !$0.sent && $0.requestedHost == nil && $0.returnedHost == nil && $0.evaluation == nil }),
              let authority=a2OrdinaryWriteAuthority else { return nil }
        guard let token=authority.continuousNoPhotoCloseDeferral(runID: context.runID,
            workflowOwner: workflowOwner, at: host) else {return nil}
        a2NoPhotoRecoveryScope.issued(noPhotoUIBinding(runID:context.runID,token:token))
        // Freeze current writers synchronously; retain only physical close and
        // known no-photo cancellation until durable restoration proof exists.
        cancelContinuousIdleTimer()
        ordinaryA2DiscoveryTimeout?.cancel();ordinaryA2DiscoveryTimeout=nil
        central?.stopScan();scanning=false;scanRequested=false;reconnectRequested=false
        peer.pauseForKnownNoPhotoCleanup()
        return token
    }
    func continuousAbortDeferredNoPhoto(runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral,
        proof:A2ContinuousAbortProof)->Bool {
        let binding=noPhotoUIBinding(runID:runID,token:token)
        guard a2NoPhotoRecoveryScope.matches(binding) else {return false}
        guard let authority=a2OrdinaryWriteAuthority,authority.session==token.sessionID,
              authority.continuousConsumeNoPhotoClose(token,runID:runID,proof:proof) else {
            release();return false
        }
        guard a2NoPhotoUILatch.begin(noPhotoUIBinding(runID:runID,token:token)) else {
            // A conflicting/consumed latch cannot grant cleanup. Keep capture
            // closed, but never trap Settings navigation behind a busy spinner.
            _=a2NoPhotoRecoveryScope.obstruct(binding,reason:"noPhotoUILatchBindingConflict")
            release(invalidateCapture:false,preservingOrdinaryBusy:true);return false
        }
        release(invalidateCapture:false,preservingOrdinaryBusy:true)
        return true
    }
    func finishKnownNoPhotoOrdinaryProfile(_ permit:A2OrdinaryProfilePermit,
        runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral,proof:A2ContinuousAbortProof,
        durableResultAndOutcome:Bool,restored:Bool)->Bool {
        dispatchPrecondition(condition:.onQueue(.main))
        guard a2NoPhotoRecoveryScope.matches(noPhotoUIBinding(runID:runID,token:token)) else {return false}
        guard permit.runID == runID,token.runID == runID,proof.runID == runID,
              proof.noAPIStarted,proof.resultSaved,proof.ordinaryOutcomeSaved,proof.cleanup.verified,
              durableResultAndOutcome,restored,
              continuousNoPhotoUIRecoveryPending(runID:runID,token:token),
              let authority=continuousAuthority(runID:runID),authority.session == token.sessionID,
              authority.continuousAPIFactStatus(runID:runID) == .notIssued,
              a2OrdinaryProfileLease.active == permit else {
            rejectNoPhotoProfileTerminal(runID:runID,token:token,reason:"knownNoPhotoProfileTerminalUnverified");return false
        }
        guard a2OrdinaryProfileLease.finish(permit,durable:true,restored:true) else {
            rejectNoPhotoProfileTerminal(runID:runID,token:token,reason:"knownNoPhotoProfileTerminalRejected");return false
        }
        return true
    }
    func continuousDeferredNoPhotoColdReady(runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral)->Bool {
        continuousAuthority(runID:runID)?.continuousNoPhotoColdReady(token,runID:runID) == true
    }
    func continuousDeferredNoPhotoClosingEvidence(runID:UUID)->[[String:Any]] {
        continuousAuthority(runID:runID)?.continuousNoPhotoClosingEvidence ?? []
    }
    func continuousCanFinishNoPhotoUI(runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral)->Bool {
        dispatchPrecondition(condition:.onQueue(.main))
        guard activeNoPhotoObstruction == nil,
              continuousNoPhotoUIRecoveryPending(runID:runID,token:token) else {return false}
        return a2NoPhotoUILatch.canFinish(noPhotoUIBinding(runID:runID,token:token),
            physicalClose:continuousDeferredNoPhotoColdReady(runID:runID,token:token),
            configurationCleared:a2UserConfiguration == nil && a2OrdinaryWriteAuthority == nil,
            profileRetired:a2OrdinaryProfileLease.active == nil)
    }
    func continuousNoPhotoUIRecoveryPending(runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral)->Bool {
        let binding=noPhotoUIBinding(runID:runID,token:token)
        return a2NoPhotoRecoveryScope.matches(binding) && a2NoPhotoUILatch.binding == binding &&
            (a2NoPhotoUILatch.phase == .closing || a2NoPhotoUILatch.phase == .blocked)
    }
    // A durable closure receipt proves restored camera/zero Take/API and the
    // actual cut. This consumes no shot authority. A later UI commit receipt is
    // written synchronously by CameraModel before it releases its normal gate.
    func continuousFinishNoPhotoUI(runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral,
        durableClosureHash:String) -> Bool {
        guard continuousCanFinishNoPhotoUI(runID:runID,token:token),
              a2NoPhotoUILatch.finish(noPhotoUIBinding(runID:runID,token:token),
                physicalClose:continuousDeferredNoPhotoColdReady(runID:runID,token:token),
                configurationCleared:a2UserConfiguration == nil && a2OrdinaryWriteAuthority == nil,
                profileRetired:a2OrdinaryProfileLease.active == nil,durableReceiptHash:durableClosureHash) else {return false}
        ordinaryA2Busy=false;objectWillChange.send();return true
    }
    func continuousMarkNoPhotoUIBlocked(runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral,
        terminalPersistenceFailed:Bool=false) {
        guard a2NoPhotoRecoveryScope.matches(noPhotoUIBinding(runID:runID,token:token)),
              a2NoPhotoUILatch.block(noPhotoUIBinding(runID:runID,token:token),
            terminalPersistenceFailed:terminalPersistenceFailed) else {return}
        // Preserve capture admission independently of a passive close wait.
        ordinaryA2Busy=true;objectWillChange.send()
    }
    func continuousAbandonNoPhotoDeferral(runID:UUID,token:PhysicalOwner.NoPhotoCloseDeferral) {
        let binding=noPhotoUIBinding(runID:runID,token:token)
        guard a2NoPhotoRecoveryScope.matches(binding) else {return}
        // UI bookkeeping survives even if the retained authority cannot be
        // found. It grants no new I/O and is checked before that lookup.
        if a2NoPhotoUILatch.binding == noPhotoUIBinding(runID:runID,token:token) {
            // Consumption already closed and retired the physical writers. Do
            // not lose the exact-run latch just because release cleared current.
            continuousMarkNoPhotoUIBlocked(runID:runID,token:token)
            if continuousAuthority(runID:runID)?.session != token.sessionID {
                _=a2NoPhotoRecoveryScope.obstruct(binding,reason:"noPhotoRetainedAuthorityUnavailable");objectWillChange.send()
            }
            return
        }
        // Never tear down a foreign/new run from a historical fallback.
        guard let authority=continuousAuthority(runID:runID),authority.session==token.sessionID else {
            _=a2NoPhotoRecoveryScope.obstruct(binding,reason:"noPhotoRetainedAuthorityUnavailable")
            ordinaryA2Busy=true;objectWillChange.send();return
        }
        authority.close(reason:"unconsumedNoPhotoCloseDeferral",at:CaptureTiming.now)
        if a2OrdinaryWriteAuthority===authority {release()}
    }
    func continuousFinalReceiptFailed(runID:UUID) {
        // Old/foreign no-photo completion cannot close a newer accepted run.
        if let accepted=a2NoPhotoRecoveryScope.acceptedRunID,accepted != runID {return}
        if let binding=a2NoPhotoRecoveryScope.latest {
            guard binding.runID == runID,a2NoPhotoRecoveryScope.matches(binding) else {return}
            _=a2NoPhotoUILatch.block(binding,terminalPersistenceFailed:true)
            _=a2NoPhotoRecoveryScope.obstruct(binding,reason:"noPhotoCleanupTerminalUnverified")
        } else if a2NoPhotoUILatch.binding?.runID == runID,a2NoPhotoUILatch.phase == .finished {
            return // Its durable UI acknowledgement already retired this deferral.
        }
        continuousAuthority(runID:runID)?.continuousFinalReceiptFailed(runID:runID)
        release()
    }
#else
    var continuousOwnerTrialEnabled:Bool {false}
#endif

    private var a2RetiredOrdinaryWriteEvidence: [String:Any]?
    private var a2OrdinaryWriteRequired: Bool {
        boundedOrdinarySessionTrialEnabled && (a2OrdinaryWriteAuthority != nil || a2OrdinarySessionID != nil)
    }
    private func a2PrepareOrdinaryWrite(_ command: A2OrdinaryWriteAuthority.Command,
        at host: Double) -> A2OrdinaryWriteAuthority.Preparation {
        guard a2OrdinaryWriteRequired else { return .unscoped }
        guard let authority=a2OrdinaryWriteAuthority else { return .rejected }
        return authority.generated(role:.primary,generation:connectionGeneration,command:command,
            at:CaptureTiming.now,payloadGeneratedHost:host)
    }
    private func a2DiscardOrdinaryWrite(_ prepared: A2OrdinaryWriteAuthority.Preparation?) {
        a2OrdinaryWriteAuthority?.discard(prepared,at:CaptureTiming.now)
    }
    private func a2RequestOrdinaryWrite(_ prepared: A2OrdinaryWriteAuthority.Preparation,
        at host: Double, willRequest: () -> Bool = {true}, sink: () -> Void) -> Bool {
        if case .unscoped=prepared {
            guard !a2OrdinaryWriteRequired else { return false }
            guard willRequest() else {return false};sink();return true
        }
        guard let authority=a2OrdinaryWriteAuthority else { return false }
        return authority.request(prepared,at:CaptureTiming.now,returnedAt:{CaptureTiming.now},willRequest:willRequest,sink:sink)
    }
    private var a2OrdinarySession: A2OrdinarySession?
    private var a2OrdinaryShot: A2OrdinarySession.Shot?
    private var a2OrdinaryPrimaryRequests = 0
    private var a2RetiredOrdinarySessionEvidence: [String: Any]?
    // Bounded per-session history. A failed second bind must not relabel its
    // active permit as run one or overwrite run one's already-retired receipt.
    private var a2RetiredOrdinarySessionByRun: [UUID: [String: Any]] = [:]
    private var a2RetiredOrdinarySessionRunOrder: [UUID] = []
    private var a2ReusingOrdinarySession = false
    // A positive first-bind rejection and its verified local teardown, never a
    // capture-success receipt. Only the exact failed run may inspect it.
    private var a2PreContextAbortClosed: A2PreContextAbort.Closed?

    private func a2CurrentOrdinaryShot(_ shot:A2OrdinarySession.Shot)->Bool {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let authority=a2OrdinaryWriteAuthority {return authority.continuousMatches(shot)}
#endif
        return a2OrdinarySession?.matches(shot) == true
    }
    private var a2PrimaryShotPermit: A2OrdinarySession.RolePermit? { a2OrdinaryShot?.primaryPermit }
    private var a2PrimaryShotPermitCount: Int {
        guard let shot = a2OrdinaryShot else { return a2OfficialTransport.statistics.takeWrites }
        return a2OfficialTransport.statistics.takeWrites - shot.baseline.primaryPermits
    }
    private var a2OrdinaryPairIdentityCurrent: Bool {
        guard let sessionID = a2OrdinarySessionID, ordinaryA2Selected,
              captureEnabled, fixedProfileEnabled, opticalSyncEnabled, stops == 7,
              UIApplication.shared.applicationState == .active,
              let radio, radio.state == .connected, radio.identifier == ordinaryA2DeviceID,
              central?.state == .poweredOn, connectionRoute == .a2StagedDiagnostic,
              a2OfficialTransport.active, a2OfficialTransport.generation == connectionGeneration,
              let peer = a2SecondaryPeer, peer.isActive,
              peer.ordinarySessionID == sessionID, peer.deviceID == ordinaryA2SecondaryDeviceID,
              a2NotifyEndpoints["FFF4"]?.isNotifying == true,
              a2NotifyEndpoints["FEC8"]?.isNotifying == true,
              a2NotifyEndpoints["FFE1"]?.isNotifying == true else { return false }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let authority=a2OrdinaryWriteAuthority {
            return authority.continuousPairCurrent(primary:connectionGeneration,secondary:peer.generation,at:CaptureTiming.now)
        }
#endif
        if let session = a2OrdinarySession {
            return !session.isClosed && session.sessionID == sessionID &&
                session.primary == .init(deviceID: radio.identifier, generation: connectionGeneration) &&
                session.secondary == .init(deviceID: peer.deviceID, generation: peer.generation) &&
                CaptureTiming.now < session.deadlineHost
        }
        return a2UserConfiguration?.entrySource == .ordinary
    }
    private var a2OrdinaryCumulativeCounters: A2OrdinarySession.Counters? {
        guard let peer = a2SecondaryPeer else { return nil }
        return .init(primaryPermits: a2OfficialTransport.statistics.takeWrites,
            secondaryPermits: peer.cumulativeTakePermitCount,
            primaryRequests: a2OrdinaryPrimaryRequests,
            secondaryRequests: peer.cumulativeTakeRequestCount)
    }
    private func a2PreparedIdleSessionCurrent(at host: Double) -> Bool {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let authority=a2OrdinaryWriteAuthority,let peer=a2SecondaryPeer {
            return a2OrdinaryShot == nil && a2OrdinaryPairIdentityCurrent &&
                authority.continuousPairCurrent(primary:connectionGeneration,secondary:peer.generation,at:host)
        }
#endif
        guard a2OrdinaryPairIdentityCurrent, let session = a2OrdinarySession,
              a2OrdinaryShot == nil, let counters = a2OrdinaryCumulativeCounters,
              let radio, let peer = a2SecondaryPeer else { return false }
        guard let sessionID = a2OrdinarySessionID else { return false }
        return session.matchesPreparedPair(sessionID: sessionID,
            primary: .init(deviceID: radio.identifier, generation: connectionGeneration),
            secondary: .init(deviceID: peer.deviceID, generation: peer.generation),
            counters: counters, at: host)
    }
    // Observation-only preparation ownership, never the actual Take predicate.
    private var a2PendingSessionPreparation: Bool {
        a2OrdinarySessionID != nil && a2ReusingOrdinarySession && a2OrdinaryShot == nil
    }
    private func a2PreparationSecondaryScopeCurrent(_ peer: A2DualPeer, runID: UUID) -> Bool {
        if a2SecondaryCurrent(runID: runID) { return true }
        guard a2ReusingOrdinarySession, a2SecondaryPeer === peer,
              let primaryID = ordinaryA2DeviceID, a2UserConfiguration?.runID == runID,
              a2OrdinaryDualRunBinding?.matchesConnections(runID: runID,
                primaryID: primaryID, primaryConnection: connectionGeneration,
                secondaryID: peer.deviceID, secondaryConnection: peer.generation) == true else { return false }
        return a2PreparedIdleSessionCurrent(at: CaptureTiming.now)
    }
    private func a2BeginBoundedOrdinaryShot(runID: UUID, cameraReady: Bool,
        restorationClear: Bool, registryEmpty: Bool) -> Bool {
        a2PreContextAbortClosed = nil
        guard a2OrdinaryPairIdentityCurrent, let id = a2OrdinarySessionID,
              let radio, let peer = a2SecondaryPeer, let deadline = a2OpticalDeadline,
              let counters = a2OrdinaryCumulativeCounters,
              a2OrdinaryDualRunBinding?.matchesConnections(runID: runID,
                primaryID: radio.identifier, primaryConnection: connectionGeneration,
                secondaryID: peer.deviceID, secondaryConnection: peer.generation) == true else { return false }
        let host = CaptureTiming.now
        // Observe the initial construction-run scope before publishing a pure
        // session. Publication would retire that pre-permit identity fallback.
        // This entire observation/binding transaction is synchronous on Main.
        let readiness = A2OrdinarySession.Readiness(
            foreground: UIApplication.shared.applicationState == .active,
            identitiesCurrent: a2OrdinaryPairIdentityCurrent,
            settingsPrepared: a2LowPower.ready(connection: connectionGeneration),
            clocksReady: a2PreparationClockConnection == connectionGeneration,
            cameraReady: cameraReady, restorationClear: restorationClear, registryEmpty: registryEmpty)
        var candidate = a2OrdinarySession ?? A2OrdinarySession(sessionID: id,
            primary: .init(deviceID: radio.identifier, generation: connectionGeneration),
            secondary: .init(deviceID: peer.deviceID, generation: peer.generation),
            startedHost: host, deadlineHost: deadline,
            minimumShotInterval: a2OrdinaryTrialSpacingSeconds)
        guard let shot = candidate?.beginShot(runID: runID, at: host,
                    counters: counters, readiness: readiness) else {
            abortBoundedOrdinaryBinding(runID: runID, at: host, candidate: candidate)
            return false
        }
        a2OrdinarySession = candidate
        guard a2OrdinaryPairIdentityCurrent,
              a2OfficialTransport.beginOrdinaryShot(shot.primaryPermit, at: host),
              peer.beginOrdinaryShot(shot.secondaryPermit, at: host) else {
            // A partially bound role never remains active; its consumed identity
            // and counters remain terminal history. No retry or refund occurs.
            abortBoundedOrdinaryBinding(runID: runID, at: CaptureTiming.now, candidate: candidate)
            return false
        }
        a2OrdinaryShot = shot
        return true
    }
    private func abortBoundedOrdinaryBinding(runID: UUID, at host: Double, candidate: A2OrdinarySession?) {
        // Capture positive zero-write evidence BEFORE release destroys live
        // peer/counter identity. A partially issued/bound permit cannot qualify.
        let peer = a2SecondaryPeer
        let rejected: A2PreContextAbort?
        if let id = a2OrdinarySessionID, let radio, let peer,
           let counters = a2OrdinaryCumulativeCounters {
            rejected = .init(runID: runID, sessionID: id,
                primary: .init(deviceID: radio.identifier, generation: connectionGeneration),
                secondary: .init(deviceID: peer.deviceID, generation: peer.generation),
                rejectedHost: host, counters: counters,
                identityCurrent: a2OrdinaryPairIdentityCurrent && a2UserConfiguration?.runID == runID &&
                    a2OrdinaryDualRunBinding?.matchesConnections(runID: runID,
                        primaryID: radio.identifier, primaryConnection: connectionGeneration,
                        secondaryID: peer.deviceID, secondaryConnection: peer.generation) == true,
                noIssuedRole: a2OrdinarySession?.activeShot == nil && a2OrdinaryShot == nil &&
                    a2OfficialTransport.activeOrdinaryPermit == nil && peer.activeOrdinaryPermit == nil)
        } else { rejected = nil }
        // Carry the local failure state into evidence only. Publishing it before
        // the positive abort observation would change live admission identity.
        release(ordinaryBindingFailure: candidate.map { (runID: runID, session: $0) })
        if let rejected, let peer {
            a2PreContextAbortClosed = .init(rejection: rejected, closedHost: CaptureTiming.now,
                primaryGeneration: a2OfficialTransport.generation,
                secondaryGeneration: peer.generation,
                primaryPermits: a2OfficialTransport.statistics.takeWrites,
                primaryRequests: a2OrdinaryPrimaryRequests,
                secondaryPermits: peer.cumulativeTakePermitCount,
                secondaryRequests: peer.cumulativeTakeRequestCount,
                ownershipCleared: a2PreContextAbortOwnershipCleared,
                primaryInactive: !a2OfficialTransport.active,
                secondaryInactive: !peer.isActive)
        }
    }
    private var a2PreContextAbortOwnershipCleared: Bool {
        a2OrdinarySessionID == nil && a2OrdinarySession == nil && a2OrdinaryShot == nil &&
            a2OrdinaryDualRunBinding == nil && a2SecondaryPeer == nil && a2UserConfiguration == nil &&
            a2OpticalCapture == nil && !a2OfficialTransport.active && a2OfficialTransport.activeOrdinaryPermit == nil &&
            radio == nil && !connected && !connecting && !ordinaryA2Busy
    }
    func preContextAbortClosed(runID: UUID) -> A2PreContextAbort.Closed? {
        guard let closed = a2PreContextAbortClosed, closed.rejection.runID == runID,
              a2PreContextAbortOwnershipCleared,
              a2OfficialTransport.generation == closed.rejection.primary.generation,
              a2OfficialTransport.statistics.takeWrites == 0, a2OrdinaryPrimaryRequests == 0 else { return nil }
        return closed
    }
    func a2BindPreparedOrdinarySessionShot(runID: UUID, cameraReady: Bool,
        restorationClear: Bool, registryEmpty: Bool) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard a2UserConfiguration?.runID == runID else { return false }
        if let shot = a2OrdinaryShot { return shot.runID == runID && a2CurrentOrdinaryShot(shot) }
        return a2BeginBoundedOrdinaryShot(runID: runID, cameraReady: cameraReady,
            restorationClear: restorationClear, registryEmpty: registryEmpty)
    }
    func a2OrdinarySessionReusesConnection(runID: UUID) -> Bool {
        a2ReusingOrdinarySession && a2UserConfiguration?.runID == runID &&
            (a2OrdinaryShot == nil || a2OrdinaryShot?.runID == runID) && a2OrdinaryPairIdentityCurrent
    }
    private func a2OrdinarySessionEvidenceValue(_ session: A2OrdinarySession, runID: UUID) -> [String: Any]? {
        guard session.activeShot == nil || session.activeShot?.runID == runID,
              let data = try? JSONEncoder().encode(session.snapshot),
              var value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        value["runID"] = runID.uuidString; value["connectionReused"] = a2ReusingOrdinarySession
        value["cumulativePrimaryRequests"] = a2OrdinaryPrimaryRequests
        if let counters = a2OrdinaryCumulativeCounters,
           let encoded = try? JSONEncoder().encode(counters) {
            value["observedCumulativeCounters"] = try? JSONSerialization.jsonObject(with: encoded)
        }
        value["intervalOrigin"] = "previous verified finalization; experiment spacing only"
        value["writeAuthority"] = a2OrdinaryWriteAuthority?.evidence ?? a2RetiredOrdinaryWriteEvidence ?? [:]
        return value
    }
    private func a2RememberOrdinarySessionEvidence(_ value: [String: Any]?, runID: UUID) {
        guard let value, value["runID"] as? String == runID.uuidString else { return }
        if a2RetiredOrdinarySessionByRun[runID] == nil { a2RetiredOrdinarySessionRunOrder.append(runID) }
        a2RetiredOrdinarySessionByRun[runID] = value
        let retainedLimit:Int
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        retainedLimit=a2OrdinaryWriteAuthority?.continuousResearchScope == nil ? A2OrdinarySession.maximumShots:A2ContinuousResearchScope.maximumIntents
#else
        retainedLimit=A2OrdinarySession.maximumShots
#endif
        while a2RetiredOrdinarySessionRunOrder.count > retainedLimit {
            a2RetiredOrdinarySessionByRun.removeValue(forKey: a2RetiredOrdinarySessionRunOrder.removeFirst())
        }
        a2RetiredOrdinarySessionEvidence = value
    }
    func a2OrdinarySessionEvidence(runID: UUID) -> [String: Any]? {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let authority=continuousAuthority(runID:runID),let value=authority.continuousEvidence {
            return ["runID":runID.uuidString,"continuousOwner":value,"connectionReused":a2ReusingOrdinarySession]
        }
#endif
        if let session = a2OrdinarySession,
           (a2OrdinaryShot?.runID == runID || session.activeShot?.runID == runID) {
            return a2OrdinarySessionEvidenceValue(session, runID: runID)
        }
        return a2RetiredOrdinarySessionByRun[runID] ??
            (a2RetiredOrdinarySessionEvidence?["runID"] as? String == runID.uuidString ? a2RetiredOrdinarySessionEvidence : nil)
    }
    // This is called only after save/original/restore/result/registry checks.
    // It cannot make a failed capture successful or refund a consumed permit.
    func finalizeOrdinarySessionShot(runID: UUID, completion: A2OrdinarySession.Completion) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let shot = a2OrdinaryShot, shot.runID == runID,
              let counters = a2OrdinaryCumulativeCounters,
              var session = a2OrdinarySession, let peer = a2SecondaryPeer else {
            endA2UserConnection(runID: runID); return false
        }
        let finalized = session.finalizeShot(shot, at: CaptureTiming.now,
            counters: counters, completion: completion)
        a2OrdinarySession = session
        let primaryFinished = a2OfficialTransport.finishOrdinaryShot(shot.primaryPermit, success: finalized)
        let secondaryFinished = peer.finishOrdinaryShot(shot.secondaryPermit, success: finalized)
        let writeFinished = finalized && primaryFinished && secondaryFinished &&
            a2OrdinaryWriteAuthority?.finishIntent(runID:runID,at:CaptureTiming.now) == true
        a2RememberOrdinarySessionEvidence(a2OrdinarySessionEvidence(runID: runID), runID: runID)
        guard finalized, primaryFinished, secondaryFinished, writeFinished, !session.isClosed,
              a2OrdinaryPairIdentityCurrent else {
            release(); return finalized && primaryFinished && secondaryFinished && writeFinished
        }
        // All shot callbacks are detached. The original session bridge remains.
        a2OpticalCapture = nil; a2OrdinaryShot = nil; a2UserConfiguration = nil
        a2OrdinaryDualRunBinding = nil; ordinaryA2Busy = false
        ordinaryA2Discovery = nil; ordinaryA2DiscoveryTimeout?.cancel(); ordinaryA2DiscoveryTimeout = nil
        return true
    }
    @Published private var a2PhaseComparison = A2DualPhaseAuthorization()
    private var a2PhaseComparisonExpiry: DispatchWorkItem?
    var a2PhaseComparisonArmedTitle: String? { a2PhaseComparison.armed?.title }
    var hasArmedA2PhaseComparison: Bool { a2PhaseComparison.armed != nil }
    var canArmA2PhaseComparison: Bool {
        ordinaryA2Selected && captureEnabled && ordinaryA2Readiness == nil &&
            ordinaryA2DeviceID != nil && ordinaryA2SecondaryDeviceID != nil &&
            a2UserConfiguration == nil && a2OrdinaryProfileLease.active == nil && a2OrdinarySessionID == nil && a2PhaseComparison.active == nil && a2EmissionComparison.active == nil &&
            UIApplication.shared.applicationState == .active
    }
    @discardableResult func armA2PhaseComparison(_ band: A2PhaseBand) -> Bool {
        guard canArmA2PhaseComparison, let primary=ordinaryA2DeviceID, let secondary=ordinaryA2SecondaryDeviceID,
              let permit=A2DualPhasePermit(runID:UUID(),primaryID:primary,secondaryID:secondary,band:band,at:CaptureTiming.now),
              a2PhaseComparison.arm(permit) else { return false }
        clearArmedA2EmissionComparison()
        a2PhaseComparisonExpiry?.cancel()
        installA2InactiveObserver()
        let expiry=DispatchWorkItem { [weak self] in
            guard let self, self.a2PhaseComparison.armed?.runID == permit.runID else { return }
            self.clearArmedA2PhaseComparison(); self.invalidateArmedA2EmissionComparison()
            self.status="比較の予約が60秒で失効しました。通常の撮影条件に戻りました"
        }
        a2PhaseComparisonExpiry=expiry
        DispatchQueue.main.asyncAfter(deadline:.now()+A2DualPhasePermit.armingLifetime,execute:expiry)
        return true
    }
    func clearArmedA2PhaseComparison() {
        a2PhaseComparisonExpiry?.cancel(); a2PhaseComparisonExpiry=nil
        a2PhaseComparison.clearArmed()
    }
    func consumeA2PhaseComparison() -> A2DualPhasePermit? {
        a2PhaseComparisonExpiry?.cancel(); a2PhaseComparisonExpiry=nil
        return a2PhaseComparison.consume(primaryID:ordinaryA2DeviceID,secondaryID:ordinaryA2SecondaryDeviceID,
            at:CaptureTiming.now,foreground:UIApplication.shared.applicationState == .active)
    }
    func endA2PhaseComparison(runID: UUID) {
        guard a2PhaseComparison.active?.runID == runID else { return }
        a2PhaseComparison.invalidate()
    }
    @Published private var a2EmissionComparison = A2EmissionComparisonAuthorization()
    private var a2EmissionComparisonExpiry: DispatchWorkItem?
    private var a2EmissionComparisonRejectedReservation = false
    var a2EmissionComparisonArmedTitle: String? { a2EmissionComparison.armed?.title }
    var hasArmedA2EmissionComparison: Bool { a2EmissionComparison.armed != nil }
    var hasPendingA2EmissionComparison: Bool { hasArmedA2EmissionComparison || a2EmissionComparisonRejectedReservation }
    var canArmA2EmissionComparison: Bool { canArmA2PhaseComparison }
    @discardableResult func armA2EmissionComparison(_ mask: A2EmissionMask) -> Bool {
        guard canArmA2EmissionComparison, let primary = ordinaryA2DeviceID, let secondary = ordinaryA2SecondaryDeviceID,
              let permit = A2EmissionComparisonPermit(runID: UUID(), primaryID: primary, secondaryID: secondary,
                  mask: mask, at: CaptureTiming.now), a2EmissionComparison.arm(permit) else { return false }
        clearArmedA2PhaseComparison()
        a2EmissionComparisonRejectedReservation = false
        a2EmissionComparisonExpiry?.cancel()
        installA2InactiveObserver()
        let expiry = DispatchWorkItem { [weak self] in
            guard let self, self.a2EmissionComparison.armed?.runID == permit.runID else { return }
            self.invalidateArmedA2EmissionComparison()
            self.status = "発光比較の予約が60秒で失効しました。予約を取り消すか新しく予約してください"
        }
        a2EmissionComparisonExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + A2EmissionComparisonPermit.armingLifetime, execute: expiry)
        return true
    }
    @discardableResult func armA2ResearchComparison(_ permit:A2EmissionComparisonPermit) -> Bool {
        guard canArmA2EmissionComparison,permit.researchAdmission != nil,permit.structurallyValid,
              permit.primaryID == ordinaryA2DeviceID,permit.secondaryID == ordinaryA2SecondaryDeviceID,
              CaptureTiming.now < permit.expiresHost,a2EmissionComparison.arm(permit) else {return false}
        clearArmedA2PhaseComparison();a2EmissionComparisonRejectedReservation=false
        a2EmissionComparisonExpiry?.cancel();installA2InactiveObserver()
        let expiry=DispatchWorkItem {[weak self] in
            guard let self,self.a2EmissionComparison.armed?.runID == permit.runID else {return}
            self.invalidateArmedA2EmissionComparison()
        }
        a2EmissionComparisonExpiry=expiry
        DispatchQueue.main.asyncAfter(deadline:.now()+max(0,permit.expiresHost-CaptureTiming.now),execute:expiry)
        return true
    }
    func clearArmedA2EmissionComparison() {
        a2EmissionComparisonExpiry?.cancel(); a2EmissionComparisonExpiry = nil
        a2EmissionComparison.clearArmed(); a2EmissionComparisonRejectedReservation = false
    }
    func invalidateArmedA2EmissionComparison() {
        if a2EmissionComparison.armed != nil { a2EmissionComparisonRejectedReservation = true }
        a2EmissionComparisonExpiry?.cancel(); a2EmissionComparisonExpiry = nil
        a2EmissionComparison.clearArmed()
    }
    func consumeA2EmissionComparison() -> A2EmissionComparisonPermit? {
        a2EmissionComparisonExpiry?.cancel(); a2EmissionComparisonExpiry = nil
        if a2EmissionComparisonRejectedReservation { return nil }
        let hadReservation = a2EmissionComparison.armed != nil
        let permit = a2EmissionComparison.consume(primaryID: ordinaryA2DeviceID, secondaryID: ordinaryA2SecondaryDeviceID,
            at: CaptureTiming.now, foreground: UIApplication.shared.applicationState == .active)
        // A deadline or selection change may be observed before its timer/observer.
        // Only explicit cancel or a new reservation clears the rejected intent.
        if hadReservation && permit == nil { a2EmissionComparisonRejectedReservation = true }
        return permit
    }
    func endA2EmissionComparison(runID: UUID) {
        guard a2EmissionComparison.active?.runID == runID else { return }
        a2EmissionComparison.invalidate()
        a2SecondaryPeer?.closeEmissionRun(permitID: runID)
    }
    // Normal shutter profile capability. It never arms an emission-comparison mask.
    // All mutations stay on the existing main-thread flash owner.
    private var a2OrdinaryProfileLease=A2OrdinaryProfileLease()
    // Admission is route-specific: the current typed normal-profile cleanup
    // belongs to the existing selected dual continuous-owner path only.
    // Single variable/N-variable routes remain product follow-ups.
    var ordinaryA2VariableProfileRouteAvailable:Bool {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        guard continuousOwnerTrialEnabled,boundedOrdinarySessionTrialEnabled,
              ordinaryA2Selected,captureEnabled,let primary=ordinaryA2DeviceID,
              let secondary=ordinaryA2SecondaryDeviceID,primary != secondary else {return false}
        return true
#else
        return false
#endif
    }
    func mintOrdinaryA2Profile(runID:UUID,profile:A2ExposureProfile,wbApplication:A2WBApplicationObservation?,
        intentRevision:UUID,whiteBalanceGeneration:UUID) -> A2OrdinaryProfilePermit? {
        dispatchPrecondition(condition:.onQueue(.main))
#if !COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        // Variable normal profiles are not qualified outside the owning
        // continuous path. Legacy fixed-default never calls this mint.
        return nil
#else
        guard ordinaryA2VariableProfileRouteAvailable,ordinaryA2Selected,captureEnabled,!ordinaryA2Busy,
              a2UserConfiguration == nil,!hasArmedA2PhaseComparison,!hasPendingA2EmissionComparison,
              UIApplication.shared.applicationState == .active,
              let primary=ordinaryA2DeviceID,let secondary=ordinaryA2SecondaryDeviceID,
              primary != secondary else {return nil}
        let ids=[primary,secondary]
        return a2OrdinaryProfileLease.mint(runID:runID,profile:profile,wbApplication:wbApplication,
            selectedIDs:ids,intentRevision:intentRevision,whiteBalanceGeneration:whiteBalanceGeneration,
            at:CaptureTiming.now)
#endif
    }
    // Read the same serialized normal lease; selection changes do not turn
    // a previously unentered intent into executed camera/transport work.
    func ordinaryA2ProfileIsUnentered(_ permit:A2OrdinaryProfilePermit) -> Bool {
        dispatchPrecondition(condition:.onQueue(.main))
        return a2OrdinaryProfileLease.isUnentered(permit)
    }
    @discardableResult func bindOrdinaryA2ProfileExecution(_ permit:A2OrdinaryProfilePermit,
        cameraEpoch:[UUID],ownerGeneration:UUID) -> Bool {
        dispatchPrecondition(condition:.onQueue(.main))
        guard a2OrdinaryProfileSelectionCurrent(permit) else {return false}
        return a2OrdinaryProfileLease.bindExecution(permit,cameraEpoch:cameraEpoch,ownerGeneration:ownerGeneration)
    }
    @discardableResult func bindOrdinaryA2ProfileReadback(_ permit:A2OrdinaryProfilePermit,
        state:A2BoundaryCameraState,at host:Double,cameraEpoch:[UUID],ownerGeneration:UUID) -> Bool {
        dispatchPrecondition(condition:.onQueue(.main))
        guard a2OrdinaryProfileSelectionCurrent(permit) else {return false}
        return a2OrdinaryProfileLease.bindReadback(permit,state:state,at:host,
            cameraEpoch:cameraEpoch,ownerGeneration:ownerGeneration)
    }
    func ordinaryA2ProfileCurrent(_ permit:A2OrdinaryProfilePermit,intentRevision:UUID,
        whiteBalanceGeneration:UUID,cameraEpoch:[UUID],ownerGeneration:UUID,at host:Double,
        requireReadback:Bool=true) -> Bool {
        dispatchPrecondition(condition:.onQueue(.main))
        guard a2OrdinaryProfileSelectionCurrent(permit) else {return false}
        return a2OrdinaryProfileLease.current(permit,selectedIDs:permit.selectedIDs,
            intentRevision:intentRevision,whiteBalanceGeneration:whiteBalanceGeneration,
            cameraEpoch:cameraEpoch,ownerGeneration:ownerGeneration,at:host,requireReadback:requireReadback)
    }
    private func a2OrdinaryProfileSelectionCurrent(_ permit:A2OrdinaryProfilePermit) -> Bool {
        guard a2OrdinaryProfileLease.active == permit,ordinaryA2Selected,captureEnabled,
              let primary=ordinaryA2DeviceID else {return false}
        let ids=[primary]+(ordinaryA2SecondaryDeviceID.map {[$0]} ?? [])
        return permit.selectedIDs == ids && a2OrdinaryProfileLease.phase != .cancelled
    }
    func cancelOrdinaryA2Profile(runID:UUID) {
        dispatchPrecondition(condition:.onQueue(.main));a2OrdinaryProfileLease.cancel(runID:runID)
    }
    @discardableResult func finishOrdinaryA2Profile(_ permit:A2OrdinaryProfilePermit,
        durable:Bool,restored:Bool) -> Bool {
        dispatchPrecondition(condition:.onQueue(.main))
        return a2OrdinaryProfileLease.finish(permit,durable:durable,restored:restored)
    }
    @discardableResult func abandonUnenteredOrdinaryA2Profile(_ permit:A2OrdinaryProfilePermit) -> Bool {
        dispatchPrecondition(condition:.onQueue(.main));return a2OrdinaryProfileLease.abandonUnentered(permit)
    }
    func a2SelectedRunAccepts(_ configuration: A2OpticalConfiguration) -> Bool {
        if let permit=configuration.ordinaryProfilePermit {
            guard a2OrdinaryProfileSelectionCurrent(permit) else {return false}
        }
        if configuration.emissionPermit != nil {
            return a2EmissionComparison.accepts(configuration, primaryID: ordinaryA2DeviceID,
                secondaryID: ordinaryA2SecondaryDeviceID, connection: connectionGeneration,
                secondaryConnection: a2SecondaryPeer?.generation)
        }
        if configuration.comparisonPermitID == nil {
            if let secondary = ordinaryA2SecondaryDeviceID {
                guard let primary = ordinaryA2DeviceID, primary != secondary else { return false }
                return A2OrdinaryDualCapture.accepts(configuration) &&
                    a2OrdinaryDualRunBinding?.matchesSelection(runID: configuration.runID,
                        primaryID: primary, secondaryID: secondary) == true
            }
            return A2OrdinaryCapture.accepts(configuration)
        }
        return a2PhaseComparison.accepts(configuration,primaryID:ordinaryA2DeviceID,
            secondaryID:ordinaryA2SecondaryDeviceID,connection:connectionGeneration)
    }
    // Called synchronously from the ordinary shutter before camera preparation awaits.
    func beginOrdinaryDualRun(configuration: A2OpticalConfiguration, primaryID: UUID, secondaryID: UUID?,
        workflowOwner:QualifiedWorkOwner?=nil,logicalStartedHost:Double?=nil) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !nGroupBusy,nLegacyConnectionAllowed,A2OrdinaryDualCapture.accepts(configuration), configuration.emissionPermit == nil,
              configuration.comparisonPermitID == nil, a2OrdinaryDualRunBinding == nil,
              !ordinaryA2Busy, a2UserConfiguration == nil,
              primaryID == ordinaryA2DeviceID, secondaryID == ordinaryA2SecondaryDeviceID,
              let secondaryID, UIApplication.shared.applicationState == .active,
              var binding = A2OrdinaryDualRunBinding(runID: configuration.runID,
                primaryID: primaryID, secondaryID: secondaryID) else { return false }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        guard let actualWorkflowOwner=workflowOwner,let originalLogicalStartedHost=logicalStartedHost,
              originalLogicalStartedHost.isFinite,originalLogicalStartedHost<=CaptureTiming.now else {return false}
        a2NoPhotoRecoveryScope.adoptAcceptedRun(configuration.runID)
        cancelContinuousIdleTimer()
#endif
        if !boundedOrdinarySessionTrialEnabled {
            guard a2SecondaryPeer == nil else { return false }
            a2OrdinaryDualRunBinding = binding; return true
        }
        if a2OrdinarySessionID != nil {
            // Read the actual exact pair BEFORE admitting any retained logical
            // intent. Historical origins alone are not current-link evidence.
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            guard a2OrdinaryPairIdentityCurrent else {release(invalidateCapture:false);return false}
#endif
            let intentAccepted:Bool
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            let admissionHost=CaptureTiming.now
            let linkObservation:A2RetainedPairLinkObservation?
            if let authority=a2OrdinaryWriteAuthority,let peer=a2SecondaryPeer,
               // This public read-only path checks current secondary radio,
               // GATT and foreground before returning a projection failure.
               // Projection readiness is re-evaluated by the later NEW proof.
               ({switch peer.readinessForPreparation(at:admissionHost).failure {
                    case .none,.projection:return true
                    case .terminal:return false
                }})(),
               let primaryOrigin=a2LinkConnectedHost,let secondary=peer.continuousNumericSnapshot,
               let scope=authority.continuousResearchScope,
               secondary.generation==peer.generation,secondary.deadlineHost==scope.physicalDeadlineHost,
               !controlInFlight,controlQueue.isEmpty,!applying,!awaitingCapture,a2OrdinaryShot==nil {
                linkObservation = .init(authority:authority,primaryGeneration:connectionGeneration,
                    secondaryGeneration:peer.generation,primaryOrigin:primaryOrigin,secondaryOrigin:secondary.originHost,
                    physicalDeadline:scope.physicalDeadlineHost,at:admissionHost)
            } else {linkObservation=nil}
            intentAccepted=a2OrdinaryWriteAuthority?.continuousBeginLogicalIntent(runID:configuration.runID,
                workflowOwner:actualWorkflowOwner,started:originalLogicalStartedHost,at:admissionHost,
                retainedLinkObservation:linkObservation) == true
#else
            intentAccepted=a2OrdinaryWriteAuthority?.beginIntent(runID:configuration.runID,at:CaptureTiming.now) == true
#endif
            guard a2OrdinaryPairIdentityCurrent, let peer = a2SecondaryPeer,
                  intentAccepted,
                  binding.bindPrimary(runID: configuration.runID, deviceID: primaryID, connection: connectionGeneration),
                  binding.bindSecondary(runID: configuration.runID, deviceID: secondaryID, connection: peer.generation) else {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
                // The actual caller immediately supplies a private no-owned-
                // camera-work proof on false. Do not destroy an accepted warm
                // intent before that causal retirement can be recorded.
                if !intentAccepted {release(invalidateCapture:false)}
#else
                release()
#endif
                return false
            }
            a2OrdinaryDualRunBinding = binding
            a2ReusingOrdinarySession = true
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            a2NoPhotoRecoveryScope.adoptAcceptedRun(configuration.runID)
#endif
            a2UserConfiguration = configuration
            ordinaryA2Busy = true
            return true
        }
        let physicalSessionID=UUID()
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        let originalColdStartedHost=originalLogicalStartedHost
#else
        let originalColdStartedHost=CaptureTiming.now
#endif
        guard a2OrdinaryWriteAuthority == nil,
              let authority=A2OrdinaryWriteAuthority(session:physicalSessionID,primaryID:primaryID,
                secondaryID:secondaryID,runID:configuration.runID,at:originalColdStartedHost) else { return false }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        guard let scope=A2ContinuousResearchScope(sessionID:physicalSessionID,at:originalColdStartedHost),
              authority.enableContinuousScope(scope),
              authority.continuousBeginLogicalIntent(runID:configuration.runID,workflowOwner:actualWorkflowOwner,
                started:originalLogicalStartedHost,at:CaptureTiming.now) else {return false}
#endif
        a2OrdinaryWriteAuthority=authority;a2RetiredOrdinaryWriteEvidence=nil
        a2OrdinarySessionID = physicalSessionID; a2OrdinaryPrimaryRequests = 0
        a2ReusingOrdinarySession = false; a2RetiredOrdinarySessionEvidence = nil
        a2RetiredOrdinarySessionByRun = [:]; a2RetiredOrdinarySessionRunOrder = []
        a2OrdinaryDualRunBinding = binding; return true
    }
    func endOrdinaryDualRun(runID: UUID) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard a2OrdinaryDualRunBinding?.runID == runID else { return }
        if a2OrdinarySessionID != nil {
            // Calling this without successful session finalization is an abort,
            // including failures before discovery created a configuration.
            release(); return
        }
        // Defensive pre-discovery retirement. Nontrial creates no authority;
        // a stale local context must still not poison a later ordinary entry.
        if let authority=a2OrdinaryWriteAuthority {
            if a2SecondaryPeer != nil || radio != nil {release();return}
            authority.close(reason:"ordinaryRunEndedBeforeDiscovery",at:CaptureTiming.now)
            a2RetiredOrdinaryWriteEvidence=authority.evidence
            a2OrdinaryWriteAuthority=nil
        }
        a2OrdinaryDualRunBinding = nil
    }
    func closeOrdinarySessionAfterFinalizationFailure(runID: UUID) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard a2OrdinarySessionID != nil,
              a2OrdinaryShot?.runID == runID ||
                (a2OrdinaryShot == nil && (a2UserConfiguration == nil || a2UserConfiguration?.runID == runID) &&
                 a2RetiredOrdinarySessionEvidence?["runID"] as? String == runID.uuidString) else { return }
        release()
    }
    private func ordinaryDualBindingCurrent(_ capture: A2OpticalCapture) -> Bool {
        guard let binding = a2OrdinaryDualRunBinding, let peer = a2SecondaryPeer,
              let dual = capture.dualTakeEvidence, dual.devices.count == 2,
              let primary = dual.devices.first(where: { $0.primary }),
              let secondary = dual.devices.first(where: { !$0.primary }) else { return false }
        return binding.matchesSelection(runID: capture.runID, primaryID: ordinaryA2DeviceID,
                   secondaryID: ordinaryA2SecondaryDeviceID) &&
            binding.matchesConnections(runID: capture.runID, primaryID: primary.deviceID,
                primaryConnection: primary.connection, secondaryID: secondary.deviceID,
                secondaryConnection: secondary.connection) &&
            primary.connection == connectionGeneration && capture.connection == connectionGeneration &&
            peer.currentRunID == capture.runID && peer.deviceID == secondary.deviceID &&
            peer.generation == secondary.connection && radio?.identifier == primary.deviceID
    }
    private var a2SecondaryStopping = false
    private var a2RetiredSecondaryEvidence: (runID: UUID, value: [String: Any])?
    private var a2TakeProjectionEvidence: A2TakeProjectionEvidence?
    private var a2EmissionProjectionEvidence: A2EmissionProjectionEvidence?
    private var a2ExactTagConsensusPreflightEvidence: A2EmissionProjectionEvidence?
    private struct PostCommitClockObservation: Encodable {
        let runID: UUID, stage: String, queryHost: Double, secondaryValidationHost: Double
        let primary: A2ProjectionClockCapture, secondary: A2ProjectionClockCapture
        // Copy at most32 tuples per peer on the timing path. Estimation and
        // encoding below run only when the bounded final report is requested.
        func encode(to encoder: Encoder) throws {
            struct Report: Encodable {
                let schema = "coscam-postcommit-clocks-v1"
                let runID: UUID, stage: String, queryHost: Double, secondaryValidationHost: Double
                let primary: A2ProjectionClockCapture.Evidence, secondary: A2ProjectionClockCapture.Evidence
                let opticalSynchronizationVerified = false
                let scope = "Recorded request and send-time admission are history; new pre-target data can question physical validity. Live health is not synchronization qualification."
            }
            try Report(runID: runID, stage: stage, queryHost: queryHost, secondaryValidationHost: secondaryValidationHost,
                primary: primary.evidence(at: queryHost), secondary: secondary.evidence(at: secondaryValidationHost)).encode(to: encoder)
        }
    }
    private var postCommitFirstClockObservation: PostCommitClockObservation?
    private var postCommitLastClockObservation: PostCommitClockObservation?
    private struct PreAPIAdmissionObservation: Encodable {
        let stage: String, entryHost: Double?
        let adapter: A2TakeTagEvaluation, mainValid: Bool
        let trace: A2AttachReadinessDiagnostic
    }
    private var preAPIAdmissionRun: UUID?
    private var preAPIAdmissionCount = 0
    private var preAPIAdmissionFirst: PreAPIAdmissionObservation?
    private var preAPIAdmissionFailure: PreAPIAdmissionObservation?
    private var preAPIAdmissionLast: PreAPIAdmissionObservation?

    // Captured only on a typed capacity refusal. Clock evidence is expanded
    // during the existing final report serialization, never before a Take.
    private struct PreEntryCapacityClockObservation: Encodable {
        let runID: UUID, epoch: Int, stage: A2EmissionAdmissionFailure.Stage, host: Double
        let primaryCapacity: Bool, secondaryCapacity: Bool
        let primary: A2ProjectionClockCapture, secondary: A2ProjectionClockCapture?
        let primaryReady: A2CapacityReadyHistory, secondaryReady: A2CapacityReadyHistory?
        func encode(to encoder: Encoder) throws {
            struct Report: Encodable {
                let runID: UUID, epoch: Int, stage: A2EmissionAdmissionFailure.Stage, host: Double
                let primaryCapacity: Bool, secondaryCapacity: Bool
                let primary: A2ProjectionClockCapture.Evidence, secondary: A2ProjectionClockCapture.Evidence?
                let primaryReady: A2CapacityReadyHistory, secondaryReady: A2CapacityReadyHistory?
                let observationOnly = true
                let timingScope = "host and ready handledHosts are main-queue handling times, not exact capacity transition or optical times"
            }
            try Report(runID: runID, epoch: epoch, stage: stage, host: host,
                primaryCapacity: primaryCapacity, secondaryCapacity: secondaryCapacity,
                primary: primary.evidence(at: host), secondary: secondary?.evidence(at: host),
                primaryReady: primaryReady, secondaryReady: secondaryReady).encode(to: encoder)
        }
    }
    private var preEntryCapacityClockRun: UUID?
    private var preEntryCapacityClockCount = 0
    private var preEntryCapacityClockFirst: PreEntryCapacityClockObservation?
    private var preEntryCapacityClockLast: PreEntryCapacityClockObservation?
    private var a2CapacityReadyHistory = A2CapacityReadyHistory()
    private func recordPreEntryCapacityClocks(_ capture: A2OpticalCapture, epoch: Int,
        stage: A2EmissionAdmissionFailure.Stage, primaryCapacity: Bool, secondaryCapacity: Bool) {
        let host = CaptureTiming.now
        guard host.isFinite else { return }
        if preEntryCapacityClockRun != capture.runID {
            preEntryCapacityClockRun = capture.runID; preEntryCapacityClockCount = 0
            preEntryCapacityClockFirst = nil; preEntryCapacityClockLast = nil
        }
        let observation = PreEntryCapacityClockObservation(runID: capture.runID, epoch: epoch, stage: stage, host: host,
            primaryCapacity: primaryCapacity, secondaryCapacity: secondaryCapacity,
            primary: .init(deviceID: ordinaryA2DeviceID, connection: connectionGeneration,
                clock: a2OfficialTransport.shadowClock, writes: a2ClockWriteHistory),
            secondary: a2SecondaryPeer?.projectionClockCapture,
            primaryReady: a2CapacityReadyHistory, secondaryReady: a2SecondaryPeer?.capacityReadyHistory)
        preEntryCapacityClockCount += 1
        if preEntryCapacityClockFirst == nil { preEntryCapacityClockFirst = observation }
        preEntryCapacityClockLast = observation
    }

    private var a2EmissionPrimaryRequests = 0
    private var a2OrdinaryDualRunBinding: A2OrdinaryDualRunBinding?
    private struct EmissionCounters {
        let permit: A2EmissionComparisonPermit
        let primaryConnection: UUID, secondaryConnection: UUID
        let primaryPermits: Int, secondaryPermits: Int
        let primaryRequests: Int, secondaryRequests: Int
    }
    private var a2RetiredEmissionCounters: EmissionCounters?
    private var a2ClockWriteHistory = A2ClockWriteHistory()
    func a2ExactTagConsensusPreflightReport(runID: UUID) -> Data? {
        guard a2ExactTagConsensusPreflightEvidence?.runID == runID else { return nil }
        return a2ExactTagConsensusPreflightEvidence?.encodedReport()
    }
    // Bounded immutable clock copies only; no extra clock/peripheral reads or
    // persistence in the sender. The full guards still decide all authority.
    private func recordA2ExactTagConsensusPreflight(_ capture: A2OpticalCapture, at host: Double, targetHost: Double) {
        guard a2OfficialTransport.ordinaryDualExactTagConsensus else { return }
        let snapshot = a2OfficialTransport.readinessSnapshot(at: host, targetHost: targetHost)
        let primary = A2ProjectionClockCapture(deviceID: ordinaryA2DeviceID, connection: connectionGeneration,
            clock: a2OfficialTransport.shadowClock, writes: a2ClockWriteHistory)
        var peers: [A2EmissionProjectionEvidence.Peer] = [.init(role: "A",
            expectedEmit: capture.emissionPermit?.mask.includesPrimary ?? true, preflightHost: host,
            preflightEvaluation: .init(mode: .projectedDevicePlus78, reason: "clockOnly_" + snapshot.status.rawValue, values: snapshot.values),
            preparationClock: primary, actual: nil)]
        if let observation = a2SecondaryPeer?.consensusPreflightObservation(at: host, targetHost: targetHost) {
            peers.append(.init(role: "B", expectedEmit: capture.emissionPermit?.mask.includesSecondary ?? true,
                preflightHost: host, preflightEvaluation: observation.evaluation, preparationClock: observation.clock, actual: nil))
        }
        a2ExactTagConsensusPreflightEvidence = .init(runID: capture.runID,
            mask: capture.emissionPermit?.mask.rawValue ?? "ordinaryAB", originHost: host, targetHost: targetHost, peers: peers)
    }

    func a2TakeProjectionReport(runID: UUID) -> Data? {
        if a2EmissionProjectionEvidence?.runID == runID { return a2EmissionProjectionEvidence?.encodedReport() }
        guard a2TakeProjectionEvidence?.runID == runID else { return nil }
        return a2TakeProjectionEvidence?.encodedReport()
    }
    func a2SecondaryConnectionEvidence(runID: UUID) -> [String: Any]? {
        if let peer = a2SecondaryPeer, peer.currentRunID == runID { return peer.evidence }
        return a2RetiredSecondaryEvidence?.runID == runID ? a2RetiredSecondaryEvidence?.value : nil
    }
    // Only initial preparation may use construction run identity before its
    // first permit. A prepared idle pair cannot masquerade as an active shot.
    private func a2PeerRunMatches(_ peer: A2DualPeer, runID: UUID) -> Bool {
        if let current = peer.currentRunID { return current == runID }
        return a2OrdinarySession == nil && peer.cumulativeTakePermitCount == 0 &&
            peer.cumulativeTakeRequestCount == 0 && peer.runID == runID
    }
    func retireExpiredIdleOrdinarySession() {
        dispatchPrecondition(condition: .onQueue(.main))
        if a2OrdinarySessionID != nil, a2OrdinaryShot == nil,
           a2UserConfiguration == nil, !a2OrdinaryPairIdentityCurrent { release() }
    }
    private func a2SecondaryCurrent(runID: UUID) -> Bool {
        guard let peer = a2SecondaryPeer else { return ordinaryA2SecondaryDeviceID == nil }
        return a2PeerRunMatches(peer, runID: runID) && peer.isActive && peer.deviceID == ordinaryA2SecondaryDeviceID &&
            peer.deviceID != ordinaryA2DeviceID
    }
    private enum A2DiscoveryOrigin: String { case advertisement, systemConnected }
    private var systemConnectedScanQueried = false
    private struct OrdinaryA2Discovery {
        let runID: UUID
        let deviceID: UUID
        let startedHost: Double
        let deadlineHost: Double
        // Actual candidate observation, not necessarily a radio advertisement.
        var candidateObservedHost: Double?
        var candidateOrigin: A2DiscoveryOrigin?
        var connectionAttempted = false
    }
    private var ordinaryA2Discovery: OrdinaryA2Discovery?
    private var ordinaryA2DiscoveryTimeout: DispatchWorkItem?
    private var a2OrdinaryRunAuthorized: Bool {
        if let configuration = a2UserConfiguration, a2ReusingOrdinarySession,
           a2OrdinaryShot == nil, let peer = a2SecondaryPeer {
            return a2SelectedRunAccepts(configuration) &&
                a2PreparationSecondaryScopeCurrent(peer, runID: configuration.runID)
        }
        if let configuration = a2UserConfiguration, let shot = a2OrdinaryShot {
            return shot.runID == configuration.runID && a2CurrentOrdinaryShot(shot) &&
                a2OrdinaryPairIdentityCurrent && a2SelectedRunAccepts(configuration)
        }
        guard let configuration = a2UserConfiguration, a2SelectedRunAccepts(configuration),
              ordinaryA2Selected, captureEnabled, let discovery = ordinaryA2Discovery,
              discovery.runID == configuration.runID, discovery.deviceID == ordinaryA2DeviceID,
              discovery.candidateObservedHost != nil, discovery.candidateOrigin != nil, discovery.connectionAttempted else { return false }
        return true
    }
    var ordinaryA2Readiness: String? {
        guard ordinaryA2Selected, ordinaryA2DeviceID != nil,
              FlashConnectionRoute.forName(ordinaryA2Name ?? "") == .a2StagedDiagnostic else {
            return "外部フラッシュ設定でA2を選択してください"
        }
        if let secondary = ordinaryA2SecondaryDeviceID,
           secondary == ordinaryA2DeviceID || FlashConnectionRoute.forName(ordinaryA2SecondaryName ?? "") != .a2StagedDiagnostic {
            return "異なるA2を2台選択するか、2台目の選択を解除してください"
        }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if a2OrdinaryWriteAuthority == nil,let primary=ordinaryA2DeviceID,let secondary=ordinaryA2SecondaryDeviceID,
           !A2OrdinaryWriteAuthority.continuousColdReadiness(primary:primary,secondary:secondary) {
            return "前の二灯結果・設定復帰・実切断の確認待ちです。自動再送はしません"
        }
#endif
        if ordinaryA2Busy { return connecting ? "A2へ接続しています" : "A2の撮影準備中です" }
        if a2ClockDiagnosticBusy { return "A2の時計記録が完了するまでお待ちください" }
        if radio != nil || connecting {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if let authority=a2OrdinaryWriteAuthority,a2OrdinaryPairIdentityCurrent,a2OrdinaryShot==nil,authority.continuousLeaseLive {
                let remaining=authority.continuousRemainingSpacing(at:CaptureTiming.now)
                return remaining>0 ? "研究用二灯の次の撮影まで約\(Int(ceil(remaining)))秒です（充電完了は未検証）":nil
            }
#endif
            if a2OrdinaryPairIdentityCurrent, a2OrdinaryShot == nil, let session = a2OrdinarySession,
               let ended = session.lastCompletedHost, let spacing = a2OrdinaryTrialSpacingSeconds {
                let remaining = spacing - (CaptureTiming.now - ended)
                if remaining > 0 { return "研究用二灯の次の撮影まで約\(Int(ceil(remaining)))秒です（充電完了は未検証）" }
            } else { return "現在のトリガーを切断してください" }
        }
        return nil
    }
    private var reconnectRequested = false
    private var reconnectOnResume = true
    private var central: CBCentralManager?
    private var diagnosticCallbackProxy: FlashCallbackProxy?
    // Explicit bounded A2 authority: receipt off main; state and writes stay on main.
    private var a2ClockCentralCallbackProxy: A2ClockCallbackBridge?
    private var a2ClockPeripheralCallbackProxy: A2ClockCallbackBridge?
    private var a2CallbackRun: A2CallbackRun? {
        if let record = a2ClockDiagnostic { return .clock(record.runID) }
        if let id = a2OrdinarySessionID { return .ordinarySession(id) }
        if let c = a2UserConfiguration, a2OrdinaryRunAuthorized || A2ProjectedTakeComparison.accepts(c) { return .optical(c.runID) }
        return nil
    }
    var a2OpticalCallbackMode: String { a2ClockPeripheralCallbackProxy == nil ? "main" : "earlySerialSnapshotMainWrite" }
    // A non-firing foreground UI run creates only temporary Sync/Time authority.
    // Optical authority still requires its separately gated one-shot path.
    @Published private(set) var a2ClockDiagnosticBusy = false
    @Published private(set) var a2ClockDiagnosticStatus = ""
    @Published private(set) var a2ClockDiagnosticReport: URL?
    private var a2ClockDiagnostic: A2ClockDiagnostic?
    private var a2ClockDiagnosticFinishingID: UUID?
    private var a2UserConfiguration: A2OpticalConfiguration?
    private var a2OpticalConfiguration: A2OpticalConfiguration? {
        if a2UserConfiguration?.entrySource == .ordinary { return a2OrdinaryRunAuthorized ? a2UserConfiguration : nil }
        return A2OpticalUserInterface.compiledIn ? a2UserConfiguration : A2OpticalLaunch.configuration
    }
    private var a2OfficialClockProbeEnabled: Bool {
        if a2ClockDiagnostic != nil { return true } // Explicit non-firing foreground UI run only.
        if a2OrdinarySessionID != nil, a2OrdinaryPairIdentityCurrent { return true }
        if a2UserConfiguration?.entrySource == .ordinary { return a2OrdinaryRunAuthorized }
#if DEBUG && COSCAM_INTERNAL_TOOLS && COSCAM_A2_OFFICIAL_TRANSPORT
        return A2OpticalUserInterface.compiledIn ? a2UserConfiguration != nil : CameraDeveloperTools.arguments.contains("--cos-cam-check-a2-official-clock")
#else
        return false
#endif
    }
    private var a2InitialTimeProbeEnabled: Bool {
        a2OfficialClockProbeEnabled && (a2ClockDiagnostic != nil || a2OrdinaryRunAuthorized || A2OpticalUserInterface.compiledIn || CameraDeveloperTools.arguments.contains("--cos-cam-a2-initial-time-once"))
    }
    private var a2InitialTimeWork: DispatchWorkItem?
    private var a2OpticalControlEndpoint: CBCharacteristic?
    private var a2LowPower = A2LowPowerPreparation()
    private var a2LowPowerDiagnostics = A2LowPowerPreparationDiagnostics()
    private struct A2LowPowerStart {
        let runID: UUID, connection: UUID
        let peripheral: ObjectIdentifier?, endpoint: ObjectIdentifier?
        let requestedHost: Double, deadlineHost: Double
        let boundedClockReadiness: Bool
        let secondaryConnection: UUID?
    }
    private var a2LowPowerCommandAdmission: [String: A2LowPowerReadinessEvidence] = [:]
    private var a2LowPowerStart: A2LowPowerStart?
    private var a2LowPowerStartOwnerCurrent: (() -> Bool)?
    private var a2LowPowerStartEvidence: [String: Any]?
    private var a2LowPowerStartChecks = 0
    private var a2LowPowerCapacityWaitChecks = 0
    func a2OpticalLowPowerEvidence(runID: UUID) -> [String: Any]? {
        guard a2LowPowerStart?.runID == (a2OrdinarySessionID ?? runID), var evidence = a2LowPowerStartEvidence else { return nil }
        evidence["capacityWaitChecksScope"] = "manualModeOnly; legacy counter excludes power"
        evidence["commandDiagnostics"] = a2LowPowerDiagnostics.evidence
        evidence["commandAdmission"] = a2LowPowerCommandAdmission.mapValues {
            $0.encodedReport().flatMap { try? JSONSerialization.jsonObject(with: $0) } as Any? ?? NSNull()
        }
        evidence["commandAdmissionScope"] = "ordinary dual only; one clock query per admission, original deadline; no write retries"
        evidence["commandAdmissionHostScope"] = "observation and command-admission terminal host use admission-entry time; deadlineExpired terminal host is timeout callback time; actual clock query hosts are in clockGuard; command request/return hosts are in commandDiagnostics"
        return evidence
    }
    private var a2LowPowerTimeout: DispatchWorkItem?
    private weak var a2OpticalCapture: A2OpticalCapture?
    private var a2OpticalEnabled: Bool { a2InitialTimeProbeEnabled && a2OpticalConfiguration != nil }
    private var a2PreparationOnlyEnabled: Bool { a2InitialTimeProbeEnabled && A2PreparationLaunch.runID != nil }
    private var a2SettingsProbeEnabled: Bool { a2ClockDiagnostic == nil && (a2OpticalEnabled || a2PreparationOnlyEnabled) }
    private var a2OfficialTransport = A2OfficialTransportSession()
    private let a2ClockShadowRecorder = A2ClockProjectionRecorder()
    private var a2LinkConnectedHost: Double?
    private var a2InactiveObserver: NSObjectProtocol?
    private func makeCentral() -> CBCentralManager {
        if ordinaryA2Discovery != nil {
            let proxy = A2ClockCallbackBridge(owner: self)
            a2ClockCentralCallbackProxy = proxy
            return CBCentralManager(delegate: proxy,
                queue: DispatchQueue(label: "a2.clock-receipt", qos: .userInitiated))
        }
#if DEBUG && COSCAM_INTERNAL_TOOLS
        if CameraDeveloperTools.arguments.contains("--cos-cam-a2-early-clock-callbacks") || A2ProjectedTakeComparison.enabled {
            let proxy = A2ClockCallbackBridge(owner: self)
            a2ClockCentralCallbackProxy = proxy
            return CBCentralManager(delegate: proxy,
                queue: DispatchQueue(label: "a2.clock-receipt", qos: .userInitiated))
        }
#endif
        // Keep generation validation, payload creation, and the actual write on
        // main. The unrelated legacy radio timing proxy remains unavailable to A2.
        if A2OpticalUserInterface.compiledIn || a2OfficialClockProbeEnabled { return CBCentralManager(delegate: self, queue: .main) }
        if CameraDeveloperTools.arguments.contains("--cos-cam-check-radio-timing") &&
           CameraDeveloperTools.arguments.contains("--cos-cam-radio-background-callbacks") {
            let proxy = FlashCallbackProxy(owner:self)
            diagnosticCallbackProxy = proxy
            return CBCentralManager(delegate:proxy,queue:DispatchQueue(label:"flash.callback-timing",qos:.userInitiated))
        }
        return CBCentralManager(delegate:self,queue:.main)
    }
    private var known: [UUID: CBPeripheral] = [:]
    private var radio: CBPeripheral?
    private var connectionRoute: FlashConnectionRoute = .existingTrigger
    private(set) var a2ServiceInventory = A2ServiceInventory()
    private var a2Probe = A2PassiveSubscriptionProbe()
    private var a2NotifyEndpoints: [String: CBCharacteristic] = [:]
    private let a2DiagnosticPlan: A2AuthenticationObservation.Plan = .authenticationOnly
    private var a2Authentication = A2AuthenticationObservation(plan: .authenticationOnly)
    private var a2AuthEndpoint: CBCharacteristic?
    private var endpoints: [String: CBCharacteristic] = [:]
    private var subscriptions = Set<String>()
    private var subscriptionStarted = false
    private var authSent = false
    private var scanRequested = false
    private var timeout: DispatchWorkItem?
    var qualifiedTimingInvalidation: (() -> Void)?
    var foregroundSelectionChanged: ((ForegroundFlashSelection) -> Void)?
    private var connectionGeneration = UUID()
    private var controlQueue: [Data] = []
    private var controlInFlight = false
    private(set) var lastControlWriteHost: Double = 0
    private var radioTraceActive = false
    private var radioTraceEvents: [[String:Any]] = []
    private var radioPreflightReceipts: [[String:Any]] = []
    private var radioTraceSequence = 0
    private var radioTracePending: (sequence:Int, host:Double, kind:Int)?
    // These times describe host callbacks, not over-the-air packet timestamps.
    func beginRadioTimingDiagnostic() -> Bool {
        guard CameraDeveloperTools.arguments.contains("--cos-cam-check-radio-timing"),
              canTest, !radioTraceActive else { return false }
        radioTraceEvents = radioPreflightReceipts; radioPreflightReceipts = []
        radioTraceSequence = 0; radioTracePending = nil
        radioTraceActive = true
        for (uuid, endpoint) in endpoints where endpoint.properties.contains(.notify) {
            traceRadio("subscription", extra:["uuid":uuid,"isNotifying":endpoint.isNotifying])
        }
        return true
    }
    func endRadioTimingDiagnostic() -> [[String:Any]] {
        radioTraceActive = false; radioTracePending = nil
        return radioTraceEvents
    }
    var radioTimingSnapshot: [[String:Any]] { radioTraceEvents }
    var radioAcknowledgementHosts: [Double] {
        radioTraceEvents.filter { $0["event"] as? String == "ack" && $0["success"] as? Bool == true }
            .compactMap { $0["host"] as? Double }
    }
    private func traceRadio(_ event: String, receivedHost: Double? = nil, extra: [String:Any] = [:]) {
        guard radioTraceActive else { return }
        var value = extra
        let handled = CaptureTiming.now
        value["event"] = event; value["host"] = receivedHost ?? handled
        value["handledHost"] = handled
        value["connection"] = connectionGeneration.uuidString
        radioTraceEvents.append(value)
    }
    private var completion: (() -> Void)?
    private(set) var diagnosticMulti: FlashMultiDiagnostic?
    private var lastTest: Date = .distantPast
    private var backgroundObserver: NSObjectProtocol?
    override init() {
        super.init()
        // The ordinary interface offers one current capture path. Earlier
        // experimental selections are only retained on a diagnostic launch.
        if !CameraDeveloperTools.enabled && !ordinaryA2Selected {
            if !fixedProfileEnabled { fixedProfileEnabled = true }
            if !opticalSyncEnabled { opticalSyncEnabled = true }
        }
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {self?.cancelNGroup()}
            self?.a2OfficialTransport.invalidate(.background)
            self?.release(); self?.status = "接続を休止しています"
        }
        if A2OpticalUserInterface.compiledIn || a2OfficialClockProbeEnabled { installA2InactiveObserver() }
    }
    private func installA2InactiveObserver() {
        guard a2InactiveObserver == nil else { return }
        a2InactiveObserver = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
            guard let self, self.nGroupBusy || self.connectionRoute == .a2StagedDiagnostic || self.ordinaryA2Busy || self.hasArmedA2PhaseComparison || self.a2PhaseComparison.active != nil || self.hasArmedA2EmissionComparison || self.a2EmissionComparison.active != nil else { return }
            MainActor.assumeIsolated {self.cancelNGroup()}
            self.a2OfficialTransport.invalidate(.background)
            self.release(); self.status = "A2の通信試験を中断しました"
        }
    }
    deinit {
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        if let a2InactiveObserver { NotificationCenter.default.removeObserver(a2InactiveObserver) }
    }
    var authenticatedConnection: UUID? { connected ? connectionGeneration : nil }
    var canTest: Bool { !nGroupBusy && nLegacyConnectionAllowed && connectionRoute.permitsExistingAuthentication &&
        FlashConnectionRoute.forName(radio?.name ?? "").permitsExistingAuthentication &&
        connected && !applying && !coolingDown && !awaitingCapture && appliedStops == stops }
    var captureConnection: UUID? { canTest ? connectionGeneration : nil }
    var captureReadiness: String {
        if !connected { return "トリガー未接続" }
        if applying { return "光量を送信中" }
        if awaitingCapture { return "撮影開始を待っています" }
        if coolingDown { return "次の発光を準備中" }
        if appliedStops != stops { return "光量を送信してください" }
        return "シャッター連動オン"
    }
    func resumeConnection() {
        guard !nGroupBusy,nLegacyConnectionAllowed,!ordinaryA2Selected, !ordinaryA2Busy, !a2ClockDiagnosticBusy else { return }
        if A2OpticalUserInterface.compiledIn,
           FlashConnectionRoute.forName(rememberedName ?? "") == .a2StagedDiagnostic { return }
        guard reconnectOnResume, rememberedID != nil, radio == nil, !scanning else { return }
        reconnect()
    }
    func reconnect() {
        guard !nGroupBusy,nLegacyConnectionAllowed,!ordinaryA2Selected, !ordinaryA2Busy, !a2ClockDiagnosticBusy, radio == nil, rememberedID != nil else { return }
        reconnectOnResume = true; reconnectRequested = true; scanRequested = false
        if central == nil { central = makeCentral() }
        else if central?.state == .poweredOn { connectRemembered() }
        else { status = "Bluetooth設定を確認してください" }
    }
    private func connectRemembered() {
        guard reconnectRequested, let id = rememberedID, let central else { return }
        reconnectRequested = false
        guard let peripheral = central.retrievePeripherals(withIdentifiers: [id]).first else {
            status = "前回のトリガーを取得できません。検索し直してください"; return
        }
        known[id] = peripheral
        connect(Device(id: id, name: rememberedName ?? peripheral.name ?? "前回のトリガー", strength: 0))
    }
    func scan() {
        guard !nGroupBusy,!ordinaryA2Busy, !a2ClockDiagnosticBusy, radio == nil else { return }
        reconnectRequested = false
        devices = []; known = [:]; systemConnectedScanQueried = false; scanRequested = true
        if central == nil { central = makeCentral() }
        else if central?.state == .poweredOn { beginScan() }
        else { status = "Mac・iPhoneのBluetooth設定を確認してください" }
    }
    private func beginScan() {
        guard scanRequested else { return }
        scanRequested = false; scanning = true; status = "トリガーを探しています"
        central?.scanForPeripherals(withServices: nil)
        if let central { discoverSystemConnectedA2(central) }
        if ordinaryA2Discovery != nil { return } // Its original absolute discovery deadline stays armed.
        guard scanning else { return } // A rejected candidate may have released this scan.
        armTimeout(seconds: 15) { [weak self] in
            guard let self else { return }
            self.central?.stopScan(); self.scanning = false
            self.status = self.devices.isEmpty ? "見つかりません。公式アプリを終了し、トリガーを再起動して検索してください" : "接続するトリガーを選んでください"
        }
    }
    // Current system membership is candidate evidence only. CoreBluetooth still
    // requires this manager's own connect/didConnect before GATT/auth/clock use.
    // Services match ANY listed UUID; the full existing GATT validation follows.
    private func discoverSystemConnectedA2(_ manager: CBCentralManager) {
        guard self.central === manager, manager.state == .poweredOn, scanning,
              !systemConnectedScanQueried, radio == nil, !connecting,
              UIApplication.shared.applicationState == .active else { return }
        systemConnectedScanQueried = true
        let expectedID = ordinaryA2Selected ? ordinaryA2DeviceID : rememberedID
        let expectedName = ordinaryA2Selected ? ordinaryA2Name : rememberedName
        guard let expectedID, let expectedName,
              FlashConnectionRoute.forName(expectedName) == .a2StagedDiagnostic else { return }
        let returned = manager.retrieveConnectedPeripherals(withServices:
            [CBUUID(string: "FFF0"), CBUUID(string: "FEC0"), CBUUID(string: "FFE0")])
        let observedHost = CaptureTiming.now
        guard observedHost.isFinite, observedHost >= 0, self.central === manager,
              manager.state == .poweredOn, scanning, UIApplication.shared.applicationState == .active else { return }
        CaptureAttemptJournal.shared.record(.flashConnection,
            sequenceID: ordinaryA2Discovery?.runID ?? connectionGeneration, host: observedHost,
            values: ["metadataCount": Double(returned.count)],
            labels: ["connectionPhase": "a2SystemConnectedQuery", "source": A2DiscoveryOrigin.systemConnected.rawValue])
        // Never substitute remembered text for a nil/unknown current name.
        // Only the already selected/remembered exact A2 identity is offered.
        guard let peripheral = returned.first(where: { $0.identifier == expectedID }),
              let name = peripheral.name, name == expectedName,
              FlashConnectionRoute.forName(name) == .a2StagedDiagnostic else { return }
        known[peripheral.identifier] = peripheral
        let item = Device(id: peripheral.identifier, name: name, strength: 0)
        if let index = devices.firstIndex(where: { $0.id == item.id }) { devices[index] = item }
        else { devices.append(item) }
        observeA2DiscoveryCandidate(peripheral, name: name, origin: .systemConnected, host: observedHost)
    }
    private func observeA2DiscoveryCandidate(_ peripheral: CBPeripheral, name: String,
                                            origin: A2DiscoveryOrigin, host: Double) {
        guard FlashConnectionRoute.forNames([name, peripheral.name ?? ""]) == .a2StagedDiagnostic,
              host.isFinite, host >= 0 else { return }
        CaptureAttemptJournal.shared.record(.flashConnection,
            sequenceID: ordinaryA2Discovery?.runID ?? connectionGeneration, host: host,
            labels: ["connectionPhase": "a2DiscoveryCandidateObserved", "source": origin.rawValue,
                     "connectionRoute": FlashConnectionRoute.a2StagedDiagnostic.rawValue,
                     "peripheralID": peripheral.identifier.uuidString])
        if let discovery = ordinaryA2Discovery, !discovery.connectionAttempted,
           discovery.deviceID == peripheral.identifier {
            guard host >= discovery.startedHost, host < discovery.deadlineHost,
                  UIApplication.shared.applicationState == .active else {
                release(); status = "A2の探索期限が切れました。もう一度シャッターを押してください"; return
            }
            ordinaryA2Discovery?.candidateObservedHost = host
            ordinaryA2Discovery?.candidateOrigin = origin
            central?.stopScan(); scanning = false; scanRequested = false
            status = "撮影用のA2を確認しました"
        }
    }
    private func a2CandidateMayConnectLocally(_ peripheral: CBPeripheral, origin: A2DiscoveryOrigin?,
                                            selectedName: String?) -> Bool {
        // Revalidate mutable name after preparation awaits. An old query result
        // cannot authorize an unnamed, changed or differently selected device.
        if origin == .systemConnected {
            guard ordinaryA2Selected, peripheral.identifier == ordinaryA2DeviceID,
                  let name = peripheral.name, let selectedName,
                  name == selectedName, name == ordinaryA2Name,
                  FlashConnectionRoute.forName(name) == .a2StagedDiagnostic else { return false }
            // System membership may be locally disconnected. A fresh local
            // connect/didConnect is still required before GATT or capture use.
            return peripheral.state == .disconnected || peripheral.state == .connected
        }
        return peripheral.state == .disconnected
    }
    func connect(_ device: Device) {
        guard !nGroupBusy,nLegacyConnectionAllowed else{return}
        clearArmedA2PhaseComparison(); invalidateArmedA2EmissionComparison()
        guard !a2ClockDiagnosticBusy || a2ClockDiagnostic != nil else { return }
        guard radio == nil, let peripheral = known[device.id] else { return }
        let route = FlashConnectionRoute.forNames([device.name, peripheral.name ?? ""])
        guard !ordinaryA2Selected || route == .a2StagedDiagnostic else { return }
        guard !ordinaryA2Busy || (a2OrdinaryRunAuthorized && ordinaryA2Discovery?.deviceID == device.id) else { return }
        if a2ClockCentralCallbackProxy != nil {
            guard route == .a2StagedDiagnostic, a2CallbackRun != nil else {
                status = "この受信モードの時計記録・明示一回比較の条件が一致しません"; return
            }
        }
        guard !route.permitsExistingAuthentication || FlashWire.authenticate(code: code) != nil else { status = "接続コードは半角数字6桁です"; return }
        // In the UI build, selecting an A2 elsewhere is discovery only. Only
        // the explicit one-shot entry may create the bounded connection.
        if (A2OpticalUserInterface.compiledIn || ordinaryA2Selected), route == .a2StagedDiagnostic, a2UserConfiguration == nil, a2ClockDiagnostic == nil {
            status = "A2は撮影画面の白いシャッターから接続します"; return
        }
        connectionRoute = route; a2ServiceInventory = A2ServiceInventory()
        a2Probe = A2PassiveSubscriptionProbe(); a2NotifyEndpoints = [:]
        a2Authentication = A2AuthenticationObservation(plan: a2DiagnosticPlan); a2AuthEndpoint = nil
        a2OfficialTransport.invalidate(.replaced)
        preAPIAdmissionRun = nil; preAPIAdmissionCount = 0; preAPIAdmissionFirst = nil; preAPIAdmissionFailure = nil; preAPIAdmissionLast = nil
        postCommitFirstClockObservation = nil; postCommitLastClockObservation = nil
        a2TakeProjectionEvidence = nil; a2EmissionProjectionEvidence = nil; a2ExactTagConsensusPreflightEvidence = nil; a2EmissionPrimaryRequests = 0; a2RetiredEmissionCounters = nil
        a2ClockWriteHistory = A2ClockWriteHistory()
        a2CapacityReadyHistory = A2CapacityReadyHistory()
        preEntryCapacityClockRun = nil; preEntryCapacityClockCount = 0
        preEntryCapacityClockFirst = nil; preEntryCapacityClockLast = nil
        a2OfficialTransport = A2OfficialTransportSession(enabled: route == .a2StagedDiagnostic && a2OfficialClockProbeEnabled)
        a2LinkConnectedHost = nil
        a2LowPower = A2LowPowerPreparation(); a2OpticalControlEndpoint = nil
        a2LowPowerDiagnostics = A2LowPowerPreparationDiagnostics()
        a2LowPowerCommandAdmission = [:]; a2LowPowerStart = nil; a2LowPowerStartOwnerCurrent = nil; a2LowPowerStartEvidence = nil; a2LowPowerStartChecks = 0; a2LowPowerCapacityWaitChecks = 0
        a2OpticalCapture = nil
        // Disable automatic retry before asking CoreBluetooth to connect: the
        // app can resign active while didConnect is still pending.
        reconnectOnResume = !(route == .a2StagedDiagnostic && a2OfficialClockProbeEnabled)
        timeout?.cancel(); central?.stopScan(); scanning = false; connecting = true
        endpoints = [:]; subscriptions = []; subscriptionStarted = false; authSent = false
        connectionGeneration = UUID(); qualifiedTimingInvalidation?(); radio = peripheral
        if a2OrdinaryWriteRequired {
            guard a2OrdinaryWriteAuthority?.bind(role:.primary,device:peripheral.identifier,
                generation:connectionGeneration,at:CaptureTiming.now) == true else {
                release();status="A2通常書込みの接続所有者を確認できません";return
            }
        }
        if let condition = a2UserConfiguration, condition.emissionPermit != nil {
            guard a2EmissionComparison.bindPrimary(runID: condition.runID, deviceID: device.id, connection: connectionGeneration) else {
                release(); status = "発光比較の接続許可が失効しました。再接続しません"; return
            }
        }
        if let condition = a2UserConfiguration, A2OrdinaryDualCapture.accepts(condition) {
            guard a2OrdinaryDualRunBinding?.bindPrimary(runID: condition.runID,
                deviceID: device.id, connection: connectionGeneration) == true else {
                release(); status = "通常二灯の初回接続が一致しません。再接続しません"; return
            }
        }
        if let condition=a2UserConfiguration, condition.comparisonPermitID != nil {
            guard a2PhaseComparison.bindPrimary(runID:condition.runID,deviceID:device.id,connection:connectionGeneration) else {
                release(); status="比較の接続許可が失効しました。再接続しません"; return
            }
        }
        if a2ClockCentralCallbackProxy != nil {
            let proxy = A2ClockCallbackBridge(owner: self, generation: connectionGeneration, run: a2CallbackRun)
            a2ClockPeripheralCallbackProxy = proxy; peripheral.delegate = proxy
        } else { peripheral.delegate = diagnosticCallbackProxy ?? self }
        status = "\(device.name)に接続しています"
        connectionReceipt("connectRequested")
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let authority=a2OrdinaryWriteAuthority,authority.continuousResearchScope != nil {
            guard let manager=central,authority.continuousObserveConnectRequest(role:.primary,generation:connectionGeneration) else {
                release();status="Continuous primary connection request ownership rejected";return
            }
            nPrimaryConnectRequestGeneration=connectionGeneration;manager.connect(peripheral)
        } else {nPrimaryConnectRequestGeneration=connectionGeneration;central?.connect(peripheral)}
#else
        nPrimaryConnectRequestGeneration=connectionGeneration;central?.connect(peripheral)
#endif
        armTimeout(seconds: 15) { [weak self] in
            self?.connectionReceipt("timeout")
            self?.fail("接続・認証が完了しませんでした。トリガーを再起動して再接続してください")
        }
    }
    func disconnect() { reconnectOnResume = false;MainActor.assumeIsolated {cancelNGroup()};release();status = "未接続" }
    private func release(invalidateCapture: Bool = true, preservingOrdinaryBusy: Bool = false,
        ordinaryBindingFailure: (runID: UUID, session: A2OrdinarySession)? = nil) {
        let nClosingPrimaryWitness:A2GroupLegacyPrimaryWitness?
        if a2OrdinaryWriteAuthority==nil && a2SecondaryPeer==nil,let radio {
            if let central,nLegacyPrimaryWitnesses.count<64,
               let witness=A2GroupLegacyPrimaryWitness(central:central,peripheral:radio,generation:connectionGeneration,
                    connectRequestObserved:nPrimaryConnectRequestGeneration==connectionGeneration,
                    didConnectObserved:nPrimaryDidConnectGeneration==connectionGeneration) {
                nLegacyPrimaryWitnesses.append(witness);nClosingPrimaryWitness=witness
            } else {nLegacyRetirementObstruction="legacyPrimaryRetirementEvidenceUnavailable";nClosingPrimaryWitness=nil}
        } else {nClosingPrimaryWitness=nil}
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        let closingAuthority=a2OrdinaryWriteAuthority
        let closingWitness: A2ClosingPairWitness? = closingAuthority == nil && a2SecondaryPeer==nil ? nil:A2ClosingPairWitness()
        let preservingKnownAcquisition=closingAuthority != nil && a2OpticalCapture?.acquisitionStarted == true
        if let authority=closingAuthority,let witness=closingWitness {
            if let central,let radio,let proxy=a2ClockCentralCallbackProxy,central.delegate === proxy {
                // Only the current dedicated callback manager can be handed to
                // the closing observer. Shared/foreign delegates are untouched.
                _=witness.track(role:.primary,device:authority.primaryID,generation:connectionGeneration,central:central,peripheral:radio)
            } else {witness.recordNoConnectionStarted(role:.primary,device:authority.primaryID,generation:authority.continuousKnownGeneration(.primary),
                connectRequestCount:authority.continuousConnectionRequestCount(.primary),knownDidConnect:authority.continuousRoleDidConnect(.primary))}
            if let peer=a2SecondaryPeer {peer.prepareContinuousClosingWitness(witness)}
            else {witness.recordNoConnectionStarted(role:.secondary,device:authority.secondaryID,generation:authority.continuousKnownGeneration(.secondary),
                connectRequestCount:authority.continuousConnectionRequestCount(.secondary),knownDidConnect:authority.continuousRoleDidConnect(.secondary))}
            authority.continuousClosingObservation = { [weak self] in self?.objectWillChange.send() }
            authority.continuousAttachClosingWitness(witness)
        }
        if closingAuthority==nil,let witness=closingWitness,let peer=a2SecondaryPeer {
            if nPrimaryDidConnectGeneration != connectionGeneration ||
                ![.subscribing,.clock,.preparing,.ready].contains(peer.phase) {
                nLegacyRetirementObstruction="legacyUnsealedPairDidConnectUnverified"
            }
            if let central,let radio {_=witness.track(role:.primary,device:radio.identifier,generation:connectionGeneration,central:central,peripheral:radio)}
            peer.prepareContinuousClosingWitness(witness)
        }
        if let witness=closingWitness {
            if nLegacyPairWitnesses.count<64 {nLegacyPairWitnesses.append(witness)}
            else {nLegacyRetirementObstruction="legacyPairRetirementHistoryLimit"}
        }
        if let authority=closingAuthority,!nLegacyAuthorities.contains(where:{$0===authority}) {
            if nLegacyAuthorities.count<64 {nLegacyAuthorities.append(authority)}
            else {nLegacyRetirementObstruction="legacyAuthorityRetirementHistoryLimit"}
        }
        let nClosingManagerRetained=closingWitness != nil || nClosingPrimaryWitness != nil
        cancelContinuousIdleTimer()
#else
        let preservingKnownAcquisition=false
        let nClosingManagerRetained=nClosingPrimaryWitness != nil
        if a2SecondaryPeer != nil || a2OrdinaryWriteAuthority != nil {nLegacyRetirementObstruction="legacyPairRetirementRequiresContinuousBuild"}
#endif
        if let authority=a2OrdinaryWriteAuthority {
            authority.close(reason:"release",at:CaptureTiming.now)
            a2RetiredOrdinaryWriteEvidence=authority.evidence
        }
        if a2OrdinarySessionID != nil {
            var finalSession = ordinaryBindingFailure?.session ?? a2OrdinarySession
            let finalRun = ordinaryBindingFailure?.runID ?? finalSession?.activeShot?.runID ??
                a2OrdinaryShot?.runID ?? (a2RetiredOrdinarySessionEvidence?["runID"] as? String).flatMap(UUID.init(uuidString:))
            finalSession?.close(.invalidated, counters: a2OrdinaryCumulativeCounters)
            if let finalRun, let finalSession {
                a2RememberOrdinarySessionEvidence(a2OrdinarySessionEvidenceValue(finalSession, runID: finalRun), runID: finalRun)
            }
            a2OrdinarySessionID = nil; a2OrdinaryShot = nil; a2OrdinarySession = nil
            a2ReusingOrdinarySession = false
        }
        if let permit = a2UserConfiguration?.emissionPermit, let peer = a2SecondaryPeer {
            a2RetiredEmissionCounters = .init(permit: permit, primaryConnection: connectionGeneration,
                secondaryConnection: peer.generation, primaryPermits: a2OfficialTransport.statistics.takeWrites,
                secondaryPermits: peer.takePermitCount, primaryRequests: a2EmissionPrimaryRequests,
                secondaryRequests: peer.takeRequestCount)
            peer.closeEmissionRun(permitID: permit.runID)
        }
        clearArmedA2PhaseComparison(); invalidateArmedA2EmissionComparison(); a2PhaseComparison.invalidate(); a2EmissionComparison.invalidate()
        if let peer = a2SecondaryPeer {
            a2SecondaryStopping = true
            peer.stop(reason: "groupCleanup")
            a2RetiredSecondaryEvidence = (peer.currentRunID ?? peer.runID, peer.evidence)
            peer.onFFE1 = nil; peer.onEvent = nil; peer.onInvalidated = nil
            a2SecondaryPeer = nil; a2SecondaryStopping = false
        }
        let cleanupConnection = connectionGeneration
        a2InitialTimeWork?.cancel(); a2InitialTimeWork = nil
        if a2LowPower.phase == .needsMode { recordA2LowPowerStart("releasedBeforeManualWrite", flags: ["connectionRetained": false], at: CaptureTiming.now) }
        a2LowPowerStartOwnerCurrent = nil
        a2LowPowerTimeout?.cancel(); a2LowPowerTimeout = nil; a2LowPower.cancel()
        a2LowPowerDiagnostics.stopped(connection: cleanupConnection, reason: "released", at: CaptureTiming.now)
        if let capture = a2OpticalCapture, !capture.willCaptureHandled,!preservingKnownAcquisition { capture.cancel("A2 connection released before capture callback") }
        a2OpticalCapture = nil; a2OpticalControlEndpoint = nil
        if a2OfficialTransport.generation == cleanupConnection {
            a2OfficialTransport.invalidate(.cancelled)
            recordA2OfficialTransportSummary()
        }
        a2LinkConnectedHost = nil
        a2Probe.cancel()
        if radio != nil { connectionReceipt("releaseRequested") }
        if invalidateCapture && !preservingKnownAcquisition { qualifiedTimingInvalidation?(); cancelCaptureState() }
        timeout?.cancel(); timeout = nil; connectionGeneration = UUID();nPrimaryConnectRequestGeneration=nil;nPrimaryDidConnectGeneration=nil
        a2CapacityReadyHistory = A2CapacityReadyHistory()
        central?.stopScan(); scanning = false; scanRequested = false; reconnectRequested = false
        connected = false; connecting = false; applying = false; coolingDown = false; appliedStops = nil
        diagnosticMulti = nil
        controlQueue = []; completion = nil; controlInFlight = false
        if let radio {
            for endpoint in a2NotifyEndpoints.values where endpoint.isNotifying {
                radio.setNotifyValue(false, for: endpoint)
                connectionReceipt("a2UnsubscribeRequested", uuid: endpoint.uuid.uuidString, connectionID: cleanupConnection)
            }
            central?.cancelPeripheralConnection(radio)
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if closingWitness == nil && nClosingPrimaryWitness==nil {radio.delegate=nil}
#else
            if nClosingPrimaryWitness==nil {radio.delegate=nil}
#endif
        }
        a2NotifyEndpoints = [:]
        a2AuthEndpoint = nil
        radio = nil; endpoints = [:]; subscriptions = []
        if a2ClockCentralCallbackProxy != nil || nClosingManagerRetained {
            // One connection attempt per callback manager. Do not rebind late
            // central callbacks for the same CBPeripheral to a newer generation.
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if closingWitness == nil && nClosingPrimaryWitness==nil {central?.delegate=nil}
#else
            if nClosingPrimaryWitness==nil {central?.delegate=nil}
#endif
            central = nil
            a2ClockPeripheralCallbackProxy = nil; a2ClockCentralCallbackProxy = nil
            known = [:]; devices = []
        }
        a2UserConfiguration = nil
        a2OrdinaryWriteAuthority = nil
        a2OrdinaryDualRunBinding = nil
        ordinaryA2DiscoveryTimeout?.cancel(); ordinaryA2DiscoveryTimeout = nil
        ordinaryA2Discovery = nil
        if !preservingOrdinaryBusy {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            // A later generic release cannot erase an unresolved no-photo gate.
            ordinaryA2Busy = activeNoPhotoLatchPhase == .closing || activeNoPhotoLatchPhase == .blocked || activeNoPhotoObstruction != nil
#else
            ordinaryA2Busy = false
#endif
        }
        finishA2ClockDiagnostic()
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        closingAuthority?.continuousWriteOwnersRetired()
#endif
    }
    // Metadata only. Never include auth codes, payloads or payload-derived hashes.
    private func connectionReceipt(_ phase: String, error: Error? = nil,
                                   uuid: String? = nil, count: Int? = nil, properties: UInt? = nil, connectionID: UUID? = nil,
                                   flags: [String: Bool] = [:], extraValues: [String: Double] = [:]) {
        var labels = ["connectionPhase": phase, "connectionRoute": connectionRoute.rawValue]
        if connectionRoute == .a2StagedDiagnostic { labels["probePhase"] = a2Probe.phase.rawValue }
        if connectionRoute == .a2StagedDiagnostic {
            labels["a2DiagnosticPlan"] = a2OfficialClockProbeEnabled
                ? (a2OpticalEnabled ? (a2OpticalConfiguration?.referenceOnly == true ? "officialOpticalReference" : "officialOpticalOnce") : a2PreparationOnlyEnabled ? "officialPrepareOnly" : a2InitialTimeProbeEnabled ? "officialClockInitialTimeOnce" : "officialClockReplyOnly")
                : a2DiagnosticPlan.rawValue
        }
        if let radio { labels["peripheralID"] = radio.identifier.uuidString }
        if let uuid { labels["endpointUUID"] = uuid }
        var values = extraValues
        if let count { values["metadataCount"] = Double(count) }
        if let properties { values["characteristicProperties"] = Double(properties) }
        if let e = error as NSError? { labels["errorDomain"] = e.domain; values["errorCode"] = Double(e.code) }
        var receiptFlags = flags; receiptFlags["success"] = error == nil
        CaptureAttemptJournal.shared.record(.flashConnection, sequenceID: connectionID ?? connectionGeneration,
            values: values, flags: receiptFlags, labels: labels)
    }
    private func fail(_ message: String) { record("failure: " + message); release(); status = message }
    // A live name can become available after didConnect. Reclassify only toward
    // the safe route and stop before any existing-protocol action can proceed.
    private func permitsExistingProtocol(_ peripheral: CBPeripheral) -> Bool {
        guard peripheral === radio, connectionRoute.permitsExistingAuthentication else { return false }
        guard FlashConnectionRoute.forName(peripheral.name ?? "").permitsExistingAuthentication else {
            connectionRoute = .a2StagedDiagnostic
            connectionReceipt("a2IdentifiedAfterConnection")
            release()
            status = "A2として検出しました。発光制御は未対応です"
            return false
        }
        return true
    }
    func peripheralDidUpdateName(_ peripheral: CBPeripheral) {
        if peripheral === radio { _ = permitsExistingProtocol(peripheral) }
    }
    private func record(_ message: String) {
        let line = "\(Date().timeIntervalSince1970): \(message)"
        logQueue.async {
            let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("flash-events.log")
            var lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            lines.append(line)
            try? lines.suffix(150).joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }
    private func armTimeout(seconds: Double, action: @escaping () -> Void) {
        timeout?.cancel()
        let work = DispatchWorkItem(block: action); timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
    func choosePower(_ value: Int) {
        guard !ordinaryA2Selected, (0...8).contains(value), !applying, !awaitingCapture, !coolingDown else { return }
        stops = value
        if connected { applyPower() }
    }
    // A diagnostic may have changed the hardware power. Restoring the UI alone
    // leaves it permanently pending; send the restored value without firing.
    func restorePowerAfterTest(_ value: Int) {
        guard (0...8).contains(value) else { return }
        cancelCapture()
        stops = value
        if connected && !applying && appliedStops != value { applyPower() }
    }
    func applyPower(diagnosticRepeatOnly: Bool = false) {
        guard !ordinaryA2Selected else { return }
        guard !diagnosticRepeatOnly || (radioTraceActive && appliedStops == stops &&
            CameraDeveloperTools.arguments.contains("--cos-cam-check-radio-timing")) else { return }
        guard connected, !applying, !awaitingCapture, let packet = FlashWire.manual(stops: stops) else { return }
        qualifiedTimingInvalidation?()
        let requested = stops
        appliedStops = nil; applying = true; status = "Aグループへ光量を送信しています"
        // Explicit Apply exits Multi/HSS/standby and turns modeling light/beep off.
        controlQueue = diagnosticRepeatOnly ? [packet] : [FlashWire.ordinaryFlash, packet]
        completion = { [weak self] in
            guard let self else { return }
            self.diagnosticMulti = nil
            UserDefaults.standard.removeObject(forKey: "flash.diagnosticMultiNeedsRestore")
            self.applying = false; self.appliedStops = requested
            self.record("power write acknowledged: stops=\(requested)")
            self.status = "A・M・1/\(1 << requested)を送信済み。実物の表示を確認してください"
            // Cancellation/cleanup can restore a different selection while a
            // prior write is in flight. Finish that write, then apply the latest.
            if self.stops != requested { self.applyPower() }
        }
        armTimeout(seconds: 5) { [weak self] in self?.fail("光量設定の送信が完了しませんでした") }
        sendNextControl()
    }
    #if DEBUG && COSCAM_INTERNAL_TOOLS
    // The bounded runner owns all writes while active. ACK is transport evidence,
    // not a readback of mode, count, frequency, or emitted light.
    func applyDiagnosticMulti(_ plan: FlashMultiDiagnostic) -> Bool {
        guard CameraDeveloperTools.arguments.contains("--cos-cam-check-multi"),
              connected, !applying, !awaitingCapture, !coolingDown,
              stops == plan.stops else { return false }
        UserDefaults.standard.set(true, forKey: "flash.diagnosticMultiNeedsRestore")
        appliedStops = nil; applying = true; diagnosticMulti = nil
        status = "連続発光の試験設定を送信中"
        controlQueue = [FlashWire.frame(plan.globalPayload), FlashWire.frame(plan.groupPayload)]
        completion = { [weak self] in
            guard let self else { return }
            self.applying = false; self.appliedStops = plan.stops; self.diagnosticMulti = plan
            self.record("multi diagnostic acknowledged: count=\(plan.count), hz=\(plan.hertz), stops=\(plan.stops); optical result unverified")
            self.status = "連続発光の試験設定を送信済み"
        }
        armTimeout(seconds: 5) { [weak self] in self?.fail("連続発光の設定送信が完了しませんでした") }
        sendNextControl()
        return true
    }
    @discardableResult func emitDiagnosticMultiTrial(timing: CaptureTiming? = nil) -> Bool {
        guard CameraDeveloperTools.arguments.contains("--cos-cam-check-multi"),
              UIApplication.shared.applicationState == .active else { return false }
        return emit(source: "bounded-multi-diagnostic", timing: timing)
    }
    #endif
    private func sendNextControl() {
        guard !controlInFlight, let radio, permitsExistingProtocol(radio), let endpoint = endpoints["FEC7"] else { return }
        if controlQueue.isEmpty {
            timeout?.cancel(); let done = completion; completion = nil; done?(); return
        }
        controlInFlight = true
        let packet = controlQueue.removeFirst()
        lastControlWriteHost = CaptureTiming.now
        if radioTraceActive {
            radioTraceSequence += 1
            let host = CaptureTiming.now, kind = packet.count > 1 ? Int(packet[packet.startIndex+1]) : -1
            radioTracePending = (radioTraceSequence,host,kind)
            traceRadio("write",extra:["sequence":radioTraceSequence,"packetType":kind,"writeHost":host])
        }
        radio.writeValue(packet, for: endpoint, type: .withResponse)
        if let pending = radioTracePending { traceRadio("write_return",extra:["sequence":pending.sequence]) }
    }
    func test() {
        _ = emit(source: "test")
    }
    func photoRecord(buttonTime: Double, testShot: FlashTimingTestShot? = nil) -> FlashPhotoRecord {
        let fixed = (testShot == nil || testShot?.exposureCondition != nil) && captureEnabled && fixedProfileEnabled
        let optical = testShot?.exposureCondition?.opticalTrigger == true || (testShot == nil && fixed && opticalSyncEnabled)
        let signedSweep = testShot?.flashOffsetMilliseconds != nil
        let sweep = signedSweep || testShot?.captureDelayMilliseconds != nil
        return FlashPhotoRecord(FlashPhotoMetadata(enabled: captureEnabled && testShot?.flashOffReference != true,
                                            requestedStops: stops, appliedStops: appliedStops,
                                            anchor: testShot == nil && independentCaptureEnabled ? "independentSchedule" : optical ? "opticalDetection" : fixed || signedSweep ? "commandOffset" : sweep ? "flashCommand" : captureAnchor.rawValue,
                                            delayMilliseconds: fixed || sweep ? nil : captureDelayMilliseconds,
                                            commandOffsetMilliseconds: fixed && !optical ? (testShot?.exposureCondition?.commandOffsetMilliseconds ?? FixedFlashProfile.offsetMilliseconds) : nil), buttonTime: buttonTime)
    }
    // Explicit sweep-shot path. No camera notification may emit a second pulse.
    // The recorded host-clock send call is the reference for the photo timer.
    func emitTimingTest(connection: UUID, photoRecord: FlashPhotoRecord, normalShutter: Bool = false,
                        diagnosticTimestampLeadMilliseconds: Int = 0) -> Double? {
        guard [0,150,300].contains(diagnosticTimestampLeadMilliseconds),
              diagnosticTimestampLeadMilliseconds == 0 || (!normalShutter && CameraDeveloperTools.arguments.contains("--cos-cam-check-test-timestamp")) else {
            photoRecord.finish(.sendFailed); return nil
        }
        guard connection == connectionGeneration, captureEnabled, canTest,
              UIApplication.shared.applicationState == .active else {
            photoRecord.finish(.sendFailed); return nil
        }
        guard emit(source: normalShutter ? "shutter" : "timing-test", timing: photoRecord.timing,
                   diagnosticTimestampLeadMilliseconds:diagnosticTimestampLeadMilliseconds) else {
            photoRecord.finish(.sendFailed); return nil
        }
        photoRecord.finish(.commandSent)
        return photoRecord.timing.time(.flashCommand)
    }
    func protectTimingCapture(_ gate: any FlashCaptureCancellation, connection: UUID) -> Bool {
        guard connected, connection == connectionGeneration,
              UIApplication.shared.applicationState == .active else { gate.cancel(); return false }
        timedCapture?.cancel()
        timedCapture = gate
        return true
    }
    // The explicit calibration timer is based on capturePhoto's host-clock
    // request time, not any camera callback. Completion notices cannot cancel it.
    func scheduleTimingTest(requestTime: Double, delayMilliseconds: Int,
                            connection: UUID, photoRecord: FlashPhotoRecord) {
        guard connection == connectionGeneration, captureEnabled, canTest,
              UIApplication.shared.applicationState == .active,
              let gate = FlashTimedCapture(flashTime: requestTime, delayMilliseconds: delayMilliseconds) else {
            photoRecord.finish(.sendFailed); return
        }
        timedFlash?.gate.cancel(); timedFlash?.record.finish(.cancelled)
        timedFlash = (gate, photoRecord)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, gate.due - CaptureTiming.now)) { [weak self] in
            guard let self, self.timedFlash?.gate === gate else {
                photoRecord.finish(.cancelled); return
            }
            self.timedFlash = nil
            guard photoRecord.snapshot().outcome == .pending else { gate.cancel(); return }
            guard connection == self.connectionGeneration, self.captureEnabled,
                  UIApplication.shared.applicationState == .active else {
                gate.cancel(); photoRecord.finish(.cancelled); return
            }
            guard gate.consume(now: CaptureTiming.now) else {
                photoRecord.finish(.missedDeadline); return
            }
            _ = self.emitTimingTest(connection: connection, photoRecord: photoRecord)
        }
    }
    func armCapture(photoID: Int64, connection: UUID, record photoRecord: FlashPhotoRecord) -> Bool {
        guard captureEnabled, canTest, connection == connectionGeneration,
              UIApplication.shared.applicationState == .active else { return false }
        let request = FlashCaptureRequest(photoID: photoID, connection: connection,
                                          delay: captureDelayMilliseconds / 1000,
                                          now: ProcessInfo.processInfo.systemUptime, anchor: captureAnchor)
        captureRequest = request; awaitingCapture = true
        capturePhotoRecord = photoRecord
        let expiry = DispatchWorkItem { [weak self, weak request] in
            guard let self, let request, self.captureRequest === request else { return }
            self.cancelCaptureState()
            self.status = "撮影開始を確認できなかったため発光しませんでした"
        }
        captureExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: expiry)
        record("capture armed: photo=\(photoID), anchor=\(request.anchor.rawValue), delay_ms=\(Int(request.delay * 1000)), power_stops=\(appliedStops ?? -1)")
        return true
    }
    func cameraWillBeginCapture(photoID: Int64, notificationTime: Double) {
        record("willBeginCapture: photo=\(photoID), uptime=\(notificationTime)")
        scheduleCapture(photoID: photoID, notificationTime: notificationTime, anchor: .preparation)
    }
    func cameraWillCapture(photoID: Int64, notificationTime: Double) {
        record("willCapture: photo=\(photoID), uptime=\(notificationTime)")
        scheduleCapture(photoID: photoID, notificationTime: notificationTime, anchor: .shutter)
    }
    private func scheduleCapture(photoID: Int64, notificationTime: Double, anchor: FlashCaptureAnchor) {
        guard let request = captureRequest,
              let due = request.schedule(photoID: photoID, notificationTime: notificationTime, anchor: anchor) else { return }
        let fire = { [weak self, weak request] in
            guard let self, let request, self.captureRequest === request else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let allowed = request.consume(now: now, connection: self.connectionGeneration)
                && self.captureEnabled && UIApplication.shared.applicationState == .active
            let photoRecord = self.capturePhotoRecord
            self.cancelCaptureState(outcome: nil)
            guard allowed else {
                photoRecord?.finish(.missedDeadline)
                self.status = "発光のタイミングに間に合わなかったため中止しました"
                self.record("capture emission skipped: stale notification")
                return
            }
            if self.emit(source: "shutter", timing: photoRecord?.timing) {
                photoRecord?.finish(.commandSent)
                self.record("capture emitted: photo=\(photoID), anchor=\(request.anchor.rawValue), callback_to_send_ms=\((now - notificationTime) * 1000)")
            } else { photoRecord?.finish(.sendFailed) }
        }
        let remaining = due - ProcessInfo.processInfo.systemUptime
        if remaining <= 0 { fire() }
        else {
            let work = DispatchWorkItem(block: fire); captureWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
        }
    }
    func cameraDidCapture(photoID: Int64, notificationTime: Double) {
        record("didCapture: photo=\(photoID), uptime=\(notificationTime)")
        if captureRequest?.photoID == photoID {
            record("capture cancelled: photo=\(photoID), reason=didCapture before emission")
            cancelCaptureState(outcome: .captureEnded)
            status = "撮影が先に終わったため発光しませんでした。発光の遅延を短くしてください"
        }
    }
    func cameraFinished(photoID: Int64) {
        if captureRequest?.photoID == photoID { cancelCaptureState() }
    }
    func recordPhoto(photoID: Int64, timestamp: Double, duration: Double?) {
        record("photo result: photo=\(photoID), capture_timestamp=\(timestamp), exposure_seconds=\(duration ?? -1)")
    }
    func cancelCapture(outcome: FlashPhotoMetadata.Outcome? = .cancelled) {
        MainActor.assumeIsolated {cancelNGroup()}
        if a2OrdinarySessionID != nil { release(invalidateCapture: false) }
        qualifiedTimingInvalidation?()
        cancelCaptureState(outcome: outcome)
    }
    private func cancelCaptureState(outcome: FlashPhotoMetadata.Outcome? = .cancelled) {
        timedCapture?.cancel(); timedCapture = nil
        timedFlash?.gate.cancel(); timedFlash?.record.finish(.cancelled); timedFlash = nil
        if let outcome { capturePhotoRecord?.finish(outcome) }
        capturePhotoRecord = nil
        captureRequest?.cancel(); captureRequest = nil
        captureWork?.cancel(); captureWork = nil
        captureExpiry?.cancel(); captureExpiry = nil
        awaitingCapture = false
    }
    // REVIEW STAGING: firmware is not exposed by the current implementation.
    // nil remains an explicit per-profile evidence limitation for the tested
    // peripheral. A future verified version must bind to this connection;
    // rememberedID alone cannot stand in for actual connected hardware.
    private var qualifiedFirmwareReceipt: (peripheralID: UUID, connection: UUID, revision: String)?

    @MainActor var qualifiedTimingState: QualifiedFlashState? {
        guard connected, let radio, let appliedStops else { return nil }
        let receipt = qualifiedFirmwareReceipt
        let firmware = receipt.flatMap { value -> String? in
            guard value.peripheralID == radio.identifier, value.connection == connectionGeneration,
                  !value.revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value.revision
        }
        return .init(connection: connectionGeneration, peripheralID: radio.identifier,
            firmwareRevision: firmware, timingRevision: timingAdjustmentRevision,
            requestedPower: stops, appliedPower: appliedStops, enabled: captureEnabled,
            foreground: UIApplication.shared.applicationState == .active, ready: canTest)
    }

    // Separate entry for the qualified branch ONLY. emit()/emitTimingTest() and
    // all ordinary fallback paths remain textually unchanged.
    @MainActor func emitQualifiedCommand(permit: QualifiedCommandPermit,
        fence: QualifiedTimingFence, record photoRecord: FlashPhotoRecord) -> QualifiedActionResult {
        guard !coolingDown, Date().timeIntervalSince(lastTest) >= 2,
              canTest, let radio, let endpoint = endpoints["FFF1"] else { return .invalidated }
        let payload = FlashWire.clock("Test")
        guard let actualFlash = qualifiedTimingState else { return .invalidated }
        let result = QualifiedBLEWriter.write(permit: permit, fence: fence, actualFlash: actualFlash,
            radio: radio, endpoint: endpoint, payload: payload, clock: { CaptureTiming.now }) { invocationHost in
                photoRecord.timing.mark(.flashCommand, at: invocationHost)
            }
        guard result == .performed else { return result }
        if let host = photoRecord.timing.time(.flashCommand) { photoRecord.timing.recordLedgerInvocation(.flashCommand, at: host) }
        // Publish only after releasing the fence. Published subscribers may
        // synchronously request a different configuration; they must not deadlock
        // a lock held across this update or retroactively cancel the actual send.
        let sentAt = Date()
        lastTest = sentAt; coolingDown = true
        let generation = connectionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.connectionGeneration == generation,
                  self.lastTest == sentAt else { return }
            self.coolingDown = false
        }
        photoRecord.finish(.commandSent)
        status = "シャッター連動で発光命令を送信しました"
        record("qualified command sent; profile write guarded at actual BLE call")
        return result
    }

    @discardableResult private func emit(source: String, timing: CaptureTiming? = nil,
                                        diagnosticTimestampLeadMilliseconds: Int = 0) -> Bool {
        guard !coolingDown, Date().timeIntervalSince(lastTest) >= 2 else {
            status = "次の発光まで2秒ほどお待ちください"; record(source + " skipped: cooldown"); return false
        }
        guard canTest else { record(source + " skipped: not ready"); return false }
        guard let radio, radio.canSendWriteWithoutResponse, let endpoint = endpoints["FFF1"] else { status = "送信待ちです。少し待って再度押してください"; return false }
        lastTest = Date(); coolingDown = true
        let generation = connectionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.connectionGeneration == generation else { return }
            self.coolingDown = false
        }
        // Never queue/retry on Bluetooth backpressure. Every emission belongs to
        // an explicit test or a still-active, bounded shutter request.
        let payload = FlashWire.clock("Test",now:Date().addingTimeInterval(Double(diagnosticTimestampLeadMilliseconds)/1000))
        let invocationHost = CaptureTiming.now
        timing?.mark(.flashCommand, at: invocationHost)
        radio.writeValue(payload, for: endpoint, type: .withoutResponse)
        timing?.recordLedgerInvocation(.flashCommand, at: invocationHost)
        status = source == "shutter" ? "シャッター連動で発光命令を送信しました" : "テスト発光の命令を送信しました。実際に光ったか確認してください"
        record(source + " command sent; canSendWriteWithoutResponse=true; timestampLeadMs=\(diagnosticTimestampLeadMilliseconds)")
        return true
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central else { return }
        if central.state == .poweredOn {
            if reconnectRequested { connectRemembered() } else { beginScan() }
        }
        else if central.state == .unknown || central.state == .resetting {
            if a2SecondaryPeer != nil {
                // A two-device operation cannot keep the primary's old clock
                // generation alive across a manager reset. Never auto-reconnect.
                a2OpticalCapture?.cancel("Primary Bluetooth reset invalidated the two-A2 operation")
                reconnectOnResume = false
                release(); status = "Bluetoothの状態が変わったため2台撮影を中止しました。再送しません"
            } else { status = "Bluetoothを準備しています" }
        }
        else {
            let message = central.state == .unauthorized ? "設定でCOS CAMのBluetooth使用を許可してください" : "Bluetoothが利用できません"
            fail(message)
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard self.central === central, scanning else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "名称不明"
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString)
        guard FlashConnectionRoute.discoveryEligible(name: name, advertisedServices: services) else { return }
        known[peripheral.identifier] = peripheral
        let item = Device(id: peripheral.identifier, name: name, strength: RSSI.intValue)
        if let index = devices.firstIndex(where: { $0.id == item.id }) { devices[index] = item }
        else { devices.append(item) }
        observeA2DiscoveryCandidate(peripheral, name: name, origin: .advertisement, host: CaptureTiming.now)
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.central === central, peripheral === radio else { central.cancelPeripheralConnection(peripheral); return }
        nPrimaryDidConnectGeneration=connectionGeneration
        // A refreshed live name may identify A2 after a stale remembered name.
        if FlashConnectionRoute.forName(peripheral.name ?? "") == .a2StagedDiagnostic { connectionRoute = .a2StagedDiagnostic }
        if (A2OpticalUserInterface.compiledIn || ordinaryA2Selected), connectionRoute == .a2StagedDiagnostic, a2UserConfiguration == nil, a2ClockDiagnostic == nil {
            release(); status = "A2は撮影画面から明示して接続してください"; return
        }
        if connectionRoute == .a2StagedDiagnostic, a2OfficialClockProbeEnabled {
            a2LinkConnectedHost = CaptureTiming.now
            if a2OrdinaryWriteRequired {
                guard let origin=a2LinkConnectedHost,
                      a2OrdinaryWriteAuthority?.bindOrigin(role:.primary,generation:connectionGeneration,
                        origin:origin,at:CaptureTiming.now) == true else {
                    release();status="A2通常書込みの時計起点を確認できません";return
                }
            }
            a2OfficialTransport = A2OfficialTransportSession(enabled: true)
            reconnectOnResume = false // A bounded trial never retries on foregrounding.
        }
        connectionReceipt("linkConnected")
        status = "通信方式を確認しています"
        if connectionRoute == .a2StagedDiagnostic { peripheral.discoverServices(nil); return }
        peripheral.discoverServices([CBUUID(string: "FFF0"), CBUUID(string: "FEC0")])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) { if self.central === central, peripheral === radio { connectionReceipt("connectFailed", error: error); fail("接続できませんでした") } }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if self.central === central, peripheral === radio {
            a2OfficialTransport.invalidate(.disconnected)
            connectionReceipt("disconnected", error: error); fail("トリガーとの接続が切れました")
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === radio else { return }
        if connectionRoute.permitsExistingAuthentication && !permitsExistingProtocol(peripheral) { return }
        let services = peripheral.services ?? []
        connectionReceipt("servicesDiscovered", error: error, count: services.count)
        if connectionRoute == .a2StagedDiagnostic {
            guard error == nil else { fail("A2のサービス情報を確認できませんでした"); return }
            a2ServiceInventory.discoveredServices(services.map { $0.uuid.uuidString })
            guard !a2ServiceInventory.invalid else { fail("A2のサービス情報が不完全です"); return }
            for service in services { peripheral.discoverCharacteristics(nil, for: service) }
            return
        }
        guard error == nil, services.contains(where: { $0.uuid == CBUUID(string: "FFF0") }), services.contains(where: { $0.uuid == CBUUID(string: "FEC0") }) else { fail("このトリガーの通信方式には対応していません"); return }
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === radio else { return }
        if connectionRoute.permitsExistingAuthentication && !permitsExistingProtocol(peripheral) { return }
        connectionReceipt("characteristicsDiscovered", error: error, uuid: service.uuid.uuidString,
            count: service.characteristics?.count ?? 0)
        guard error == nil else { fail("通信窓口を確認できませんでした"); return }
        for endpoint in service.characteristics ?? [] {
            connectionReceipt("characteristicMetadata", uuid: endpoint.uuid.uuidString, properties: endpoint.properties.rawValue)
        }
        if connectionRoute == .a2StagedDiagnostic {
            a2ServiceInventory.discoveredCharacteristics(service: service.uuid.uuidString,
                values: (service.characteristics ?? []).map { .init(uuid: $0.uuid.uuidString, propertiesRaw: $0.properties.rawValue) })
            if a2ServiceInventory.invalid { fail("A2の通信窓口情報が不完全です") }
            else if a2ServiceInventory.complete {
                connectionReceipt("a2MetadataComplete")
                beginA2PassiveSubscriptions(peripheral)
            }
            return
        }
        for endpoint in service.characteristics ?? [] { endpoints[endpoint.uuid.uuidString] = endpoint }
        guard !subscriptionStarted, let auth = endpoints["FFF1"], let control = endpoints["FEC7"], let authNotify = endpoints["FFF4"], let controlNotify = endpoints["FEC8"] else { return }
        guard auth.properties.contains(.writeWithoutResponse), control.properties.contains(.write), authNotify.properties.contains(.notify), controlNotify.properties.contains(.notify) else { fail("このトリガーの通信機能には対応していません"); return }
        subscriptionStarted = true; peripheral.setNotifyValue(true, for: authNotify)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === radio else { return }
        if connectionRoute == .a2StagedDiagnostic {
            handleA2Subscription(peripheral, characteristic: characteristic, error: error)
            return
        }
        guard permitsExistingProtocol(peripheral) else { return }
        connectionReceipt("notificationSubscription", error: error, uuid: characteristic.uuid.uuidString)
        guard error == nil, characteristic.isNotifying else { fail("トリガーからの応答を受信できません"); return }
        subscriptions.insert(characteristic.uuid.uuidString)
        if characteristic.uuid == CBUUID(string: "FFF4"), let notify = endpoints["FEC8"] { peripheral.setNotifyValue(true, for: notify) }
        if subscriptions.count == 2 { sendAuthenticationIfReady() }
    }
    private func sendAuthenticationIfReady() {
        guard !authSent, subscriptions.count == 2, let radio, permitsExistingProtocol(radio), radio.canSendWriteWithoutResponse, let endpoint = endpoints["FFF1"], let data = FlashWire.authenticate(code: code) else { return }
        authSent = true; status = "認証しています"
        radio.writeValue(data, for: endpoint, type: .withoutResponse)
        connectionReceipt("authenticationWriteRequested")
    }
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard peripheral === radio else { return }
        a2CapacityReadyHistory.record(at: CaptureTiming.now)
        if connectionRoute == .a2StagedDiagnostic, a2OfficialClockProbeEnabled {
            drainA2OfficialTransport(peripheral); return
        }
        sendAuthenticationIfReady()
    }
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard peripheral === radio, a2OfficialTransport.active else { return }
        a2OfficialTransport.invalidate(.subscriptionsLost)
        release(); status = "A2の通信窓口が変更されたため試験を終了しました"
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if connectionRoute == .a2StagedDiagnostic, a2OfficialClockProbeEnabled,
           a2NotifyEndpoints[characteristic.uuid.uuidString] !== characteristic { return }
        handleRadioValue(peripheral,uuid:characteristic.uuid,data:characteristic.value,error:error,receivedHost:CaptureTiming.now,isNotifying:characteristic.isNotifying)
    }
    fileprivate func acceptsA2ClockCallback(_ bridge: A2ClockCallbackBridge, central: CBCentralManager) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        return a2ClockCentralCallbackProxy === bridge && self.central === central
    }
    fileprivate func acceptsA2ClockCallback(_ bridge: A2ClockCallbackBridge,
                                           peripheral: CBPeripheral, generation: UUID, run: A2CallbackRun?) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        return a2ClockPeripheralCallbackProxy === bridge && connectionGeneration == generation &&
            radio === peripheral && run != nil && run == a2CallbackRun && connectionRoute == .a2StagedDiagnostic
    }
    fileprivate func handleA2ClockSnapshot(_ peripheral: CBPeripheral, snapshot: A2ClockValueSnapshot) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard a2NotifyEndpoints[snapshot.uuid.uuidString] === snapshot.characteristic else { return }
        handleRadioValue(peripheral, uuid: snapshot.uuid, data: snapshot.data, error: snapshot.error,
            receivedHost: snapshot.receivedHost, isNotifying: snapshot.isNotifying)
    }
    fileprivate func handleRadioValue(_ peripheral:CBPeripheral,uuid:CBUUID,data:Data?,error:Error?,receivedHost:Double,isNotifying:Bool) {
        guard peripheral === radio else { return }
        if connectionRoute == .a2StagedDiagnostic {
            if a2OfficialClockProbeEnabled {
                handleA2OfficialNotification(peripheral, uuid: uuid.uuidString, data: data,
                    error: error, receivedHost: receivedHost, isNotifying: isNotifying)
                return
            }
            guard a2Probe.received(uuid.uuidString) else { return }
            connectionReceipt("a2NotificationMetadata", error: error, uuid: uuid.uuidString, count: data?.count ?? 0)
            if error == nil, let data, uuid.uuidString == "FFF4",
               a2Authentication.isResponseAfterRequest(host: receivedHost, connection: connectionGeneration) {
                let meta = A2AuthenticationObservation.ResponseMetadata(data)
                connectionReceipt("a2AuthenticationResponseMetadata", uuid: "FFF4", count: meta.byteCount,
                    flags: ["validUTF8": meta.validUTF8, "legacyPWOKPrefix": meta.legacyPWOKPrefix,
                            "suffixIsASCIIDigits": meta.suffixIsASCIIDigits],
                    extraValues: ["authResponseFields": Double(meta.fieldCount), "callbackHost": receivedHost,
                                  "authRequestHost": a2Authentication.requestHost ?? 0])
                let check = A2LegacyResponseCheck(data, unixSeconds: Date().timeIntervalSince1970)
                connectionReceipt("a2LegacyResponseCheck", uuid: "FFF4", count: data.count,
                    flags: ["terminalWhitespace": check.terminalWhitespace, "containsNUL": check.containsNUL,
                            "transformedTokenShape": check.transformedTokenShape,
                            "timeWindowMatches": check.timeWindowMatches])
                // The fixed authentication-only plan and existing Sync guard
                // are unchanged by this diagnostic response classification.
                if a2Authentication.permitsSync(after: meta, receivedHost: receivedHost, connection: connectionGeneration) { sendA2DiagnosticSync(peripheral) }
            }
            if error == nil, let data, uuid.uuidString == "FEC8" {
                connectionReceipt("a2ControlNotificationShape", uuid: "FEC8", count: data.count,
                    flags: ["recognizedHeartbeatShape": data.count == 6 && data.prefix(2).elementsEqual([0xF0, 0xE0])])
            }
            if a2Probe.phase == .finished {
                connectionReceipt("a2ObservationNotificationCap")
                release(); status = "A2の通知観測を完了しました。発光制御は未対応です"
            }
            return
        }
        guard permitsExistingProtocol(peripheral) else { return }
        connectionReceipt("notificationReceived", error: error, uuid: uuid.uuidString, count: data?.count ?? 0)
        // Receipt metadata for EVERY characteristic, including FFF4 after auth.
        // Never persist authentication strings, payloads, or payload-derived hashes.
        var receipt: [String:Any] = ["uuid":uuid.uuidString,
            "bytes":data?.count ?? 0,"hasValue":data != nil,"success":error == nil,
            "isNotifying":isNotifying,"errorCode":(error as NSError?)?.code ?? 0]
        if radioTraceActive {
            traceRadio("value_received", receivedHost:receivedHost, extra:receipt)
        } else if CameraDeveloperTools.arguments.contains("--cos-cam-check-radio-timing") {
            // Authentication notification is a positive control for receipt logging.
            // Store only metadata in a bounded diagnostic-only preflight buffer.
            receipt["event"] = "value_received"; receipt["host"] = receivedHost
            receipt["handledHost"] = CaptureTiming.now; receipt["connection"] = connectionGeneration.uuidString
            receipt["preflight"] = true
            radioPreflightReceipts.append(receipt)
            if radioPreflightReceipts.count > 16 { radioPreflightReceipts.removeFirst() }
        }
        guard error == nil, let data else { return }
        if uuid == CBUUID(string: "FFF4"), authSent, !connected {
            let response = String(data: data, encoding: .utf8) ?? ""
            guard response.hasPrefix("PWOK,") else { fail("認証できませんでした。6桁の接続コードを確認してください"); return }
            guard peripheral.canSendWriteWithoutResponse, let endpoint = endpoints["FFF1"] else { fail("認証後の通信が準備できませんでした。再接続してください"); return }
            connectionReceipt("authenticationAccepted")
            peripheral.writeValue(FlashWire.clock("Sync"), for: endpoint, type: .withoutResponse)
            connectionReceipt("syncWriteRequested")
            timeout?.cancel(); connecting = false; connected = true
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: "flash.triggerID")
            rememberedName = peripheral.name ?? "Godoxトリガー"
            UserDefaults.standard.set(rememberedName, forKey: "flash.triggerName")
            status = "接続・認証済み。光量を設定して送信してください"
            record("authentication accepted; clock alignment sent")
            // Recover a diagnostic interrupted by termination/backgrounding.
            // Never automatically emit; restore ordinary M before allowing Test.
            if UserDefaults.standard.bool(forKey: "flash.diagnosticMultiNeedsRestore") { applyPower() }
        } else if uuid == CBUUID(string: "FEC8") {
            let bytes = [UInt8](data)
            traceRadio("notification",receivedHost:receivedHost,extra:["packetType":bytes.count > 1 ? Int(bytes[1]) : -1,"bytes":bytes.count])
            record("control notification: bytes=\(bytes.count), type=\(bytes.count > 1 ? Int(bytes[1]) : -1)")
            if bytes.count == 6, bytes.prefix(2).elementsEqual([0xF0, 0xE0]), let endpoint = endpoints["FEC7"], peripheral.canSendWriteWithoutResponse {
                // Keepalive uses the endpoint's supported no-response path so its
                // acknowledgement cannot be confused with a settings write.
                lastControlWriteHost = CaptureTiming.now
                traceRadio("keepalive_write")
                peripheral.writeValue(Data([0xF0, 0xE0]), for: endpoint, type: .withoutResponse)
            }
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        handleRadioWrite(peripheral,uuid:characteristic.uuid,error:error,receivedHost:CaptureTiming.now)
    }
    fileprivate func handleRadioWrite(_ peripheral:CBPeripheral,uuid:CBUUID,error:Error?,receivedHost:Double) {
        guard peripheral === radio, uuid == CBUUID(string: "FEC7"), controlInFlight else { return }
        if let pending = radioTracePending {
            traceRadio("ack",receivedHost:receivedHost,extra:["sequence":pending.sequence,"packetType":pending.kind,
                "writeHost":pending.host,"roundTripMilliseconds":(receivedHost-pending.host)*1000,"success":error == nil])
            radioTracePending = nil
        }
        guard error == nil else { fail("光量設定を送信できませんでした"); return }
        controlInFlight = false; sendNextControl()
    }
    private func beginA2PassiveSubscriptions(_ peripheral: CBPeripheral) {
        // Bind only the two actually observed legacy notification windows;
        // never populate control endpoints or mark the A2 connection trusted.
        for service in peripheral.services ?? [] {
            for endpoint in service.characteristics ?? [] {
                let expected = (service.uuid.uuidString == "FFF0" && endpoint.uuid.uuidString == "FFF4") ||
                    (service.uuid.uuidString == "FEC0" && endpoint.uuid.uuidString == "FEC8")
                let opticalNotify = a2SettingsProbeEnabled && service.uuid.uuidString == "FFE0" && endpoint.uuid.uuidString == "FFE1"
                if (expected || opticalNotify) && endpoint.properties.contains(.notify) { a2NotifyEndpoints[endpoint.uuid.uuidString] = endpoint }
                if a2SettingsProbeEnabled, service.uuid.uuidString == "FEC0", endpoint.uuid.uuidString == "FEC7",
                   endpoint.properties.contains(.writeWithoutResponse) { a2OpticalControlEndpoint = endpoint }
                if service.uuid.uuidString == "FFF0", endpoint.uuid.uuidString == "FFF1",
                   endpoint.properties.contains(.writeWithoutResponse) { a2AuthEndpoint = endpoint }
            }
        }
        guard !a2SettingsProbeEnabled || (a2NotifyEndpoints["FFE1"] != nil && a2OpticalControlEndpoint != nil),
              a2Probe.start(notificationCapable: Set(a2NotifyEndpoints.keys)) else {
            fail("A2の通知窓口を確認できませんでした"); return
        }
        status = "A2の通知受信を確認しています（発光なし）"
        let generation = connectionGeneration
        armTimeout(seconds: 8) { [weak self] in
            guard let self, self.connectionGeneration == generation else { return }
            self.a2Probe.fail(); self.connectionReceipt("a2SubscriptionTimeout")
            self.fail("A2の通知購読が完了しませんでした")
        }
        requestNextA2Subscription(peripheral)
    }
    private func requestNextA2Subscription(_ peripheral: CBPeripheral) {
        guard peripheral === radio, connectionRoute == .a2StagedDiagnostic,
              let next = a2Probe.nextSubscription, let endpoint = a2NotifyEndpoints[next] else { return }
        peripheral.setNotifyValue(true, for: endpoint)
        connectionReceipt("a2SubscribeRequested", uuid: next)
    }
    private func handleA2Subscription(_ peripheral: CBPeripheral, characteristic: CBCharacteristic, error: Error?) {
        let uuid = characteristic.uuid.uuidString
        guard a2NotifyEndpoints[uuid] === characteristic else { return }
        connectionReceipt("a2SubscriptionReturned", error: error, uuid: uuid)
        if a2OfficialTransport.active {
            if error != nil || !characteristic.isNotifying {
                a2OfficialTransport.invalidate(.subscriptionsLost)
                release(); status = "A2の通知が停止したため試験を終了しました"
            }
            return
        }
        if a2SettingsProbeEnabled, uuid == "FFE1" {
            guard a2Probe.phase == .observing, error == nil, characteristic.isNotifying else {
                fail("A2の撮影通知を購読できませんでした"); return
            }
            beginA2OfficialTransport(peripheral); return
        }
        guard a2Probe.subscribed(uuid, success: error == nil && characteristic.isNotifying) else {
            fail("A2の通知を購読できませんでした"); return
        }
        if a2Probe.phase == .observing {
            connectionReceipt("a2SubscriptionsReady")
            if a2SettingsProbeEnabled, let endpoint = a2NotifyEndpoints["FFE1"] {
                peripheral.setNotifyValue(true, for: endpoint)
                connectionReceipt("a2OpticalSubscribeRequested", uuid: "FFE1"); return
            }
            if a2OfficialClockProbeEnabled { beginA2OfficialTransport(peripheral); return }
            // A bounded ordinary context must never fall into diagnostic auth
            // when its live configuration expires during subscription callbacks.
            // Excluded nontrial/diagnostic paths retain their original routing.
            if a2OrdinaryWriteRequired {
                connectionReceipt("ordinaryDiagnosticAuthenticationSuppressed")
                release();status="A2通常撮影の接続条件が失効しました。再接続は行いません";return
            }
            guard sendA2DiagnosticAuthentication(peripheral) else { return }
            let generation = connectionGeneration
            armTimeout(seconds: 12) { [weak self] in
                guard let self, self.connectionGeneration == generation, self.a2Probe.finishObservation() else { return }
                self.connectionReceipt("a2ObservationComplete")
                self.release(); self.status = "A2の認証観測を完了しました。発光制御は未対応です"
            }
        } else { requestNextA2Subscription(peripheral) }
    }
    private func beginA2OfficialTransport(_ peripheral: CBPeripheral) {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let scope=a2OrdinaryWriteAuthority?.continuousResearchScope {
            guard a2OfficialTransport.configureContinuousScope(scope) else {
                fail("Continuous clock scope changed before Sync");return
            }
        }
#endif
        guard a2OfficialClockProbeEnabled, connectionRoute == .a2StagedDiagnostic,
              peripheral === radio, UIApplication.shared.applicationState == .active,
              let origin = a2LinkConnectedHost,
              a2OfficialTransport.start(generation: connectionGeneration, connectedHost: origin, now: CaptureTiming.now,
                  sendInitialTimeOnce: a2InitialTimeProbeEnabled,
                  ordinaryDualExactTagConsensus: a2UserConfiguration?.entrySource == .ordinary &&
                      a2UserConfiguration?.takeTagMode == .projectedDevicePlus78 && ordinaryA2SecondaryDeviceID != nil,
                  ordinarySessionID: a2OrdinarySessionID) else {
            fail("A2の限定通信試験を開始できませんでした"); return
        }
        // Clock setup itself sends only Sync/Time. Optical-once additionally
        // requires its separate launch gate, exact M/power ACKs and photo gate.
        // No B0/E1 replay or existing-trigger readiness is introduced.
        status = a2OpticalEnabled ? "A2一回撮影の時計通信を準備しています" : "A2の時計通信を15秒確認しています（発光なし）"
        a2ClockDiagnostic?.transportStarted(connection: connectionGeneration, originHost: origin,
            host: CaptureTiming.now, deadline: a2OfficialTransport.deadlineHost ?? CaptureTiming.now)
        connectionReceipt("a2OfficialProbeStarted", flags: ["boundedNonFiring": !a2OpticalEnabled || a2OpticalConfiguration?.referenceOnly == true,
            "clockOriginVerified": false, "initialTimeOnce": a2InitialTimeProbeEnabled])
        let generation = connectionGeneration
        let originalTransportTimeout:Double
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        originalTransportTimeout=a2OrdinaryWriteAuthority?.continuousResearchScope.map {max(0,$0.physicalDeadlineHost-CaptureTiming.now)} ?? A2OfficialTransportSession.duration
#else
        originalTransportTimeout=A2OfficialTransportSession.duration
#endif
        armTimeout(seconds: originalTransportTimeout) { [weak self] in
            guard let self, self.connectionGeneration == generation else { return }
            self.a2OfficialTransport.invalidate(.deadline)
            self.release(); self.status = "A2の15秒通信試験を終了しました"
        }
        drainA2OfficialTransport(peripheral)
    }
    private func handleA2OfficialNotification(_ peripheral: CBPeripheral, uuid: String, data: Data?,
                                              error: Error?, receivedHost: Double, isNotifying: Bool) {
        guard a2OfficialTransport.active, ["FFF4", "FEC8", "FFE1"].contains(uuid) else { return }
        guard error == nil, isNotifying, let data else {
            a2OfficialTransport.invalidate(.subscriptionsLost)
            release(); status = "A2の通知エラーで試験を終了しました"; return
        }
        if uuid == "FFF4" {
            let handledHost = CaptureTiming.now, numericBefore = a2OfficialTransport.statistics.numericNotifications
            let accepted = a2OfficialTransport.receiveClock(data, generation: connectionGeneration,
                receivedHost: receivedHost, now: handledHost,
                foreground: UIApplication.shared.applicationState == .active)
            a2ClockDiagnostic?.notification(connection: connectionGeneration, value: A2OfficialNotification.clockMilliseconds(data),
                callbackHost: receivedHost, handledHost: handledHost, accepted: accepted,
                counted: a2OfficialTransport.statistics.numericNotifications > numericBefore)
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if let snapshot=a2OfficialTransport.numericAdoptionSnapshot {
                a2OrdinaryWriteAuthority?.continuousNumeric(role:.primary,snapshot:snapshot,at:CaptureTiming.now)
            }
#endif
            drainA2OfficialTransport(peripheral)
        } else if uuid == "FFE1" {
            if let capture = a2OpticalCapture {
                if a2OrdinarySessionID == nil { capture.receiveFFE1(data, at: receivedHost) }
                else if a2OrdinaryShot?.runID == capture.runID,
                        let request = capture.takeWriteRequestedHost, receivedHost >= request,
                        A2FFE1Observation.parse(data) != nil {
                    capture.receiveFFE1(data, at: receivedHost, requireCurrentTake: true)
                }
            }
            connectionReceipt("a2OpticalFFE1Received", uuid: uuid, count: data.count,
                flags: ["recognizedA2FFE1": A2FFE1Observation.parse(data) != nil])
        } else {
            if a2SettingsProbeEnabled, a2LowPower.receive(data, connection: connectionGeneration, host: receivedHost, processedHost: CaptureTiming.now) {
                a2LowPowerStartEvidence?[a2LowPower.phase == .prepared ? "powerACKCallbackHost" : "modeACKCallbackHost"] = receivedHost
                let ackHandledHost = CaptureTiming.now
                a2LowPowerStartEvidence?[a2LowPower.phase == .prepared ? "powerACKHandledHost" : "modeACKHandledHost"] = ackHandledHost
                a2LowPowerDiagnostics.acknowledged(a2LowPower.phase == .prepared ? .power : .mode,
                    connection: connectionGeneration, callbackHost: receivedHost, handledHost: ackHandledHost)
                connectionReceipt("a2OpticalSettingAcknowledged_" + a2LowPower.phase.rawValue, uuid: "FEC8")
                if a2LowPower.phase == .needsPower {
                    let powerCapacity = peripheral.canSendWriteWithoutResponse
                    a2LowPowerDiagnostics.capacity(.power, connection: connectionGeneration, available: powerCapacity,
                        at: ackHandledHost, source: .ackFollowupProbe)
                    if !powerCapacity {
                        connectionReceipt("a2OpticalPowerWaitingForCapacity", uuid: "FEC7")
                    }
                    sendA2OpticalPower(peripheral)
                }
                if a2LowPower.phase == .prepared { a2LowPowerTimeout?.cancel(); a2LowPowerTimeout = nil }
            }
            let shape = A2OfficialNotification.controlShape(data)
            connectionReceipt("a2OfficialControlShape_" + shape.rawValue, uuid: uuid, count: data.count)
        }
    }
    private func drainA2OfficialTransport(_ peripheral: CBPeripheral) {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if a2OrdinaryWriteAuthority?.continuousNoPhotoClosePending == true {return}
#endif
        guard a2OfficialClockProbeEnabled, connectionRoute == .a2StagedDiagnostic,
              peripheral === radio else { return }
        guard a2OfficialTransport.active else {
            if a2OfficialTransport.phase == .stopped {
                release(); status = "A2の限定通信試験を終了しました"
            }
            return
        }
        guard peripheral.state == .connected, a2Probe.phase == .observing,
              a2NotifyEndpoints["FFF4"]?.isNotifying == true,
              a2NotifyEndpoints["FEC8"]?.isNotifying == true,
              let endpoint = a2AuthEndpoint, endpoint.properties.contains(.writeWithoutResponse) else {
            a2OfficialTransport.invalidate(.subscriptionsLost)
            release(); status = "A2の通信準備が失効したため試験を終了しました"; return
        }
        // Drain only unsent settings before Time. Each sender rechecks capacity;
        // awaitingMode/awaitingPower are never retransmitted.
        sendA2OpticalMode(peripheral)
        sendA2OpticalPower(peripheral)
        // Payload is generated at drain time, on the same main queue as writeValue.
        // canSend and maximum length are checked for the current peripheral.
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        let generationScoped = a2OfficialTransport.continuousScope != nil
        let generationAuthority = a2OrdinaryWriteAuthority
#endif
        let write = a2OfficialTransport.takeWrite(generation: connectionGeneration, now: CaptureTiming.now,
            foreground: UIApplication.shared.applicationState == .active,
            canSend: peripheral.canSendWriteWithoutResponse,
            maximumPayloadLength: peripheral.maximumWriteValueLength(for: .withoutResponse),
            generationAdmission:{ command,initial,_ in
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
                guard generationScoped else {return .allow}
                guard let authority=generationAuthority else {return .rejected}
                return authority.continuousGenerationAdmission(role:.primary,
                    command:command == .sync ? .sync:initial ? .initialTime:.time,at:CaptureTiming.now)
#else
                return .allow
#endif
            })
        if let write {
            let shadowRequestedHost = CaptureTiming.now
            let preparedWrite=a2PrepareOrdinaryWrite(write.command == .sync ? .sync : write.isInitialTime ? .initialTime : .time,
                at:write.generatedHost)
            guard a2RequestOrdinaryWrite(preparedWrite,at:CaptureTiming.now,sink:{
                peripheral.writeValue(write.payload, for: endpoint, type: .withoutResponse)
            }) else {
                a2DiscardOrdinaryWrite(preparedWrite)
                release();status="A2通常時計書込みの所有権を確認できません";return
            }
            let shadowReturnedHost = CaptureTiming.now
            a2ClockWriteHistory.append(.init(command: write.command == .sync ? .sync : .time, payload: write.payload,
                tagHost: write.generatedHost, requestedHost: shadowRequestedHost, returnedHost: shadowReturnedHost),
                isInitialTime: write.isInitialTime, numericNotifications: a2OfficialTransport.statistics.numericNotifications)
            if write.command == .sync { scheduleA2InitialTime(peripheral) }
            if write.isInitialTime { a2InitialTimeWork?.cancel(); a2InitialTimeWork = nil }
            let count = a2OfficialTransport.statistics.timeWrites
            a2ClockDiagnostic?.write(connection: connectionGeneration, command: write.command, payload: write.payload,
                generatedHost: write.generatedHost, requestedHost: shadowRequestedHost, returnedHost: shadowReturnedHost,
                projection: write.command == .sync || write.isInitialTime || count == 1 || count.isMultiple(of: 32)
                    ? a2OfficialTransport.shadowClock : nil)
            if write.command == .sync || write.isInitialTime || count == 1 || count.isMultiple(of: 32) {
                connectionReceipt("a2Official" + write.command.rawValue + "WriteRequested", uuid: "FFF1",
                    count: write.payload.count, flags: ["unsolicitedInitialTime": write.isInitialTime],
                    extraValues: ["generatedHost": write.generatedHost,
                    "timeWriteCount": Double(count)])
                recordA2ClockShadow(write.command == .sync ? .sync : .time, payload: write.payload,
                    tagHost: write.generatedHost, requestedHost: shadowRequestedHost, returnedHost: shadowReturnedHost)
            }
        }
        if a2OfficialTransport.phase == .stopped {
            release(); status = "A2の限定通信試験を終了しました"
        }
    }
    private func scheduleA2InitialTime(_ peripheral: CBPeripheral) {
        guard a2InitialTimeProbeEnabled, a2InitialTimeWork == nil,
              let due = a2OfficialTransport.initialTimeDueHost else { return }
        let generation = connectionGeneration
        let work = DispatchWorkItem { [weak self, weak peripheral] in
            guard let self, let peripheral, self.radio === peripheral,
                  self.connectionGeneration == generation, self.a2OfficialTransport.active else { return }
            self.a2InitialTimeWork = nil
            self.a2OfficialTransport.queueInitialTime(generation: generation, now: CaptureTiming.now,
                foreground: UIApplication.shared.applicationState == .active)
            self.drainA2OfficialTransport(peripheral)
            guard self.connectionGeneration == generation, self.a2OfficialTransport.active,
                  self.a2OfficialTransport.statistics.initialTimeWrites == 0 else { return }
            // Capacity may not return. End this comparison condition when its
            // one-time stimulus expires, even without a ready callback.
            let expiry = DispatchWorkItem { [weak self, weak peripheral] in
                guard let self, let peripheral, self.radio === peripheral,
                      self.connectionGeneration == generation,
                      self.a2OfficialTransport.statistics.initialTimeWrites == 0 else { return }
                self.a2OfficialTransport.invalidate(.initialTimeExpired)
                self.release(); self.status = "A2の初回Time送信期限を超えたため試験を終了しました"
            }
            self.a2InitialTimeWork = expiry
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due + A2OfficialTransportSession.responseLifetime - CaptureTiming.now), execute: expiry)
        }
        a2InitialTimeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due - CaptureTiming.now), execute: work)
    }
    // UI selection never connects, changes remembered GDBH preferences, or
    // creates authority. The immutable request is installed only by the tap's
    // camera workflow after preparation and before this fresh connection.
    // Available in ordinary Release, through one foreground settings button.
    // This capability does not create an A2OpticalConfiguration or touch camera settings.
    func canStartA2ClockDiagnostic(deviceID: UUID) -> Bool {
        !ordinaryA2Busy && !a2ClockDiagnosticBusy && a2OpticalConfiguration == nil && A2PreparationLaunch.runID == nil &&
            radio == nil && !connecting && !awaitingCapture && !applying && diagnosticCallbackProxy == nil &&
            devices.contains { $0.id == deviceID && FlashConnectionRoute.forName($0.name) == .a2StagedDiagnostic } &&
            known[deviceID] != nil
    }
    @discardableResult func beginA2ClockDiagnostic(deviceID: UUID) -> Bool {
        guard UIApplication.shared.applicationState == .active, canStartA2ClockDiagnostic(deviceID: deviceID),
              let selected = devices.first(where: { $0.id == deviceID }), let peripheral = known[deviceID],
              peripheral.state == .disconnected,
              FlashConnectionRoute.forNames([selected.name, peripheral.name ?? ""]) == .a2StagedDiagnostic else { return false }
        a2ClockDiagnosticReport = nil // A failed new request must not export the prior run as its result.
        let record: A2ClockDiagnostic
        do { record = try A2ClockDiagnostic(runID: UUID(), selectedPeripheral: deviceID, host: CaptureTiming.now,
            callbackMode: a2ClockCentralCallbackProxy == nil ? .main : .earlySerialSnapshotMainWrite) }
        catch { a2ClockDiagnosticStatus = "時計記録を開始できません。保存領域を確認してください"; return false }
        a2ClockDiagnostic = record; a2ClockDiagnosticBusy = true; a2ClockDiagnosticReport = nil
        a2ClockDiagnosticStatus = "A2へ接続中です。撮影・発光は行いません"
        installA2InactiveObserver()
        connect(selected)
        guard radio === peripheral, connecting, connectionRoute == .a2StagedDiagnostic,
              record.bind(connection: connectionGeneration, host: CaptureTiming.now) else {
            reconnectOnResume = false; release(); return false
        }
        return true
    }
    func cancelA2ClockDiagnostic() {
        guard a2ClockDiagnostic != nil else { return }
        reconnectOnResume = false; release()
    }
    private func finishA2ClockDiagnostic() {
        guard let record = a2ClockDiagnostic else { return }
        a2ClockDiagnostic = nil; a2ClockDiagnosticFinishingID = record.runID
        a2ClockDiagnosticStatus = "時計記録を保存しています"
        record.close(stop: a2OfficialTransport.stop, statistics: a2OfficialTransport.statistics, host: CaptureTiming.now) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.a2ClockDiagnosticFinishingID == result.runID else { return }
                self.a2ClockDiagnosticFinishingID = nil
                self.a2ClockDiagnosticReport = result.report; self.a2ClockDiagnosticStatus = result.message
                self.a2ClockDiagnosticBusy = false
            }
        }
    }

    @discardableResult func selectOrdinaryA2Target(_ device: Device) -> Bool {
        guard !ordinaryA2Busy, !a2ClockDiagnosticBusy, radio == nil, !connecting,
              !awaitingCapture, !applying, a2UserConfiguration == nil,
              UIApplication.shared.applicationState == .active,
              device.id != ordinaryA2SecondaryDeviceID,
              let discovered = devices.first(where: { $0.id == device.id }), discovered.name == device.name,
              let live = known[device.id],
              FlashConnectionRoute.forNames([discovered.name, live.name ?? ""]) == .a2StagedDiagnostic else { return false }
        timeout?.cancel(); central?.stopScan(); scanning = false; scanRequested = false; reconnectRequested = false
        clearArmedA2PhaseComparison(); invalidateArmedA2EmissionComparison()
        ordinaryA2DeviceID = device.id; ordinaryA2Name = device.name; ordinaryA2Selected = true
        UserDefaults.standard.set(device.id.uuidString, forKey: "flash.a2.deviceID")
        UserDefaults.standard.set(device.name, forKey: "flash.a2.deviceName")
        UserDefaults.standard.set(true, forKey: "flash.a2.selected")
        reconnectOnResume = false; qualifiedTimingInvalidation?()
        status = "A2を選択しました。白いシャッターで1枚撮影します"
        return true
    }
    @discardableResult func selectOrdinaryA2SecondaryTarget(_ device: Device) -> Bool {
        guard ordinaryA2Selected, let primary = ordinaryA2DeviceID, device.id != primary,
              !ordinaryA2Busy, !a2ClockDiagnosticBusy, radio == nil, !connecting,
              !awaitingCapture, !applying, a2UserConfiguration == nil, a2SecondaryPeer == nil,
              UIApplication.shared.applicationState == .active,
              let discovered = devices.first(where: { $0.id == device.id }), discovered.name == device.name,
              let live = known[device.id],
              FlashConnectionRoute.forNames([discovered.name, live.name ?? ""]) == .a2StagedDiagnostic else { return false }
        clearArmedA2PhaseComparison(); invalidateArmedA2EmissionComparison()
        ordinaryA2SecondaryDeviceID = device.id; ordinaryA2SecondaryName = device.name
        UserDefaults.standard.set(device.id.uuidString, forKey: "flash.a2.secondaryDeviceID")
        UserDefaults.standard.set(device.name, forKey: "flash.a2.secondaryDeviceName")
        qualifiedTimingInvalidation?()
        status = "2台目のA2を選択しました。選択だけでは接続・発光しません"
        return true
    }
    @discardableResult func clearOrdinaryA2SecondaryTarget() -> Bool {
        guard !ordinaryA2Busy, !a2ClockDiagnosticBusy, radio == nil, !connecting,
              !awaitingCapture, !applying, a2UserConfiguration == nil, a2SecondaryPeer == nil else { return false }
        clearArmedA2PhaseComparison(); invalidateArmedA2EmissionComparison()
        ordinaryA2SecondaryDeviceID = nil; ordinaryA2SecondaryName = nil
        UserDefaults.standard.removeObject(forKey: "flash.a2.secondaryDeviceID")
        UserDefaults.standard.removeObject(forKey: "flash.a2.secondaryDeviceName")
        qualifiedTimingInvalidation?(); status = "2台目の選択を解除しました。1台目は保持しています"
        return true
    }
    @discardableResult func selectLegacyCaptureTarget() -> Bool {
        guard !ordinaryA2Busy, !a2ClockDiagnosticBusy, radio == nil, !connecting,
              !awaitingCapture, !applying, a2UserConfiguration == nil else { return false }
        clearArmedA2PhaseComparison(); invalidateArmedA2EmissionComparison()
        ordinaryA2Selected = false; UserDefaults.standard.set(false, forKey: "flash.a2.selected")
        reconnectOnResume = true; qualifiedTimingInvalidation?()
        status = "従来トリガーを選択しました。必要なら再接続してください"
        return true
    }
    // Each shutter resolves its target on a new manager from a current
    // advertisement or system-connected query. Cached-ID lookup alone, automatic
    // reconnect and prior UI observations cannot supply this authority.
    func beginOrdinaryA2Discovery(runID: UUID, deviceID: UUID) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !nGroupBusy,nLegacyConnectionAllowed,ordinaryA2Selected, captureEnabled, ordinaryA2DeviceID == deviceID,
              !ordinaryA2Busy, !a2ClockDiagnosticBusy, a2UserConfiguration == nil,
              a2OpticalConfiguration == nil, A2PreparationLaunch.runID == nil,
              radio == nil, !connecting, !awaitingCapture, !applying,
              UIApplication.shared.applicationState == .active else { return false }
        let now = CaptureTiming.now
        guard now.isFinite else { return false }
        timeout?.cancel(); timeout = nil; central?.stopScan(); central?.delegate = nil; central = nil
        diagnosticCallbackProxy = nil; a2ClockCentralCallbackProxy = nil; a2ClockPeripheralCallbackProxy = nil
        known = [:]; devices = []; systemConnectedScanQueried = false
        scanning = false; reconnectRequested = false; reconnectOnResume = false
        ordinaryA2Discovery = .init(runID: runID, deviceID: deviceID, startedHost: now, deadlineHost: now + 15)
        ordinaryA2Busy = true; scanRequested = true
        installA2InactiveObserver()
        let expiry = DispatchWorkItem { [weak self] in
            guard let self, self.ordinaryA2Discovery?.runID == runID,
                  self.ordinaryA2Discovery?.connectionAttempted == false else { return }
            self.release(); self.status = "A2が見つかりません。電源と公式アプリの終了を確認してください"
        }
        ordinaryA2DiscoveryTimeout = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: expiry)
        status = "撮影用のA2を新しく探しています"
        central = makeCentral()
        return true
    }
    func ordinaryA2DiscoveryReady(runID: UUID, deviceID: UUID) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let discovery = ordinaryA2Discovery, discovery.runID == runID, discovery.deviceID == deviceID,
              discovery.deviceID == ordinaryA2DeviceID, ordinaryA2Selected, captureEnabled, ordinaryA2Busy,
              !discovery.connectionAttempted, let found = discovery.candidateObservedHost,
              let origin = discovery.candidateOrigin,
              a2ClockCentralCallbackProxy != nil, central?.state == .poweredOn,
              let peripheral = known[deviceID], a2CandidateMayConnectLocally(peripheral, origin: origin,
                  selectedName: devices.first(where: { $0.id == deviceID })?.name),
              UIApplication.shared.applicationState == .active else { return false }
        let now = CaptureTiming.now
        return found >= discovery.startedHost && now.isFinite && now >= found && now < discovery.deadlineHost
    }
    func cancelOrdinaryA2Discovery(runID: UUID) {
        guard ordinaryA2Discovery?.runID == runID else { return }
        reconnectOnResume = false; release()
    }

    var a2UserDevices: [Device] {
        devices.filter { FlashConnectionRoute.forName($0.name) == .a2StagedDiagnostic }
    }
    var a2UserSelectionAvailable: Bool {
        A2OpticalUserInterface.compiledIn && !ordinaryA2Busy && !a2ClockDiagnosticBusy && radio == nil && !connecting && a2UserConfiguration == nil
    }
    func scanA2ForUser() {
        guard a2UserSelectionAvailable, UIApplication.shared.applicationState == .active else { return }
        scan()
    }
    func a2UserCanStart(deviceID: UUID) -> Bool {
        a2UserSelectionAvailable && a2UserDevices.contains { $0.id == deviceID } && known[deviceID] != nil
    }
    func beginA2UserConnection(configuration: A2OpticalConfiguration, deviceID: UUID) -> Bool {
        guard !nGroupBusy,nLegacyConnectionAllowed else{return false}
        let ordinary = configuration.entrySource == .ordinary
        if ordinary, a2OrdinarySessionReusesConnection(runID: configuration.runID) {
            return a2UserConfiguration == configuration && a2OrdinaryRunAuthorized
        }
        let authorized = ordinary
            ? a2SelectedRunAccepts(configuration) && ordinaryA2DiscoveryReady(runID: configuration.runID, deviceID: deviceID)
            : A2OpticalUserInterface.compiledIn && A2OpticalUserInterface.accepts(configuration) &&
                (!A2ProjectedTakeComparison.enabled || A2ProjectedTakeComparison.accepts(configuration)) &&
                a2UserCanStart(deviceID: deviceID)
        guard authorized,
              configuration.takeTagMode == .connectionClock || a2ClockCentralCallbackProxy != nil,
              UIApplication.shared.applicationState == .active,
              let selected = a2UserDevices.first(where: { $0.id == deviceID }),
              let peripheral = known[deviceID],
              a2CandidateMayConnectLocally(peripheral, origin: ordinary ? ordinaryA2Discovery?.candidateOrigin : nil,
                  selectedName: selected.name),
              FlashConnectionRoute.forNames([selected.name, peripheral.name ?? ""]) == .a2StagedDiagnostic else { return false }
        if ordinary {
            ordinaryA2Discovery?.connectionAttempted = true
            ordinaryA2DiscoveryTimeout?.cancel(); ordinaryA2DiscoveryTimeout = nil
        }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        a2NoPhotoRecoveryScope.adoptAcceptedRun(configuration.runID)
#endif
        a2UserConfiguration = configuration
        if ordinary, let secondaryID = ordinaryA2SecondaryDeviceID {
            guard secondaryID != deviceID, let name = ordinaryA2SecondaryName,
                  FlashConnectionRoute.forName(name) == .a2StagedDiagnostic, a2SecondaryPeer == nil else {
                release(); return false
            }
            let peer = A2DualPeer(deviceID: secondaryID, name: name, runID: configuration.runID,
                emissionPermit: configuration.emissionPermit,
                ordinaryDualExactTagConsensus: configuration.takeTagMode == .projectedDevicePlus78,
                ordinarySessionID: A2OrdinaryDualCapture.accepts(configuration) ? a2OrdinarySessionID : nil,
                ordinaryWriteAuthority: A2OrdinaryDualCapture.accepts(configuration) ? a2OrdinaryWriteAuthority : nil,
                ordinaryWriteAuthorityRequired: boundedOrdinarySessionTrialEnabled && A2OrdinaryDualCapture.accepts(configuration))
            if configuration.emissionPermit != nil {
                guard a2EmissionComparison.bindSecondary(runID: configuration.runID, deviceID: secondaryID, connection: peer.generation) else {
                    release(); return false
                }
            }
            if A2OrdinaryDualCapture.accepts(configuration) {
                guard a2OrdinaryDualRunBinding?.bindSecondary(runID: configuration.runID,
                    deviceID: secondaryID, connection: peer.generation) == true else {
                    release(); return false
                }
            }

#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if let scope=a2OrdinaryWriteAuthority?.continuousResearchScope,
               !peer.configureContinuousScope(scope) {release();return false}
#endif
            a2RetiredSecondaryEvidence = nil; a2SecondaryPeer = peer
            peer.onInvalidated = { [weak self, weak peer] reason in
                guard let self, let peer, self.a2SecondaryPeer === peer,
                      !self.a2SecondaryStopping else { return }
                // Cancellation must reach the capture lock before a queued
                // camera API commit; diagnostic event delivery may stay async.
                self.a2OpticalCapture?.cancel("Second A2 connection invalidated: " + reason)
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
                // peer.stop already closed its authority synchronously. Only a
                // certified no-active-work idle/park cleanup may retire the
                // primary here; active Take/API/save/noPhoto flow is unchanged.
                if self.a2OpticalCapture==nil,self.a2OrdinaryShot==nil,self.a2UserConfiguration==nil,
                   !self.ordinaryA2Busy,!self.awaitingCapture,
                   let authority=self.a2OrdinaryWriteAuthority,authority.continuousStoppedIdlePairCanRelease {
                    let stoppedGeneration=peer.generation
                    // Leave peer.stop's own stack before installing closing
                    // witnesses or retiring writers; revalidate all ownership.
                    DispatchQueue.main.async { [weak self,weak peer,weak authority] in
                        guard let self,let peer,let authority,!self.a2SecondaryStopping,
                              self.a2SecondaryPeer === peer,self.a2OrdinaryWriteAuthority === authority,
                              self.a2OrdinarySessionID==authority.session,
                              peer.generation==stoppedGeneration,
                              authority.continuousKnownGeneration(.secondary)==stoppedGeneration,
                              self.a2OpticalCapture==nil,self.a2OrdinaryShot==nil,self.a2UserConfiguration==nil,
                              !self.ordinaryA2Busy,!self.awaitingCapture,
                              authority.continuousStoppedIdlePairCanRelease else {return}
                        self.release(invalidateCapture:false)
                    }
                }
#endif
            }
            guard peer.start() else { release(); return false }
        }
        connect(selected)
        guard radio === peripheral, connecting, connectionRoute == .a2StagedDiagnostic else {
            if ordinary { release() } else { a2UserConfiguration = nil }
            return false
        }
        return true
    }
    func a2UserConnectionCurrent(runID: UUID) -> Bool {
        guard let configuration = a2UserConfiguration, configuration.runID == runID else { return false }
        let authorized = configuration.entrySource == .ordinary ? a2OrdinaryRunAuthorized : A2OpticalUserInterface.compiledIn
        return authorized && radio != nil && connectionRoute == .a2StagedDiagnostic &&
            (configuration.entrySource != .ordinary || (a2PendingSessionPreparation
                ? a2SecondaryPeer.map { a2PreparationSecondaryScopeCurrent($0, runID: runID) } == true
                : a2SecondaryCurrent(runID: runID)))
    }
    func endA2UserConnection(runID: UUID) {
        guard a2UserConfiguration?.runID == runID,
              a2UserConfiguration?.entrySource == .ordinary || A2OpticalUserInterface.compiledIn else { return }
        reconnectOnResume = false
        release()
    }

    // Separate bounded A2 capability; never changes connected/canTest or the
    // legacy flash settings and trigger path.
    var a2OpticalClockConnection: UUID? {
        a2OpticalClockConnection(observing: nil)
    }
    private func a2OpticalClockConnection(observing trace: A2AttachReadinessRecorder?,
        secondaryReadiness: ((A2DualPeer, Double) -> A2DualPeer.Readiness)? = nil,
        allowIdleSessionPreparation: Bool = false) -> UUID? {
        // Keep non-attach callers on the original short-circuit path, without
        // constructing diagnostic values or recording any observations.
        if trace == nil {
            guard a2SettingsProbeEnabled, connectionRoute == .a2StagedDiagnostic,
                  a2OfficialTransport.phase == .responding,
                  a2OfficialTransport.statistics.initialTimeWrites == 1,
                  a2OfficialTransport.statistics.numericNotifications >= 10,
                  let deadline = a2OfficialTransport.deadlineHost, deadline - CaptureTiming.now > 3,
                  a2NotifyEndpoints["FFE1"]?.isNotifying == true else { return nil }
            if a2UserConfiguration?.entrySource == .ordinary, let peer = a2SecondaryPeer {
                guard (allowIdleSessionPreparation
                    ? a2PreparationSecondaryScopeCurrent(peer, runID: a2UserConfiguration?.runID ?? peer.runID)
                    : a2SecondaryCurrent(runID: peer.currentRunID ?? peer.runID)), (secondaryReadiness?(peer, CaptureTiming.now) ?? peer.readiness(at: CaptureTiming.now)).ready else { return nil }
            }
            return connectionGeneration
        }
        func check(_ name: String, _ passed: Bool, values: [String: Double] = [:]) -> Bool {
            trace?.check(name, passed, values: values) ?? passed
        }
        guard check("clock.settingsProbeEnabled", a2SettingsProbeEnabled),
              check("clock.routeMatches", connectionRoute == .a2StagedDiagnostic),
              check("clock.responding", a2OfficialTransport.phase == .responding) else { return nil }
        let initialTimeWrites = a2OfficialTransport.statistics.initialTimeWrites
        guard check("clock.initialTimeWrites", initialTimeWrites == 1,
                    values: ["observed": Double(initialTimeWrites)]) else { return nil }
        let numericNotifications = a2OfficialTransport.statistics.numericNotifications
        guard check("clock.numericNotifications", numericNotifications >= 10,
                    values: ["observed": Double(numericNotifications)]) else { return nil }
        guard let deadline = a2OfficialTransport.deadlineHost else {
            _ = trace?.check("clock.deadlinePresent", false); return nil
        }
        _ = trace?.check("clock.deadlinePresent", true, values: ["deadlineHost": deadline])
        let deadlineCheckedHost = CaptureTiming.now
        guard check("clock.deadlineRemaining", deadline - deadlineCheckedHost > 3,
                    values: ["deadlineHost": deadline, "checkedHost": deadlineCheckedHost,
                             "remainingSeconds": deadline - deadlineCheckedHost]),
              check("clock.ffe1Notifying", a2NotifyEndpoints["FFE1"]?.isNotifying == true) else { return nil }
        let ordinary = a2UserConfiguration?.entrySource == .ordinary
        trace?.note("clock.secondaryBranch", flags: ["ordinary": ordinary])
        if ordinary {
            if let peer = a2SecondaryPeer {
                trace?.note("clock.secondaryPeer", flags: ["present": true])
                guard check("clock.secondaryCurrent", allowIdleSessionPreparation
                    ? a2PreparationSecondaryScopeCurrent(peer, runID: a2UserConfiguration?.runID ?? peer.runID)
                    : a2SecondaryCurrent(runID: peer.currentRunID ?? peer.runID)) else { return nil }
                let readinessHost = CaptureTiming.now
                let readiness = secondaryReadiness?(peer, readinessHost) ?? peer.readiness(at: readinessHost)
                let ready = trace?.check("clock.secondaryReadiness", readiness.ready,
                    values: readiness.projection.merging(["queryHost": readinessHost,
                        "deadlineHost": readiness.deadlineHost, "capacity": readiness.capacity ? 1 : 0]) { _, new in new },
                    labels: ["reason": readiness.reason, "generation": readiness.generation.uuidString]) ?? readiness.ready
                guard ready else { return nil }
            } else { trace?.note("clock.secondaryPeer", flags: ["present": false]) }
        }
        return connectionGeneration
    }
    // Explicit stage entry. Public/default clockConnection retains its old
    // semantics; only the ordinary projected two-peer route opts into quality.
    private var a2PreparationQualityEnabled: Bool {
        a2UserConfiguration?.entrySource == .ordinary &&
            a2OpticalConfiguration?.takeTagMode == .projectedDevicePlus78 &&
            a2OfficialTransport.ordinaryDualExactTagConsensus && a2SecondaryPeer != nil
    }
    var a2PreparationClockConnection: UUID? { a2PreparationClockConnection(observing: nil) }
    private func a2PreparationClockConnection(observing trace: A2AttachReadinessRecorder?,
        secondaryReadiness: ((A2DualPeer, Double) -> A2DualPeer.Readiness)? = nil) -> UUID? {
        guard a2PreparationQualityEnabled else { return a2OpticalClockConnection(observing: trace) }
        return a2OpticalClockConnection(observing: trace,
            secondaryReadiness: secondaryReadiness ?? { peer, host in peer.readinessForPreparation(at: host) },
            allowIdleSessionPreparation: a2PendingSessionPreparation)
    }
    private func a2PreparationPowerReady(connection: UUID, observing trace: A2AttachReadinessRecorder? = nil,
        secondaryReadiness: ((A2DualPeer, Double) -> A2DualPeer.Readiness)? = nil) -> Bool {
        guard a2PreparationQualityEnabled else { return a2OpticalPowerReady(connection: connection, observing: trace) }
        let observed = a2PreparationClockConnection(observing: trace, secondaryReadiness: secondaryReadiness)
        guard trace?.check("power.clockConnectionMatches", observed == connection,
            labels: ["expectedConnection": connection.uuidString, "observedConnection": observed?.uuidString ?? "nil"]) ?? (observed == connection) else { return false }
        let ready = a2LowPower.ready(connection: connection)
        return trace?.check("power.lowPowerReady", ready) ?? ready
    }
    var a2OpticalDeadline: Double? {
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let run=a2UserConfiguration?.runID,let deadline=a2OrdinaryWriteAuthority?.continuousIntentDeadline(runID:run) {return deadline}
#endif
        guard let primary = a2OfficialTransport.deadlineHost else { return nil }
        return a2SecondaryPeer.map { min(primary, $0.deadlineHost) } ?? primary
    }
    func a2OpticalTakeWriteCount(connection: UUID) -> Int? {
        guard a2OfficialTransport.generation == connection else { return nil }
        return a2PrimaryShotPermitCount
    }
    func a2OpticalPowerReady(connection: UUID, observing trace: A2AttachReadinessRecorder? = nil) -> Bool {
        if trace == nil {
            return a2OpticalClockConnection == connection && a2LowPower.ready(connection: connection)
        }
        let observedConnection = a2OpticalClockConnection(observing: trace)
        let connectionMatches = observedConnection == connection
        guard trace?.check("power.clockConnectionMatches", connectionMatches,
            labels: ["expectedConnection": connection.uuidString,
                     "observedConnection": observedConnection?.uuidString ?? "nil"]) ?? connectionMatches else { return false }
        let lowPowerReady = a2LowPower.ready(connection: connection)
        return trace?.check("power.lowPowerReady", lowPowerReady) ?? lowPowerReady
    }
    // Private low-power scope only. The existing UUID? and default/no-trace
    // clock APIs keep their behavior; this adapter captures the actual returned
    // peer outcome synchronously, without another clock or capacity query.
    private enum A2LowPowerClockGate {
        case connected(UUID), secondary(A2DualPeer.Readiness), unavailable
        var connection: UUID? { if case .connected(let value) = self { return value }; return nil }
    }
    private enum A2LowPowerClockDisposition {
        case ready, wait(A2ClockProjection.Status), stop(String)
        var waitReason: String? {
            if case .wait(let status) = self { return "projection_" + status.rawValue }; return nil
        }
    }
    private func a2LowPowerClockGate(observing trace: A2AttachReadinessRecorder?,
        secondaryReadiness: ((A2DualPeer, Double) -> A2DualPeer.Readiness)? = nil) -> A2LowPowerClockGate {
        guard a2PreparationQualityEnabled else { return .unavailable }
        var observed: A2DualPeer.Readiness?
        let callback: (A2DualPeer, Double) -> A2DualPeer.Readiness = { peer, host in
            let value = secondaryReadiness?(peer, host) ?? peer.readinessForPreparation(at: host)
            observed = value
            return value
        }
        // The aggregate only calls callback after its primary and secondary
        // identity gates passed. Nil without an observed peer failure is terminal.
        let connection = a2OpticalClockConnection(observing: trace, secondaryReadiness: callback,
            allowIdleSessionPreparation: a2PendingSessionPreparation)
        if let connection { return .connected(connection) }
        if let observed, !observed.ready { return .secondary(observed) }
        return .unavailable
    }
    private static func classifyA2LowPowerClock(_ gate: A2LowPowerClockGate,
        scope: A2LowPowerStart) -> A2LowPowerClockDisposition {
        guard scope.boundedClockReadiness, let expectedSecondary = scope.secondaryConnection else {
            return .stop("preparationScope")
        }
        switch gate {
        case .connected(let connection):
            return connection == scope.connection ? .ready : .stop("clockConnectionMismatch")
        case .secondary(let readiness):
            guard readiness.generation == expectedSecondary else { return .stop("secondaryGeneration") }
            if case .projection(let status) = readiness.failure {
                switch status {
                case .warming, .stale, .unstableResidual, .delayedHandler: return .wait(status)
                default: break
                }
            }
            return .stop(readiness.reason)
        case .unavailable: return .stop("clockConnectionUnavailable")
        }
    }
    // Used only by the ordinary dual-A2 ACK wait. No commands, permits,
    // additional peer readiness query, or state reset occur here.
    func a2ObserveLowPowerReadiness(connection: UUID, secondaryConnection: UUID?, runID: UUID,
        at host: Double, ownerCurrent: () -> Bool, authorizationCurrent: () -> Bool) -> A2LowPowerReadinessObservation {
        dispatchPrecondition(condition: .onQueue(.main))
        let first = A2AttachReadinessRecorder(), terminal = A2AttachReadinessRecorder()
        var observation: A2DualPeer.PreAPIClockObservation?
        var activeTrace = first
        let observe: ((A2DualPeer, Double) -> A2DualPeer.Readiness)? = a2PreparationQualityEnabled ? { peer, query in
            if let observation { return peer.readinessForPreAPI(at: query, reusing: observation, trace: activeTrace) }
            return peer.readinessForPreparation(at: query, observing: { observation = $0 }, trace: activeTrace)
        } : nil
        let firstGate = a2LowPowerClockGate(observing: first, secondaryReadiness: observe)
        let observedConnection = firstGate.connection
        let firstTrace = first.finish(observedConnection == connection)
        var secondTrace: A2AttachReadinessDiagnostic?
        func result(_ reason: String, ready: Bool = false, mayWait: Bool = false) -> A2LowPowerReadinessObservation {
            let clocks = a2ProjectionPreparationClocks()
            let terminalTrace = terminal.finish(false)
            return .init(host: host, reason: reason, ready: ready, mayWait: mayWait,
                clockGuard: firstTrace, terminalGuards: terminal.finish(terminalTrace.firstFailedPredicate == nil),
                powerQuery: secondTrace, primary: clocks.primary, secondary: clocks.secondary)
        }
        // A transient clock result cannot hide lost authority, identities,
        // notification endpoints or a preparation already cancelled by its sender.
        guard terminal.check("wait.foreground", UIApplication.shared.applicationState == .active),
              terminal.check("wait.ownerCurrent", ownerCurrent()),
              terminal.check("wait.authorizationCurrent", authorizationCurrent()),
              terminal.check("wait.runCurrent", a2UserConnectionCurrent(runID: runID)),
              terminal.check("wait.primaryGeneration", connectionGeneration == connection && a2OfficialTransport.generation == connection),
              terminal.check("wait.preparationIdentity", a2LowPowerStart?.runID == (a2OrdinarySessionID ?? runID) && a2LowPowerStart?.connection == connection && a2LowPower.connection == connection),
              terminal.check("wait.preparationOwner", a2LowPowerStartOwnerCurrent?() == true),
              terminal.check("wait.peripheralCurrent", radio != nil && radio.map(ObjectIdentifier.init) == a2LowPowerStart?.peripheral && radio?.state == .connected),
              terminal.check("wait.endpointCurrent", a2OpticalControlEndpoint != nil && a2OpticalControlEndpoint.map(ObjectIdentifier.init) == a2LowPowerStart?.endpoint),
              terminal.check("wait.notificationsCurrent", a2NotifyEndpoints["FFF4"]?.isNotifying == true && a2NotifyEndpoints["FEC8"]?.isNotifying == true),
              terminal.check("wait.secondaryGeneration", secondaryConnection != nil && a2SecondaryPeer?.generation == secondaryConnection && a2SecondaryPeer.map { a2PreparationSecondaryScopeCurrent($0, runID: runID) } == true),
              terminal.check("wait.preparationPhase", a2LowPower.phase != .failed && a2LowPower.phase != .idle,
                labels: ["phase": a2LowPower.phase.rawValue]) else {
            return result(terminal.finish(false).firstFailedPredicate ?? "wait.invalidated")
        }
        guard let start = a2LowPowerStart,
              terminal.check("wait.commandDeadline", host.isFinite && host >= start.requestedHost &&
                (a2LowPower.phase == .prepared || host < start.deadlineHost),
                values: ["checkedHost": host, "deadlineHost": start.deadlineHost]),
              let secondaryDeadline = a2SecondaryPeer?.deadlineHost,
              terminal.check("wait.secondaryDeadline", secondaryDeadline - host > 3,
                values: ["checkedHost": host, "deadlineHost": secondaryDeadline]) else {
            return result(terminal.finish(false).firstFailedPredicate ?? "wait.deadlineMissing")
        }
        guard observedConnection == connection else {
            switch Self.classifyA2LowPowerClock(firstGate, scope: start) {
            case .wait(let status): return result("projection_" + status.rawValue, mayWait: true)
            case .stop(let reason): return result(reason)
            case .ready: return result("wait.clockConnectionMismatch")
            }
        }
        // Preserve the existing second aggregate clock query in powerReady.
        let second = A2AttachReadinessRecorder()
        activeTrace = second
        let secondGate = a2LowPowerClockGate(observing: second, secondaryReadiness: observe)
        let connectionMatches = second.check("power.clockConnectionMatches", secondGate.connection == connection,
            labels: ["expectedConnection": connection.uuidString,
                "observedConnection": secondGate.connection?.uuidString ?? "nil"])
        let lowPowerReady = connectionMatches && second.check("power.lowPowerReady", a2LowPower.ready(connection: connection))
        let ready = connectionMatches && lowPowerReady
        secondTrace = second.finish(ready)
        guard terminal.check("wait.preparationStillCurrent", a2LowPower.connection == connection &&
            a2LowPower.phase != .failed && a2LowPower.phase != .idle,
            labels: ["phase": a2LowPower.phase.rawValue]),
              terminal.check("wait.secondaryStillCurrent", a2SecondaryPeer?.generation == secondaryConnection &&
                a2SecondaryPeer.map { a2PreparationSecondaryScopeCurrent($0, runID: runID) } == true) else {
            return result(terminal.finish(false).firstFailedPredicate ?? "wait.invalidated")
        }
        if ready { return result("ready", ready: true) }
        if connectionMatches && !lowPowerReady { return result("awaitingACK", mayWait: true) }
        switch Self.classifyA2LowPowerClock(secondGate, scope: start) {
        case .wait(let status): return result("projection_" + status.rawValue, mayWait: true)
        case .stop(let reason): return result(reason)
        case .ready: return result("wait.powerReadinessInvalidated")
        }
    }
    // Value copies only: no extra readiness/capacity query, clock read or write.
    func a2ProjectionPreparationClocks() -> (primary: A2ProjectionClockCapture, secondary: A2ProjectionClockCapture?) {
        dispatchPrecondition(condition: .onQueue(.main))
        return (.init(deviceID: radio?.identifier, connection: connectionGeneration, clock: a2OfficialTransport.shadowClock, writes: a2ClockWriteHistory),
                a2SecondaryPeer?.projectionClockCapture)
    }
    // Preparation observes only. No payload/Take permit is produced or retained;
    // sendA2OpticalTake still evaluates a fresh snapshot in its write turn.
    func a2ProjectionPreparationReadiness(connection: UUID, secondaryConnection: UUID?, runID: UUID, at now: Double) -> A2TakeTagEvaluation {
        a2OpticalProjectionReadiness(connection: connection, secondaryConnection: secondaryConnection,
            runID: runID, at: now, preparationQuality: a2PreparationQualityEnabled)
    }
    func a2OpticalProjectionReadiness(connection: UUID, secondaryConnection: UUID?, runID: UUID, at now: Double, preparationQuality: Bool = false) -> A2TakeTagEvaluation {
        dispatchPrecondition(condition: .onQueue(.main))
        guard a2OrdinaryRunAuthorized || A2ProjectedTakeComparison.enabled, a2ClockPeripheralCallbackProxy != nil,
              let condition = a2OpticalConfiguration, condition.runID == runID,
              condition.takeTagMode == .projectedDevicePlus78,
              UIApplication.shared.applicationState == .active,
              connectionGeneration == connection, a2OfficialTransport.generation == connection,
              a2SettingsProbeEnabled, connectionRoute == .a2StagedDiagnostic,
              a2OfficialTransport.phase == .responding,
              a2OfficialTransport.statistics.initialTimeWrites == 1,
              a2OfficialTransport.statistics.numericNotifications >= 10,
              a2NotifyEndpoints["FFE1"]?.isNotifying == true,
              a2LowPower.ready(connection: connection), radio?.state == .connected,
              a2NotifyEndpoints["FFF4"]?.isNotifying == true, a2NotifyEndpoints["FEC8"]?.isNotifying == true,
              let primaryDeadline = a2OfficialTransport.deadlineHost,
              now.isFinite, primaryDeadline - now > 3 else {
            return .init(mode: .projectedDevicePlus78, reason: "preparationInvalidated", values: ["queryHost": now])
        }
        // Do not use the aggregate power-ready Boolean here: it intentionally
        // rejects a transient secondary projection at attach/send, but this
        // bounded observation must distinguish that from lost authority.
        let snapshot = preparationQuality ? a2OfficialTransport.shadowClock.snapshot(at: now) : a2OfficialTransport.readinessSnapshot(at: now)
        let quality = preparationQuality ? a2OfficialTransport.shadowClock.preparationQuality(at: now) : nil
        var values = (quality?.values ?? snapshot.values).merging(["queryHost": now, "connectionDeadlineHost": primaryDeadline]) { _, new in new }
        var secondaryReason: String?
        var experimentalConsensus = quality?.experimental ?? (snapshot.status == .experimentalConsensus)
        if condition.entrySource == .ordinary {
            guard (preparationQuality && a2PendingSessionPreparation
                    ? a2SecondaryPeer.map { a2PreparationSecondaryScopeCurrent($0, runID: runID) } == true
                    : a2SecondaryCurrent(runID: runID)),
                  a2SecondaryPeer?.generation == secondaryConnection else {
                return .init(mode: .projectedDevicePlus78, reason: "secondary_identity", values: values)
            }
            if let peer = a2SecondaryPeer {
                let readiness = preparationQuality ? peer.readinessForPreparation(at: now) : peer.readiness(at: now)
                values.merge(readiness.projection.map { ("secondary_" + $0.key, $0.value) }) { _, new in new }
                values["secondaryCapacity"] = readiness.capacity ? 1 : 0
                values["secondaryDeadlineHost"] = readiness.deadlineHost
                values["connectionDeadlineHost"] = min(primaryDeadline, readiness.deadlineHost)
                guard readiness.deadlineHost - now > 3 else {
                    return .init(mode: .projectedDevicePlus78, reason: "secondary_deadline", values: values)
                }
                experimentalConsensus = experimentalConsensus || readiness.reason == "experimentalConsensus" || readiness.reason == "experimentalPreparation"
                secondaryReason = readiness.ready ? "usable" : "secondary_" + readiness.reason
            }
        } else if secondaryConnection != nil {
            return .init(mode: .projectedDevicePlus78, reason: "secondary_identity", values: values)
        }
        let reason = A2ProjectionPreparationPolicy.combinedReason(
            primary: (quality?.ready ?? snapshot.usable) ? "usable" : "projection_" + snapshot.status.rawValue,
            secondary: secondaryReason)
        return .init(mode: .projectedDevicePlus78,
            reason: reason == "usable" && experimentalConsensus ? (preparationQuality ? "experimentalPreparation" : "experimentalConsensus") : reason, values: values)
    }
    private var a2LowPowerRunID: UUID? {
        a2OrdinarySessionID ?? a2OpticalConfiguration?.runID ?? (a2PreparationOnlyEnabled ? A2PreparationLaunch.runID : nil)
    }
    func prepareA2OpticalLowPower(connection: UUID, isCurrent: (() -> Bool)? = nil) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        if a2ReusingOrdinarySession {
            guard a2OrdinaryPairIdentityCurrent, a2LowPower.ready(connection: connection),
                  let sessionID = a2OrdinarySessionID,
                  let peer = a2SecondaryPeer,
                  a2PreparationSecondaryScopeCurrent(peer, runID: a2UserConfiguration?.runID ?? peer.runID) else { return false }
            a2LowPowerStartOwnerCurrent = { [weak self] in
                self?.a2OrdinarySessionID == sessionID && self?.a2OrdinaryPairIdentityCurrent == true &&
                    (isCurrent?() ?? false)
            }
            return a2LowPowerStartOwnerCurrent?() == true
        }
        guard a2LowPowerStart == nil, let runID = a2LowPowerRunID else { return false }
        let now = CaptureTiming.now
        guard now.isFinite, now >= 0 else { return false }
        if let sessionID = a2OrdinarySessionID {
            a2LowPowerStartOwnerCurrent = { [weak self] in
                self?.a2OrdinarySessionID == sessionID && self?.a2OrdinaryPairIdentityCurrent == true &&
                    (isCurrent?() ?? false)
            }
        } else { a2LowPowerStartOwnerCurrent = isCurrent ?? { true } }
        a2LowPowerStart = .init(runID: runID, connection: connection,
            peripheral: radio.map(ObjectIdentifier.init), endpoint: a2OpticalControlEndpoint.map(ObjectIdentifier.init),
            requestedHost: now, deadlineHost: now + 1,
            boundedClockReadiness: a2OfficialTransport.ordinaryDualExactTagConsensus,
            secondaryConnection: a2OfficialTransport.ordinaryDualExactTagConsensus ? a2SecondaryPeer?.generation : nil)
        a2LowPowerStartEvidence = ["runID": runID.uuidString, "connection": connection.uuidString,
            "requestedHost": now, "deadlineHost": now + 1,
            "deadlineOrigin": "preparation request; capacity wait and both ACKs share one second",
            "causeOfV9Failure": "unknown; capacity was not recorded",
            "manualWrites": 0, "firstFailureReason": NSNull()]
        guard a2LowPower.request(connection: connection, now: now) else {
            recordA2LowPowerStart("stateNotIdle", flags: ["stateIdle": false], at: now); return false
        }
        a2LowPowerDiagnostics.start(connection: connection, requestedHost: now, deadlineHost: now + 1)
        guard let radio else {
            recordA2LowPowerStart("radioMissing", flags: ["radioPresent": false], at: now)
            a2LowPowerDiagnostics.stopped(connection: connection, reason: "radioMissing", at: now)
            a2LowPower.cancel(); return false
        }
        sendA2OpticalMode(radio)
        guard a2LowPower.phase == .needsMode || a2LowPower.phase == .awaitingMode else { return false }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.connectionGeneration == connection,
                  self.a2LowPowerStart?.runID == runID,
                  !self.a2LowPower.ready(connection: connection) else { return }
            let expiredHost = CaptureTiming.now
            self.recordA2LowPowerStart("deadlineExpired", flags: ["withinDeadline": false], at: expiredHost)
            self.a2LowPowerDiagnostics.stopped(connection: connection, reason: "deadlineExpired", at: expiredHost)
            for command in Array(self.a2LowPowerCommandAdmission.keys)
                where self.a2LowPowerCommandAdmission[command]?.lastPoll?.mayWait == true {
                self.a2LowPowerCommandAdmission[command]?.finish("deadlineExpired", at: expiredHost)
            }
            self.a2LowPower.cancel(); self.connectionReceipt("a2OpticalSettingTimeout")
        }
        a2LowPowerTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, now + 1 - CaptureTiming.now), execute: work)
        return true
    }
    private func recordA2LowPowerStart(_ reason: String, flags: [String: Bool], at now: Double,
                                       maximumLength: Int? = nil) {
        a2LowPowerStartChecks += 1
        if reason == "capacityUnavailable" { a2LowPowerCapacityWaitChecks += 1 }
        var evaluation: [String: Any] = ["reason": reason, "flags": flags,
            "evaluatedHost": now.isFinite ? now as Any : NSNull(),
            "maximumPayloadLength": maximumLength as Any? ?? NSNull()]
        evaluation["lowPowerPhase"] = a2LowPower.phase.rawValue
        if a2LowPowerStartEvidence?["firstEvaluation"] == nil { a2LowPowerStartEvidence?["firstEvaluation"] = evaluation }
        a2LowPowerStartEvidence?["lastEvaluation"] = evaluation
        a2LowPowerStartEvidence?["evaluationCount"] = a2LowPowerStartChecks
        a2LowPowerStartEvidence?["capacityWaitChecks"] = a2LowPowerCapacityWaitChecks
        if reason != "capacityUnavailable" && reason != "manualWriteRequested" {
            if a2LowPowerStartEvidence?["firstFailureReason"] is NSNull {
                a2LowPowerStartEvidence?["firstFailureReason"] = reason
            }
        }
        // Bounded journal metadata only; full same-evaluation values live in result.json.
        if a2LowPowerStartChecks == 1 || reason != "capacityUnavailable" {
            connectionReceipt("a2OpticalPreparation_" + reason, uuid: "FEC7")
        }
    }
    private func a2LowPowerStartConditions(_ peripheral: CBPeripheral, at now: Double,
                                            maximumLength maximum: Int,
                                            observing trace: A2AttachReadinessRecorder? = nil,
                                            clockOutcome: ((A2LowPowerClockGate) -> Void)? = nil) -> [(String, Bool)] {
        guard let start = a2LowPowerStart else { return [("requestPresent", false)] }
        let endpoint = a2OpticalControlEndpoint
        func clockCurrent() -> Bool {
            if start.boundedClockReadiness, let clockOutcome {
                let gate = a2LowPowerClockGate(observing: trace)
                clockOutcome(gate)
                return gate.connection == start.connection
            }
            return (start.boundedClockReadiness ? a2PreparationClockConnection(observing: trace)
                : (trace == nil ? a2OpticalClockConnection : a2OpticalClockConnection(observing: trace))) == start.connection
        }
        return [
            ("runCurrent", a2LowPowerRunID == start.runID && a2SettingsProbeEnabled),
            ("ownerCurrent", a2LowPowerStartOwnerCurrent?() == true),
            ("connectionCurrent", connectionGeneration == start.connection && a2OfficialTransport.generation == start.connection),
            ("peripheralCurrent", peripheral === radio && ObjectIdentifier(peripheral) == start.peripheral),
            ("foreground", UIApplication.shared.applicationState == .active),
            ("connected", peripheral.state == .connected),
            ("withinDeadline", now.isFinite && now >= start.requestedHost && now < start.deadlineHost),
            ("clockCurrent", clockCurrent()),
            ("fff4Notifying", a2NotifyEndpoints["FFF4"]?.isNotifying == true),
            ("fec8Notifying", a2NotifyEndpoints["FEC8"]?.isNotifying == true),
            ("ffe1Notifying", a2NotifyEndpoints["FFE1"]?.isNotifying == true),
            ("endpointCurrent", endpoint.map(ObjectIdentifier.init) == start.endpoint && endpoint != nil),
            ("endpointWritable", endpoint?.properties.contains(.writeWithoutResponse) == true),
            ("payloadFits", maximum >= A2LowPowerPreparation.manualCommand.count)]
    }
    // Ordinary-dual preparation only. Clock-only transient rejection leaves an
    // UNSENT command pending for the existing numeric/ready drain callbacks.
    // The original one-second timer and requestMode/requestPower deadlines apply.
    private func sendA2BoundedPowerCommand(_ command: A2LowPowerPreparationDiagnostics.Command, peripheral: CBPeripheral) {
        guard let start = a2LowPowerStart, start.boundedClockReadiness else { return }
        let now = CaptureTiming.now, maximum = peripheral.maximumWriteValueLength(for: .withoutResponse)
        let clock = A2AttachReadinessRecorder(), terminal = A2AttachReadinessRecorder()
        var clockGate = A2LowPowerClockGate.unavailable
        let checks = a2LowPowerStartConditions(peripheral, at: now, maximumLength: maximum,
            observing: clock, clockOutcome: { clockGate = $0 })
        let clockReady = checks.first(where: { $0.0 == "clockCurrent" })?.1 == true
        let clockTrace = clock.finish(clockReady)
        var terminalReady = true
        for (name, passed) in checks where name != "clockCurrent" {
            terminalReady = terminal.check("admission." + name, passed) && terminalReady
        }
        func require(_ name: String, _ passed: Bool) {
            terminalReady = terminal.check("admission." + name, passed) && terminalReady
        }
        require("preparationConnection", a2LowPower.connection == start.connection)
        require("commandPhase", command == .mode ? a2LowPower.phase == .needsMode : a2LowPower.phase == .needsPower)
        require("secondaryGeneration", start.secondaryConnection != nil && a2SecondaryPeer?.generation == start.secondaryConnection)
        require("secondaryCurrent", a2SecondaryCurrent(runID: a2UserConfiguration?.runID ?? start.runID))
        require("secondaryDeadline", a2SecondaryPeer.map { $0.deadlineHost - now > 3 } == true)
        if command == .power {
            // Preserve the former second admission's non-clock guards. Its
            // duplicate moving-target clock query is the single trace above.
            require("powerSettingsEnabled", a2SettingsProbeEnabled)
            require("powerPeripheralCurrent", peripheral === radio)
            require("powerForeground", UIApplication.shared.applicationState == .active)
            require("powerConnected", peripheral.state == .connected)
            require("powerPreparationConnection", a2LowPower.connection == connectionGeneration)
            require("powerTransportGeneration", a2OfficialTransport.generation == connectionGeneration)
            require("powerFFF4Notifying", a2NotifyEndpoints["FFF4"]?.isNotifying == true)
            require("powerFEC8Notifying", a2NotifyEndpoints["FEC8"]?.isNotifying == true)
            require("powerEndpointPresent", a2OpticalControlEndpoint != nil)
        }
        let endpoint = a2OpticalControlEndpoint
        let terminalTrace = terminal.finish(terminalReady)
        func record(_ reason: String, ready: Bool = false, mayWait: Bool = false) {
            let clocks = a2ProjectionPreparationClocks()
            var evidence = a2LowPowerCommandAdmission[command.rawValue] ?? .init(runID: start.runID,
                expectedConnection: start.connection, expectedSecondaryConnection: start.secondaryConnection,
                startedHost: start.requestedHost, limitHost: start.deadlineHost)
            evidence.observe(.init(host: now, reason: reason, ready: ready, mayWait: mayWait,
                clockGuard: clockTrace, terminalGuards: terminalTrace, powerQuery: nil,
                primary: clocks.primary, secondary: clocks.secondary))
            if !mayWait { evidence.finish(reason, at: now) }
            a2LowPowerCommandAdmission[command.rawValue] = evidence
        }
        func stop(_ reason: String) {
            record(reason)
            a2LowPowerDiagnostics.stopped(connection: start.connection, reason: command.rawValue + "_" + reason, at: now)
            a2LowPower.cancel()
        }
        guard terminalReady else { stop(terminalTrace.firstFailedPredicate ?? "admission.invalidated"); return }
        guard clockReady else {
            switch Self.classifyA2LowPowerClock(clockGate, scope: start) {
            case .wait(let status): record("projection_" + status.rawValue, mayWait: true)
            case .stop(let reason): stop(reason)
            case .ready: stop("admission.clockConnectionMismatch")
            }
            return
        }
        let capacity = peripheral.canSendWriteWithoutResponse
        a2LowPowerDiagnostics.capacity(command, connection: start.connection, available: capacity, at: now)
        guard capacity else { record("capacityUnavailable", mayWait: true); return }
        let writeHost = CaptureTiming.now
        let payload = command == .mode ? a2LowPower.requestMode(connection: start.connection, now: writeHost)
                                       : a2LowPower.requestPower(connection: start.connection, now: writeHost)
        let preparedWrite=payload.map { _ in a2PrepareOrdinaryWrite(command == .mode ? .mode : .power,at:writeHost) }
        defer {a2DiscardOrdinaryWrite(preparedWrite)}
        guard let payload, let endpoint,
              payload.count <= peripheral.maximumWriteValueLength(for: .withoutResponse) else {
            a2DiscardOrdinaryWrite(preparedWrite);stop("permitOrPayload"); return
        }
        guard let preparedWrite,a2RequestOrdinaryWrite(preparedWrite,at:CaptureTiming.now,sink:{
            peripheral.writeValue(payload, for: endpoint, type: .withoutResponse)
        }) else {a2DiscardOrdinaryWrite(preparedWrite);stop("ordinaryWriteAuthority");return}
        let returned = CaptureTiming.now
        a2LowPowerDiagnostics.wrote(command, connection: start.connection, requestedHost: writeHost, returnedHost: returned)
        if command == .mode {
            a2LowPowerStartEvidence?["manualWriteRequestedHost"] = writeHost
            a2LowPowerStartEvidence?["manualWriteReturnedHost"] = returned
            a2LowPowerStartEvidence?["manualWrites"] = 1
        }
        record("writeRequested", ready: true)
        connectionReceipt(command == .mode ? "a2OpticalManualWriteRequested" : "a2OpticalPower128WriteRequested", uuid: "FEC7")
    }

    private func sendA2OpticalMode(_ peripheral: CBPeripheral) {
        guard a2LowPower.phase == .needsMode, let start = a2LowPowerStart else { return }
        if start.boundedClockReadiness { sendA2BoundedPowerCommand(.mode, peripheral: peripheral); return }
        let now = CaptureTiming.now
        let endpoint = a2OpticalControlEndpoint
        let maximum = peripheral.maximumWriteValueLength(for: .withoutResponse)
        let checks = a2LowPowerStartConditions(peripheral, at: now, maximumLength: maximum)
        var flags = Dictionary(uniqueKeysWithValues: checks)
        if let failed = checks.first(where: { !$0.1 }) {
            recordA2LowPowerStart(failed.0, flags: flags, at: now, maximumLength: maximum)
            a2LowPowerDiagnostics.stopped(connection: start.connection, reason: failed.0, at: now)
            a2LowPower.cancel(); return
        }
        // Capacity is the only transient condition. No payload is retained.
        let capacity = peripheral.canSendWriteWithoutResponse
        a2LowPowerDiagnostics.capacity(.mode, connection: start.connection, available: capacity, at: now)
        flags["capacityAvailable"] = capacity
        guard capacity else {
            recordA2LowPowerStart("capacityUnavailable", flags: flags, at: now, maximumLength: maximum); return
        }
        let writeHost = CaptureTiming.now
        let generatedPayload=a2LowPower.requestMode(connection: start.connection, now: writeHost)
        let preparedWrite=generatedPayload.map { _ in a2PrepareOrdinaryWrite(.mode,at:writeHost) }
        defer {a2DiscardOrdinaryWrite(preparedWrite)}
        guard let payload = generatedPayload, let endpoint else {
            a2DiscardOrdinaryWrite(preparedWrite)
            recordA2LowPowerStart("modePermitExpired", flags: flags, at: writeHost, maximumLength: maximum)
            a2LowPowerDiagnostics.stopped(connection: start.connection, reason: "modePermitExpired", at: writeHost)
            a2LowPower.cancel(); return
        }
        guard let preparedWrite,a2RequestOrdinaryWrite(preparedWrite,at:CaptureTiming.now,sink:{
            peripheral.writeValue(payload, for: endpoint, type: .withoutResponse)
        }) else {a2DiscardOrdinaryWrite(preparedWrite);a2LowPower.cancel();return}
        let returnedHost = CaptureTiming.now
        a2LowPowerStartEvidence?["manualWriteRequestedHost"] = writeHost
        a2LowPowerStartEvidence?["manualWriteReturnedHost"] = returnedHost
        a2LowPowerDiagnostics.wrote(.mode, connection: start.connection, requestedHost: writeHost, returnedHost: returnedHost)
        a2LowPowerStartEvidence?["manualWrites"] = 1
        recordA2LowPowerStart("manualWriteRequested", flags: flags, at: writeHost, maximumLength: maximum)
        connectionReceipt("a2OpticalManualWriteRequested", uuid: "FEC7")
    }
    private func sendA2OpticalPower(_ peripheral: CBPeripheral) {
        guard a2LowPower.phase == .needsPower else { return }
        if a2LowPowerStart?.boundedClockReadiness == true { sendA2BoundedPowerCommand(.power, peripheral: peripheral); return }
        let now = CaptureTiming.now, maximum = peripheral.maximumWriteValueLength(for: .withoutResponse)
        let checks = a2LowPowerStartConditions(peripheral, at: now, maximumLength: maximum)
        if let failed = checks.first(where: { !$0.1 }) {
            recordA2LowPowerStart("power_" + failed.0, flags: Dictionary(uniqueKeysWithValues: checks), at: now, maximumLength: maximum)
            a2LowPowerDiagnostics.stopped(connection: connectionGeneration, reason: "power_" + failed.0, at: now)
            a2LowPower.cancel(); return
        }
        guard a2SettingsProbeEnabled, peripheral === radio, UIApplication.shared.applicationState == .active,
              peripheral.state == .connected, a2LowPower.connection == connectionGeneration,
              a2OfficialTransport.generation == connectionGeneration,
              a2OpticalClockConnection == connectionGeneration,
              a2NotifyEndpoints["FFF4"]?.isNotifying == true,
              a2NotifyEndpoints["FEC8"]?.isNotifying == true,
              let endpoint = a2OpticalControlEndpoint else {
            a2LowPowerDiagnostics.stopped(connection: connectionGeneration, reason: "powerAdmission", at: now)
            a2LowPower.cancel(); return
        }
        // Capacity loss is not an ACK failure. Keep needsPower until the
        // original one-second deadline; ready/numeric callbacks resume drain.
        let capacity = peripheral.canSendWriteWithoutResponse
        a2LowPowerDiagnostics.capacity(.power, connection: connectionGeneration, available: capacity, at: now)
        guard capacity else { return }
        let writeHost = CaptureTiming.now
        let generatedPayload=a2LowPower.requestPower(connection: connectionGeneration, now: writeHost)
        let preparedWrite=generatedPayload.map { _ in a2PrepareOrdinaryWrite(.power,at:writeHost) }
        defer {a2DiscardOrdinaryWrite(preparedWrite)}
        guard let payload = generatedPayload,
              payload.count <= peripheral.maximumWriteValueLength(for: .withoutResponse) else {
            a2DiscardOrdinaryWrite(preparedWrite)
            a2LowPowerDiagnostics.stopped(connection: connectionGeneration, reason: "powerPermitOrPayload", at: writeHost)
            a2LowPower.cancel(); return
        }
        guard let preparedWrite,a2RequestOrdinaryWrite(preparedWrite,at:CaptureTiming.now,sink:{
            peripheral.writeValue(payload, for: endpoint, type: .withoutResponse)
        }) else {a2DiscardOrdinaryWrite(preparedWrite);a2LowPower.cancel();return}
        a2LowPowerDiagnostics.wrote(.power, connection: connectionGeneration, requestedHost: writeHost, returnedHost: CaptureTiming.now)
        connectionReceipt("a2OpticalPower128WriteRequested", uuid: "FEC7")
    }
    func attachA2OpticalCapture(_ capture: A2OpticalCapture) -> Bool { attachA2Capture(capture, preparationQuality: false) }
    func attachA2PreparationCapture(_ capture: A2OpticalCapture) -> Bool {
        let intended = capture.entrySource == .ordinary && capture.takeTagMode == .projectedDevicePlus78 &&
            (capture.emissionPermit != nil || ordinaryA2SecondaryDeviceID != nil)
        guard !intended || a2PreparationQualityEnabled else { return false }
        return attachA2Capture(capture, preparationQuality: intended)
    }
    private func attachA2Capture(_ capture: A2OpticalCapture, preparationQuality: Bool) -> Bool {
        let trace = A2AttachReadinessRecorder()
        var attached = false
        defer { capture.recordAttachReadiness(trace.finish(attached)) }
        var clockObservation: A2DualPeer.PreAPIClockObservation?
        let secondaryReadiness: ((A2DualPeer, Double) -> A2DualPeer.Readiness)? = preparationQuality ? { peer, host in
            if let clockObservation {
                return peer.readinessForPreAPI(at: host, reusing: clockObservation, trace: trace)
            }
            return peer.readinessForPreparation(at: host, observing: { clockObservation = $0 }, trace: trace)
        } : nil
        func equal<T: Equatable>(_ name: String, _ observed: T, _ expected: T) -> Bool {
            trace.check(name, observed == expected,
                labels: ["observed": String(describing: observed), "expected": String(describing: expected)])
        }
        guard let condition = a2OpticalConfiguration else {
            _ = trace.check("attach.configurationPresent", false); return false
        }
        _ = trace.check("attach.configurationPresent", true)
        guard equal("attach.runIDMatches", condition.runID, capture.runID),
              equal("attach.entrySourceMatches", condition.entrySource, capture.entrySource),
              equal("attach.comparisonPermitMatches", condition.comparisonPermitID, capture.comparisonPermitID),
              equal("attach.emissionPermitMatches", condition.emissionPermit, capture.emissionPermit),
              equal("attach.referenceOnlyMatches", condition.referenceOnly, capture.referenceOnly),
              equal("attach.shutterMatches", condition.shutter, capture.shutter),
              equal("attach.rawChoiceMatches", condition.rawChoice, capture.rawChoice),
              equal("attach.takeTagModeMatches", condition.takeTagMode, capture.takeTagMode),
              equal("attach.takeAnchorMatches", condition.takeAnchor, capture.takeAnchor),
              equal("attach.apiDelayMatches", condition.apiDelay, capture.apiDelay),
              equal("attach.apiScheduleMatches", condition.apiSchedule, capture.apiSchedule),
              equal("attach.phaseBandMatches", condition.phaseBand, capture.phaseBand),
              trace.check("attach.powerReady", preparationQuality
                ? a2PreparationPowerReady(connection: capture.connection, observing: trace, secondaryReadiness: secondaryReadiness)
                : a2OpticalPowerReady(connection: capture.connection, observing: trace)),
              trace.check("attach.captureSlotEmpty", a2OpticalCapture == nil),
              !preparationQuality || a2PrimaryPreparationQuality(trace: trace) else { return false }
        if let peer = a2SecondaryPeer {
            trace.note("attach.secondaryPeer", flags: ["present": true])
            guard trace.check("attach.secondaryRunMatches", peer.currentRunID == capture.runID),
                  trace.check("attach.secondaryCurrent", a2SecondaryCurrent(runID: capture.runID)) else { return false }
            let readinessHost = CaptureTiming.now
            let readiness = secondaryReadiness?(peer, readinessHost) ?? peer.readiness(at: readinessHost)
            guard trace.check("attach.secondaryReadiness", readiness.ready,
                values: readiness.projection.merging(["queryHost": readinessHost,
                    "deadlineHost": readiness.deadlineHost, "capacity": readiness.capacity ? 1 : 0]) { _, new in new },
                labels: ["reason": readiness.reason, "generation": readiness.generation.uuidString]) else { return false }
            guard let primaryID = ordinaryA2DeviceID else {
                _ = trace.check("attach.primaryIDPresent", false); return false
            }
            _ = trace.check("attach.primaryIDPresent", true, labels: ["primaryID": primaryID.uuidString])
            if A2OrdinaryDualCapture.accepts(condition) {
                guard trace.check("attach.ordinaryTapBinding",
                    a2OrdinaryDualRunBinding?.matchesConnections(runID: capture.runID,
                        primaryID: primaryID, primaryConnection: capture.connection,
                        secondaryID: peer.deviceID, secondaryConnection: peer.generation) == true) else { return false }
            }
            let emission = capture.emissionPermit != nil
            trace.note("attach.groupBranch", flags: ["emission": emission])
            guard trace.check("attach.groupConfigured", emission
                ? capture.configureEmissionGroup(primaryID: primaryID, secondaryID: peer.deviceID, secondaryConnection: peer.generation)
                : capture.configureDualTake(primaryID: primaryID, secondaryID: peer.deviceID, secondaryConnection: peer.generation)) else { return false }
            peer.onFFE1 = { [weak capture, weak peer] data, host in
                guard let peer else { return }
                capture?.receiveSecondaryFFE1(data, at: host, generation: peer.generation)
            }
        } else { trace.note("attach.secondaryPeer", flags: ["present": false]) }
        a2OpticalCapture = capture; attached = true; return true
    }
    func a2PreAPIAdmissionReport(runID: UUID) -> Data? {
        guard preAPIAdmissionRun == runID else { return nil }
        struct Report: Encodable {
            let schema = "coscam-coherent-preapi-admission-v1"
            let runID: UUID, evaluationCount: Int
            let first: PreAPIAdmissionObservation?, firstFailure: PreAPIAdmissionObservation?, last: PreAPIAdmissionObservation?
            let postCommitFirst: PostCommitClockObservation?, postCommitLast: PostCommitClockObservation?
            let capacityClockFirst: PreEntryCapacityClockObservation?, capacityClockLast: PreEntryCapacityClockObservation?
            let capacityClockCount: Int
            let maximumCapacityClockPairs = 2
            let maximumRetained = 3
            let maximumPostCommitClockPairs = 2
            let synchronizationQualified = false
            let observationOnly = true
            let hostScope = "entryHost and clock.observed.queryHost are the caller evaluation host; clock.forwardHost.currentHost and flash.deadline.checkedHost are fresh consumption checks"
            let firstFailureScope = "firstFailedPredicate is the first false across adapter and main validation; inspect later false steps for a distinct main-validation failure"
        }
        let report = Report(runID: runID, evaluationCount: preAPIAdmissionCount,
            first: preAPIAdmissionFirst, firstFailure: preAPIAdmissionFailure, last: preAPIAdmissionLast,
            postCommitFirst: postCommitFirstClockObservation, postCommitLast: postCommitLastClockObservation,
            capacityClockFirst: preEntryCapacityClockRun == runID ? preEntryCapacityClockFirst : nil,
            capacityClockLast: preEntryCapacityClockRun == runID ? preEntryCapacityClockLast : nil,
            capacityClockCount: preEntryCapacityClockRun == runID ? preEntryCapacityClockCount : 0)
        guard let data = try? JSONEncoder().encode(report), data.count <= 262_144 else { return nil }
        return data
    }
    // Capability only, never authority. The final route still requires every
    // live guard and the actual sender's two-peer consensus before any permit.
    func a2UsesStageSpecificClockReadiness(_ capture: A2OpticalCapture) -> Bool {
        capture.entrySource == .ordinary && capture.takeTagMode == .projectedDevicePlus78 &&
            (capture.dualTakeEvidence != nil || capture.emissionGroupEvidence != nil)
    }
    func a2RequiresActualTargetPreAPIAdmission(_ capture: A2OpticalCapture) -> Bool {
        capture.entrySource == .ordinary && capture.takeTagMode == .projectedDevicePlus78 &&
            a2OfficialTransport.ordinaryDualExactTagConsensus &&
            (capture.dualTakeEvidence != nil || capture.emissionGroupEvidence != nil)
    }
    func withA2PreparationAdmission(_ capture: A2OpticalCapture, at host: Double, stage: String,
        admissionOutcome: ((A2PreEntryAdmission) -> Void)? = nil,
        validate: (A2AttachReadinessRecorder, () -> Bool) -> Bool) -> (adapter: A2TakeTagEvaluation, mainValid: Bool)? {
        guard a2UsesStageSpecificClockReadiness(capture), a2PreparationQualityEnabled else { return nil }
        return withA2CoherentPreAPIAdmission(capture, at: host, stage: stage,
            preparationQuality: true, admissionOutcome: admissionOutcome, validate: validate)
    }
    func withA2CoherentPreAPIAdmission(_ capture: A2OpticalCapture, at host: Double, stage: String,
        targetHost: Double? = nil, readbackHost: Double? = nil, preparationQuality: Bool = false,
        admissionOutcome: ((A2PreEntryAdmission) -> Void)? = nil,
        validate: (A2AttachReadinessRecorder, () -> Bool) -> Bool) -> (adapter: A2TakeTagEvaluation, mainValid: Bool)? {
        dispatchPrecondition(condition: .onQueue(.main))
        guard a2RequiresActualTargetPreAPIAdmission(capture),
              (targetHost == nil || readbackHost != nil),
              !preparationQuality || (targetHost == nil && a2PreparationQualityEnabled) else { return nil }
        let trace = A2AttachReadinessRecorder(maximumSteps: targetHost == nil ? 96 : 128), primary = connectionGeneration, runID = capture.runID
        var active = true, peer: A2DualPeer?, observation: A2DualPeer.PreAPIClockObservation?
        defer { active = false }
        var semanticAdapter = A2PreEntryAdmission.rejected
        let adapter = a2EvaluateTakeAdapter(capture, anchor: .preAPI, at: host, targetHost: targetHost,
            secondaryReadiness: { observedPeer, query in
                peer = observedPeer
                if preparationQuality {
                    return observedPeer.readinessForPreparation(at: query, observing: { observation = $0 }, trace: trace)
                }
                return observedPeer.readinessForPreAPI(at: query, targetHost: targetHost, observing: { observation = $0 }, trace: trace)
            }, trace: trace, admissionOutcome: { semanticAdapter = $0 })
        _ = trace.check("adapter.result", adapter.reason == "adapterReady", labels: ["reason": adapter.reason])
        var mainValid = validate(trace, {
            guard trace.check("scope.active", active),
                  trace.check("scope.captureAndRun", self.a2OpticalCapture === capture && capture.runID == runID && capture.flash === self),
                  trace.check("scope.primaryGeneration", self.connectionGeneration == primary && capture.connection == primary),
                  trace.check("scope.peerAndQuery", self.a2SecondaryPeer === peer && peer != nil && observation?.queryHost == host && observation?.targetHost == targetHost),
                  let peer, let observation else { return false }
            return self.a2PreAPICaptureCurrent(capture, peer: peer, observation: observation, trace: trace, preparationQuality: preparationQuality)
        })
        if mainValid, let targetHost, let readbackHost {
            // The explicit actual-target route must finish before its original
            // camera-readback, target and both peer deadlines. No extra query on
            // legacy/nil-target paths; a scope may not renew any of these limits.
            let completed = CaptureTiming.now
            mainValid = trace.check("scope.finalReadback", completed.isFinite && readbackHost.isFinite &&
                completed >= host && completed >= readbackHost && completed - readbackHost < 0.040,
                values: ["completedHost": completed, "readbackHost": readbackHost, "evaluationHost": host]) &&
                trace.check("scope.finalTarget", targetHost.isFinite && completed < targetHost,
                    values: ["targetHost": targetHost, "completedHost": completed]) &&
                trace.check("scope.finalCaptureDeadline", completed < capture.deadlineHost - 1,
                    values: ["deadlineHost": capture.deadlineHost, "completedHost": completed]) &&
                trace.check("scope.finalPeerDeadline", peer.map { completed < $0.deadlineHost - 1 } == true,
                    values: ["deadlineHost": peer?.deadlineHost ?? .nan, "completedHost": completed])
        }
        let item = PreAPIAdmissionObservation(stage: String(stage.prefix(64)), entryHost: host.isFinite ? host : nil,
            adapter: .init(mode: adapter.mode, reason: adapter.reason, values: adapter.values.filter { $0.value.isFinite }),
            mainValid: mainValid, trace: trace.finish(mainValid && adapter.reason == "adapterReady"))
        if preAPIAdmissionRun != runID {
            preAPIAdmissionRun = runID; preAPIAdmissionCount = 0
            preAPIAdmissionFirst = nil; preAPIAdmissionFailure = nil; preAPIAdmissionLast = nil
            postCommitFirstClockObservation = nil; postCommitLastClockObservation = nil
        }
        preAPIAdmissionCount += 1
        if preAPIAdmissionFirst == nil { preAPIAdmissionFirst = item }
        if (!mainValid || adapter.reason != "adapterReady") && preAPIAdmissionFailure == nil { preAPIAdmissionFailure = item }
        preAPIAdmissionLast = item
        admissionOutcome?(mainValid ? semanticAdapter : .rejected)
        return (adapter, mainValid)
    }
    private func a2PreAPICaptureCurrent(_ capture: A2OpticalCapture, peer: A2DualPeer,
        observation: A2DualPeer.PreAPIClockObservation, trace: A2AttachReadinessRecorder, preparationQuality: Bool = false) -> Bool {
        func check(_ name: String, _ passed: Bool) -> Bool { trace.check("flash." + name, passed) }
        func deadline() -> Bool {
            let host = CaptureTiming.now
            return trace.check("flash.deadline", host < capture.deadlineHost - 1,
                values: ["checkedHost": host, "deadlineHost": capture.deadlineHost])
        }
        return check("opticalEnabled", a2OpticalEnabled) && check("captureIdentity", a2OpticalCapture === capture) &&
            check("connection", capture.connection == connectionGeneration) &&
            check("transportGeneration", a2OfficialTransport.generation == connectionGeneration) &&
            check("responding", a2OfficialTransport.phase == .responding) &&
            (!preparationQuality || a2PrimaryPreparationQuality(trace: trace)) && deadline() &&
            check("lowPower", a2LowPower.ready(connection: connectionGeneration)) &&
            check("connected", radio?.state == .connected) && check("FFF4", a2NotifyEndpoints["FFF4"]?.isNotifying == true) &&
            check("FEC8", a2NotifyEndpoints["FEC8"]?.isNotifying == true) && check("FFE1", a2NotifyEndpoints["FFE1"]?.isNotifying == true) &&
            check("manager", central?.state == .poweredOn) && check("secondaryCurrent", a2SecondaryCurrent(runID: capture.runID)) &&
            peer.readinessForPreAPI(at: CaptureTiming.now, reusing: observation, trace: trace).ready &&
            (capture.emissionPermit == nil || (check("emissionPermit", a2UserConfiguration?.emissionPermit == capture.emissionPermit) &&
                check("selectedRun", a2UserConfiguration.map(a2SelectedRunAccepts) == true)))
    }
    func a2OpticalCaptureCurrent(_ capture: A2OpticalCapture, targetHost: Double? = nil,
        onFailure: ((String) -> Void)? = nil) -> Bool {
        func check(_ name: String, _ passed: Bool) -> Bool {
            if !passed { onFailure?(name) }; return passed
        }
        func secondaryReady() -> Bool {
            let state = a2SecondaryPeer?.readiness(at: CaptureTiming.now, targetHost: targetHost)
            return check("secondary." + (state?.reason ?? "missing"), state?.ready == true)
        }
        return check("opticalEnabled", a2OpticalEnabled) && check("captureIdentity", a2OpticalCapture === capture) &&
            check("primaryConnection", capture.connection == connectionGeneration) &&
            check("transportGeneration", a2OfficialTransport.generation == connectionGeneration) &&
            check("transportResponding", a2OfficialTransport.phase == .responding) &&
            check("captureDeadline", CaptureTiming.now < capture.deadlineHost - 1) &&
            check("primaryLowPower", a2LowPower.ready(connection: connectionGeneration)) &&
            check("primaryConnected", radio?.state == .connected) && check("primaryFFF4", a2NotifyEndpoints["FFF4"]?.isNotifying == true) &&
            check("primaryFEC8", a2NotifyEndpoints["FEC8"]?.isNotifying == true) && check("primaryFFE1", a2NotifyEndpoints["FFE1"]?.isNotifying == true) &&
            ((capture.dualTakeEvidence == nil && capture.emissionPermit == nil) ||
                (check("primaryManager", central?.state == .poweredOn) && check("secondaryIdentity", a2SecondaryCurrent(runID: capture.runID)) &&
                secondaryReady())) &&
            (capture.emissionPermit == nil || (check("emissionPermit", a2UserConfiguration?.emissionPermit == capture.emissionPermit) &&
                check("selectedRun", a2UserConfiguration.map(a2SelectedRunAccepts) == true)))
    }
    private func a2PrimaryPreparationQuality(trace: A2AttachReadinessRecorder?) -> Bool {
        let quality = a2OfficialTransport.shadowClock.preparationQuality(at: CaptureTiming.now)
        return trace?.check("primary.preparationQuality", quality.ready, values: quality.values,
            labels: ["rawStatus": quality.rawStatus.rawValue, "qualityReason": quality.reason,
                "purpose": "nonWireQuality"]) ?? quality.ready
    }
    private func a2QualityCaptureCurrent(_ capture: A2OpticalCapture,
        trace: A2AttachReadinessRecorder? = nil) -> Bool {
        func check(_ name: String, _ passed: Bool) -> Bool { trace?.check("stage." + name, passed) ?? passed }
        guard check("opticalEnabled", a2OpticalEnabled), check("captureIdentity", a2OpticalCapture === capture),
              check("connection", capture.connection == connectionGeneration),
              check("transportGeneration", a2OfficialTransport.generation == connectionGeneration),
              check("responding", a2OfficialTransport.phase == .responding),
              check("deadline", CaptureTiming.now < capture.deadlineHost - 1),
              check("lowPower", a2LowPower.ready(connection: connectionGeneration)),
              check("connected", radio?.state == .connected),
              check("FFF4", a2NotifyEndpoints["FFF4"]?.isNotifying == true),
              check("FEC8", a2NotifyEndpoints["FEC8"]?.isNotifying == true),
              check("FFE1", a2NotifyEndpoints["FFE1"]?.isNotifying == true),
              check("manager", central?.state == .poweredOn),
              check("secondaryCurrent", a2SecondaryCurrent(runID: capture.runID)),
              a2PrimaryPreparationQuality(trace: trace), let peer = a2SecondaryPeer else { return false }
        let ready: Bool
        if let trace {
            ready = peer.readinessForPreparation(at: CaptureTiming.now, observing: { _ in }, trace: trace).ready
        } else { ready = peer.readinessForPreparation(at: CaptureTiming.now).ready }
        return ready && (capture.emissionPermit == nil ||
            (check("emissionPermit", a2UserConfiguration?.emissionPermit == capture.emissionPermit) &&
             check("selectedRun", a2UserConfiguration.map(a2SelectedRunAccepts) == true)))
    }
    func recordA2StageReadiness(_ capture: A2OpticalCapture, stage: String, host: Double,
        passed: Bool, trace: A2AttachReadinessRecorder) {
        let diagnostic = trace.finish(passed), runID = capture.runID
        let item = PreAPIAdmissionObservation(stage: stage, entryHost: host.isFinite ? host : nil,
            adapter: .init(mode: capture.takeTagMode,
                reason: passed ? "stageReady" : (diagnostic.firstFailedPredicate ?? "stageRejected"), values: [:]),
            mainValid: passed, trace: diagnostic)
        if preAPIAdmissionRun != runID {
            preAPIAdmissionRun = runID; preAPIAdmissionCount = 0
            preAPIAdmissionFirst = nil; preAPIAdmissionFailure = nil; preAPIAdmissionLast = nil
            postCommitFirstClockObservation = nil; postCommitLastClockObservation = nil
        }
        preAPIAdmissionCount += 1
        if preAPIAdmissionFirst == nil { preAPIAdmissionFirst = item }
        if !passed && preAPIAdmissionFailure == nil { preAPIAdmissionFailure = item }
        preAPIAdmissionLast = item
    }
    func a2PreparationCaptureCurrent(_ capture: A2OpticalCapture) -> Bool {
        guard a2UsesStageSpecificClockReadiness(capture) else { return a2OpticalCaptureCurrent(capture) }
        return a2PreparationQualityEnabled && a2QualityCaptureCurrent(capture)
    }
    // The complete group and exact counters must already have passed in this
    // synchronous call. No new target/permit is created. Clock quality remains
    // independently recorded even when residual-only degradation allows Photo.
    private func a2CompletedCaptureCurrent(_ capture: A2OpticalCapture, stage: String,
        trace: A2AttachReadinessRecorder, clocks: inout PostCommitClockObservation?) -> Bool {
        func check(_ name: String, _ passed: Bool) -> Bool { trace.check("stage." + name, passed) }
        guard check("opticalEnabled", a2OpticalEnabled), check("captureIdentity", a2OpticalCapture === capture),
              check("connection", capture.connection == connectionGeneration),
              check("transportGeneration", a2OfficialTransport.generation == connectionGeneration),
              check("responding", a2OfficialTransport.phase == .responding),
              check("deadline", CaptureTiming.now < capture.deadlineHost - 1),
              check("lowPower", a2LowPower.ready(connection: connectionGeneration)),
              check("connected", radio?.state == .connected),
              check("FFF4", a2NotifyEndpoints["FFF4"]?.isNotifying == true),
              check("FEC8", a2NotifyEndpoints["FEC8"]?.isNotifying == true),
              check("FFE1", a2NotifyEndpoints["FFE1"]?.isNotifying == true),
              check("manager", central?.state == .poweredOn),
              check("secondaryCurrent", a2SecondaryCurrent(runID: capture.runID)),
              let peer = a2SecondaryPeer else { return false }
        let queryHost = CaptureTiming.now
        let primary = A2ProjectionClockCapture(deviceID: radio?.identifier, connection: connectionGeneration,
            clock: a2OfficialTransport.shadowClock, writes: a2ClockWriteHistory)
        let secondary = peer.projectionClockCapture
        let health = primary.clock.postCommitHealth(at: queryHost)
        let primaryLive = trace.check("primary.postCommitLiveHealth", health.live, values: health.values,
            labels: ["rawStatus": health.rawStatus.rawValue, "qualityReason": health.reason,
                "purpose": "completedReservationLiveHealth"])
        // A synchronous observation is not permission to stop time. Recheck B
        // at its consumption time, after A's calculation, so age/deadline cannot
        // be extended by work between the two peers.
        let secondaryValidationHost = CaptureTiming.now
        let secondaryReady = peer.readinessAfterCompletedTake(at: secondaryValidationHost, clock: secondary.clock, trace: trace).ready
        clocks = .init(runID: capture.runID, stage: stage, queryHost: queryHost,
            secondaryValidationHost: secondaryValidationHost, primary: primary, secondary: secondary)
        return primaryLive && secondaryReady && (capture.emissionPermit == nil ||
            (check("emissionPermit", a2UserConfiguration?.emissionPermit == capture.emissionPermit) &&
             check("selectedRun", a2UserConfiguration.map(a2SelectedRunAccepts) == true)))
    }
    private func recordA2PostCommitClocks(_ clocks: PostCommitClockObservation?) {
        guard let clocks, preAPIAdmissionRun == clocks.runID else { return }
        if postCommitFirstClockObservation == nil { postCommitFirstClockObservation = clocks }
        postCommitLastClockObservation = clocks
    }
    func a2PostTakeCaptureCurrent(_ capture: A2OpticalCapture) -> Bool {
        guard a2UsesStageSpecificClockReadiness(capture) else { return a2OpticalCaptureCurrent(capture) }
        let trace = A2AttachReadinessRecorder(maximumSteps: 96), host = CaptureTiming.now
        var clocks: PostCommitClockObservation?
        let passed = trace.check("postTake.scope", a2PreparationQualityEnabled) &&
            trace.check("postTake.completedGroup", capture.completedTakeGroupCurrent(beforePhoto: true)) &&
            a2CompletedGroupCountersMatch(capture, trace: trace) &&
            a2CompletedCaptureCurrent(capture, stage: "postTakePrePhoto", trace: trace, clocks: &clocks)
        recordA2StageReadiness(capture, stage: "postTakePrePhoto", host: host, passed: passed, trace: trace)
        recordA2PostCommitClocks(clocks)
        return passed
    }
    func a2PostSaveCaptureCurrent(_ capture: A2OpticalCapture, normalCompletion: Bool) -> A2PostSaveAssessment {
        dispatchPrecondition(condition: .onQueue(.main))
        let trace = A2AttachReadinessRecorder(maximumSteps: 96), host = CaptureTiming.now
        // Tier A checks are all recorded. Generation/identity changes do not
        // become successful merely because a retired counter exists.
        let coreChecks = [
            trace.check("postSave.scope", a2UsesStageSpecificClockReadiness(capture) && a2PreparationQualityEnabled),
            trace.check("postSave.normalCompletion", normalCompletion),
            trace.check("postSave.completedGroup", capture.completedTakeGroupCurrent(beforePhoto: false)),
            trace.check("postSave.preparationEnd", capture.postSavePreparationValid),
            trace.check("postSave.acquisitionStarted", capture.acquisitionStarted),
            trace.check("postSave.savedAsset", capture.savedAssetID?.isEmpty == false)
        ]
        let attributionChecks = [
            trace.check("postSave.captureIdentity", a2OpticalCapture === capture),
            trace.check("postSave.connection", capture.connection == connectionGeneration),
            trace.check("postSave.transportGeneration", a2OfficialTransport.generation == connectionGeneration),
            trace.check("postSave.secondaryIdentity", a2SecondaryCurrent(runID: capture.runID)),
            trace.check("postSave.emissionPermit", capture.emissionPermit == nil || a2UserConfiguration?.emissionPermit == capture.emissionPermit),
            trace.check("postSave.selectedRun", capture.emissionPermit == nil || a2UserConfiguration.map(a2SelectedRunAccepts) == true)
        ]
        let attribution = attributionChecks.allSatisfy { $0 }
        let counters = a2CompletedGroupCountersMatch(capture, trace: trace)
        let history: A2PostSaveAssessment.History = !coreChecks.allSatisfy({ $0 }) ? .invalidHistory :
            !attribution ? .attributionIncomplete : counters ? .verified : .invalidHistory
        let workflow = A2AttachReadinessRecorder(maximumSteps: 96)
        let queryHost = CaptureTiming.now
        let primary = A2ProjectionClockCapture(deviceID: radio?.identifier, connection: connectionGeneration,
            clock: a2OfficialTransport.shadowClock, writes: a2ClockWriteHistory)
        let secondary = a2SecondaryPeer?.projectionClockCapture
        let health = primary.clock.postCommitHealth(at: queryHost)
        let workflowChecks = [
            workflow.check("primary.opticalEnabled", a2OpticalEnabled),
            workflow.check("primary.responding", a2OfficialTransport.phase == .responding),
            workflow.check("primary.deadline", queryHost < capture.deadlineHost - 1),
            workflow.check("primary.foreground", UIApplication.shared.applicationState == .active),
            workflow.check("primary.lowPower", a2LowPower.ready(connection: connectionGeneration)),
            workflow.check("primary.connected", radio?.state == .connected),
            workflow.check("primary.FFF4", a2NotifyEndpoints["FFF4"]?.isNotifying == true),
            workflow.check("primary.FEC8", a2NotifyEndpoints["FEC8"]?.isNotifying == true),
            workflow.check("primary.FFE1", a2NotifyEndpoints["FFE1"]?.isNotifying == true),
            workflow.check("primary.manager", central?.state == .poweredOn),
            workflow.check("primary.postSaveClockHealth", health.live, values: health.values,
                labels: ["rawStatus": health.rawStatus.rawValue, "reason": health.reason,
                    "purpose": "currentWorkflowOnly_notPastSendOrNextCaptureAdmission"])
        ]
        let secondaryHost = CaptureTiming.now
        let secondaryCurrent = a2SecondaryPeer?.postSaveWorkflowReadiness(at: secondaryHost, trace: workflow) ??
            workflow.check("secondary.present", false)
        let secondaryStatus = secondary?.clock.snapshot(at: secondaryHost).status.rawValue ?? "missing"
        let terminalClock = ["regression", "invalidHost", "outOfRange"].contains(health.rawStatus.rawValue) ||
            ["regression", "invalidHost", "outOfRange"].contains(secondaryStatus)
        let assessment = A2PostSaveAssessment(runID: capture.runID, connection: capture.connection,
            photoID: capture.photoID, observedHost: host, history: history,
            historyDiagnostic: trace.finish(history == .verified),
            workflowDiagnostic: workflow.finish(workflowChecks.allSatisfy { $0 } && secondaryCurrent),
            primaryClockStatus: health.rawStatus.rawValue, secondaryClockStatus: secondaryStatus,
            primaryExpiredClockCallback: a2OfficialTransport.lastExpiredClockCallback,
            secondaryExpiredClockCallback: a2SecondaryPeer?.postSaveExpiredClockCallback,
            timingEvidenceStatus: terminalClock && capture.emissionPermit?.mask != .off
                ? "unverified_terminalClockObservation_timeWindowUnresolved" : "opticalUnverified")
        recordA2StageReadiness(capture, stage: "postSaveHistory", host: host,
            passed: history == .verified, trace: trace)
        if let secondary {
            recordA2PostCommitClocks(.init(runID: capture.runID, stage: "postSaveWorkflowObservation", queryHost: queryHost,
                secondaryValidationHost: secondaryHost, primary: primary, secondary: secondary))
        }
        return assessment
    }
    private func a2CompletedGroupCountersMatch(_ capture: A2OpticalCapture, trace: A2AttachReadinessRecorder) -> Bool {
        if capture.emissionPermit != nil {
            return trace.check("completed.emissionCounters", a2CompletedEmissionCountersMatch(capture))
        }
        guard let dual = capture.dualTakeEvidence, let peer = a2SecondaryPeer,
              let primary = dual.devices.first(where: { $0.primary }),
              let secondary = dual.devices.first(where: { !$0.primary }) else {
            return trace.check("completed.dualPresent", false)
        }
        return trace.check("completed.primaryIdentity", radio?.identifier == primary.deviceID &&
                primary.connection == connectionGeneration && a2OfficialTransport.generation == primary.connection) &&
            trace.check("completed.secondaryIdentity", peer.currentRunID == capture.runID && peer.deviceID == secondary.deviceID &&
                peer.generation == secondary.connection) &&
            trace.check("completed.primaryPermit", a2PrimaryShotPermitCount == 1) &&
            trace.check("completed.primaryRequests", !capture.ordinaryDualConsensusPreparationEnabled ||
                (ordinaryDualBindingCurrent(capture) && a2OrdinaryDualRunBinding?.primaryRequests == 1)) &&
            trace.check("completed.primaryReceipt", capture.takeWriteRequestedHost == primary.requestedHost && primary.sent) &&
            trace.check("completed.secondaryCounters", peer.takePermitCount == 1 && peer.takeRequestCount == 1)
    }
    // Snapshot every adapter guard once on main. Capacity is last so a capacity
    // reason means all other guards passed; it never creates a Take permit.
    func a2OpticalTakeAdapterEvaluation(_ capture: A2OpticalCapture, anchor: A2TakeAnchor,
                                        at host: Double, targetHost: Double? = nil) -> A2TakeTagEvaluation {
        a2EvaluateTakeAdapter(capture, anchor: anchor, at: host, targetHost: targetHost)
    }
    private func a2EvaluateTakeAdapter(_ capture: A2OpticalCapture, anchor: A2TakeAnchor,
                                        at host: Double, targetHost: Double?,
        secondaryReadiness: ((A2DualPeer, Double) -> A2DualPeer.Readiness)? = nil,
        trace: A2AttachReadinessRecorder? = nil,
        admissionOutcome: ((A2PreEntryAdmission) -> Void)? = nil) -> A2TakeTagEvaluation {
        dispatchPrecondition(condition: .onQueue(.main))
        var semantic = A2PreEntryAdmission.rejected
        defer { admissionOutcome?(semantic) }
        let nonCapacityChecks: [(String, Bool)] = [
            ("anchorMatches", capture.referenceOnly ? anchor == .willCapture : capture.takeAnchor == anchor),
            ("opticalEnabled", a2OpticalEnabled),
            ("captureIdentityCurrent", a2OpticalCapture === capture),
            ("configurationModeMatches", a2OpticalConfiguration?.entrySource == capture.entrySource &&
                a2OpticalConfiguration?.comparisonPermitID == capture.comparisonPermitID &&
                a2OpticalConfiguration?.emissionPermit == capture.emissionPermit &&
                a2OpticalConfiguration?.ordinaryProfilePermit == capture.ordinaryProfilePermit &&
                a2OpticalConfiguration?.exposureProfile == capture.exposureProfile &&
                a2OpticalConfiguration?.wbApplication == capture.wbApplication &&
                a2OpticalConfiguration?.takeTagMode == capture.takeTagMode &&
                a2OpticalConfiguration?.apiSchedule == capture.apiSchedule && a2OpticalConfiguration?.phaseBand == capture.phaseBand),
            ("normalProfileBinding", capture.ordinaryProfilePermit.map {
                a2OrdinaryProfileSelectionCurrent($0) && a2OrdinaryProfileLease.readback != nil
            } ?? (capture.exposureProfile.isLegacyEnvelope || capture.exposureProfile.researchEnvelope)),
            ("projectionCapability", capture.takeTagMode == .connectionClock ||
                ((a2OrdinaryRunAuthorized || A2ProjectedTakeComparison.enabled) && a2ClockPeripheralCallbackProxy != nil)),
            ("connectionGenerationMatches", capture.connection == connectionGeneration),
            ("lowPowerReady", a2LowPower.ready(connection: connectionGeneration)),
            ("radioPresent", radio != nil),
            ("radioConnected", radio?.state == .connected),
            ("fff4Notifying", a2NotifyEndpoints["FFF4"]?.isNotifying == true),
            ("ffe1Notifying", a2NotifyEndpoints["FFE1"]?.isNotifying == true),
            ("authEndpointPresent", a2AuthEndpoint != nil)
        ]
        let primaryCapacity = radio?.canSendWriteWithoutResponse == true
        let checks = nonCapacityChecks + [("canSendWithoutResponse", primaryCapacity)]
        var nonCapacityReady = nonCapacityChecks.allSatisfy { $0.1 }
        var secondaryCapacity = true
        for (name, passed) in checks { _ = trace?.check("adapter." + name, passed) }
        var values = Dictionary(uniqueKeysWithValues: checks.map { ("adapter_" + $0.0, $0.1 ? 1.0 : 0.0) })
        values["adapterCheckedHost"] = host
        var reason = checks.first(where: { !$0.1 }).map { "adapter_" + $0.0 } ?? "adapterReady"
        if capture.dualTakeEvidence != nil || capture.emissionGroupEvidence != nil {
            values["adapter_primaryPoweredOn"] = central?.state == .poweredOn ? 1 : 0
            guard trace?.check("adapter.primaryManager", central?.state == .poweredOn) ?? (central?.state == .poweredOn) else {
                return .init(mode: capture.takeTagMode, reason: "adapter_primaryManagerUnavailable", values: values)
            }
            guard let peer = a2SecondaryPeer, a2SecondaryCurrent(runID: capture.runID),
                  (capture.dualTakeEvidence?.devices.contains(where: { !$0.primary && $0.deviceID == peer.deviceID && $0.connection == peer.generation }) == true ||
                   capture.emissionGroupEvidence?.devices.contains(where: { !$0.primary && $0.deviceID == peer.deviceID && $0.connection == peer.generation }) == true) else {
                _ = trace?.check("adapter.secondaryIdentity", false)
                return .init(mode: capture.takeTagMode, reason: "adapter_secondaryIdentity", values: values)
            }
            _ = trace?.check("adapter.secondaryIdentity", true)
            let state = secondaryReadiness?(peer, host) ?? peer.readiness(at: host, targetHost: targetHost)
            values["adapter_secondaryReady"] = state.ready ? 1 : 0
            values["adapter_secondaryCapacity"] = state.capacity ? 1 : 0
            nonCapacityReady = nonCapacityReady && state.ready
            secondaryCapacity = state.capacity
            _ = trace?.check("adapter.secondaryCapacity", state.capacity)
            if !state.ready { reason = "adapter_secondary_" + state.reason }
            else if !state.capacity && reason == "adapterReady" { reason = "adapter_canSendWithoutResponse" }
        }
        semantic = .init(nonCapacityReady: nonCapacityReady, primaryCapacity: primaryCapacity, secondaryCapacity: secondaryCapacity)
        return .init(mode: capture.takeTagMode, reason: reason, values: values)
    }
    // Failure-only snapshots and numeric guards; no persistence, request or
    // new projection is added to a successful critical section by diagnostics.
    private func recordEmissionAdmissionFailure(_ capture: A2OpticalCapture,
        stage: A2EmissionAdmissionFailure.Stage, predicate: String, at host: Double,
        target: Double, callbackHost: Double, extra: [String: Double] = [:]) {
        let observed = host.isFinite ? host : CaptureTiming.now
        let primary = a2OfficialTransport.readinessSnapshot(at: observed, targetHost: target)
        let secondary = a2SecondaryPeer?.admissionClockSnapshot(at: observed, targetHost: target)
        var values: [String: Double] = ["evaluationHost": host, "targetHost": target, "readbackHost": callbackHost,
            "readbackAgeMs": (host - callbackHost) * 1000, "captureDeadlineHost": capture.deadlineHost,
            "secondaryDeadlineHost": a2SecondaryPeer?.deadlineHost ?? .nan,
            "primaryPermits": Double(a2OfficialTransport.statistics.takeWrites),
            "primaryRequests": Double(capture.emissionPermit == nil
                ? (a2OrdinaryDualRunBinding?.runID == capture.runID ? a2OrdinaryDualRunBinding?.primaryRequests ?? -1 : -1)
                : a2EmissionPrimaryRequests),
            "secondaryPermits": Double(a2SecondaryPeer?.takePermitCount ?? -1),
            "secondaryRequests": Double(a2SecondaryPeer?.takeRequestCount ?? -1),
            "primaryMTU": Double(radio?.maximumWriteValueLength(for: .withoutResponse) ?? -1),
            "primaryCapacity": radio?.canSendWriteWithoutResponse == true ? 1 : 0]
        let keys = ["a2ClockDeviceAtQueryMs", "a2ClockDistinctAgeMs", "a2ClockResidualSpanMs",
            "a2ClockConsensusFullTagMs", "a2ClockConsensusRecentTagMs", "a2ClockConsensusQueryInvariant"]
        for key in keys {
            values["A_" + key] = primary.values[key]
            values["B_" + key] = secondary?.values[key]
        }
        values.merge(extra) { _, new in new }
        capture.recordEmissionAdmissionFailure(stage: stage, predicate: predicate, at: observed,
            primaryClockStatus: primary.status.rawValue, secondaryClockStatus: secondary?.status.rawValue ?? "unavailable",
            values: values)
    }

    // Non-projection safety only. Origin-bound typed clock probes run exactly
    // once per peer outside this function; camera finalAdmission retains the
    // fresh preparation quality / observer / phase checks before consumption.
    private func emissionPreEntrySafetyCurrent(_ capture: A2OpticalCapture, photoID: Int64,
        epoch: Int, callbackHost: Double, origin: Double, target: Double, at host: Double,
        capacityObservation: ((Bool, Bool) -> Void)? = nil) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        // Observe before non-capacity identity/counter checks. This mode is a
        // classification proof only; the post-entry writer keeps its own guards.
        var primaryCapacity = radio?.canSendWriteWithoutResponse == true
        var secondaryCapacity = true
        defer { capacityObservation?(primaryCapacity, secondaryCapacity) }
        func check(_ name: String, _ passed: Bool) -> Bool {
            if !passed {
                recordEmissionAdmissionFailure(capture, stage: .preEntrySafety, predicate: name, at: host,
                    target: target, callbackHost: callbackHost, extra: ["originHost": origin, "epoch": Double(epoch)])
            }
            return passed
        }
        guard check("emissionPermitPresent", capture.emissionPermit != nil), let permit = capture.emissionPermit,
              check("run", capture.runID == permit.runID),
              check("scope", capture.entrySource == .ordinary && !capture.referenceOnly && capture.comparisonPermitID == nil &&
                capture.takeAnchor == .preAPI && capture.takeTagMode == .projectedDevicePlus78 &&
                capture.phaseBand == .early && capture.comparisonRecoveryEnabled),
              check("photoID", capture.photoID == photoID), check("epochUntouched", capture.currentPreparation(epoch)),
              check("originTarget", origin.isFinite && capture.targetPlanGeometryCurrent(originHost: origin, targetHost: target) && host.isFinite && host >= origin && host < target),
              check("readback", callbackHost.isFinite && host >= callbackHost && host - callbackHost < 0.040),
              check("captureDeadline", target < capture.deadlineHost - 1),
              check("originPhase", capture.emissionGroupOriginEligible(at: origin)),
              check("observer", capture.frameBoundaryCurrent(at: host)),
              check("foreground", UIApplication.shared.applicationState == .active),
              check("opticalAndCaptureIdentity", a2OpticalEnabled && a2OpticalCapture === capture),
              check("primaryConnection", capture.connection == connectionGeneration),
              check("primaryLowPower", a2LowPower.ready(connection: connectionGeneration)),
              check("primaryManager", central?.state == .poweredOn),
              check("primaryConnected", radio?.state == .connected),
              check("primarySubscriptions", a2NotifyEndpoints["FFF4"]?.isNotifying == true &&
                a2NotifyEndpoints["FEC8"]?.isNotifying == true && a2NotifyEndpoints["FFE1"]?.isNotifying == true),
              check("selectedRun", a2UserConfiguration?.emissionPermit == permit && a2UserConfiguration.map(a2SelectedRunAccepts) == true),
              check("secondaryIdentity", a2SecondaryCurrent(runID: capture.runID)),
              let peer = a2SecondaryPeer,
              check("secondaryPermit", peer.currentRunID == permit.runID && peer.deviceID == permit.secondaryID),
              check("secondaryDeadline", target < peer.deadlineHost - 1),
              check("primaryDevice", ordinaryA2DeviceID == permit.primaryID && radio?.identifier == permit.primaryID),
              let radio, check("primaryEndpoint", a2AuthEndpoint != nil),
              check("primaryCapacity", capacityObservation != nil || primaryCapacity),
              check("primaryMTU", radio.maximumWriteValueLength(for: .withoutResponse) >= 15),
              check("primaryPermits", a2PrimaryShotPermitCount == 0),
              check("primaryRequests", a2EmissionPrimaryRequests == 0),
              check("secondaryPermits", peer.takePermitCount == 0),
              check("secondaryRequests", peer.takeRequestCount == 0) else { return false }
        let primaryFailure = a2OfficialTransport.preEntryNonProjectionFailure(generation: connectionGeneration,
            callbackHost: callbackHost, now: host, foreground: true, canSend: capacityObservation != nil || radio.canSendWriteWithoutResponse,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse), targetHost: target, ordinaryPermit: a2PrimaryShotPermit)
        guard check(primaryFailure ?? "primaryTransport", primaryFailure == nil) else { return false }
        let secondaryFailure: String?
        if capacityObservation != nil {
            let state = peer.preEntryCapacitySafety(commonTargetHost: target,
                callbackHost: callbackHost, at: host, permit: permit)
            secondaryCapacity = state.capacity; secondaryFailure = state.failure
        } else {
            secondaryFailure = peer.preEntryNonProjectionFailure(commonTargetHost: target,
                callbackHost: callbackHost, at: host, permit: permit)
        }
        guard check(secondaryFailure ?? "secondaryTransport", secondaryFailure == nil) else { return false }
        var adapterOutcome = A2PreEntryAdmission.rejected
        let adapter = a2EvaluateTakeAdapter(capture, anchor: .preAPI, at: host, targetHost: nil,
            secondaryReadiness: { peer, _ in
                .init(ready: true, reason: "preEntryNonProjectionOnly", generation: peer.generation,
                    deadlineHost: peer.deadlineHost, capacity: true, projection: [:])
            }, admissionOutcome: { adapterOutcome = $0 })
        if capacityObservation != nil {
            primaryCapacity = primaryCapacity && adapterOutcome.primaryCapacity
            secondaryCapacity = secondaryCapacity && adapterOutcome.secondaryCapacity
            return check("nonCapacityAdapter", adapterOutcome.outcome != .rejected)
        }
        return check(adapter.reason, adapter.reason == "adapterReady")
    }

    private func ordinaryDualPreEntrySafetyCurrent(_ capture: A2OpticalCapture, photoID: Int64,
        epoch: Int, callbackHost: Double, origin: Double, target: Double, at host: Double,
        capacityObservation: ((Bool, Bool) -> Void)? = nil) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        // Observe before non-capacity identity/counter checks. This mode is a
        // classification proof only; the post-entry writer keeps its own guards.
        var primaryCapacity = radio?.canSendWriteWithoutResponse == true
        var secondaryCapacity = true
        defer { capacityObservation?(primaryCapacity, secondaryCapacity) }
        func check(_ name: String, _ passed: Bool) -> Bool {
            if !passed {
                recordEmissionAdmissionFailure(capture, stage: .preEntrySafety, predicate: name, at: host,
                    target: target, callbackHost: callbackHost, extra: ["originHost": origin, "epoch": Double(epoch)])
            }
            return passed
        }
        guard check("ordinaryDualScope", capture.ordinaryDualConsensusPreparationEnabled),
              check("ordinaryTapBinding", ordinaryDualBindingCurrent(capture)),
              let dual = capture.dualTakeEvidence, dual.devices.count == 2,
              let primaryRole = dual.devices.first(where: { $0.primary }),
              let secondaryRole = dual.devices.first(where: { !$0.primary }),
              check("scope", capture.entrySource == .ordinary && !capture.referenceOnly && capture.comparisonPermitID == nil && capture.emissionPermit == nil &&
                capture.takeAnchor == .preAPI && capture.takeTagMode == .projectedDevicePlus78 &&
                capture.phaseBand == .early && capture.comparisonRecoveryEnabled),
              check("photoID", capture.photoID == photoID), check("epochUntouched", capture.currentPreparation(epoch)),
              check("originTarget", origin.isFinite && capture.targetPlanGeometryCurrent(originHost: origin, targetHost: target) && host.isFinite && host >= origin && host < target),
              check("readback", callbackHost.isFinite && host >= callbackHost && host - callbackHost < 0.040),
              check("captureDeadline", target < capture.deadlineHost - 1),
              check("originPhase", capture.dualGroupOriginEligible(at: origin)),
              check("observer", capture.frameBoundaryCurrent(at: host)),
              check("foreground", UIApplication.shared.applicationState == .active),
              check("opticalAndCaptureIdentity", a2OpticalEnabled && a2OpticalCapture === capture),
              check("primaryConnection", capture.connection == connectionGeneration),
              check("primaryLowPower", a2LowPower.ready(connection: connectionGeneration)),
              check("primaryManager", central?.state == .poweredOn),
              check("primaryConnected", radio?.state == .connected),
              check("primarySubscriptions", a2NotifyEndpoints["FFF4"]?.isNotifying == true &&
                a2NotifyEndpoints["FEC8"]?.isNotifying == true && a2NotifyEndpoints["FFE1"]?.isNotifying == true),
              check("selectedRun", a2UserConfiguration?.runID == capture.runID && a2UserConfiguration.map(A2OrdinaryDualCapture.accepts) == true && a2UserConfiguration.map(a2SelectedRunAccepts) == true),
              check("secondaryIdentity", a2SecondaryCurrent(runID: capture.runID)),
              let peer = a2SecondaryPeer,
              check("secondaryRole", peer.currentRunID == capture.runID && peer.deviceID == secondaryRole.deviceID && peer.generation == secondaryRole.connection),
              check("secondaryDeadline", target < peer.deadlineHost - 1),
              check("primaryDevice", ordinaryA2DeviceID == primaryRole.deviceID && radio?.identifier == primaryRole.deviceID && primaryRole.connection == connectionGeneration),
              let radio, check("primaryEndpoint", a2AuthEndpoint != nil),
              check("primaryCapacity", capacityObservation != nil || primaryCapacity),
              check("primaryMTU", radio.maximumWriteValueLength(for: .withoutResponse) >= 15),
              check("primaryPermits", a2PrimaryShotPermitCount == 0),
              check("primaryRequests", a2OrdinaryDualRunBinding?.runID == capture.runID && a2OrdinaryDualRunBinding?.primaryRequests == 0),
              check("secondaryPermits", peer.takePermitCount == 0),
              check("secondaryRequests", peer.takeRequestCount == 0) else { return false }
        let primaryFailure = a2OfficialTransport.preEntryNonProjectionFailure(generation: connectionGeneration,
            callbackHost: callbackHost, now: host, foreground: true, canSend: capacityObservation != nil || radio.canSendWriteWithoutResponse,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse), targetHost: target, ordinaryPermit: a2PrimaryShotPermit)
        guard check(primaryFailure ?? "primaryTransport", primaryFailure == nil) else { return false }
        let secondaryFailure: String?
        if capacityObservation != nil {
            let state = peer.preEntryCapacitySafety(commonTargetHost: target,
                callbackHost: callbackHost, at: host, ordinaryRunID: capture.runID,
                expectedDeviceID: secondaryRole.deviceID, expectedGeneration: secondaryRole.connection)
            secondaryCapacity = state.capacity; secondaryFailure = state.failure
        } else {
            secondaryFailure = peer.preEntryNonProjectionFailure(commonTargetHost: target,
                callbackHost: callbackHost, at: host, ordinaryRunID: capture.runID,
                expectedDeviceID: secondaryRole.deviceID, expectedGeneration: secondaryRole.connection)
        }
        guard check(secondaryFailure ?? "secondaryTransport", secondaryFailure == nil) else { return false }
        var adapterOutcome = A2PreEntryAdmission.rejected
        let adapter = a2EvaluateTakeAdapter(capture, anchor: .preAPI, at: host, targetHost: nil,
            secondaryReadiness: { peer, _ in
                .init(ready: true, reason: "preEntryNonProjectionOnly", generation: peer.generation,
                    deadlineHost: peer.deadlineHost, capacity: true, projection: [:])
            }, admissionOutcome: { adapterOutcome = $0 })
        if capacityObservation != nil {
            primaryCapacity = primaryCapacity && adapterOutcome.primaryCapacity
            secondaryCapacity = secondaryCapacity && adapterOutcome.secondaryCapacity
            return check("nonCapacityAdapter", adapterOutcome.outcome != .rejected)
        }
        return check(adapter.reason, adapter.reason == "adapterReady")
    }

    private func a2PreEntrySafetyCurrent(_ capture: A2OpticalCapture, photoID: Int64,
        epoch: Int, callbackHost: Double, origin: Double, target: Double, at host: Double,
        capacityObservation: ((Bool, Bool) -> Void)? = nil) -> Bool {
        if capture.emissionPermit != nil {
            return emissionPreEntrySafetyCurrent(capture, photoID: photoID, epoch: epoch,
                callbackHost: callbackHost, origin: origin, target: target, at: host, capacityObservation: capacityObservation)
        }
        return ordinaryDualPreEntrySafetyCurrent(capture, photoID: photoID, epoch: epoch,
            callbackHost: callbackHost, origin: origin, target: target, at: host, capacityObservation: capacityObservation)
    }

    private func a2PreEntrySafetyOutcome(_ capture: A2OpticalCapture, photoID: Int64,
        epoch: Int, callbackHost: Double, origin: Double, target: Double, at host: Double) -> A2PreEntryAdmission {
        var primaryCapacity = false, secondaryCapacity = false
        let valid = a2PreEntrySafetyCurrent(capture, photoID: photoID, epoch: epoch,
            callbackHost: callbackHost, origin: origin, target: target, at: host,
            capacityObservation: { primaryCapacity = $0; secondaryCapacity = $1 })
        return .init(nonCapacityReady: valid, primaryCapacity: primaryCapacity, secondaryCapacity: secondaryCapacity)
    }

    // The two real clocks are evaluated even if either radio is backpressured.
    // Only value copies are used. No payload or live permit escapes this helper.
    private func a2PreEntryCapacityProbes(_ capture: A2OpticalCapture, photoID: Int64,
        epoch: Int, callbackHost: Double, origin: Double, target: Double, at host: Double)
        -> (observation: A2PreEntryConsensusObservation, primaryCapacity: Bool, secondaryCapacity: Bool)? {
        guard let peer = a2SecondaryPeer, let radio else { return nil }
        let primary = a2OfficialTransport.preEntryCapacityProbe(generation: connectionGeneration,
            callbackHost: callbackHost, now: host, foreground: UIApplication.shared.applicationState == .active,
            canSend: radio.canSendWriteWithoutResponse,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse), targetHost: target, ordinaryPermit: a2PrimaryShotPermit)
        let secondary: A2OfficialTransportSession.PreEntryCapacityProbe
        if let permit = capture.emissionPermit {
            secondary = peer.preEntryCapacityProbe(commonTargetHost: target, callbackHost: callbackHost,
                at: host, permit: permit)
        } else {
            guard let role = capture.dualTakeEvidence?.devices.first(where: { !$0.primary }) else { return nil }
            secondary = peer.preEntryCapacityProbe(commonTargetHost: target, callbackHost: callbackHost,
                at: host, ordinaryRunID: capture.runID, expectedDeviceID: role.deviceID, expectedGeneration: role.connection)
        }
        return (.init(runID: capture.runID, primaryConnection: connectionGeneration,
            secondaryConnection: peer.generation, photoID: photoID, epoch: epoch,
            originHost: origin, targetHost: target, readbackHost: callbackHost,
            captureDeadlineHost: capture.deadlineHost, secondaryDeadlineHost: peer.deadlineHost,
            primary: primary.clock, secondary: secondary.clock), primary.capacity, secondary.capacity)
    }
    private func a2PreEntryCapacityRefusal(_ capture: A2OpticalCapture, photoID: Int64,
        epoch: Int, callbackHost: Double, origin: Double, target: Double,
        stage: A2EmissionAdmissionFailure.Stage, observedPrimaryCapacity: Bool, observedSecondaryCapacity: Bool,
        cameraCurrent: () -> A2PreEntryAdmission) -> A2PreEntrySendResult {
        recordPreEntryCapacityClocks(capture, epoch: epoch, stage: stage,
            primaryCapacity: observedPrimaryCapacity, secondaryCapacity: observedSecondaryCapacity)
        let checked = CaptureTiming.now
        // Recheck every non-capacity guard. Recovery of the capacity bit itself
        // does not erase the observed refusal or authorize the old plan to send.
        guard cameraCurrent().outcome != .rejected,
              a2PreEntrySafetyOutcome(capture, photoID: photoID, epoch: epoch,
                callbackHost: callbackHost, origin: origin, target: target, at: checked).outcome != .rejected,
              let probes = a2PreEntryCapacityProbes(capture, photoID: photoID, epoch: epoch,
                callbackHost: callbackHost, origin: origin, target: target, at: CaptureTiming.now),
              let plan = capture.committedPhasePlan else {
            capture.cancel("Pre-entry capacity accompanied by a non-capacity failure; no Take requested"); return .stopped
        }
        guard probes.observation.ready else {
            // Preserve the original capacity refusal even when its full clock
            // proof makes it terminal. This diagnostic cannot reserve an epoch.
            recordEmissionAdmissionFailure(capture, stage: stage,
                predicate: observedPrimaryCapacity ? "secondaryCapacity" : "primaryCapacity",
                at: CaptureTiming.now, target: target, callbackHost: callbackHost,
                extra: ["observedPrimaryCapacity": observedPrimaryCapacity ? 1 : 0,
                    "observedSecondaryCapacity": observedSecondaryCapacity ? 1 : 0,
                    "capacityMixedExactTag": probes.observation.exactTagDisagreement ? 1 : 0,
                    "capacityMixedClockRejected": probes.observation.primary.outcome == .rejected || probes.observation.secondary.outcome == .rejected ? 1 : 0])
            capture.cancel("Pre-entry capacity accompanied by a non-capacity failure; no Take requested"); return .stopped
        }
        let witness = A2PreEntryCapacityObservation(witnessID: UUID(), planID: plan.planID, stage: stage,
            observedHost: CaptureTiming.now, primaryCapacity: observedPrimaryCapacity,
            secondaryCapacity: observedSecondaryCapacity, consensus: probes.observation)
        guard capture.recordPreEntryCapacity(witness) else {
            capture.cancel("Pre-entry capacity witness is stale; no Take requested"); return .stopped
        }
        return .capacityPending(witness)
    }
    // Failure-only observation. The already bound RolePermits stay unchanged;
    // no payload, selected wire target or new shot permission is created.
    func a2PhaseMissObservation(_ capture: A2OpticalCapture, photoID: Int64, epoch: Int,
        plan: A2PhaseGatePlan, actualWakeHost: Double, checkedHost: Double) -> A2PrePhaseMissObservation? {
        dispatchPrecondition(condition: .onQueue(.main))
        guard capture.ordinaryDualConsensusPreparationEnabled, let shot=a2OrdinaryShot,
              shot.runID == capture.runID, let generation=capture.generation,
              let peer=a2SecondaryPeer else { return nil }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        if let projection=a2OrdinaryWriteAuthority?.continuousRoleProjection(.primary) {
            return .init(runID:capture.runID,photoID:photoID,cameraGeneration:generation,shot:shot,epoch:epoch,plan:plan,
                actualWakeHost:actualWakeHost,checkedHost:checkedHost,captureDeadlineHost:capture.deadlineHost,
                secondaryDeadlineHost:peer.deadlineHost,ownerProjection:projection)
        }
#endif
        return .init(runID: capture.runID, photoID: photoID, cameraGeneration: generation,
            shot: shot, epoch: epoch, plan: plan, actualWakeHost: actualWakeHost, checkedHost: checkedHost,
            captureDeadlineHost: capture.deadlineHost, secondaryDeadlineHost: peer.deadlineHost)
    }
    // Preparation purpose only: a phase refusal has no committed target to
    // validate. Every actual sender retains its existing target/clock guards.
    func reserveA2PhaseMissPreparation(_ capture: A2OpticalCapture,
        after observation: A2PrePhaseMissObservation, cameraCurrent: () -> Bool) -> Int? {
        dispatchPrecondition(condition: .onQueue(.main))
        guard cameraCurrent(), capture.ordinaryDualConsensusPreparationEnabled,
              capture.entrySource == .ordinary, capture.emissionPermit == nil, capture.comparisonPermitID == nil,
              capture.runID == observation.runID, capture.photoID == observation.photoID,
              capture.generation == observation.cameraGeneration, capture.currentPreparation(observation.epoch),
              capture.committedPhasePlan == nil, ordinaryDualBindingCurrent(capture),
              a2OrdinaryPairIdentityCurrent, let shot=a2OrdinaryShot, observation.matches(shot),
              a2CurrentOrdinaryShot(shot), let counters=a2OrdinaryCumulativeCounters,
              counters == observation.baseline, counters == shot.baseline,
              a2UserConfiguration?.runID == capture.runID,
              a2UserConfiguration.map(A2OrdinaryDualCapture.accepts) == true,
              a2UserConfiguration.map(a2SelectedRunAccepts) == true,
              let peer=a2SecondaryPeer, let radio, a2AuthEndpoint != nil,
              peer.currentRunID == capture.runID, peer.activeOrdinaryPermit == shot.secondaryPermit,
              a2OfficialTransport.activeOrdinaryPermit == shot.primaryPermit,
              a2OrdinaryDualRunBinding?.primaryRequests == 0,
              a2OrdinaryPrimaryRequests == shot.baseline.primaryRequests,
              a2OfficialTransport.ordinaryTakeRequestCount == shot.baseline.primaryRequests,
              peer.cumulativeTakeRequestCount == shot.baseline.secondaryRequests,
              let primary=a2OfficialTransport.ordinaryShotSnapshot, let secondary=peer.ordinaryShotSnapshot,
              primary.permit == shot.primaryPermit, secondary.permit == shot.secondaryPermit,
              !primary.attempted, !secondary.attempted,
              primary.generatedPermits == 0, primary.actualRequests == 0,
              secondary.generatedPermits == 0, secondary.actualRequests == 0,
              primary.generatedHost == nil, primary.requestedHost == nil,
              secondary.generatedHost == nil, secondary.requestedHost == nil,
              radio.canSendWriteWithoutResponse, radio.maximumWriteValueLength(for: .withoutResponse) >= 15,
              a2OfficialTransport.statistics.syncWrites + a2OfficialTransport.statistics.timeWrites + a2OfficialTransport.statistics.takeWrites < a2OfficialTransport.maximumWriteBudget,
              a2PreparationCaptureCurrent(capture) else { return nil }
        let host=CaptureTiming.now
        let readiness=peer.readinessForPreparation(at: host)
        guard readiness.ready, readiness.capacity,
              peer.ordinaryUnsentPreparationCurrent(shot.secondaryPermit, at: host),
              observation.secondaryDeadlineHost == peer.deadlineHost,
              observation.captureDeadlineHost == capture.deadlineHost,
              observation.primary.generation == connectionGeneration,
              observation.secondary.generation == peer.generation,
              observation.validLateMiss(at: host), capture.frameBoundaryCurrent(at: host),
              cameraCurrent() else { return nil }
        // No await, I/O or sender entry intervenes; the capture lock checks the
        // fresh final instant again before consuming the shared epoch budget.
        return capture.reserveSecondPreparation(afterPhaseMiss: observation, at: CaptureTiming.now)
    }

    func reserveA2PreEntryCapacityPreparation(_ capture: A2OpticalCapture,
        after observation: A2PreEntryCapacityObservation,
        cameraCurrent: () -> A2PreEntryAdmission) -> Int? {
        dispatchPrecondition(condition: .onQueue(.main))
        let value = observation.consensus
        guard observation.capacityOnly, cameraCurrent().outcome != .rejected,
              observation.planID == capture.committedPhasePlan?.planID,
              value.primaryConnection == connectionGeneration,
              value.secondaryConnection == a2SecondaryPeer?.generation,
              value.captureDeadlineHost == capture.deadlineHost,
              value.secondaryDeadlineHost == a2SecondaryPeer?.deadlineHost,
              a2PreEntrySafetyOutcome(capture, photoID: value.photoID, epoch: value.epoch,
                callbackHost: value.readbackHost, origin: value.originHost, target: value.targetHost, at: CaptureTiming.now).outcome != .rejected,
              let probes = a2PreEntryCapacityProbes(capture, photoID: value.photoID, epoch: value.epoch,
                callbackHost: value.readbackHost, origin: value.originHost, target: value.targetHost, at: CaptureTiming.now),
              probes.observation.ready else { return nil }
        return capture.reserveSecondPreparation(afterCapacity: observation, at: CaptureTiming.now)
    }
    // Only a recorded typed refusal can reserve the one existing fresh camera
    // readback. The caller revalidates camera/phase state; this rechecks live
    // transport identity/counters/MTU/deadlines immediately before reservation.
    func reserveA2PreEntryPreparation(_ capture: A2OpticalCapture,
        after observation: A2PreEntryConsensusObservation, cameraCurrent: () -> Bool) -> Int? {
        dispatchPrecondition(condition: .onQueue(.main))
        guard observation.exactTagDisagreement, cameraCurrent(),
              observation.primaryConnection == connectionGeneration,
              observation.secondaryConnection == a2SecondaryPeer?.generation,
              observation.captureDeadlineHost == capture.deadlineHost,
              observation.secondaryDeadlineHost == a2SecondaryPeer?.deadlineHost,
              a2PreEntrySafetyCurrent(capture, photoID: observation.photoID, epoch: observation.epoch,
                callbackHost: observation.readbackHost, origin: observation.originHost, target: observation.targetHost,
                at: CaptureTiming.now) else { return nil }
        return capture.reserveSecondPreparation(after: observation, at: CaptureTiming.now)
    }

    private func a2SelectedTargetCurrent(_ capture: A2OpticalCapture, at host: Double) -> Bool {
        guard let peer = a2SecondaryPeer else { return false }
        return capture.selectedTargetCurrent(primary: .init(deviceID: ordinaryA2DeviceID,
            connection: connectionGeneration, clock: a2OfficialTransport.shadowClock, writes: a2ClockWriteHistory),
            secondary: peer.projectionClockCapture, at: host)
    }

    @discardableResult
    func sendA2OpticalTakeWithFinalAdmission(_ capture: A2OpticalCapture, photoID: Int64, callbackHost: Double,
        cameraReadbackValid: Bool, anchor: A2TakeAnchor, preparationValues: [String: Double],
        preparationEpoch: Int, preEntryAdmission: (Double, Double) -> A2PreEntryAdmission,
        finalAdmission: (Double, Double) -> Bool) -> A2PreEntrySendResult {
        dispatchPrecondition(condition: .onQueue(.main))
        if capture.emissionPermit != nil || capture.ordinaryDualProfileEnabled {
            // Private synchronous plan: one origin/target, no await, no stored
            // payload and no escaping token. Entry consumes the capture latch.
            let origin = CaptureTiming.now
            guard a2RequiresActualTargetPreAPIAdmission(capture), anchor == .preAPI, cameraReadbackValid else {
                recordEmissionAdmissionFailure(capture, stage: .preEntryCamera, predicate: "preEntryScope", at: origin,
                    target: origin + 0.078, callbackHost: callbackHost)
                capture.cancel("Two-peer pre-entry scope rejected; no Take requested"); return .stopped
            }
            guard let planPeer = a2SecondaryPeer,
                  let plan = capture.commitSelectedPhasePlan(photoID: photoID, epoch: preparationEpoch,
                    originHost: origin, readbackHost: callbackHost,
                    primary: .init(deviceID: ordinaryA2DeviceID, connection: connectionGeneration,
                        clock: a2OfficialTransport.shadowClock, writes: a2ClockWriteHistory),
                    secondary: planPeer.projectionClockCapture, secondaryDeadlineHost: planPeer.deadlineHost) else {
                recordEmissionAdmissionFailure(capture, stage: .preEntryCamera, predicate: "commitPhasePlan",
                    at: CaptureTiming.now, target: origin + 0.078, callbackHost: callbackHost)
                capture.cancel("Committed phase plan unavailable; no Take requested"); return .stopped
            }
            let target = plan.targetHost
            func capacityRefusal(_ state: A2PreEntryAdmission, stage: A2EmissionAdmissionFailure.Stage) -> A2PreEntrySendResult {
                a2PreEntryCapacityRefusal(capture, photoID: photoID, epoch: preparationEpoch,
                    callbackHost: callbackHost, origin: origin, target: target, stage: stage,
                    observedPrimaryCapacity: state.primaryCapacity, observedSecondaryCapacity: state.secondaryCapacity,
                    cameraCurrent: { preEntryAdmission(origin, target) })
            }
            let cameraFirst = preEntryAdmission(origin, target)
            if cameraFirst.outcome == .capacityPending { return capacityRefusal(cameraFirst, stage: .preEntryCamera) }
            guard cameraFirst.outcome == .ready else {
                recordEmissionAdmissionFailure(capture, stage: .preEntryCamera,
                    predicate: preAPIAdmissionLast?.trace.firstFailedPredicate ?? "preEntryCameraAdmission", at: CaptureTiming.now,
                    target: target, callbackHost: callbackHost)
                capture.cancel("Two-peer pre-entry camera rejected; no Take requested"); return .stopped
            }
            let safetyFirst = a2PreEntrySafetyOutcome(capture, photoID: photoID, epoch: preparationEpoch,
                callbackHost: callbackHost, origin: origin, target: target, at: CaptureTiming.now)
            if safetyFirst.outcome == .capacityPending { return capacityRefusal(safetyFirst, stage: .preEntrySafety) }
            guard safetyFirst.outcome == .ready,
                  let probes = a2PreEntryCapacityProbes(capture, photoID: photoID, epoch: preparationEpoch,
                    callbackHost: callbackHost, origin: origin, target: target, at: origin) else {
                capture.cancel("Two-peer pre-entry safety rejected; no Take requested"); return .stopped
            }
            let observation = probes.observation, primary = observation.primary, secondary = observation.secondary
            guard capture.recordPreEntryConsensus(observation) else {
                recordEmissionAdmissionFailure(capture, stage: .preEntryBinding, predicate: "recordPreEntryConsensus", at: CaptureTiming.now,
                    target: target, callbackHost: callbackHost)
                capture.cancel("Two-peer pre-entry binding rejected; no Take requested"); return .stopped
            }
            guard primary.outcome != .rejected, secondary.outcome != .rejected else {
                recordEmissionAdmissionFailure(capture, stage: .preEntryProbe,
                    predicate: primary.outcome == .rejected ? "A." + primary.evaluation.reason : "B." + secondary.evaluation.reason,
                    at: CaptureTiming.now, target: target, callbackHost: callbackHost)
                capture.cancel("Two-peer typed pre-entry rejected; no Take requested"); return .stopped
            }
            if !probes.primaryCapacity || !probes.secondaryCapacity {
                // Do not call a mixed clock/capacity refusal "capacity only".
                guard observation.ready else {
                    recordEmissionAdmissionFailure(capture, stage: .preEntryProbe,
                        predicate: probes.primaryCapacity ? "secondaryCapacity" : "primaryCapacity",
                        at: CaptureTiming.now, target: target, callbackHost: callbackHost,
                        extra: ["observedPrimaryCapacity": probes.primaryCapacity ? 1 : 0,
                            "observedSecondaryCapacity": probes.secondaryCapacity ? 1 : 0,
                            "capacityMixedExactTag": observation.exactTagDisagreement ? 1 : 0])
                    capture.cancel("Pre-entry capacity and exact consensus both failed; no Take requested"); return .stopped
                }
                return capacityRefusal(.init(nonCapacityReady: true, primaryCapacity: probes.primaryCapacity,
                    secondaryCapacity: probes.secondaryCapacity), stage: .preEntryProbe)
            }
            if observation.exactTagDisagreement { return .exactTagDisagreement(observation) }
            // A failed selection may flow through the original typed refusal
            // and shared recovery budget, but a ready legacy probe cannot grant
            // authority without the selected proof for this new product route.
            guard a2SelectedTargetCurrent(capture, at: CaptureTiming.now) else {
                recordEmissionAdmissionFailure(capture, stage: .preEntryConsume,
                    predicate: plan.targetSelection == nil ? "noSelectionProof" : "selectedTargetBinding",
                    at: CaptureTiming.now, target: target, callbackHost: callbackHost)
                capture.cancel("No current common-target proof; no Take requested"); return .stopped
            }
            let cameraSecond = preEntryAdmission(origin, target)
            if cameraSecond.outcome == .capacityPending { return capacityRefusal(cameraSecond, stage: .preEntryConsume) }
            guard cameraSecond.outcome == .ready else {
                recordEmissionAdmissionFailure(capture, stage: .preEntryConsume,
                    predicate: preAPIAdmissionLast?.trace.firstFailedPredicate ?? "preEntryConsume", at: CaptureTiming.now,
                    target: target, callbackHost: callbackHost)
                capture.cancel("Two-peer pre-entry consume rejected; no Take requested"); return .stopped
            }
            let safetySecond = a2PreEntrySafetyOutcome(capture, photoID: photoID, epoch: preparationEpoch,
                callbackHost: callbackHost, origin: origin, target: target, at: CaptureTiming.now)
            if safetySecond.outcome == .capacityPending { return capacityRefusal(safetySecond, stage: .preEntryConsume) }
            guard safetySecond.outcome == .ready,
                  capture.enterPreparedEmissionSender(observation, at: CaptureTiming.now) else {
                recordEmissionAdmissionFailure(capture, stage: .preEntryConsume, predicate: "preEntryConsumeSafetyOrLatch",
                    at: CaptureTiming.now, target: target, callbackHost: callbackHost)
                capture.cancel("Two-peer pre-entry consume rejected; no Take requested"); return .stopped
            }
            if capture.emissionPermit != nil {
                sendEmissionComparisonTake(capture, photoID: photoID, callbackHost: callbackHost,
                    cameraReadbackValid: cameraReadbackValid, anchor: anchor, preparationValues: preparationValues,
                    preparedTiming: (origin, target), finalAdmission: finalAdmission)
                return capture.healthy && capture.emissionPlanSatisfied ? .completed : .stopped
            }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if let authority=a2OrdinaryWriteAuthority,
               !authority.continuousBindPlan(capture,photoID:photoID,at:CaptureTiming.now) {
                capture.cancel("Continuous committed owner plan rejected before payload generation");return .stopped
            }
#endif
            sendDualA2OpticalTake(capture, photoID: photoID, callbackHost: callbackHost,
                cameraReadbackValid: cameraReadbackValid, anchor: anchor, preparationValues: preparationValues,
                preparedTiming: (origin, target), finalAdmission: finalAdmission)
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if capture.healthy,capture.takeSent,let authority=a2OrdinaryWriteAuthority,
               !authority.continuousIssueAPI(capture,at:CaptureTiming.now) {
                capture.cancel("Continuous API capability unavailable after sent Take; no resend");return .stopped
            }
#endif
            return capture.healthy && capture.takeSent ? .completed : .stopped
        }
        // All other routes retain the original irreversible entry point.
        capture.enterTakeSender(at: CaptureTiming.now)
        guard a2RequiresActualTargetPreAPIAdmission(capture), anchor == .preAPI, capture.phaseBand != nil else {
            capture.cancel("Actual-target final admission scope unavailable"); return .stopped
        }
        if capture.dualTakeEvidence != nil {
            sendDualA2OpticalTake(capture, photoID: photoID, callbackHost: callbackHost,
                cameraReadbackValid: cameraReadbackValid, anchor: anchor, preparationValues: preparationValues,
                finalAdmission: finalAdmission)
        } else { capture.cancel("Actual-target final admission requires two peers") }
        return capture.healthy && capture.takeSent ? .completed : .stopped
    }
    func sendA2OpticalTake(_ capture: A2OpticalCapture, photoID: Int64, callbackHost: Double,
                          cameraReadbackValid: Bool, anchor: A2TakeAnchor = .willCapture,
                          preparationValues: [String: Double] = [:]) {
        dispatchPrecondition(condition: .onQueue(.main))
        // Pre-API Take has already consumed the one command before this callback.
        // Reference still needs its qualified willCapture observation.
        if capture.takeAnchor == .preAPI, anchor == .willCapture, !capture.referenceOnly { return }
        if capture.ordinaryDualProfileEnabled {
            capture.cancel("Ordinary dual requires typed pre-entry camera admission; no Take requested"); return
        }
        capture.enterTakeSender(at: CaptureTiming.now)
        if capture.emissionPermit != nil {
            sendEmissionComparisonTake(capture, photoID: photoID, callbackHost: callbackHost,
                cameraReadbackValid: cameraReadbackValid, anchor: anchor, preparationValues: preparationValues)
            return
        }
        if capture.dualTakeEvidence != nil {
            sendDualA2OpticalTake(capture, photoID: photoID, callbackHost: callbackHost,
                cameraReadbackValid: cameraReadbackValid, anchor: anchor, preparationValues: preparationValues,
                finalAdmission: { _, _ in true })
            return
        }
        let now = CaptureTiming.now
        let adapter = a2OpticalTakeAdapterEvaluation(capture, anchor: anchor, at: now)
        let adapterValues = preparationValues.merging(adapter.values) { _, new in new }
        func evaluated(_ evaluation: A2TakeTagEvaluation) -> A2TakeTagEvaluation {
            .init(mode: evaluation.mode, reason: evaluation.reason,
                values: evaluation.values.merging(adapterValues) { old, _ in old })
        }
        guard adapter.reason == "adapterReady", let radio, let endpoint = a2AuthEndpoint else {
            capture.recordTakeEvaluation(evaluated(.init(mode: capture.takeTagMode, reason: adapter.reason,
                values: ["queryHost": now, "callbackHost": callbackHost])))
            capture.cancel("A2 capture preconditions failed: " + adapter.reason); return
        }
        if capture.referenceOnly {
            guard a2OfficialTransport.generation == connectionGeneration, a2OfficialTransport.phase == .responding,
                  a2OfficialTransport.statistics.initialTimeWrites == 1, a2OfficialTransport.statistics.numericNotifications >= 10,
                  capture.observeReference(photoID: photoID, callbackHost: callbackHost, now: now,
                    foreground: UIApplication.shared.applicationState == .active, cameraReadbackValid: cameraReadbackValid) else {
                capture.cancel("Reference callback preconditions failed"); return
            }
            connectionReceipt("a2ReferenceTakeSuppressed", extraValues: ["takeWrites": Double(a2OfficialTransport.statistics.takeWrites)])
            return // The reference condition never enters takeOnce or any radio write.
        }
        guard capture.claimTake(photoID: photoID, callbackHost: callbackHost, now: now,
                  foreground: UIApplication.shared.applicationState == .active,
                  cameraReadbackValid: cameraReadbackValid) else {
            capture.recordTakeEvaluation(evaluated(.init(mode: capture.takeTagMode, reason: "captureGateRejected",
                values: ["queryHost": now, "callbackHost": callbackHost])))
            capture.cancel("Take capture gate rejected"); return
        }
        // Fresh query after any camera-gate lock wait. The evaluation, payload
        // generation and raw write stay in this main turn with no await/dispatch.
        let queryHost = CaptureTiming.now
        let clockAtDecision = a2OfficialTransport.shadowClock
        let writesAtDecision = a2ClockWriteHistory
        let decision = a2OfficialTransport.takeOnceDecision(generation: connectionGeneration,
            callbackHost: callbackHost, now: queryHost, foreground: UIApplication.shared.applicationState == .active,
            canSend: radio.canSendWriteWithoutResponse,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse), mode: capture.takeTagMode, ordinaryPermit: a2PrimaryShotPermit)
        guard let payload = decision.payload else {
            capture.recordTakeEvaluation(evaluated(decision.evaluation))
            capture.cancel("Take rejected: " + decision.evaluation.reason); return
        }
        let shadowRequestedHost = CaptureTiming.now
        radio.writeValue(payload, for: endpoint, type: .withoutResponse)
        let shadowReturnedHost = CaptureTiming.now
        a2TakeProjectionEvidence = .init(runID: capture.runID,
            primary: .init(queryHost: queryHost, evaluation: decision.evaluation,
                clock: .init(deviceID: radio.identifier, connection: connectionGeneration, clock: clockAtDecision, writes: writesAtDecision)), secondary: nil)
        capture.recordTakeEvaluation(evaluated(decision.evaluation), requestedHost: shadowRequestedHost, returnedHost: shadowReturnedHost)
        capture.sentTake(payload: payload, at: shadowRequestedHost)
        CaptureAttemptJournal.shared.record(.bleWriteRequested, attempt: capture.attempt, sequenceID: connectionGeneration,
            host: shadowRequestedHost, values: ["generatedHost": queryHost, "callbackHost": callbackHost,
                "writeReturnedHost": shadowReturnedHost, "takeWrites": 1],
            flags: ["success": true, "opticalSynchronizationVerified": false],
            labels: ["source": anchor == .preAPI ? "a2TakePreAPI" : "a2TakeWillCapture", "photoUniqueID": String(photoID)])
        recordA2ClockShadow(.take, payload: payload,
            tagHost: capture.takeTagMode == .connectionClock ? callbackHost : queryHost,
            requestedHost: shadowRequestedHost, returnedHost: shadowReturnedHost, attempt: capture.attempt)
    }
    // Exact live/retired counters remain separate from legacy primary permit counts.
    // The retired snapshot is taken before intentional connection cleanup.
    func a2EmissionCountersMatch(_ capture: A2OpticalCapture) -> Bool {
        guard let permit = capture.emissionPermit, let group = capture.emissionGroupEvidence,
              capture.emissionPlanSatisfied, group.devices.count == 2,
              let primary = group.devices.first(where: { $0.primary }),
              let secondary = group.devices.first(where: { !$0.primary }),
              primary.deviceID == permit.primaryID, secondary.deviceID == permit.secondaryID else { return false }
        let counters: EmissionCounters
        if a2UserConfiguration?.emissionPermit == permit, let peer = a2SecondaryPeer {
            if capture.postSaveOutcomeSealed {
                guard a2OpticalCapture === capture, capture.connection == connectionGeneration,
                      a2OfficialTransport.generation == connectionGeneration,
                      peer.currentRunID == capture.runID, peer.generation == secondary.connection else { return false }
            } else { guard a2OpticalCaptureCurrent(capture) else { return false } }
            counters = .init(permit: permit, primaryConnection: connectionGeneration,
                secondaryConnection: peer.generation, primaryPermits: a2OfficialTransport.statistics.takeWrites,
                secondaryPermits: peer.takePermitCount, primaryRequests: a2EmissionPrimaryRequests,
                secondaryRequests: peer.takeRequestCount)
        } else if let retired = a2RetiredEmissionCounters, retired.permit == permit { counters = retired }
        else { return false }
        return counters.primaryConnection == primary.connection && counters.secondaryConnection == secondary.connection &&
            counters.primaryPermits == primary.permitCount && counters.secondaryPermits == secondary.permitCount &&
            counters.primaryRequests == primary.requestCount && counters.secondaryRequests == secondary.requestCount &&
            counters.primaryPermits == (permit.mask.includesPrimary ? 1 : 0) &&
            counters.secondaryPermits == (permit.mask.includesSecondary ? 1 : 0) &&
            counters.primaryRequests == (permit.mask.includesPrimary ? 1 : 0) &&
            counters.secondaryRequests == (permit.mask.includesSecondary ? 1 : 0)
    }

    private func a2CompletedEmissionCountersMatch(_ capture: A2OpticalCapture) -> Bool {
        guard let permit = capture.emissionPermit, let group = capture.emissionGroupEvidence,
              capture.emissionPlanSatisfied, group.devices.count == 2,
              let primary = group.devices.first(where: { $0.primary }),
              let secondary = group.devices.first(where: { !$0.primary }),
              primary.deviceID == permit.primaryID, secondary.deviceID == permit.secondaryID else { return false }
        let counters: EmissionCounters
        if a2UserConfiguration?.emissionPermit == permit, let peer = a2SecondaryPeer {
            // Historical counter check, followed by fresh live-health validation
            // turn. Recheck identities/counters; do not create a second clock purpose.
            guard a2OpticalCapture === capture, capture.connection == connectionGeneration,
                  a2OfficialTransport.generation == connectionGeneration,
                  a2SecondaryCurrent(runID: capture.runID) else { return false }
            counters = .init(permit: permit, primaryConnection: connectionGeneration,
                secondaryConnection: peer.generation, primaryPermits: a2OfficialTransport.statistics.takeWrites,
                secondaryPermits: peer.takePermitCount, primaryRequests: a2EmissionPrimaryRequests,
                secondaryRequests: peer.takeRequestCount)
        } else { return false } // Retired counts alone cannot prove live stage authority.
        return counters.primaryConnection == primary.connection && counters.secondaryConnection == secondary.connection &&
            counters.primaryPermits == primary.permitCount && counters.secondaryPermits == secondary.permitCount &&
            counters.primaryRequests == primary.requestCount && counters.secondaryRequests == secondary.requestCount &&
            counters.primaryPermits == (permit.mask.includesPrimary ? 1 : 0) &&
            counters.secondaryPermits == (permit.mask.includesSecondary ? 1 : 0) &&
            counters.primaryRequests == (permit.mask.includesPrimary ? 1 : 0) &&
            counters.secondaryRequests == (permit.mask.includesSecondary ? 1 : 0)
    }

    private func sendEmissionComparisonTake(_ capture: A2OpticalCapture, photoID: Int64, callbackHost: Double,
        cameraReadbackValid: Bool, anchor: A2TakeAnchor, preparationValues: [String: Double],
        preparedTiming: (origin: Double, target: Double)? = nil,
        finalAdmission: (Double, Double) -> Bool = { _, _ in true }) {
        dispatchPrecondition(condition: .onQueue(.main))
        let origin = preparedTiming?.origin ?? CaptureTiming.now
        let target = preparedTiming?.target ?? (origin + 0.078)
        recordA2ExactTagConsensusPreflight(capture, at: origin, targetHost: target)
        guard finalAdmission(origin, target) else {
            recordEmissionAdmissionFailure(capture, stage: .postEntryCamera,
                predicate: preAPIAdmissionLast?.trace.firstFailedPredicate ?? "finalAdmission", at: CaptureTiming.now,
                target: target, callbackHost: callbackHost)
            capture.cancel("Actual-target final camera admission rejected; no Take requested"); return
        }
        let adapter = a2OpticalTakeAdapterEvaluation(capture, anchor: anchor, at: origin, targetHost: target)
        func postCheck(_ name: String, _ passed: Bool) -> Bool {
            if !passed {
                recordEmissionAdmissionFailure(capture, stage: .postEntryAdapter, predicate: name,
                    at: CaptureTiming.now, target: target, callbackHost: callbackHost)
            }
            return passed
        }
        guard postCheck("emissionPermitPresent", capture.emissionPermit != nil), let permit = capture.emissionPermit,
              postCheck("run", capture.runID == permit.runID),
              postCheck("scope", anchor == .preAPI && capture.entrySource == .ordinary && !capture.referenceOnly &&
                capture.comparisonPermitID == nil && capture.takeTagMode == .projectedDevicePlus78 && capture.phaseBand == .early),
              postCheck("healthy", capture.healthy),
              postCheck("readback", origin >= callbackHost && origin - callbackHost < 0.040),
              postCheck("originPhase", capture.emissionGroupOriginEligible(at: origin)), postCheck(adapter.reason, adapter.reason == "adapterReady"),
              postCheck("secondaryPresent", a2SecondaryPeer != nil), let peer = a2SecondaryPeer,
              postCheck("secondaryDevice", peer.deviceID == permit.secondaryID),
              postCheck("selectedPrimary", ordinaryA2DeviceID == permit.primaryID),
              postCheck("primaryPresent", radio != nil), let radio, postCheck("primaryDevice", radio.identifier == permit.primaryID),
              postCheck("primaryEndpoint", a2AuthEndpoint != nil), let endpoint = a2AuthEndpoint,
              a2OpticalCaptureCurrent(capture, targetHost: target, onFailure: { name in _ = postCheck(name, false) }),
              postCheck("primaryPermits", a2PrimaryShotPermitCount == 0),
              postCheck("primaryRequests", a2EmissionPrimaryRequests == 0),
              postCheck("secondaryPermits", peer.takePermitCount == 0), postCheck("secondaryRequests", peer.takeRequestCount == 0) else {
            capture.cancel("Shared-early comparison preflight failed: " + adapter.reason); return
        }
        let primaryPreparationClock = A2ProjectionClockCapture(deviceID: permit.primaryID,
            connection: connectionGeneration, clock: a2OfficialTransport.shadowClock, writes: a2ClockWriteHistory)
        let secondaryPreparationClock = peer.projectionClockCapture
        let secondaryReadiness = peer.readiness(at: origin, targetHost: target)
        // A value-copy probe checks A's exact transport policy even when A is suppressed.
        var probe = a2OfficialTransport
        let primaryPreflight = probe.takeOnceDecision(generation: connectionGeneration, callbackHost: callbackHost,
            now: origin, foreground: UIApplication.shared.applicationState == .active,
            canSend: radio.canSendWriteWithoutResponse,
            maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse),
            mode: capture.takeTagMode, targetHost: target, ordinaryPermit: a2PrimaryShotPermit)
        guard primaryPreflight.payload != nil else {
            recordEmissionAdmissionFailure(capture, stage: .postEntryProbe, predicate: "A." + primaryPreflight.evaluation.reason,
                at: CaptureTiming.now, target: target, callbackHost: callbackHost)
            capture.cancel("Shared-early primary preflight rejected; no Take requested"); return
        }
        guard secondaryReadiness.ready, secondaryReadiness.capacity else {
            recordEmissionAdmissionFailure(capture, stage: .postEntryProbe,
                predicate: secondaryReadiness.ready ? "B.capacity" : "B." + secondaryReadiness.reason,
                at: CaptureTiming.now, target: target, callbackHost: callbackHost)
            capture.cancel("Shared-early secondary readiness rejected; no Take requested"); return
        }
        guard let peerPreparation = peer.takePreflight(commonTargetHost: target, at: origin) else {
            recordEmissionAdmissionFailure(capture, stage: .postEntryProbe, predicate: "B.takePreflight",
                at: CaptureTiming.now, target: target, callbackHost: callbackHost)
            capture.cancel("Shared-early secondary preflight rejected; no Take requested"); return
        }
        guard capture.beginEmissionGroup(photoID: photoID, callbackHost: callbackHost, originHost: origin,
            targetHost: target, foreground: UIApplication.shared.applicationState == .active,
            cameraReadbackValid: cameraReadbackValid) else {
            recordEmissionAdmissionFailure(capture, stage: .postEntryGroup, predicate: "beginEmissionGroup",
                at: CaptureTiming.now, target: target, callbackHost: callbackHost)
            capture.cancel("Shared-early comparison admission rejected; no Take requested"); return
        }
        var primaryActual: A2TakeProjectionObservation?
        var primaryShadow: (payload: Data, query: Double, requested: Double, returned: Double)?
        // This defer runs after the last actual request or failed immediate guard.
        // No journal/persistence submission separates the A and B write requests.
        defer {
            peer.closeEmissionRun(permitID: permit.runID)
            a2EmissionProjectionEvidence = .init(runID: permit.runID, mask: permit.mask.rawValue,
                originHost: origin, targetHost: target, peers: [
                    .init(role: "A", expectedEmit: permit.mask.includesPrimary, preflightHost: origin,
                        preflightEvaluation: primaryPreflight.evaluation, preparationClock: primaryPreparationClock,
                        actual: primaryActual),
                    .init(role: "B", expectedEmit: permit.mask.includesSecondary, preflightHost: origin,
                        preflightEvaluation: .init(mode: .projectedDevicePlus78, reason: secondaryReadiness.reason,
                            values: secondaryReadiness.projection), preparationClock: secondaryPreparationClock,
                        actual: peer.takeProjectionObservation)])
            capture.publishEmissionGroupReceipt()
            for receipt in capture.emissionGroupEvidence?.devices ?? [] {
                if receipt.requestCount > 0, let requested = receipt.requestedHost, requested.isFinite {
                    var requestValues = ["groupOriginHost": origin, "groupTargetHost": target, "takeWrites": Double(receipt.requestCount)]
                    if let returned = receipt.returnedHost, returned.isFinite { requestValues["writeReturnedHost"] = returned }
                    CaptureAttemptJournal.shared.record(.bleWriteRequested, attempt: capture.attempt,
                        sequenceID: receipt.connection, host: requested,
                        values: requestValues,
                        flags: ["success": receipt.sent, "opticalSynchronizationVerified": false,
                            "comparisonPlanSatisfied": capture.emissionPlanSatisfied],
                        labels: ["source": "a2EmissionComparison", "role": receipt.primary ? "A" : "B",
                            "mask": permit.mask.rawValue, "photoUniqueID": String(photoID)])
                } else if receipt.suppressed {
                    CaptureAttemptJournal.shared.record(.timingEvidence, attempt: capture.attempt,
                        sequenceID: receipt.connection, host: origin,
                        values: ["expectedTakeRequests": 0, "actualTakeRequests": 0, "liveTakePermits": 0],
                        flags: ["intentionalSuppression": true, "opticalEmissionAbsenceVerified": false],
                        labels: ["source": "a2EmissionComparisonSuppression", "role": receipt.primary ? "A" : "B",
                            "mask": permit.mask.rawValue])
                }
            }
            if let write = primaryShadow {
                recordA2ClockShadow(.take, payload: write.payload, tagHost: write.query,
                    requestedHost: write.requested, returnedHost: write.returned, attempt: capture.attempt)
            }
        }
        func current(_ stage: A2EmissionAdmissionFailure.Stage) -> Bool {
            let host = CaptureTiming.now
            func failed(_ name: String) {
                recordEmissionAdmissionFailure(capture, stage: stage, predicate: name, at: CaptureTiming.now,
                    target: target, callbackHost: callbackHost, extra: ["guardHost": host])
            }
            func check(_ name: String, _ passed: Bool) -> Bool { if !passed { failed(name) }; return passed }
            return check("captureHealthy", capture.healthy) &&
                check("selectedTargetBinding", stage == .completion || a2SelectedTargetCurrent(capture, at: host)) &&
                a2OpticalCaptureCurrent(capture, targetHost: target, onFailure: failed) &&
                check("emissionPermit", a2UserConfiguration?.emissionPermit == permit) &&
                check("secondaryIdentity", a2SecondaryPeer === peer) &&
                check("foreground", UIApplication.shared.applicationState == .active) &&
                check("manager", central?.state == .poweredOn) &&
                check("primaryRadioIdentity", radio === self.radio) && check("primaryEndpointIdentity", endpoint === a2AuthEndpoint) &&
                check("primaryConnected", radio.state == .connected) &&
                check("hostTargetDeadline", host.isFinite && host < target && host < capture.deadlineHost - 1) &&
                check("readback", host >= callbackHost && host - callbackHost < 0.040) &&
                check("primaryExactProjection", a2OfficialTransport.readinessSnapshot(at: host, targetHost: target).usable)
        }
        if permit.mask.includesPrimary {
            let query = CaptureTiming.now
            let clockAtDecision = a2OfficialTransport.shadowClock, writesAtDecision = a2ClockWriteHistory
            guard current(.primaryAuthority) else { capture.cancel("Shared-early A authority expired; no retry"); return }
            let decision = a2OfficialTransport.takeOnceDecision(generation: connectionGeneration,
                callbackHost: callbackHost, now: query, foreground: UIApplication.shared.applicationState == .active,
                canSend: radio.canSendWriteWithoutResponse,
                maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse),
                mode: capture.takeTagMode, targetHost: target, ordinaryPermit: a2PrimaryShotPermit)
            guard let payload = decision.payload else {
                recordEmissionAdmissionFailure(capture, stage: .primaryDecision, predicate: decision.evaluation.reason,
                    at: CaptureTiming.now, target: target, callbackHost: callbackHost)
                capture.recordEmissionDeviceTake(deviceID: permit.primaryID, connection: connectionGeneration,
                    evaluation: decision.evaluation, payload: nil, requestedHost: nil, returnedHost: nil,
                    permitCount: a2OfficialTransport.statistics.takeWrites)
                capture.cancel("Shared-early A decision rejected; no retry"); return
            }
            guard capture.selectedTargetPayloadMatches(payload, evaluation: decision.evaluation, primary: true) else {
                recordEmissionAdmissionFailure(capture, stage: .primaryDecision, predicate: "selectedTagBinding",
                    at: CaptureTiming.now, target: target, callbackHost: callbackHost)
                capture.recordEmissionDeviceTake(deviceID: permit.primaryID, connection: connectionGeneration,
                    evaluation: .init(mode: capture.takeTagMode, reason: "selectedTagBinding", values: decision.evaluation.values),
                    payload: nil, requestedHost: nil, returnedHost: nil, permitCount: a2OfficialTransport.statistics.takeWrites)
                capture.cancel("Shared-early A selected payload/tag binding rejected; no Take requested and no retry"); return
            }
            // Complete clock/current callbacks before stamping the request;
            // the remaining checks are immediate state and numeric bounds.
            let ownerCurrent = current(.primaryImmediate)
            let requested = CaptureTiming.now
            guard ownerCurrent, requested.isFinite, requested >= query, requested < target,
                  requested >= callbackHost, requested - callbackHost < 0.040,
                  requested < capture.deadlineHost - 1, requested < peer.deadlineHost - 1,
                  capture.connection == connectionGeneration, a2OfficialTransport.generation == connectionGeneration,
                  a2UserConfiguration?.emissionPermit == permit, a2SecondaryPeer === peer,
                  UIApplication.shared.applicationState == .active, central?.state == .poweredOn,
                  radio === self.radio, endpoint === a2AuthEndpoint, radio.state == .connected,
                  radio.canSendWriteWithoutResponse,
                  radio.maximumWriteValueLength(for: .withoutResponse) >= payload.count else {
                recordEmissionAdmissionFailure(capture, stage: .primaryImmediate, predicate: "immediateWriteGuard",
                    at: CaptureTiming.now, target: target, callbackHost: callbackHost,
                    extra: ["queryHost": query, "requestedHost": requested, "payloadBytes": Double(payload.count)])
                capture.recordEmissionDeviceTake(deviceID: permit.primaryID, connection: connectionGeneration,
                    evaluation: .init(mode: capture.takeTagMode, reason: "primaryImmediateWriteGuardRejected",
                        values: ["writeCheckHost": requested]), payload: nil, requestedHost: nil, returnedHost: nil,
                    permitCount: a2OfficialTransport.statistics.takeWrites)
                capture.cancel("Shared-early A immediate write guard rejected; no retry"); return
            }
            a2EmissionPrimaryRequests += 1
            radio.writeValue(payload, for: endpoint, type: .withoutResponse)
            let returned = CaptureTiming.now
            primaryActual = .init(queryHost: query, evaluation: decision.evaluation,
                clock: .init(deviceID: permit.primaryID, connection: connectionGeneration,
                    clock: clockAtDecision, writes: writesAtDecision))
            primaryShadow = (payload, query, requested, returned)
            capture.recordEmissionDeviceTake(deviceID: permit.primaryID, connection: connectionGeneration,
                evaluation: decision.evaluation, payload: payload, requestedHost: requested, returnedHost: returned,
                permitCount: a2OfficialTransport.statistics.takeWrites)
        } else {
            capture.recordEmissionSuppression(deviceID: permit.primaryID, connection: connectionGeneration)
        }
        if permit.mask.includesSecondary {
            guard current(.secondaryAuthority) else { capture.cancel("Shared-early B authority expired after group admission; no retry"); return }
            let second = peer.writeTakeOnce(peerPreparation, at: CaptureTiming.now,
                emissionPermitID: permit.runID, emissionCurrent: { current(.secondaryAuthority) },
                emissionReadbackHost: callbackHost, expectedTargetTag: capture.selectedSecondaryTargetTag)
            var values = ["groupOriginHost": origin, "groupTargetHost": target]
            values["writeRequestedHost"] = second.requestedHost
            values["writeReturnedHost"] = second.returnedHost
            capture.recordEmissionDeviceTake(deviceID: peer.deviceID, connection: second.generation,
                evaluation: .init(mode: .projectedDevicePlus78, reason: second.reason, values: values),
                payload: second.sent ? second.payload : nil, requestedHost: second.requestedHost,
                returnedHost: second.returnedHost, permitCount: peer.takePermitCount)
            guard second.sent, second.payload != nil, second.requestedHost != nil, second.returnedHost != nil else {
                recordEmissionAdmissionFailure(capture, stage: .secondaryDecision, predicate: second.reason,
                    at: CaptureTiming.now, target: target, callbackHost: callbackHost)
                capture.cancel("Shared-early expected B request failed; no photo and no retry"); return
            }
        } else {
            capture.recordEmissionSuppression(deviceID: peer.deviceID, connection: peer.generation)
        }
        guard current(.completion), capture.finishEmissionGroup(primaryPermitCount: a2OfficialTransport.statistics.takeWrites,
            secondaryPermitCount: peer.takePermitCount, primaryRequestCount: a2EmissionPrimaryRequests,
            secondaryRequestCount: peer.takeRequestCount) else {
            recordEmissionAdmissionFailure(capture, stage: .completion, predicate: "finishEmissionGroup",
                at: CaptureTiming.now, target: target, callbackHost: callbackHost)
            capture.cancel("Shared-early exact emission plan failed; no photo and no retry"); return
        }
        var values = preparationValues
        values["groupOriginHost"] = origin; values["groupTargetHost"] = target
        values["expectedTakeRequests"] = Double(permit.mask.expectedCount)
        values["actualTakeRequests"] = Double(a2EmissionPrimaryRequests + peer.takeRequestCount)
        capture.recordTakeEvaluation(.init(mode: capture.takeTagMode,
            reason: permit.mask == .off ? "sharedEarlyNoSendAdmitted" : "sharedEarlyExpectedRequestsComplete", values: values))
    }
    private func sendDualA2OpticalTake(_ capture: A2OpticalCapture, photoID: Int64, callbackHost: Double,
                                      cameraReadbackValid: Bool, anchor: A2TakeAnchor,
                                      preparationValues: [String: Double],
        preparedTiming: (origin: Double, target: Double)? = nil,
        finalAdmission: (Double, Double) -> Bool) {
        if capture.ordinaryDualProfileEnabled && preparedTiming == nil {
            capture.cancel("Ordinary dual requires prepared origin and target; no Take requested"); return
        }
        if preparedTiming == nil { capture.enterTakeSender(at: CaptureTiming.now) }
        // One main-actor turn, no await. Radio writes are still NOT atomic.
        // A scoped pre-entry caller keeps its original target through both admissions.
        let origin = preparedTiming?.origin ?? CaptureTiming.now
        let target = preparedTiming?.target ?? (origin + 0.078)
        recordA2ExactTagConsensusPreflight(capture, at: origin, targetHost: target)
        guard finalAdmission(origin, target) else {
            capture.cancel("Actual-target final camera admission rejected; no Take requested"); return
        }
        let adapter = a2OpticalTakeAdapterEvaluation(capture, anchor: anchor, at: origin, targetHost: target)
        guard anchor == .preAPI, capture.entrySource == .ordinary, !capture.referenceOnly,
              central?.state == .poweredOn, capture.takeTagMode == .projectedDevicePlus78, capture.healthy,
              origin >= callbackHost, origin - callbackHost < 0.040, capture.dualGroupOriginEligible(at: origin),
              adapter.reason == "adapterReady", let peer = a2SecondaryPeer,
              let primaryID = ordinaryA2DeviceID, let radio, let endpoint = a2AuthEndpoint,
              a2OpticalCaptureCurrent(capture, targetHost: target) else {
            capture.cancel("Two-A2 preflight failed: " + adapter.reason); return
        }
        // A copy exercises the identical primary decision without consuming its
        // one-shot permit. Neither preflight retains a payload for later reuse.
        var probe = a2OfficialTransport
        let primaryPreflight = probe.takeOnceDecision(generation: connectionGeneration, callbackHost: callbackHost,
            now: origin, foreground: UIApplication.shared.applicationState == .active,
            canSend: radio.canSendWriteWithoutResponse, maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse),
            mode: capture.takeTagMode, targetHost: target, ordinaryPermit: a2PrimaryShotPermit)
        guard primaryPreflight.payload != nil,
              let peerPreparation = peer.takePreflight(commonTargetHost: target, at: origin),
              capture.claimTake(photoID: photoID, callbackHost: callbackHost, now: origin,
                  foreground: UIApplication.shared.applicationState == .active, cameraReadbackValid: cameraReadbackValid),
              capture.beginDualTake(originHost: origin, targetHost: target) else {
            capture.cancel("Two-A2 preflight/gate rejected; no Take requested"); return
        }
        // Every exit after group admission publishes the memory receipt, including
        // the irreversible one-write/zero-photo outcome. No I/O queue submission
        // or journal work is inserted between the two peripheral writes.
        var primaryShadow: (payload: Data, query: Double, requested: Double, returned: Double)?
        var primaryClockObservation: A2TakeProjectionObservation?
        defer {
            if let primaryClockObservation {
                a2TakeProjectionEvidence = .init(runID: capture.runID, primary: primaryClockObservation,
                    secondary: peer.takeProjectionObservation)
            }
            capture.publishDualTakeReceipt()
            // Partial sends belong in the all-attempt ledger too. Publish only
            // actual write requests, after the complete radio critical section.
            for receipt in capture.dualTakeEvidence?.devices ?? [] where receipt.sent {
                if let sentHost = receipt.requestedHost, let endedHost = receipt.returnedHost {
                    CaptureAttemptJournal.shared.record(.bleWriteRequested, attempt: capture.attempt, sequenceID: receipt.connection,
                        host: sentHost, values: ["groupOriginHost": origin, "groupTargetHost": target, "writeReturnedHost": endedHost, "takeWrites": 1],
                        flags: ["success": true, "opticalSynchronizationVerified": false, "groupComplete": capture.takeSent],
                        labels: ["source": "a2DualTakePreAPI", "deviceID": receipt.deviceID.uuidString, "photoUniqueID": String(photoID)])
                }
            }
            if let write = primaryShadow {
                recordA2ClockShadow(.take, payload: write.payload, tagHost: write.query,
                    requestedHost: write.requested, returnedHost: write.returned, attempt: capture.attempt)
            }
        }
        let query = CaptureTiming.now
        let clockAtDecision = a2OfficialTransport.shadowClock
        let writesAtDecision = a2ClockWriteHistory
        guard !capture.ordinaryDualProfileEnabled || a2SelectedTargetCurrent(capture, at: query) else {
            capture.cancel("Selected common-target proof expired before A decision; no Take requested"); return
        }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        let takeScoped = a2OfficialTransport.continuousScope != nil
        let takeAuthority = a2OrdinaryWriteAuthority
        let takeFacts = takeScoped ? takeAuthority?.continuousTakeFacts(role:.primary,at:query) : nil
#endif
        let primary = a2OfficialTransport.takeOnceDecision(generation: connectionGeneration, callbackHost: callbackHost,
            now: query, foreground: UIApplication.shared.applicationState == .active,
            canSend: radio.canSendWriteWithoutResponse, maximumPayloadLength: radio.maximumWriteValueLength(for: .withoutResponse),
            mode: capture.takeTagMode, targetHost: target, ordinaryPermit: a2PrimaryShotPermit,
            beforeGenerate:{host in
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
                guard takeScoped else {return true}
                guard let authority=takeAuthority,host==query else {return false}
                return authority.continuousReserveTake(takeFacts,role:.primary,at:host)
#else
                return true
#endif
            })
        let preparedWrite=primary.payload.map { _ in a2PrepareOrdinaryWrite(.take,at:query) }
        defer {a2DiscardOrdinaryWrite(preparedWrite)}
        guard capture.healthy, a2OpticalCaptureCurrent(capture, targetHost: target), let payload = primary.payload else {
            a2DiscardOrdinaryWrite(preparedWrite)
            capture.recordDualDeviceTake(deviceID: primaryID, connection: connectionGeneration, evaluation: primary.evaluation,
                payload: nil, requestedHost: nil, returnedHost: nil)
            a2DiscardOrdinaryWrite(preparedWrite);capture.cancel("Two-A2 primary fresh decision rejected; no retry"); return
        }
        guard !capture.ordinaryDualProfileEnabled ||
              capture.selectedTargetPayloadMatches(payload, evaluation: primary.evaluation, primary: true) else {
            a2DiscardOrdinaryWrite(preparedWrite)
            capture.recordDualDeviceTake(deviceID: primaryID, connection: connectionGeneration,
                evaluation: .init(mode: capture.takeTagMode, reason: "selectedTagBinding", values: primary.evaluation.values),
                payload: nil, requestedHost: nil, returnedHost: nil)
            a2DiscardOrdinaryWrite(preparedWrite);capture.cancel("Two-A2 primary selected payload/tag binding rejected; no Take requested and no retry"); return
        }
        let ownerCurrent = capture.healthy && a2OpticalCaptureCurrent(capture, targetHost: target) &&
            (!capture.ordinaryDualProfileEnabled || a2SelectedTargetCurrent(capture, at: CaptureTiming.now))
        let requested = CaptureTiming.now
        guard ownerCurrent, requested.isFinite, requested >= query, requested < target,
              requested >= callbackHost, requested - callbackHost < 0.040,
              requested < capture.deadlineHost - 1,
              UIApplication.shared.applicationState == .active, central?.state == .poweredOn, radio === self.radio,
              endpoint === a2AuthEndpoint, radio.state == .connected,
              radio.canSendWriteWithoutResponse,
              radio.maximumWriteValueLength(for: .withoutResponse) >= payload.count else {
            a2DiscardOrdinaryWrite(preparedWrite)
            capture.recordDualDeviceTake(deviceID: primaryID, connection: connectionGeneration,
                evaluation: .init(mode: capture.takeTagMode, reason: "primaryImmediateWriteGuardRejected",
                    values: ["groupTargetHost": target, "writeCheckHost": requested]),
                payload: nil, requestedHost: nil, returnedHost: nil)
            a2DiscardOrdinaryWrite(preparedWrite);capture.cancel("Two-A2 primary immediate write guard rejected; no Take requested and no retry"); return
        }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
        var continuousBindingAfterRequest:A2OrdinaryDualRunBinding?
#endif
        var ordinaryRequestRejection="Ordinary primary write authority rejected; no retry"
        guard let preparedWrite,a2RequestOrdinaryWrite(preparedWrite,at:CaptureTiming.now,willRequest:{
            guard capture.healthy else {
                ordinaryRequestRejection=capture.failureReason.map { "Current capture rejected before primary request: " + $0 + "; no retry" } ?? "Current capture authority/cancellation evidence unavailable before primary request; no retry"
                return false
            }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if self.a2OfficialTransport.continuousOwnerGoverned {
                guard self.ordinaryDualBindingCurrent(capture),var copy=self.a2OrdinaryDualRunBinding,
                      copy.recordPrimaryRequest(runID:capture.runID,connection:self.connectionGeneration),
                      let permit=self.a2PrimaryShotPermit,
                      self.a2OfficialTransport.recordOrdinaryTakeRequest(permit,at:requested) else {return false}
                continuousBindingAfterRequest=copy;return true
            }
#endif
            if capture.ordinaryDualConsensusPreparationEnabled {
                guard self.ordinaryDualBindingCurrent(capture),
                      self.a2OrdinaryDualRunBinding?.recordPrimaryRequest(runID: capture.runID, connection: self.connectionGeneration) == true else {
                    ordinaryRequestRejection="Ordinary dual primary request identity/counter rejected; no retry"; return false
                }
            }
            if let permit = self.a2PrimaryShotPermit {
                guard self.a2OfficialTransport.recordOrdinaryTakeRequest(permit, at: requested) else {
                    ordinaryRequestRejection="Ordinary session primary request replay rejected; no retry"; return false
                }
                self.a2OrdinaryPrimaryRequests += 1
            }
            return true
        },sink:{
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if self.a2OfficialTransport.continuousOwnerGoverned,let permit=self.a2PrimaryShotPermit {
                self.a2OrdinaryDualRunBinding=continuousBindingAfterRequest
                self.a2OfficialTransport.continuousObserveActualTakeRequest(permit,at:CaptureTiming.now)
                self.a2OrdinaryPrimaryRequests+=1
            }
#endif
            radio.writeValue(payload, for: endpoint, type: .withoutResponse)
        }) else {a2DiscardOrdinaryWrite(preparedWrite);capture.cancel(ordinaryRequestRejection);return}
        let returned = CaptureTiming.now
        primaryClockObservation = .init(queryHost: query, evaluation: primary.evaluation,
            clock: .init(deviceID: primaryID, connection: connectionGeneration, clock: clockAtDecision, writes: writesAtDecision))
        capture.recordDualDeviceTake(deviceID: primaryID, connection: connectionGeneration, evaluation: primary.evaluation,
            payload: payload, requestedHost: requested, returnedHost: returned)
        primaryShadow = (payload, query, requested, returned)
        // The first write cannot be revoked if the second capacity/deadline or
        // generation changes. Record that partial result and never re-send it.
        guard capture.healthy, central?.state == .poweredOn, a2OpticalCaptureCurrent(capture, targetHost: target), UIApplication.shared.applicationState == .active else {
            a2DiscardOrdinaryWrite(preparedWrite);capture.cancel("2台のうち1台へ発光指示済みです。条件が失効したため撮影せず、再送しません"); return
        }
        let second: A2DualPeer.TakeReceipt
        if capture.ordinaryDualConsensusPreparationEnabled {
            second = peer.writeTakeOnce(peerPreparation, at: CaptureTiming.now,
                ordinaryRunID: capture.runID, expectedDeviceID: peer.deviceID, expectedGeneration: peer.generation,
                cameraReadbackHost: callbackHost, expectedTargetTag: capture.selectedSecondaryTargetTag, ordinaryCurrent: {
                    capture.healthy && self.ordinaryDualBindingCurrent(capture) &&
                        self.a2OrdinaryDualRunBinding?.primaryRequests == 1 &&
                        self.a2OpticalCaptureCurrent(capture, targetHost: target) &&
                        self.a2SelectedTargetCurrent(capture, at: CaptureTiming.now)
                })
        } else { second = peer.writeTakeOnce(peerPreparation, at: CaptureTiming.now) }
        var secondaryValues = ["groupOriginHost": origin, "groupTargetHost": target]
        secondaryValues["cameraReadbackHost"] = callbackHost
        secondaryValues["readbackAgeAtWriteMs"] = second.requestedHost.map { ($0 - callbackHost) * 1000 }
        secondaryValues["writeRequestedHost"] = second.requestedHost
        secondaryValues["writeReturnedHost"] = second.returnedHost
        let secondaryEvaluation = A2TakeTagEvaluation(mode: .projectedDevicePlus78, reason: second.reason, values: secondaryValues)
        capture.recordDualDeviceTake(deviceID: peer.deviceID, connection: second.generation, evaluation: secondaryEvaluation,
            payload: second.sent ? second.payload : nil, requestedHost: second.requestedHost, returnedHost: second.returnedHost)
        guard second.sent, second.payload != nil, let secondaryRequested = second.requestedHost,
              let secondaryReturned = second.returnedHost, capture.healthy else {
            a2DiscardOrdinaryWrite(preparedWrite);capture.cancel("2台のうち1台へ発光指示済みです。2台目の指示を確認できず撮影を中止しました。再送しません"); return
        }
        var values = primary.evaluation.values.merging(preparationValues) { _, new in new }
        values["groupOriginHost"] = origin; values["groupTargetHost"] = target; values["dualTakeWriteRequests"] = 2
        values["secondaryWriteRequestedHost"] = secondaryRequested
        values["secondaryWriteReturnedHost"] = secondaryReturned
        capture.recordTakeEvaluation(.init(mode: capture.takeTagMode, reason: "dualWritesRequested", values: values),
            requestedHost: requested, returnedHost: returned)
        capture.sentTake(payload: payload, at: requested)

    }
    // Passive copies only: estimation and journal work run off the BLE/camera path.
    // Times bracket writeValue, not HCI transmission or exposure. Join Take to
    // existing API/photo timestamps by attemptID; never mutate retired evidence.
    private func recordA2ClockShadow(_ command: A2ClockProjectionRecorder.Command, payload: Data,
                                    tagHost: Double, requestedHost: Double, returnedHost: Double,
                                    attempt: UUID? = nil) {
        guard connectionRoute == .a2StagedDiagnostic,
              a2OfficialTransport.generation == connectionGeneration else { return }
        let projection = a2OfficialTransport.shadowClock, generation = connectionGeneration
        let write = A2ClockProjectionRecorder.Write(command: command, payload: payload,
            tagHost: tagHost, requestedHost: requestedHost, returnedHost: returnedHost)
        a2ClockShadowRecorder.submit(projection, write: write) { snapshot in
            CaptureAttemptJournal.shared.record(.timingEvidence, attempt: attempt, sequenceID: generation,
                host: requestedHost, values: snapshot.values, flags: snapshot.flags,
                labels: ["source": "a2ClockShadow" + command.rawValue, "reason": snapshot.status.rawValue,
                    "timeDomain": "host-monotonic", "timeUnit": "seconds"])
        }
    }
    private func recordA2OfficialTransportSummary() {
        let stats = a2OfficialTransport.statistics
        connectionReceipt("a2OfficialProbeStopped_" + (a2OfficialTransport.stop?.rawValue ?? "unknown"),
            flags: ["opticalSynchronizationVerified": false], extraValues: [
                "numericNotifications": Double(stats.numericNotifications),
                "rejectedNotifications": Double(stats.rejectedNotifications),
                "regressingDeviceValues": Double(stats.regressingDeviceValues),
                "replacedPendingResponses": Double(stats.replacedPendingResponses),
                "expiredResponses": Double(stats.expiredResponses),
                "syncWrites": Double(stats.syncWrites), "timeWrites": Double(stats.timeWrites), "takeWrites": Double(stats.takeWrites),
                "initialTimeWrites": Double(stats.initialTimeWrites),
                "notificationsCoalescedIntoInitialTime": Double(stats.notificationsCoalescedIntoInitialTime),
                "backpressureObservations": Double(stats.backpressureObservations),
                "a2ClockShadowDropped": Double(a2ClockShadowRecorder.droppedCount)])
    }
    private func sendA2DiagnosticAuthentication(_ peripheral: CBPeripheral) -> Bool {
        guard peripheral === radio, connectionRoute == .a2StagedDiagnostic, a2Probe.phase == .observing,
              let endpoint = a2AuthEndpoint, peripheral.canSendWriteWithoutResponse,
              let payload = FlashWire.authenticate(code: code) else {
            connectionReceipt("a2AuthenticationNotSent")
            fail("A2の認証観測を開始できませんでした"); return false
        }
        let requestHost = CaptureTiming.now
        guard a2Authentication.markAuthenticationRequest(host: requestHost, connection: connectionGeneration) else {
            connectionReceipt("a2DuplicateAuthenticationSuppressed"); return false
        }
        // Reuse the existing product handshake once; never persist code/token.
        // This does not mark connected, unlock Test or change remembered settings.
        peripheral.writeValue(payload, for: endpoint, type: .withoutResponse)
        connectionReceipt("a2AuthenticationWriteRequested", uuid: "FFF1", count: payload.count,
            extraValues: ["authRequestHost": requestHost])
        return true
    }
    private func sendA2DiagnosticSync(_ peripheral: CBPeripheral) {
        guard a2DiagnosticPlan == .authenticationAndSync, peripheral === radio,
              connectionRoute == .a2StagedDiagnostic, a2Probe.phase == .observing,
              let endpoint = a2AuthEndpoint, peripheral.canSendWriteWithoutResponse else {
            connectionReceipt("a2DiagnosticSyncNotSent"); return
        }
        peripheral.writeValue(FlashWire.clock("Sync"), for: endpoint, type: .withoutResponse)
        connectionReceipt("a2DiagnosticSyncWriteRequested", uuid: "FFF1")
    }
}

// Only the diagnostic launch uses this transport callback queue. It snapshots
// callback data and time before enqueueing existing state/UI handling on main.
// It never accesses the owner's mutable state on the Bluetooth callback queue.
private final class FlashCallbackProxy: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    weak var owner: ExternalFlash?
    init(owner:ExternalFlash) { self.owner = owner }
    private func deliver(_ action:@escaping (ExternalFlash)->Void) {
        DispatchQueue.main.async { [weak self] in if let owner = self?.owner { action(owner) } }
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager) {
        deliver { $0.centralManagerDidUpdateState(central) }
    }
    func centralManager(_ central:CBCentralManager,didDiscover peripheral:CBPeripheral,advertisementData:[String:Any],rssi RSSI:NSNumber) {
        deliver { $0.centralManager(central,didDiscover:peripheral,advertisementData:advertisementData,rssi:RSSI) }
    }
    func centralManager(_ central:CBCentralManager,didConnect peripheral:CBPeripheral) {
        deliver { $0.centralManager(central,didConnect:peripheral) }
    }
    func centralManager(_ central:CBCentralManager,didFailToConnect peripheral:CBPeripheral,error:Error?) {
        deliver { $0.centralManager(central,didFailToConnect:peripheral,error:error) }
    }
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral peripheral:CBPeripheral,error:Error?) {
        deliver { $0.centralManager(central,didDisconnectPeripheral:peripheral,error:error) }
    }
    func peripheral(_ peripheral:CBPeripheral,didDiscoverServices error:Error?) {
        deliver { $0.peripheral(peripheral,didDiscoverServices:error) }
    }
    func peripheralDidUpdateName(_ peripheral:CBPeripheral) {
        deliver { $0.peripheralDidUpdateName(peripheral) }
    }
    func peripheral(_ peripheral:CBPeripheral,didDiscoverCharacteristicsFor service:CBService,error:Error?) {
        deliver { $0.peripheral(peripheral,didDiscoverCharacteristicsFor:service,error:error) }
    }
    func peripheral(_ peripheral:CBPeripheral,didUpdateNotificationStateFor characteristic:CBCharacteristic,error:Error?) {
        deliver { $0.peripheral(peripheral,didUpdateNotificationStateFor:characteristic,error:error) }
    }
    func peripheralIsReady(toSendWriteWithoutResponse peripheral:CBPeripheral) {
        deliver { $0.peripheralIsReady(toSendWriteWithoutResponse:peripheral) }
    }
    func peripheral(_ peripheral:CBPeripheral,didUpdateValueFor characteristic:CBCharacteristic,error:Error?) {
        let received = CaptureTiming.now, uuid = characteristic.uuid, data = characteristic.value
        let notifying = characteristic.isNotifying
        deliver { $0.handleRadioValue(peripheral,uuid:uuid,data:data,error:error,receivedHost:received,isNotifying:notifying) }
    }
    func peripheral(_ peripheral:CBPeripheral,didWriteValueFor characteristic:CBCharacteristic,error:Error?) {
        let received = CaptureTiming.now, uuid = characteristic.uuid
        deliver { $0.handleRadioWrite(peripheral,uuid:uuid,error:error,receivedHost:received) }
    }
}

// A2 bounded-run receipt bridge. Its connection and run tokens never change.
// The callback queue reads only callback arguments and immutable token values;
// every owner state access, generation check, lifecycle action and write is main.
fileprivate enum A2CallbackRun: Equatable { case clock(UUID), optical(UUID), ordinarySession(UUID) }
fileprivate struct A2ClockValueSnapshot {
    let receivedHost: Double
    let characteristic: CBCharacteristic // Identity only after the queue hop.
    let uuid: CBUUID
    let data: Data?
    let error: Error?
    let isNotifying: Bool
}
fileprivate final class A2ClockCallbackBridge: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private weak var owner: ExternalFlash?
    private let generation: UUID?
    private let run: A2CallbackRun?
    init(owner: ExternalFlash, generation: UUID? = nil, run: A2CallbackRun? = nil) {
        self.owner = owner; self.generation = generation; self.run = run
    }
    private func deliver(_ central: CBCentralManager, _ action: @escaping (ExternalFlash) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let owner = self.owner,
                  owner.acceptsA2ClockCallback(self, central: central) else { return }
            action(owner)
        }
    }
    private func deliver(_ peripheral: CBPeripheral, _ action: @escaping (ExternalFlash) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let owner = self.owner, let generation = self.generation,
                  owner.acceptsA2ClockCallback(self, peripheral: peripheral, generation: generation, run: self.run) else { return }
            action(owner)
        }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        deliver(central) { $0.centralManagerDidUpdateState(central) }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        deliver(central) { $0.centralManager(central, didDiscover: peripheral, advertisementData: advertisementData, rssi: RSSI) }
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        deliver(central) { $0.centralManager(central, didConnect: peripheral) }
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        deliver(central) { $0.centralManager(central, didFailToConnect: peripheral, error: error) }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        deliver(central) { $0.centralManager(central, didDisconnectPeripheral: peripheral, error: error) }
    }
    func peripheralDidUpdateName(_ peripheral: CBPeripheral) {
        deliver(peripheral) { $0.peripheralDidUpdateName(peripheral) }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        deliver(peripheral) { $0.peripheral(peripheral, didDiscoverServices: error) }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        deliver(peripheral) { $0.peripheral(peripheral, didDiscoverCharacteristicsFor: service, error: error) }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        deliver(peripheral) { $0.peripheral(peripheral, didUpdateNotificationStateFor: characteristic, error: error) }
    }
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        deliver(peripheral) { $0.peripheral(peripheral, didModifyServices: invalidatedServices) }
    }
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        deliver(peripheral) { $0.peripheralIsReady(toSendWriteWithoutResponse: peripheral) }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let receivedHost = CaptureTiming.now
        let snapshot = A2ClockValueSnapshot(receivedHost: receivedHost, characteristic: characteristic,
            uuid: characteristic.uuid, data: characteristic.value.map { Data($0) }, error: error,
            isNotifying: characteristic.isNotifying)
        deliver(peripheral) { $0.handleA2ClockSnapshot(peripheral, snapshot: snapshot) }
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        let receivedHost = CaptureTiming.now, uuid = characteristic.uuid
        deliver(peripheral) { $0.handleRadioWrite(peripheral, uuid: uuid, error: error, receivedHost: receivedHost) }
    }
}
