import Foundation
@preconcurrency import CoreBluetooth
import UIKit

enum A2GroupNormalRouteState {
    case legacy
    case invalid(String)
    case group(A2GroupSelection)
}
enum A2GroupExternalError: Error, LocalizedError {
    case invalidSelection, requestChanged, legacyCameraBusy, legacyRetirementUnverified, groupClockUnavailable
    case settingsUnacknowledged, cancelled, deadline, existingGroup
    var errorDescription:String? {
        switch self {
        case .invalidSelection:return "多灯の選択記録が一致しません。選択し直してください。"
        case .requestChanged:return "撮影条件または多灯の選択が変わりました。"
        case .legacyCameraBusy:return "前の撮影・保存・設定復帰がまだ終わっていません。"
        case .legacyRetirementUnverified:return "以前のフラッシュ接続の終了を確認できません。追加送信はしていません。"
        case .groupClockUnavailable:return "選択した全フラッシュの時計準備が完了しませんでした。"
        case .settingsUnacknowledged:return "選択した全フラッシュの設定応答を確認できません。"
        case .cancelled:return "多灯撮影を中止しました。"
        case .deadline:return "撮影準備の期限が切れました。"
        case .existingGroup:return "前の多灯撮影の終了確認が必要です。"
        }
    }
}

// CM supplies actual old capture/registry/API/restoration observations. N's own
// current exclusive configuration owner is permitted; a legacy capture is not.
// No default implementation or caller-supplied positive Bool exists.
@MainActor protocol A2GroupLegacyCameraPort:AnyObject {
    var evidenceReference:String {get}
    func legacyCaptureWorkClear(at host:Double)->Bool
    // Exact synchronous known-mutation scope owned by the real CM workflow.
    // It must validate that owner, execute this closure once, and return whether
    // it actually did so; no default positive implementation exists.
    func performLegacyRadioRetirement(_ operation:()->Void)->Bool
    // Stronger terminal observation includes this N run's actual acquisition,
    // original store, restoration and capture-registry retirement.
    func groupCaptureWorkClear(runID:UUID,at host:Double)->Bool
}

// Physical ownership must outlive each logical photo. There is deliberately
// no adapter from the run-bound NormalCameraPort and no positive default.
// A future CM provider must read its actual exclusive owner/registry state;
// its own N photo may be active while all legacy work remains excluded.
struct A2GroupWarmPhysicalCameraObservation:Equatable,Sendable {
    let observationID:UUID,physicalSessionID:UUID,selectionID:UUID,cameraOwnerID:UUID
    let cameraEpoch:QualifiedEpoch,deviceIdentity:String,formatKey:String
    let requestedHost:Double,sampledHost:Double,completedHost:Double,decisionHost:Double
    let exclusiveCameraOwnerCurrent:Bool,legacyCameraWorkClear:Bool,legacyRegistryClear:Bool
    var complete:Bool {
        [requestedHost,sampledHost,completedHost,decisionHost].allSatisfy({$0.isFinite}) && requestedHost>=0 &&
            requestedHost<=sampledHost && sampledHost<=completedHost && completedHost<=decisionHost &&
            !deviceIdentity.isEmpty && !formatKey.isEmpty && exclusiveCameraOwnerCurrent && legacyCameraWorkClear && legacyRegistryClear
    }
}
struct A2GroupWarmPhysicalCameraRetirement:Equatable,Sendable {
    let observationID:UUID,physicalSessionID:UUID,selectionID:UUID,cameraOwnerID:UUID
    let cameraEpoch:QualifiedEpoch,deviceIdentity:String,formatKey:String
    let requestedHost:Double,sampledHost:Double,completedHost:Double,decisionHost:Double
    let logicalCaptureWorkClear:Bool,cameraRestored:Bool,captureRegistryRetired:Bool
    var complete:Bool {
        [requestedHost,sampledHost,completedHost,decisionHost].allSatisfy({$0.isFinite}) && requestedHost>=0 &&
            requestedHost<=sampledHost && sampledHost<=completedHost && completedHost<=decisionHost &&
            !deviceIdentity.isEmpty && !formatKey.isEmpty && logicalCaptureWorkClear && cameraRestored && captureRegistryRetired
    }
}
@MainActor protocol A2GroupWarmPhysicalCameraPort:AnyObject {
    var physicalSessionID:UUID {get}
    var selectionID:UUID {get}
    var cameraOwnerID:UUID {get}
    var cameraEpoch:QualifiedEpoch {get}
    var evidenceReference:String {get}
    func observePhysicalOwnership(at host:Double)->A2GroupWarmPhysicalCameraObservation?
    func observePhysicalOwnershipResult(at host:Double)->Result<A2GroupWarmPhysicalCameraObservation,A2GroupWarmPhysicalObservationFailure>
    func performLegacyRadioRetirement(_ operation:()->Void)->Bool
    func observePhysicalRetirement(at host:Double)->A2GroupWarmPhysicalCameraRetirement?
}
// Compatibility preserves the existing single Optional observation call.
// A conformer without the diagnosed path supplies explicit unavailable metadata,
// never a fabricated clause or positive authority. The live CM port overrides it.
extension A2GroupWarmPhysicalCameraPort {
    func observePhysicalOwnershipResult(at host:Double)->Result<A2GroupWarmPhysicalCameraObservation,A2GroupWarmPhysicalObservationFailure> {
        if let value=observePhysicalOwnership(at:host) {return .success(value)}
        return .failure(.unavailable(at:host))
    }
}
@MainActor protocol A2GroupExternalRetirementEvidence:AnyObject {
    var retired:Bool {get}
    var lastObservation:A2GroupLegacyExternalObservation? {get}
}
enum A2GroupWarmPhysicalRetirementResult:Equatable,Sendable {
    case retired(UUID)
    case pending(UUID,String)
    case blocked(String)
}
// Historical metadata from a real, effectful External retirement call. This
// value is not retirement authority and has no decoding-to-authority path.
struct A2GroupWarmRetirementObservation:Equatable,Sendable {
    let observationID:UUID,sequence:Int
    let physicalSessionID:UUID,selectionID:UUID,cameraOwnerID:UUID
    let cameraEpoch:QualifiedEpoch,observedHost:Double
    let result:A2GroupWarmPhysicalRetirementResult
}

struct A2GroupLegacyExternalObservation:Sendable {
    let observationID:UUID,observedHost:Double
    let writerReferencesClear:Bool,localCaptureClear:Bool
    let primaryRetirementCount:Int,pairRetirementCount:Int
    let allOwnedLinksObservedDisconnected:Bool,allPriorAuthoritiesKnownClosed:Bool
    let obstruction:String?
    var complete:Bool {
        observedHost.isFinite && observedHost>=0 && writerReferencesClear && localCaptureClear &&
            allOwnedLinksObservedDisconnected && allPriorAuthoritiesKnownClosed && obstruction==nil
    }
}

// Exact retired primary objects, retained independently from mutable
// ExternalFlash.radio/connectionGeneration. This observer never connects,
// writes, subscribes, or equates cancelPeripheralConnection with disconnection.
final class A2GroupLegacyPrimaryWitness:NSObject,CBCentralManagerDelegate,CBPeripheralDelegate,@unchecked Sendable {
    let deviceID:UUID,generation:UUID
    private let central:CBCentralManager,peripheral:CBPeripheral
    private let connectRequestObserved:Bool,didConnectObserved:Bool
    private(set) var disconnectedHost:Double?,source:String?
    init?(central:CBCentralManager,peripheral:CBPeripheral,generation:UUID,connectRequestObserved:Bool,didConnectObserved:Bool) {
        guard peripheral.identifier != UUID(uuidString:"00000000-0000-0000-0000-000000000000") else{return nil}
        self.central=central;self.peripheral=peripheral;deviceID=peripheral.identifier;self.generation=generation
        self.connectRequestObserved=connectRequestObserved
        self.didConnectObserved=didConnectObserved
        super.init()
        if !connectRequestObserved && !self.didConnectObserved && peripheral.state == .disconnected {
            disconnectedHost=CaptureTiming.now;source="exactOwnedContextNoConnectRequest"
        }
        central.delegate=self;peripheral.delegate=self
        refreshObservedState()
    }
    func refreshObservedState() {
        dispatchPrecondition(condition:.onQueue(.main))
        guard disconnectedHost==nil,didConnectObserved,peripheral.state == .disconnected else{return}
        disconnectedHost=CaptureTiming.now;source="actualOwnedPeripheralStateDisconnected"
    }
    var observedDisconnected:Bool {refreshObservedState();return disconnectedHost != nil}
    var evidence:[String:Any] {
        refreshObservedState()
        return ["deviceID":deviceID.uuidString,"generation":generation.uuidString,"connectRequestObserved":connectRequestObserved,
            "didConnectObserved":didConnectObserved,"disconnectedHost":disconnectedHost as Any? ?? NSNull(),
            "source":source as Any? ?? NSNull(),"writerAuthority":false]
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager) {}
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral peripheral:CBPeripheral,error:Error?) {
        let callback=CaptureTiming.now
        DispatchQueue.main.async { [weak self] in
            guard let self,self.central===central,self.peripheral===peripheral,
                  peripheral.identifier==self.deviceID,peripheral.state == .disconnected else{return}
            self.disconnectedHost=callback;self.source="actualOwnedDidDisconnectCallback"
        }
    }
    func centralManager(_ central:CBCentralManager,didFailToConnect peripheral:CBPeripheral,error:Error?) {
        let callback=CaptureTiming.now
        DispatchQueue.main.async { [weak self] in
            guard let self,self.central===central,self.peripheral===peripheral,
                  peripheral.identifier==self.deviceID,!self.didConnectObserved,
                  self.connectRequestObserved,peripheral.state == .disconnected else{return}
            self.disconnectedHost=callback;self.source="actualOwnedDidFailToConnectCallback"
        }
    }
}

@MainActor final class A2GroupExternalLegacyContract:A2GroupLegacyRetirementContract,A2GroupExternalRetirementEvidence {
    private weak var flash:ExternalFlash?
    private let camera:any A2GroupLegacyCameraPort
    private let selection:A2GroupSelection,runID:UUID
    private var scope:A2GroupLegacyRetirementScope?
    private(set) var retired=false
    private(set) var lastObservation:A2GroupLegacyExternalObservation?
    init(flash:ExternalFlash,camera:any A2GroupLegacyCameraPort,selection:A2GroupSelection,runID:UUID) {
        self.flash=flash;self.camera=camera;self.selection=selection;self.runID=runID
    }
    func performAfterRetirement(selection:A2GroupSelection,at host:Double,
                                claim:(A2GroupLegacyRetirementScope)->Bool)->Bool {
        guard scope==nil,self.selection==selection,let flash,
              flash.nGroupRequestCurrent(runID:runID,selection:selection),
              !camera.evidenceReference.isEmpty,camera.evidenceReference.utf8.count<=1024,
              camera.legacyCaptureWorkClear(at:host) else{return false}
        let observed=flash.nLegacyRetirementObservation(at:host);lastObservation=observed
        guard observed.complete else{return false}
        let value=A2GroupLegacyRetirementScope(claimID:UUID(),selectionID:selection.selectionID,
            selectedDeviceIDs:selection.deviceIDs,checkedHost:host,expiresHost:host+120,
            evidenceReference:"legacy-radio:\(observed.observationID.uuidString);camera:\(camera.evidenceReference)")
        scope=value
        return claim(value)
    }
    func isCurrent(_ value:A2GroupLegacyRetirementScope,selection:A2GroupSelection,at host:Double)->Bool {
        guard !retired,let scope,value.claimID==scope.claimID,value.selectionID==scope.selectionID,
              value.selectedDeviceIDs==scope.selectedDeviceIDs,self.selection==selection,
              host.isFinite,host>=scope.checkedHost,host<scope.expiresHost,let flash,
              flash.nGroupRequestCurrent(runID:runID,selection:selection),
              camera.legacyCaptureWorkClear(at:host) else{return false}
        let observed=flash.nLegacyRetirementObservation(at:host);lastObservation=observed
        return observed.complete
    }
    func groupRetired(_ scope:A2GroupLegacyRetirementScope,observations:[A2GroupPeripheralLaneState.Disconnection]) {
        guard self.scope?.claimID==scope.claimID,observations.count==selection.expectedCount,
              Set(observations.map(\.role))==selection.roleSet,
              observations.allSatisfy({o in selection.peers[o.role].deviceID==o.deviceID}) else{return}
        retired=true
    }
}

// One invocation's descriptive values, never a cached currentness permit.
// Missing keys/values mean unreached; hosts are encoded only at terminal time.
struct A2GroupWarmPhysicalCurrentTerms:Encodable,Sendable {
    let requestedHost:Double,leaf:String,reached:[String:Bool]
    private enum CodingKeys:String,CodingKey {case requestedHost,leaf,reached}
    func encode(to encoder:Encoder)throws {
        var c=encoder.container(keyedBy:CodingKeys.self)
        try c.encode(A2GroupAdmissionNumber(raw:requestedHost),forKey:.requestedHost)
        try c.encode(leaf,forKey:.leaf);try c.encode(reached,forKey:.reached)
    }
}
struct A2GroupRootCurrentObservation:Encodable,Sendable {
    let requestedHost:Double,leaf:String,providerCallCount:Int,reached:[String:Bool]
    let physicalBefore:A2GroupWarmPhysicalCurrentTerms?,physicalAfter:A2GroupWarmPhysicalCurrentTerms?
    let cameraObservation:A2GroupWarmPhysicalCameraObservation?,cameraFailure:A2GroupWarmPhysicalObservationFailure?
    let cameraLeaf:String?,cameraReached:[String:Bool]?,legacyComplete:Bool?,legacyObstruction:String?
    private struct Encoded:Encodable {
        let requestedHost:A2GroupAdmissionNumber,leaf:String,providerCallCount:Int,reached:[String:Bool]
        let physicalBefore:A2GroupWarmPhysicalCurrentTerms?,physicalAfter:A2GroupWarmPhysicalCurrentTerms?
        let cameraObservation:A2GroupRootCameraMetadata?,cameraFailure:A2GroupRootCameraFailureMetadata?
        let cameraLeaf:String?,cameraReached:[String:Bool]?,legacyComplete:Bool?,legacyObstruction:String?
        let providerCallCountMeaning="direct camera observePhysicalOwnershipResult calls in this evaluation; not inferred hardware queue entries"
        let absentMeaning="unreached or unavailable as identified by leaf and reached terms; never false or zero substituted"
    }
    func encode(to encoder:Encoder)throws {
        try Encoded(requestedHost:.init(raw:requestedHost),leaf:leaf,providerCallCount:providerCallCount,reached:reached,
            physicalBefore:physicalBefore,physicalAfter:physicalAfter,
            cameraObservation:cameraObservation.map(A2GroupRootCameraMetadata.init),
            cameraFailure:cameraFailure.map(A2GroupRootCameraFailureMetadata.init),cameraLeaf:cameraLeaf,cameraReached:cameraReached,
            legacyComplete:legacyComplete,legacyObstruction:legacyObstruction).encode(to:encoder)
    }
}
// These views are built only from the already-captured values during encoding.
// They perform no provider, hardware, clock, UUID or observer operation.
private struct A2GroupRootEpochMetadata:Encodable {
    let configuration:UUID,session:UUID,device:UUID
    init(_ value:QualifiedEpoch){configuration=value.configuration;session=value.session;device=value.device}
}
private struct A2GroupRootCameraMetadata:Encodable {
    let observationID:UUID,physicalSessionID:UUID,selectionID:UUID,cameraOwnerID:UUID
    let cameraEpoch:A2GroupRootEpochMetadata,deviceIdentity:String,formatKey:String
    let requestedHost:A2GroupAdmissionNumber,sampledHost:A2GroupAdmissionNumber,completedHost:A2GroupAdmissionNumber,decisionHost:A2GroupAdmissionNumber
    let exclusiveCameraOwnerCurrent:Bool,legacyCameraWorkClear:Bool,legacyRegistryClear:Bool
    init(_ value:A2GroupWarmPhysicalCameraObservation){
        observationID=value.observationID;physicalSessionID=value.physicalSessionID;selectionID=value.selectionID;cameraOwnerID=value.cameraOwnerID
        cameraEpoch = .init(value.cameraEpoch);deviceIdentity=value.deviceIdentity;formatKey=value.formatKey
        requestedHost = .init(raw:value.requestedHost);sampledHost = .init(raw:value.sampledHost)
        completedHost = .init(raw:value.completedHost);decisionHost = .init(raw:value.decisionHost)
        exclusiveCameraOwnerCurrent=value.exclusiveCameraOwnerCurrent;legacyCameraWorkClear=value.legacyCameraWorkClear;legacyRegistryClear=value.legacyRegistryClear
    }
}
private struct A2GroupRootCameraBindingMetadata:Encodable {
    let physicalSessionID:UUID,selectionID:UUID,cameraOwnerID:UUID,cameraEpoch:A2GroupRootEpochMetadata,deviceIdentity:String,formatKey:String
    init(_ value:A2GroupWarmPhysicalObservationBinding){
        physicalSessionID=value.physicalSessionID;selectionID=value.selectionID;cameraOwnerID=value.cameraOwnerID
        cameraEpoch = .init(value.cameraEpoch);deviceIdentity=value.deviceIdentity;formatKey=value.formatKey
    }
}
private struct A2GroupRootMainMetadata:Encodable {
    let legacyTerms:[Bool?],registryClear:Bool,ownerCurrent:Bool,logicalClear:Bool,restored:Bool,registryRetired:Bool
    init(_ value:A2GroupWarmPhysicalMainDiagnostic){
        legacyTerms=value.legacyTerms;registryClear=value.registryClear;ownerCurrent=value.ownerCurrent
        logicalClear=value.logicalClear;restored=value.restored;registryRetired=value.registryRetired
    }
}
private struct A2GroupRootCameraFactsMetadata:Encodable {
    let sampledHost:A2GroupAdmissionNumber?,actualApertureBits:UInt32?,savedApertureBits:UInt32?
    let sampleDeviceIdentity:String?,sampleFormatKey:String?,mainBefore:A2GroupRootMainMetadata?,mainAfter:A2GroupRootMainMetadata?
    let checks:[String:Bool]
    init(_ value:A2GroupWarmPhysicalDiagnosticFacts){
        sampledHost=value.sampledHost.map{.init(raw:$0)};actualApertureBits=value.actualApertureBits;savedApertureBits=value.savedApertureBits
        sampleDeviceIdentity=value.sampleDeviceIdentity;sampleFormatKey=value.sampleFormatKey
        mainBefore=value.mainBefore.map(A2GroupRootMainMetadata.init);mainAfter=value.mainAfter.map(A2GroupRootMainMetadata.init)
        checks=Dictionary(uniqueKeysWithValues:value.checks.map{($0.key.rawValue,$0.value)})
    }
}
private struct A2GroupRootCameraFailureMetadata:Encodable {
    let binding:A2GroupRootCameraBindingMetadata?,purpose:String,requestedHost:A2GroupAdmissionNumber
    let completedHost:A2GroupAdmissionNumber?,decisionHost:A2GroupAdmissionNumber?
    let stage:String,clause:String,facts:A2GroupRootCameraFactsMetadata
    init(_ value:A2GroupWarmPhysicalObservationFailure){
        binding=value.binding.map(A2GroupRootCameraBindingMetadata.init)
        purpose=value.purpose == .preparation ? "preparation":"retirement"
        requestedHost = .init(raw:value.requestedHost);completedHost=value.completedHost.map{.init(raw:$0)}
        decisionHost=value.decisionHost.map{.init(raw:$0)};stage=value.diagnostic.stage.rawValue;clause=value.diagnostic.clause.rawValue
        facts = .init(value.diagnostic.facts)
    }
}

// Separate physical-session contract. A changed logical context never rewrites
// its identity, camera owner or the original legacy retirement evidence.
@MainActor final class A2GroupWarmPhysicalContract:A2GroupLegacyRetirementContract,A2GroupExternalRetirementEvidence {
    let physicalSessionID:UUID,selection:A2GroupSelection
    let cameraEpoch:QualifiedEpoch
    private weak var flash:ExternalFlash?
    private let camera:any A2GroupWarmPhysicalCameraPort
    private var scope:A2GroupLegacyRetirementScope?
    private(set) var cameraOwnerID:UUID?
    private(set) var retired=false
    private(set) var lastObservation:A2GroupLegacyExternalObservation?
    private(set) var lastCameraObservation:A2GroupWarmPhysicalCameraObservation?
    private(set) var lastCurrentObservation:A2GroupRootCurrentObservation?
    private(set) var disconnections:[A2GroupPeripheralLaneState.Disconnection]=[]
    init(flash:ExternalFlash,camera:any A2GroupWarmPhysicalCameraPort,physicalSessionID:UUID,selection:A2GroupSelection,cameraOwnerID:UUID) {
        self.flash=flash;self.camera=camera;self.physicalSessionID=physicalSessionID;self.selection=selection
        self.cameraOwnerID=cameraOwnerID;self.cameraEpoch=camera.cameraEpoch
    }
    private struct CameraEvaluation {
        let value:A2GroupWarmPhysicalCameraObservation?,observation:A2GroupWarmPhysicalCameraObservation?
        let failure:A2GroupWarmPhysicalObservationFailure?,leaf:String,reached:[String:Bool],providerCallCount:Int
    }
    private func cameraObservation(at host:Double)->A2GroupWarmPhysicalCameraObservation? {
        cameraObservationEvaluation(at:host).value
    }
    private func cameraObservationEvaluation(at host:Double)->CameraEvaluation {
        var reached:[String:Bool]=[:],providerCalls=0
        var observation:A2GroupWarmPhysicalCameraObservation?,failure:A2GroupWarmPhysicalObservationFailure?
        func check(_ value:Bool,_ name:String)->Bool {reached[name]=value;return value}
        func result(_ leaf:String,_ value:A2GroupWarmPhysicalCameraObservation?=nil)->CameraEvaluation {
            .init(value:value,observation:observation,failure:failure,leaf:leaf,reached:reached,providerCallCount:providerCalls)
        }
        guard check(camera.physicalSessionID==physicalSessionID,"physicalSession") else{return result("physicalSession")}
        guard check(camera.selectionID==selection.selectionID,"selection") else{return result("selection")}
        guard check(!camera.evidenceReference.isEmpty,"evidenceNonempty") else{return result("evidenceNonempty")}
        guard check(camera.evidenceReference.utf8.count<=1024,"evidenceLength") else{return result("evidenceLength")}
        guard check(camera.cameraOwnerID==cameraOwnerID,"owner") else{return result("owner")}
        guard check(camera.cameraEpoch==cameraEpoch,"epoch") else{return result("epoch")}
        providerCalls=1
        let value:A2GroupWarmPhysicalCameraObservation
        switch camera.observePhysicalOwnershipResult(at:host) {
        case .failure(let error):failure=error;return result("providerFailure")
        case .success(let observed):value=observed;observation=observed
        }
        guard check(value.complete,"complete") else{return result("complete")}
        guard check(value.requestedHost==host,"requestedHost") else{return result("requestedHost")}
        guard check(value.physicalSessionID==physicalSessionID,"observedPhysicalSession") else{return result("observedPhysicalSession")}
        guard check(value.selectionID==selection.selectionID,"observedSelection") else{return result("observedSelection")}
        guard check(value.cameraEpoch==cameraEpoch,"observedEpoch") else{return result("observedEpoch")}
        guard check(lastCameraObservation.map({$0.deviceIdentity==value.deviceIdentity && $0.formatKey==value.formatKey}) ?? true,"historicalDeviceFormat") else{return result("historicalDeviceFormat")}
        guard check(cameraOwnerID.map({$0==value.cameraOwnerID}) ?? true,"observedOwner") else{return result("observedOwner")}
        return result("passed",value)
    }
    func performAfterRetirement(selection:A2GroupSelection,at host:Double,
                                claim:(A2GroupLegacyRetirementScope)->Bool)->Bool {
        guard scope==nil,!retired,self.selection==selection,let flash,
              flash.nWarmPhysicalCurrent(physicalSessionID:physicalSessionID,selection:selection,at:host),
              let cameraValue=cameraObservation(at:host) else{return false}
        guard cameraValue.decisionHost<host+120,
              flash.nWarmPhysicalCurrent(physicalSessionID:physicalSessionID,selection:selection,at:cameraValue.decisionHost) else{return false}
        let observed=flash.nLegacyRetirementObservation(at:cameraValue.decisionHost);lastObservation=observed
        guard observed.complete else{return false}
        let value=A2GroupLegacyRetirementScope(claimID:UUID(),selectionID:selection.selectionID,
            selectedDeviceIDs:selection.deviceIDs,checkedHost:host,expiresHost:host+120,
            evidenceReference:"warm-physical:\(physicalSessionID.uuidString);legacy-radio:\(observed.observationID.uuidString);camera:\(camera.evidenceReference)")
        lastCameraObservation=cameraValue;scope=value
        return claim(value)
    }
    func isCurrent(_ value:A2GroupLegacyRetirementScope,selection:A2GroupSelection,at host:Double)->Bool {
        var reached:[String:Bool]=[:],providerCalls=0
        var physicalBefore:A2GroupWarmPhysicalCurrentTerms?,physicalAfter:A2GroupWarmPhysicalCurrentTerms?
        var cameraValue:A2GroupWarmPhysicalCameraObservation?,cameraFailure:A2GroupWarmPhysicalObservationFailure?,cameraLeaf:String?,cameraReached:[String:Bool]?
        var legacyComplete:Bool?,legacyObstruction:String?
        func check(_ value:Bool,_ name:String)->Bool {reached[name]=value;return value}
        func finish(_ leaf:String,_ allowed:Bool=false)->Bool {
            lastCurrentObservation = .init(requestedHost:host,leaf:leaf,providerCallCount:providerCalls,reached:reached,
                physicalBefore:physicalBefore,physicalAfter:physicalAfter,cameraObservation:cameraValue,cameraFailure:cameraFailure,
                cameraLeaf:cameraLeaf,cameraReached:cameraReached,legacyComplete:legacyComplete,legacyObstruction:legacyObstruction)
            return allowed
        }
        guard check(!retired,"notRetired") else{return finish("notRetired")}
        guard let scope else {reached["scopePresent"]=false;return finish("scopePresent")};reached["scopePresent"]=true
        guard check(value.claimID==scope.claimID,"claim") else{return finish("claim")}
        guard check(value.selectionID==scope.selectionID,"scopeSelection") else{return finish("scopeSelection")}
        guard check(value.selectedDeviceIDs==scope.selectedDeviceIDs,"scopeRoster") else{return finish("scopeRoster")}
        guard check(self.selection==selection,"selection") else{return finish("selection")}
        guard check(host.isFinite,"hostFinite") else{return finish("hostFinite")}
        guard check(host>=scope.checkedHost,"hostNotBeforeScope") else{return finish("hostNotBeforeScope")}
        guard check(host<scope.expiresHost,"hostBeforeExpiry") else{return finish("hostBeforeExpiry")}
        guard let flash else {reached["flashPresent"]=false;return finish("flashPresent")};reached["flashPresent"]=true
        let before=flash.nWarmPhysicalCurrentTerms(physicalSessionID:physicalSessionID,selection:selection,at:host);physicalBefore=before
        guard check(before.leaf == "passed","physicalBefore") else{return finish("physicalBefore")}
        let observedCamera=cameraObservationEvaluation(at:host)
        providerCalls=observedCamera.providerCallCount;cameraValue=observedCamera.observation
        cameraFailure=observedCamera.failure;cameraLeaf=observedCamera.leaf;cameraReached=observedCamera.reached
        guard let camera=observedCamera.value else {reached["cameraObservation"]=false;return finish("cameraObservation")};reached["cameraObservation"]=true
        guard check(camera.decisionHost<scope.expiresHost,"decisionBeforeExpiry") else{return finish("decisionBeforeExpiry")}
        let after=flash.nWarmPhysicalCurrentTerms(physicalSessionID:physicalSessionID,selection:selection,at:camera.decisionHost);physicalAfter=after
        guard check(after.leaf == "passed","physicalAfter") else{return finish("physicalAfter")}
        let observed=flash.nLegacyRetirementObservation(at:camera.decisionHost);lastObservation=observed
        let complete=observed.complete;legacyComplete=complete;legacyObstruction=observed.obstruction
        guard check(complete,"legacyObservationComplete") else{return finish("legacyObservationComplete")}
        lastCameraObservation=camera;return finish("passed",true)
    }
    func groupRetired(_ scope:A2GroupLegacyRetirementScope,observations:[A2GroupPeripheralLaneState.Disconnection]) {
        guard !retired,self.scope?.claimID==scope.claimID,observations.count==selection.expectedCount,
              Set(observations.map(\.role))==selection.roleSet,
              observations.allSatisfy({o in selection.peers[o.role].deviceID==o.deviceID && o.observedHost.isFinite}) else{return}
        disconnections=observations;retired=true
    }
}

// Clock-only physical handle. Per-photo ports and ordinary ExternalSession
// objects are always new; this handle supplies no settings/Take/API authority.
@MainActor final class A2GroupWarmExternalSession {
    let physicalSessionID:UUID,selection:A2GroupSelection,candidate:String
    let coordinator:A2GroupCoordinator,initialPlanningSnapshot:A2GroupPlanningSnapshot
    let retirement:A2GroupWarmPhysicalContract
    let bindings:[A2GroupLaneBinding],clockEpochs:[UUID]
    let captureMode:A2GroupCaptureMode,firingEnabled:Bool
    let settingsPolicyClosed=false // Never a hardware-readback/recharge claim.
    init(physicalSessionID:UUID,selection:A2GroupSelection,candidate:String,coordinator:A2GroupCoordinator,
         initialPlanningSnapshot:A2GroupPlanningSnapshot,retirement:A2GroupWarmPhysicalContract) {
        self.physicalSessionID=physicalSessionID;self.selection=selection;self.candidate=candidate;self.coordinator=coordinator
        self.initialPlanningSnapshot=initialPlanningSnapshot;self.retirement=retirement
        captureMode=coordinator.captureMode
        switch coordinator.captureMode {case .cold:firingEnabled=false;case .warmKeeperNonfiring:firingEnabled=false;case .warmSavedCaptureV1:firingEnabled=true}
        bindings=initialPlanningSnapshot.peers.map{.init(role:$0.role,deviceID:$0.deviceID,generation:$0.generation,physicalOriginHost:$0.connectedHost)}
        clockEpochs=initialPlanningSnapshot.peers.map(\.clockEpoch)
    }
    var radiosRetired:Bool {retirement.retired && [.stopped,.failed].contains(coordinator.phase)}
    // The coordinator remains the canonical transport owner. Only a new
    // logical session is returned; no previous photo context is rewritten.
    func makeLogicalSession(context:A2GroupCaptureContext,transport:A2GroupCaptureTransport)->A2GroupExternalSession? {
        guard context.valid,context.selectionID==selection.selectionID,context.candidate==candidate,
              transport.context==context,coordinator.captureMode.retainsPhysicalSession,coordinator.captureMode==captureMode,
              coordinator.warmPhysicalSessionID==physicalSessionID,coordinator.ownsLogicalCapture(transport),
              !retirement.retired,let snapshot=coordinator.planningSnapshot(),snapshot.selection==selection,
              snapshot.ownerID==initialPlanningSnapshot.ownerID,snapshot.physicalLeaseID==initialPlanningSnapshot.physicalLeaseID,
              snapshot.peers.count==bindings.count,snapshot.peers.enumerated().allSatisfy({role,value in
                  value.role==role && value.deviceID==bindings[role].deviceID && value.generation==bindings[role].generation &&
                  value.connectedHost==bindings[role].physicalOriginHost && value.clockEpoch==clockEpochs[role]
              }) else{return nil}
        return A2GroupExternalSession(context:context,selection:selection,coordinator:coordinator,transport:transport,
            initialPlanningSnapshot:snapshot,retirement:retirement)
    }
    var evidence:[String:Any] {
        ["schema":captureMode == .warmSavedCaptureV1 ? "coscam-N-warm-physical-saved-v1":"coscam-N-warm-physical-unlit-v17","physicalSessionID":physicalSessionID.uuidString,
         "selectionID":selection.selectionID.uuidString,"candidate":candidate,"expectedCount":selection.expectedCount,
         "coordinatorPhase":coordinator.phase.rawValue,"physicalLeaseID":initialPlanningSnapshot.physicalLeaseID.uuidString,
         "ownerID":initialPlanningSnapshot.ownerID.uuidString,"physicalGeneration":bindings.map{$0.generation.uuidString},
         "clockEpochs":clockEpochs.map(\.uuidString),"physicalOriginHost":bindings.map(\.physicalOriginHost),
         "firingEnabled":firingEnabled,"settingsPolicyClosed":false,
         "settingsEvidencePolicy":captureMode == .warmSavedCaptureV1 ? "per-photo-ordered-notification-integrity-v1":"unlit-only",
         "groupRadiosRetired":radiosRetired,
         "physicalCameraOwnerID":retirement.cameraOwnerID?.uuidString as Any? ?? NSNull(),
         "opticalSynchronizationVerified":false]
    }
}

@MainActor final class A2GroupExternalSession {
    let context:A2GroupCaptureContext,selection:A2GroupSelection
    let coordinator:A2GroupCoordinator,transport:A2GroupCaptureTransport
    let initialPlanningSnapshot:A2GroupPlanningSnapshot
    let bindings:[A2GroupLaneBinding],clockEpochs:[UUID]
    private let retirement:any A2GroupExternalRetirementEvidence
    init(context:A2GroupCaptureContext,selection:A2GroupSelection,coordinator:A2GroupCoordinator,
         transport:A2GroupCaptureTransport,initialPlanningSnapshot:A2GroupPlanningSnapshot,retirement:any A2GroupExternalRetirementEvidence) {
        self.context=context;self.selection=selection;self.coordinator=coordinator;self.transport=transport
        self.initialPlanningSnapshot=initialPlanningSnapshot;self.retirement=retirement
        bindings=initialPlanningSnapshot.peers.map{.init(role:$0.role,deviceID:$0.deviceID,generation:$0.generation,physicalOriginHost:$0.connectedHost)}
        clockEpochs=initialPlanningSnapshot.peers.map(\.clockEpoch)
    }
    var radiosRetired:Bool {retirement.retired && [.stopped,.failed].contains(coordinator.phase)}
    var evidence:[String:Any] {
        ["schema":"coscam-N-external-session-v1","runID":context.runID.uuidString,"candidate":context.candidate,
         "selectionID":selection.selectionID.uuidString,"expectedCount":selection.expectedCount,
         "coordinatorPhase":coordinator.phase.rawValue,"coordinatorFailure":coordinator.failure?.rawValue as Any? ?? NSNull(),
         "transportPhase":transport.phase.rawValue,"transportFailure":transport.failure as Any? ?? NSNull(),
         "requestedRoles":transport.requestedRoles.sorted(),"returnedRoles":transport.returnedRoles.sorted(),
         "ownerClaimedRoles":transport.ownerClaimedRoles.sorted(),"partial":transport.partial,
         "physicalClockGeneration":bindings.map{$0.generation.uuidString},
         "clockEpochs":clockEpochs.map(\.uuidString),"oldRadioRetirementObserved":retirement.lastObservation?.complete == true,
         "groupRadiosRetired":radiosRetired,"opticalSynchronizationVerified":false,"rechargeVerified":false,
         "scheduledReservationHorizonVerified":false]
    }
}

