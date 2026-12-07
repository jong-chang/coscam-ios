#if COSCAM_A2_UNLIT_SETTINGS_PROBE && COSCAM_A2_CONTINUOUS_OWNER_TRIAL
import Foundation
import CryptoKit

// A separate, noncapture launch. Reading the saved group never changes it.
struct A2UnlitProbeLaunch:Equatable,Sendable {
    let selectionID:UUID,peer:A2GroupPeer
    static func requested(_ arguments:[String])->Bool {arguments.contains{$0.hasPrefix("--a2-unlit")}}
    enum Failure:String,Error {case malformedArguments,selectionMismatch,peerMismatch,invalidSelection}
    static func parse(_ arguments:[String],selection:A2GroupSelection)->Result<Self,Failure> {
        let flag="--a2-unlit-settings-probe"
        let prefixes=["--a2-unlit-selection-id=","--a2-unlit-role=","--a2-unlit-device-id="]
        guard arguments.filter({$0==flag}).count==1,
              !arguments.contains(where:{$0.hasPrefix("--cos-cam-") || $0.hasPrefix("--native-pair-")}),
              !arguments.contains(where:{$0.hasPrefix("--a2-unlit") && $0 != flag && !prefixes.contains(where:$0.hasPrefix)}) else{return .failure(.malformedArguments)}
        func value(_ prefix:String)->String? {
            let matches=arguments.filter{$0.hasPrefix(prefix)}
            guard matches.count==1 else{return nil};return String(matches[0].dropFirst(prefix.count))
        }
        guard let selectionText=value(prefixes[0]),let selectionID=UUID(uuidString:selectionText),
              let roleText=value(prefixes[1]),let role=Int(roleText),String(role)==roleText,
              let deviceText=value(prefixes[2]),let deviceID=UUID(uuidString:deviceText) else{return .failure(.malformedArguments)}
        do {try selection.validate()}catch{return .failure(.invalidSelection)}
        guard selection.selectionID==selectionID else{return .failure(.selectionMismatch)}
        guard let peer=selection.peer(role:role),peer.deviceID==deviceID,
              FlashConnectionRoute.forName(peer.name) == .a2StagedDiagnostic else{return .failure(.peerMismatch)}
        return .success(.init(selectionID:selectionID,peer:peer))
    }
}

enum A2UnlitProbeCommand:String,Codable,Sendable {
    case manualMode,powerOne128
    var payload:Data {switch self {case .manualMode:return Data([0xA0,0x04,0x01,0x93]);case .powerOne128:return Data([0xA0,0x01,0x46,0xA9])}}
    var expectedByte:UInt8 {self == .manualMode ? 0xA4:0xA1}
}
enum A2UnlitProbeOperationKind:Equatable,Codable,Sendable {
    case write(A2UnlitProbeCommand),readFEC8,notify(Bool)
}
struct A2UnlitProbeOperation:Equatable,Codable,Sendable {
    let id:UUID,leaseID:UUID,generation:UUID,kind:A2UnlitProbeOperationKind
    let requestedHost:Double,expiryHost:Double
}
struct A2UnlitProbeSourceContext:Equatable,Sendable {
    let leaseID:UUID,generation:UUID,observerID:UUID
    let phase:String,readID:UUID?,writeID:UUID?
}
struct A2UnlitProbeCapturedSource:Sendable {
    let sequence:UInt64,context:A2UnlitProbeSourceContext?
}
struct A2UnlitProbeRawCallback:Sendable {
    let sequence:UInt64,context:A2UnlitProbeSourceContext?
    let callbackHost:Double,handledHost:Double,characteristicUUID:String
    let bytes:Data?,originalByteCount:Int,isNotifying:Bool,errorCode:Int?
}
struct A2UnlitProbeEvent:Codable,Sendable {
    let event:String,host:Double
    let labels:[String:String],numbers:[String:Double]
}
// These gates are used by the real View/Driver, not inferred from a timer or
// a balanced write ledger. Closure is app-level CB evidence, not RF teardown.
struct A2UnlitProbeStartLatch {
    private(set) var started=false
    mutating func claim(isActive:Bool)->Bool {
        guard isActive,!started else{return false};started=true;return true
    }
}
struct A2UnlitProbePersistenceGate {
    var terminalPersisted=false,closureObserved=false,closurePersisted=false
    var returnPermitted:Bool {terminalPersisted && closureObserved && closurePersisted}
}
enum A2UnlitProbeRecordKind:String {case terminal,closure}
struct A2UnlitProbeRecordStore {
    enum Failure:Error {case alreadyExists}
    // Two atomic renames, not an fsync or a multi-file transaction. A partial
    // pair is retained as a persistence failure and never overwritten.
    static func write(_ data:Data,folder:URL,kind:A2UnlitProbeRecordKind)throws->String {
        let file=folder.appendingPathComponent(kind.rawValue+".json")
        let hashFile=folder.appendingPathComponent(kind.rawValue+".sha256")
        guard !FileManager.default.fileExists(atPath:file.path),!FileManager.default.fileExists(atPath:hashFile.path) else{throw Failure.alreadyExists}
        let digest=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
        try data.write(to:file,options:.atomic)
        try Data((digest+"\n").utf8).write(to:hashFile,options:.atomic)
        return digest
    }
}
struct A2UnlitProbeLaneClosure:Encodable,Sendable {
    let checkedHost:Double,phase:String,reason:String?
    let generationWriteRequests:UInt64,generationWriteReturns:UInt64
    let rejectedCallbacks:Int,connectRequests:Int
    let disconnectionSource:String?,disconnectionHost:Double?
    let captureWriteUnknown:Bool,pendingUnlitCallbacks:Int,stopRequested:Bool
    let authorizingRequestID:UUID?,captureRequestID:UUID?,clockEpoch:UUID?
    let unlitUnsentWriteClaims:Int
    var radioJobsClosed:Bool {
        stopRequested && disconnectionSource != nil && pendingUnlitCallbacks==0 &&
        authorizingRequestID==nil && captureRequestID==nil
    }
    var writeLedgerBalanced:Bool {generationWriteRequests==generationWriteReturns}
    private enum CodingKeys:String,CodingKey {
        case checkedHost,phase,reason,generationWriteRequests,generationWriteReturns,rejectedCallbacks,connectRequests
        case disconnectionSource,disconnectionHost,captureWriteUnknown,pendingUnlitCallbacks,stopRequested
        case authorizingRequestID,captureRequestID,clockEpoch,unlitUnsentWriteClaims,radioJobsClosed,writeLedgerBalanced
    }
    func encode(to encoder:Encoder)throws {
        var c=encoder.container(keyedBy:CodingKeys.self)
        try c.encode(checkedHost,forKey:.checkedHost);try c.encode(phase,forKey:.phase);try c.encode(reason,forKey:.reason)
        try c.encode(generationWriteRequests,forKey:.generationWriteRequests);try c.encode(generationWriteReturns,forKey:.generationWriteReturns)
        try c.encode(rejectedCallbacks,forKey:.rejectedCallbacks);try c.encode(connectRequests,forKey:.connectRequests)
        try c.encode(disconnectionSource,forKey:.disconnectionSource);try c.encode(disconnectionHost,forKey:.disconnectionHost)
        try c.encode(captureWriteUnknown,forKey:.captureWriteUnknown);try c.encode(pendingUnlitCallbacks,forKey:.pendingUnlitCallbacks)
        try c.encode(stopRequested,forKey:.stopRequested);try c.encode(authorizingRequestID,forKey:.authorizingRequestID)
        try c.encode(captureRequestID,forKey:.captureRequestID);try c.encode(clockEpoch,forKey:.clockEpoch)
        try c.encode(unlitUnsentWriteClaims,forKey:.unlitUnsentWriteClaims)
        try c.encode(radioJobsClosed,forKey:.radioJobsClosed);try c.encode(writeLedgerBalanced,forKey:.writeLedgerBalanced)
    }
}
struct A2UnlitProbeReport:Encodable,Sendable {
    let schema="coscam-a2-unlit-settings-probe-v2"
    let runID:UUID,leaseID:UUID,selectionID:UUID,peer:A2GroupPeer,generation:UUID
    let startedHost:Double,deadlineHost:Double
    let firstFailure:String?,phase:String
    let writesGenerated:Int,writesRequested:Int,writesReturned:Int,readsRequested:Int,readWindowsWithValue:Int
    let events:[A2UnlitProbeEvent],rawCallbackCount:Int,revokedCallbackCount:Int,otherCharacteristicCount:Int
    let notificationChanges:Int,notificationStateCallbackCount:Int,findings:[String]
    let rawDispositions:[String:Int],eventDrops:Int,truncatedRawByteCount:Int,closureChecks:[A2UnlitProbeEvent]
    let laneClosure:A2UnlitProbeLaneClosure?
    let noClockEvidence="structural permanent unlit latch; no reachable FFF1 sink; compare lane requests with probe requests"
    let rawCallbacksAreNotCausallyAttributed=true
    let settingValueReadbackVerified=false,warmPhotoAttributionVerified=false,rechargeVerified=false
}
struct A2UnlitProbeLateClosureReport:Encodable,Sendable {
    let schema="coscam-a2-unlit-settings-probe-late-closure-v1"
    let terminalSHA256:String,closureObservedHost:Double,appLevelEvidenceOnly=true
    let report:A2UnlitProbeReport
}

// This lease has no Owner/Intent/ExecutionPlan/API/finish conversion. Its
// generation and 90-second wall clock are fixed once; counts never reset.
@MainActor final class A2UnlitSettingsProbeLease {
    nonisolated static let lifetimeSeconds=90.0,maximumWrites=6,maximumReads=8,maximumEvents=512,maximumBytes=64
    nonisolated static let maximumNotificationChanges=24
    let runID=UUID(),leaseID=UUID(),launch:A2UnlitProbeLaunch,generation:UUID
    let startedHost:Double,deadlineHost:Double
    private(set) var observerID=UUID(),phase="connecting",firstFailure:String?
    private(set) var linked=false,closed=false,notifying:Bool?,readSupported:Bool?
    private(set) var writesGenerated=0,writesRequested=0,writesReturned=0,readsRequested=0,readWindowsWithValue=0
    private(set) var rawCallbackCount=0,revokedCallbackCount=0,otherCharacteristicCount=0,notificationStateCallbackCount=0
    private(set) var findings:[String]=[],events:[A2UnlitProbeEvent]=[]
    private(set) var rawDispositions:[String:Int]=[:],eventDrops=0,truncatedRawByteCount=0,closureChecks:[A2UnlitProbeEvent]=[]
    private(set) var pending:A2UnlitProbeOperation?
    private(set) var currentWriteID:UUID?,currentReadID:UUID?
    private var lastWrite:A2UnlitProbeOperation?,writeReturnedHost:Double?,writeACKCount=0,readCallbackCount=0
    private var lastSourceSequence:UInt64=0,drainCount=0
    private var enteredWrites=Set<UUID>(),notificationChanges=0
    init?(launch:A2UnlitProbeLaunch,generation:UUID=UUID(),at host:Double) {
        guard host.isFinite,host>=0,(host+Self.lifetimeSeconds).isFinite else{return nil}
        self.launch=launch;self.generation=generation;startedHost=host;deadlineHost=host+Self.lifetimeSeconds
        note("leaseCreated",at:host)
    }
    var sourceContext:A2UnlitProbeSourceContext {
        .init(leaseID:leaseID,generation:generation,observerID:observerID,phase:phase,readID:currentReadID,writeID:currentWriteID)
    }
    func current(at host:Double)->Bool {
        host.isFinite && host>=startedHost && host<deadlineHost && !closed && phase != "closing" && firstFailure==nil
    }
    func matches(leaseID:UUID,generation:UUID,deviceID:UUID,at host:Double)->Bool {
        self.leaseID==leaseID && self.generation==generation && launch.peer.deviceID==deviceID && current(at:host)
    }
    func fail(_ reason:String,at host:Double) {
        let bounded=String(reason.prefix(128))
        if !findings.contains(bounded),findings.count<64 {findings.append(bounded);note("failureFinding",at:host,labels:["reason":bounded])}
        if firstFailure==nil {firstFailure=bounded;note("firstFailure",at:host,labels:["reason":bounded])}
    }
    func note(_ event:String,at host:Double,labels:[String:String]=[:],numbers:[String:Double]=[:]) {
        guard events.count<Self.maximumEvents else {eventDrops+=1;if firstFailure==nil {firstFailure="eventOverflow"};return}
        events.append(.init(event:event,host:host,labels:labels,numbers:numbers))
    }
    func becameLinked(readSupported:Bool,notifying:Bool,at host:Double)->Bool {
        guard current(at:host),!linked else{return false}
        linked=true;self.readSupported=readSupported;self.notifying=notifying
        note("linkedWithoutClock",at:host,labels:["readSupported":String(readSupported),"notifying":String(notifying)])
        return true
    }
    func setPhase(_ value:String,at host:Double)->Bool {
        guard current(at:host),pending==nil else{return false}
        phase=String(value.prefix(64));drainCount=0;note("phase",at:host,labels:["phase":phase]);return true
    }
    func begin(_ kind:A2UnlitProbeOperationKind,at host:Double)->A2UnlitProbeOperation? {
        guard current(at:host),linked,pending==nil else{return nil}
        switch kind {
        case .write:
            guard notifying==true,writesGenerated<Self.maximumWrites else{return nil}
            writesGenerated+=1;writeACKCount=0;writeReturnedHost=nil;phase="writeWindow"
        case .readFEC8:
            guard readSupported==true,notifying==false,readsRequested<Self.maximumReads else{return nil}
            readsRequested+=1;readCallbackCount=0;phase="readWindow"
        case .notify:
            guard notificationChanges<Self.maximumNotificationChanges else{return nil};notificationChanges+=1
        }
        let operation=A2UnlitProbeOperation(id:UUID(),leaseID:leaseID,generation:generation,kind:kind,
            requestedHost:host,expiryHost:min(host+2,deadlineHost))
        pending=operation
        switch kind {case .write:lastWrite=operation;currentWriteID=operation.id;currentReadID=nil
        case .readFEC8:currentReadID=operation.id;currentWriteID=nil
        case .notify:break}
        note("operationRequested",at:host,labels:["id":operation.id.uuidString,"kind":String(describing:kind)])
        return operation
    }
    func writeEntered(_ operation:A2UnlitProbeOperation,at host:Double)->Bool {
        guard pending==operation,case .write=operation.kind,!enteredWrites.contains(operation.id),
              current(at:host),host>=operation.requestedHost,host<operation.expiryHost else{return false}
        enteredWrites.insert(operation.id);writesRequested+=1
        note("writeEnteredWithoutResponse",at:host,labels:["id":operation.id.uuidString]);return true
    }
    func writeReturned(_ operation:A2UnlitProbeOperation,at host:Double)->Bool {
        guard pending==operation,case .write=operation.kind,enteredWrites.contains(operation.id),
              current(at:host),host>=operation.requestedHost,host<operation.expiryHost else{return false}
        writesReturned+=1;writeReturnedHost=host;pending=nil
        note("writeFrameworkReturned",at:host,labels:["id":operation.id.uuidString]);return true
    }
    func notifyReturned(_ value:Bool,at host:Double)->Bool {
        guard let operation=pending,operation.kind == .notify(value),current(at:host),host>=operation.requestedHost,host<operation.expiryHost else{return false}
        notifying=value;pending=nil;note("notifyStateObserved",at:host,labels:["id":operation.id.uuidString,"notifying":String(value)]);return true
    }
    func endReadWindow(at host:Double)->Bool {
        guard let operation=pending,operation.kind == .readFEC8,current(at:host),
              host>=operation.requestedHost,host<operation.expiryHost else{return false}
        pending=nil;currentReadID=nil
        guard readCallbackCount==1 else {fail("readWindowNoSingleValue",at:host);return false}
        readWindowsWithValue+=1;note("readWindowClosedAmbiguousOrigin",at:host,labels:["id":operation.id.uuidString]);return true
    }
    func endWriteWindow(at host:Double)->Bool {
        guard current(at:host),pending==nil,let operation=lastWrite,host<operation.expiryHost else{return false}
        guard writeACKCount==1 else {fail("writeWindowNoSingleExpectedByte",at:host);return false}
        note("writeObservationClosedEmpirical",at:host,labels:["id":currentWriteID?.uuidString ?? "none"])
        currentWriteID=nil;lastWrite=nil;return true
    }
    func rotateObserver(at host:Double)->UUID? {
        guard current(at:host),pending==nil else{return nil}
        let old=observerID;observerID=UUID();note("observerLabelRotatedNoCBRevocationClaim",at:host,labels:["old":old.uuidString,"new":observerID.uuidString]);return observerID
    }
    func finishDrain(at host:Double)->Bool {
        guard current(at:host),pending==nil else{return false}
        guard drainCount==0 else {fail("drainWindowNotQuiet",at:host);return false};return true
    }
    func received(_ value:A2UnlitProbeRawCallback) {
        rawCallbackCount+=1
        truncatedRawByteCount+=max(0,value.originalByteCount-Self.maximumBytes)
        var labels=["uuid":value.characteristicUUID,"phaseAtCallback":value.context?.phase ?? "none",
            "leaseAtCallback":value.context?.leaseID.uuidString ?? "none","generationAtCallback":value.context?.generation.uuidString ?? "none",
            "observerAtCallback":value.context?.observerID.uuidString ?? "none","observerAtHandle":observerID.uuidString,
            "readWindowID":value.context?.readID?.uuidString ?? "none","writeWindowID":value.context?.writeID?.uuidString ?? "none",
            "isNotifying":String(value.isNotifying),"origin":"didUpdateValue; read/notify ambiguous"]
        var numbers=["sequence":Double(value.sequence),"callbackHost":value.callbackHost,"handledHost":value.handledHost,"originalByteCount":Double(value.originalByteCount)]
        if let error=value.errorCode {numbers["errorCode"]=Double(error)}
        if let bytes=value.bytes {labels["payloadBase64"]=bytes.base64EncodedString()}
        func record(_ disposition:String) {rawDispositions[disposition,default:0]+=1;labels["disposition"]=disposition;note("rawValueCallback",at:value.handledHost,labels:labels,numbers:numbers)}
        guard value.sequence>lastSourceSequence else {record("sourceSequenceRejected");fail("sourceSequenceRegression",at:value.handledHost);return}
        lastSourceSequence=value.sequence
        guard value.callbackHost.isFinite,value.handledHost.isFinite,value.handledHost>=value.callbackHost else {record("invalidHost");fail("callbackHostOrdering",at:value.handledHost);return}
        guard let context=value.context,context.leaseID==leaseID,context.generation==generation else {record("foreignLeaseOrGeneration");fail("foreignCallbackScope",at:value.handledHost);return}
        guard context.observerID==observerID else {revokedCallbackCount+=1;record("revokedObserver");return}
        guard value.characteristicUUID=="FEC8" else {otherCharacteristicCount+=1;record("otherCharacteristic");return}
        guard !closed,phase != "closing" else {record("afterRevocationClosing");return}
        guard current(at:value.handledHost) else {record("expiredOrFailed");if firstFailure==nil {fail("leaseExpired",at:value.handledHost)};return}
        guard value.originalByteCount<=Self.maximumBytes else {record("payloadOverflow");fail("payloadOverflow",at:value.handledHost);return}
        guard value.errorCode==nil,let bytes=value.bytes else {record("callbackErrorOrMissingValue");fail("callbackErrorOrMissingValue",at:value.handledHost);return}
        if phase=="readWindow" {
            guard let pending,pending.kind == .readFEC8,context.readID==pending.id,
                  value.callbackHost>=pending.requestedHost,value.callbackHost<pending.expiryHost,
                  value.handledHost<pending.expiryHost,!value.isNotifying else {record("foreignOrExpiredReadWindow");fail("readWindowScopeOrExpiryOrNotifying",at:value.handledHost);return}
            readCallbackCount+=1;record("candidateReadWindowValueNotProvenOrigin")
            if readCallbackCount>1 {fail("multipleReadWindowCallbacks",at:value.handledHost)};return
        }
        if phase=="writeWindow",let operation=lastWrite,case .write(let command)=operation.kind {
            guard context.writeID==operation.id,let returned=writeReturnedHost,value.callbackHost>=returned,
                  value.callbackHost<operation.expiryHost,value.handledHost<operation.expiryHost,value.isNotifying else {record("writeWindowOrderingRejected");fail("writeCallbackBeforeReturnOrScopeOrExpiry",at:value.handledHost);return}
            guard bytes==Data([command.expectedByte]) else {record("unexpectedPayload");fail("unexpectedWriteWindowPayload",at:value.handledHost);return}
            writeACKCount+=1;record("expectedByteObservedNotCausallyAttributed")
            if writeACKCount>1 {fail("duplicateExpectedByte",at:value.handledHost)};return
        }
        if phase=="readDrain" {drainCount+=1;record("drainBytesNotAccepted");return}
        record("unsolicited");fail("unsolicitedFEC8",at:value.handledHost)
    }
    func closing(at host:Double) {phase="closing";pending=nil;currentReadID=nil;currentWriteID=nil;note("closing",at:host)}
    func didClose(at host:Double) {phase="closed";closed=true;note("closed",at:host)}
    func recordNotificationState(_ source:A2UnlitProbeCapturedSource,uuid:String,notifying:Bool,errorCode:Int?,callbackHost:Double,handledHost:Double) {
        notificationStateCallbackCount+=1
        var labels=["uuid":uuid,"notifying":String(notifying),"phaseAtCallback":source.context?.phase ?? "none",
            "leaseAtCallback":source.context?.leaseID.uuidString ?? "none","generationAtCallback":source.context?.generation.uuidString ?? "none",
            "observerAtCallback":source.context?.observerID.uuidString ?? "none",
            "readWindowID":source.context?.readID?.uuidString ?? "none","writeWindowID":source.context?.writeID?.uuidString ?? "none"]
        var numbers=["sequence":Double(source.sequence),"callbackHost":callbackHost,"handledHost":handledHost]
        if let errorCode {numbers["errorCode"]=Double(errorCode)}
        if source.sequence<=lastSourceSequence {labels["disposition"]="sourceSequenceRejected";fail("sourceSequenceRegression",at:handledHost)}
        else {lastSourceSequence=source.sequence;labels["disposition"]="recordedBeforeFilters"}
        note("notificationStateCallback",at:handledHost,labels:labels,numbers:numbers)
    }
    func recordClosureCheck(_ facts:A2UnlitProbeLaneClosure,at host:Double) {
        let requestsMatch=facts.generationWriteRequests==UInt64(writesRequested)
        let returnsMatch=facts.generationWriteReturns==UInt64(writesReturned)
        let labels=["radioJobsClosed":String(facts.radioJobsClosed),
            "writeLedgerBalanced":String(facts.writeLedgerBalanced),"probeRequestsMatch":String(requestsMatch),
            "probeReturnsMatch":String(returnsMatch),"clockEpochAbsent":String(facts.clockEpoch==nil),
            "noUnknownWrite":String(!facts.captureWriteUnknown),"appLevelEvidenceOnly":"true"]
        let numbers=["laneRequests":Double(facts.generationWriteRequests),"laneReturns":Double(facts.generationWriteReturns),
                "probeRequests":Double(writesRequested),"probeReturns":Double(writesReturned),
                "pendingUnlitCallbacks":Double(facts.pendingUnlitCallbacks)]
        // Preserve initial + late closure comparisons even if the ordinary
        // callback event budget was exhausted. No radio authority comes here.
        if closureChecks.count<2 {closureChecks.append(.init(event:"closureCheck",host:host,labels:labels,numbers:numbers))}
        note("closureCheck",at:host,labels:labels,numbers:numbers)
        if !facts.radioJobsClosed {fail("radioClosureNotObserved",at:host)}
        if !facts.writeLedgerBalanced || !requestsMatch || !returnsMatch || facts.captureWriteUnknown || facts.unlitUnsentWriteClaims>0 {fail("writeLedgerQuarantineFinding",at:host)}
        if facts.clockEpoch != nil {fail("unexpectedClockEpoch",at:host)}
    }
    func report(laneClosure:A2UnlitProbeLaneClosure?=nil)->A2UnlitProbeReport {
        .init(runID:runID,leaseID:leaseID,selectionID:launch.selectionID,peer:launch.peer,generation:generation,
            startedHost:startedHost,deadlineHost:deadlineHost,firstFailure:firstFailure,phase:phase,
            writesGenerated:writesGenerated,writesRequested:writesRequested,writesReturned:writesReturned,
            readsRequested:readsRequested,readWindowsWithValue:readWindowsWithValue,events:events,
            rawCallbackCount:rawCallbackCount,revokedCallbackCount:revokedCallbackCount,otherCharacteristicCount:otherCharacteristicCount,
            notificationChanges:notificationChanges,notificationStateCallbackCount:notificationStateCallbackCount,findings:findings,
            rawDispositions:rawDispositions,eventDrops:eventDrops,truncatedRawByteCount:truncatedRawByteCount,closureChecks:closureChecks,laneClosure:laneClosure)
    }
}

#if !COSCAM_A2_UNLIT_PROBE_HOST_TEST
import SwiftUI
import CoreBluetooth
import UIKit
import GoogleSignIn

@MainActor final class A2UnlitSettingsProbeDriver:ObservableObject {
    @Published private(set) var status="準備しています"
    @Published private(set) var radioJobsClosed=false
    @Published private(set) var persisted=false
    @Published private(set) var returnPermitted=false
    @Published private(set) var reportPath:String?
    private var lane:A2GroupPeripheralLane?,lease:A2UnlitSettingsProbeLease?,task:Task<Void,Never>?
    private var closing=false,startLatch=A2UnlitProbeStartLatch(),persistenceGate=A2UnlitProbePersistenceGate()
    private var rejectionReason:String?,terminalDigest:String?,lateClosureSaved=false
    private var closureDeadlineHost:Double?,lateReconcileTask:Task<Void,Never>?
    private enum Failure:String,Error {case launch,permission,notActive,connectTimeout,operationRejected,operationTimeout,expired,closedOrFailed}
    func start(isActive:Bool) {
        guard startLatch.claim(isActive:isActive) else{return}
        task=Task { [weak self] in await self?.run() }
    }
    func cancel() {task?.cancel();lane?.stop(reason:"probeCancelled")}
    private func require(_ value:Bool,_ reason:String)throws {
        guard value else {lease?.fail(reason,at:CaptureTiming.now);throw Failure.operationRejected}
    }
    private func check()throws {
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else{throw Failure.notActive}
        guard let lease,lease.current(at:CaptureTiming.now) else{throw Failure.closedOrFailed}
    }
    private func hold(_ seconds:Double)async throws {
        let end=CaptureTiming.now+seconds
        while CaptureTiming.now<end {
            try check();try await Task.sleep(for:.milliseconds(20))
        }
        try check()
    }
    private func waitFor(_ label:String,seconds:Double,predicate:()->Bool)async throws {
        let end=CaptureTiming.now+seconds
        while !predicate() {
            try check()
            guard CaptureTiming.now<end else {lease?.fail(label+"Timeout",at:CaptureTiming.now);throw Failure.operationTimeout}
            try await Task.sleep(for:.milliseconds(20))
        }
    }
    private func update()throws {
        guard let lease,let lane else{throw Failure.closedOrFailed}
        try require(lane.updateUnlitProbeContext(lease),"sourceContextUpdateRejected")
    }
    private func phase(_ value:String)throws {
        guard let lease else{throw Failure.closedOrFailed}
        try require(lease.setPhase(value,at:CaptureTiming.now),"phaseRejected");try update()
    }
    private func notify(_ enabled:Bool)async throws {
        guard let lease,let lane else{throw Failure.closedOrFailed}
        if lease.notifying==enabled {return}
        try require(lane.setUnlitProbeNotifications(lease,enabled:enabled),"notifyRequestRejected")
        try await waitFor("notificationState",seconds:2) {lease.pending==nil && lease.notifying==enabled}
    }
    private func read(_ label:String)async throws {
        guard let lease,let lane else{throw Failure.closedOrFailed}
        guard lease.readSupported==true else {lease.note("notReadableSkipped",at:CaptureTiming.now,labels:["turn":label]);return}
        try phase("readDrain");try await notify(false)
        // Fixed quiet window is an experimental budget, not a measured bound
        // and not a proof that no later over-air notification can arrive.
        try await hold(0.250)
        try require(lease.finishDrain(at:CaptureTiming.now),"preReadDrainNotQuiet")
        try require(lane.readUnlitProbeFEC8(lease),"readRequestRejected")
        try await hold(1.0)
        try require(lease.endReadWindow(at:CaptureTiming.now),"readWindowIncomplete");try update()
        try phase("readDrain");try await hold(0.250)
        try require(lease.finishDrain(at:CaptureTiming.now),"postReadDrainNotQuiet")
        try await notify(true)
        try phase("baseline");try await hold(0.250)
    }
    private func write(_ command:A2UnlitProbeCommand,shiftObserver:Bool=false)async throws {
        guard let lease,let lane else{throw Failure.closedOrFailed}
        try phase("writeReady")
        try require(lane.writeUnlitProbeFEC7(lease,command:command),"writeRequestRejected")
        if shiftObserver {
            try require(lease.rotateObserver(at:CaptureTiming.now) != nil,"observerShiftRejected")
            try update()
        }
        try await hold(1.0)
        try require(lease.endWriteWindow(at:CaptureTiming.now),"writeWindowIncomplete");try update()
        try await read(command.rawValue)
        try phase("baseline");try await hold(0.250)
    }
    private func run()async {
        do {
            guard CBManager.authorization == .allowedAlways else{throw Failure.permission}
            guard case .group(let envelope)=A2GroupSelectionStore().load(),envelope.enabled else{throw Failure.launch}
            let launch:A2UnlitProbeLaunch
            switch A2UnlitProbeLaunch.parse(ProcessInfo.processInfo.arguments,selection:envelope.selection) {
            case .success(let value):launch=value
            case .failure(let failure):rejectionReason="launch."+failure.rawValue;status="起動条件が一致しません: "+failure.rawValue;throw Failure.launch
            }
            guard UIApplication.shared.applicationState == .active else{throw Failure.notActive}
            guard let lease=A2UnlitSettingsProbeLease(launch:launch,at:CaptureTiming.now),
                  let lane=A2GroupPeripheralLane(role:launch.peer.role,deviceID:launch.peer.deviceID,name:launch.peer.name,
                    generation:lease.generation,authorize:{_,_ in false}) else{throw Failure.launch}
            self.lease=lease;self.lane=lane
            lane.onInvalidated={ [weak self,weak lease] reason in
                guard self?.closing != true else{return};lease?.fail("lane_"+reason,at:CaptureTiming.now)
            }
            lane.onChanged={ [weak self] _ in
                // A callback-completion event is delivered after the pending
                // count decrements. No reconnect/read/write is authorized.
                Task { @MainActor [weak self] in self?.reconcileLateClosure() }
            }
            status="選択した1台を接続しています（発光なし）"
            try require(lane.startUnlitProbe(lease,raw:{[weak lease] in lease?.received($0)}),"startRejected")
            try await waitFor("connection",seconds:15) {lane.unlitProbeConnected}
            guard let readSupport=lane.unlitProbeReadSupport(lease),let notifying=lane.unlitProbeNotifying(lease) else{throw Failure.operationRejected}
            try require(lease.becameLinked(readSupported:readSupport,notifying:notifying,at:CaptureTiming.now),"linkedLeaseRejected")
            try phase("baseline");status="FEC8を観測しています（発光なし）"
            try await hold(3.0)
            try await read("baseline")
            for command:A2UnlitProbeCommand in [.manualMode,.powerOne128,.manualMode,.powerOne128] {
                try await write(command)
            }
            try await write(.manualMode,shiftObserver:true)
            try require(lease.rotateObserver(at:CaptureTiming.now) != nil,"noWriteObserverShiftRejected")
            try phase("observerIdle");try await hold(1.0)
            lease.note("finiteScenarioCompleted",at:CaptureTiming.now)
            status="観測が完了しました。接続を終了しています"
        }catch {
            if rejectionReason==nil {rejectionReason=error is CancellationError ? "cancelled":(error as? Failure)?.rawValue ?? String(describing:error)}
            if let lease,lease.firstFailure==nil {lease.fail(error is CancellationError ? "cancelled":String(describing:error),at:CaptureTiming.now)}
            status="観測を終了しています: "+(lease?.firstFailure ?? String(describing:error))
        }
        await closeAndPersist()
    }
    private func closeAndPersist()async {
        closing=true
        if let lease,let lane {
            // This bound is fixed before stopping and is never extended by a
            // callback, timer, failure, or button. It stays inside the lease.
            closureDeadlineHost=lease.deadlineHost
            lease.closing(at:CaptureTiming.now);_ = lane.updateUnlitProbeContext(lease)
            lane.stop(reason:"unlitProbeTerminal")
            let end=min(CaptureTiming.now+5,lease.deadlineHost)
            while !lane.unlitProbeAllRadioJobsClosed && CaptureTiming.now<end {
                _ = lane.observeDisconnectedState()
                await withCheckedContinuation { (c:CheckedContinuation<Void,Never>) in
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.020){c.resume()}
                }
            }
            let facts=lane.unlitProbeClosureFacts()
            radioJobsClosed=facts.radioJobsClosed
            if radioJobsClosed {lease.didClose(at:CaptureTiming.now)}else {lease.fail("radioClosureNotObserved",at:CaptureTiming.now)}
            lease.recordClosureCheck(facts,at:CaptureTiming.now)
            let saved=persist(lease.report(laneClosure:facts),runID:lease.runID)
            persistenceGate.terminalPersisted=saved
            persistenceGate.closureObserved=radioJobsClosed
            persistenceGate.closurePersisted=saved && radioJobsClosed
            publishGate()
            if !radioJobsClosed,saved {
                lateReconcileTask=Task { @MainActor [weak self] in
                    guard let self else{return}
                    while let deadline=self.closureDeadlineHost,CaptureTiming.now<deadline,!self.lateClosureSaved {
                        self.reconcileLateClosure()
                        if self.lateClosureSaved {break}
                        await withCheckedContinuation { (c:CheckedContinuation<Void,Never>) in
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.050){c.resume()}
                        }
                    }
                    if !self.lateClosureSaved {self.status="記録を保存しました。固定期限内に接続終了を確認できませんでした。診断画面を保持します"}
                }
            }
        }else {
            radioJobsClosed=true
            let saved=persist(["schema":"coscam-a2-unlit-settings-probe-rejected-v2","reason":rejectionReason ?? "launch.unknown","noRadioCreated":true] as [String:Any],runID:UUID())
            persistenceGate.terminalPersisted=saved;persistenceGate.closureObserved=true;persistenceGate.closurePersisted=saved;publishGate()
        }
    }
    private func publishGate() {returnPermitted=persistenceGate.returnPermitted}
    private func reconcileLateClosure() {
        guard closing,persistenceGate.terminalPersisted,!persistenceGate.closurePersisted,!lateClosureSaved,
              let deadline=closureDeadlineHost,CaptureTiming.now<deadline,let lane,let lease,let terminalDigest else{return}
        let facts=lane.unlitProbeClosureFacts()
        guard facts.radioJobsClosed else{return}
        radioJobsClosed=true;lease.didClose(at:CaptureTiming.now)
        lease.recordClosureCheck(facts,at:CaptureTiming.now)
        let report=A2UnlitProbeLateClosureReport(terminalSHA256:terminalDigest,closureObservedHost:facts.checkedHost,
            report:lease.report(laneClosure:facts))
        // A failed append remains fail-closed. Never rewrite terminal.json and
        // never silently replace an already-written partial closure pair.
        lateClosureSaved=true
        let saved=persist(report,runID:lease.runID,kind:.closure)
        persistenceGate.closureObserved=true;persistenceGate.closurePersisted=saved;publishGate()
    }
    private func destination(_ runID:UUID)throws->URL {
        let parent=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("A2UnlitSettingsProbe-v1",isDirectory:true)
        let folder=parent.appendingPathComponent(runID.uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        var values=URLResourceValues();values.isExcludedFromBackup=true
        var mutable=folder;try mutable.setResourceValues(values);return folder
    }
    private func save(_ data:Data,runID:UUID,kind:A2UnlitProbeRecordKind)throws {
        let folder=try destination(runID),file=folder.appendingPathComponent(kind.rawValue+".json")
        let digest=try A2UnlitProbeRecordStore.write(data,folder:folder,kind:kind)
        if kind == .terminal {terminalDigest=digest}
        reportPath=file.path;persisted=true
        status=radioJobsClosed ? "記録を保存し、接続を終了しました":"記録を保存しました。接続終了が未確認です"
    }
    @discardableResult private func persist<T:Encodable>(_ report:T,runID:UUID,kind:A2UnlitProbeRecordKind = .terminal)->Bool {
        do {
            let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
            encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity:"nonfinite:+infinity",negativeInfinity:"nonfinite:-infinity",nan:"nonfinite:nan")
            try save(encoder.encode(report),runID:runID,kind:kind);return true
        }catch {status="記録保存に失敗しました。診断画面を保持します: "+error.localizedDescription;return false}
    }
    @discardableResult private func persist(_ report:[String:Any],runID:UUID)->Bool {
        do {try save(JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]),runID:runID,kind:.terminal);return true}
        catch {status="記録保存に失敗しました。診断画面を保持します: "+error.localizedDescription;return false}
    }
}

@MainActor struct A2UnlitSettingsProbeView:View {
    @StateObject private var driver=A2UnlitSettingsProbeDriver()
    @State private var normal=false
    @Environment(\.scenePhase) private var scenePhase
    var body:some View {
        if normal {CameraView().onOpenURL { GIDSignIn.sharedInstance.handle($0) }}
        else {
            VStack(spacing:16) {
                Text("A2 設定通信の記録").font(.headline)
                Text("撮影・発光は行いません")
                Text(driver.status)
                if let path=driver.reportPath {Text(path).font(.caption).textSelection(.enabled)}
                Button("中止") {driver.cancel()}.disabled(driver.radioJobsClosed)
                Button("記録完了・カメラへ") {if driver.returnPermitted {normal=true}}.disabled(!driver.returnPermitted)
            }.padding()
                .onChange(of:scenePhase,initial:true) {_,value in
                    if value == .active {driver.start(isActive:true)}else {driver.cancel()}
                }
        }
    }
}
#endif
#endif
