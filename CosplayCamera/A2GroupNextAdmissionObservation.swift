import Foundation

// Values only. Encoding is terminal work; no clock/UUID/provider is sampled by
// these types and no capture/readiness/retirement predicate reads their fields.
struct A2GroupAdmissionNumber:Encodable,Sendable {
    let raw:Double
    init(raw:Double){self.raw=raw}
    private enum CodingKeys:String,CodingKey {case value,bits,classification}
    func encode(to encoder:Encoder)throws {
        var c=encoder.container(keyedBy:CodingKeys.self)
        if raw.isFinite {try c.encode(raw,forKey:.value)}else{try c.encodeNil(forKey:.value)}
        try c.encode(String(raw.bitPattern,radix:16),forKey:.bits)
        try c.encode(raw.isFinite ? "finite":(raw.isNaN ? "nan":(raw>0 ? "positiveInfinity":"negativeInfinity")),forKey:.classification)
    }
}
struct A2GroupAdmissionUnsigned:Encodable,Sendable {
    let raw:UInt64
    init(_ raw:UInt64){self.raw=raw}
    func encode(to encoder:Encoder)throws {var c=encoder.singleValueContainer();try c.encode(String(raw))}
}
struct A2GroupAdmissionFacts:Encodable,Sendable {
    private(set) var numbers:[String:A2GroupAdmissionNumber]=[:],counts:[String:A2GroupAdmissionUnsigned]=[:]
    private(set) var flags:[String:Bool]=[:],labels:[String:String]=[:],reachedClauses:[String]=[]
    private(set) var overflow=false
    mutating func number(_ key:String,_ value:Double){if numbers.count<64 || numbers[key] != nil {numbers[key] = .init(raw:value)}else{overflow=true}}
    mutating func count(_ key:String,_ value:UInt64){if counts.count<64 || counts[key] != nil {counts[key] = .init(value)}else{overflow=true}}
    mutating func flag(_ key:String,_ value:Bool){if flags.count<64 || flags[key] != nil {flags[key]=value}else{overflow=true}}
    mutating func label(_ key:String,_ value:String){if labels.count<64 || labels[key] != nil {labels[key]=value}else{overflow=true}}
    mutating func reached(_ value:String){if reachedClauses.count<64 {reachedClauses.append(value)}else{overflow=true}}
    mutating func merge(_ other:Self){
        for (k,v) in other.numbers {number(k,v.raw)}
        for (k,v) in other.counts {count(k,v.raw)}
        for (k,v) in other.flags {flag(k,v)}
        for (k,v) in other.labels {label(k,v)}
        for v in other.reachedClauses {reached(v)}
        overflow = overflow || other.overflow
    }
    let absentFactMeaning="unreached or unavailable; never an inferred false/zero"
}
struct A2GroupRootReadObservation:Encodable,Sendable {
    let requestedHost:A2GroupAdmissionNumber,leaf:String,providerCallCount:Int?
    let detail:A2GroupRootCurrentObservation?
    let detailBinding:String
}
struct A2GroupProcessObservation:Encodable,Sendable {
    enum Leaf:String,Encodable,Sendable {
        case reentrantDeferred,terminalReconcile,phaseOrSelectionCompound,rootContract,physicalDeadline,idleExpired
        case bootstrapPending,bootstrapBinding,bootstrapCreate,bootstrapClock,ownerMissing,laneLinkOrUnknown
        case laneWritePending,laneSnapshotNil,laneIdentity,laneSetupCounts,laneGenerationAccounting,laneProofIneligible
        case qualityNotReady,qualityQueryHost,lastDistinctMissing,aged,snapshotCount,proofInstall,ready
    }
    let invocation:A2GroupAdmissionUnsigned?,invocationOverflow:Bool,leaf:Leaf,role:Int?
    let phaseBefore:String,phaseAfter:String,stopReasonAfter:String?,facts:A2GroupAdmissionFacts
    let roles:[Int:String],rootRead:A2GroupRootReadObservation?
}
struct A2GroupNextAdmissionObservation:Encodable,Sendable {
    let schema="coscam-N-next-admission-observation-v1"
    let runID:UUID,photoID:Int64,selectionID:UUID,candidate:String
    let outcome:String,leaf:String,keeperPhaseBefore:String?,keeperPhaseAfter:String?
    let lifecycle:String,coordinatorPhaseAfter:String,coordinatorFailureAfter:String?
    let process:A2GroupProcessObservation?,facts:A2GroupAdmissionFacts,roles:[Int:String]
    let rootReads:[A2GroupRootReadObservation]
    let originalRequestHost:A2GroupAdmissionNumber
    let entryReadinessHostMeaning="unmeasured; originalRequestHost is the first existing post-readiness host read, not the exact readiness time"
    let rolesMeaning="Numeric boundary/freshness stages; eligibility budget operands are recorded separately in facts"
    let authority=false,readinessConsumesObservation=false
    func withKeeper(before:String,after:String)->Self {
        .init(runID:runID,photoID:photoID,selectionID:selectionID,candidate:candidate,outcome:outcome,leaf:leaf,
            keeperPhaseBefore:before,keeperPhaseAfter:after,lifecycle:lifecycle,coordinatorPhaseAfter:coordinatorPhaseAfter,
            coordinatorFailureAfter:coordinatorFailureAfter,process:process,facts:facts,roles:roles,rootReads:rootReads,originalRequestHost:originalRequestHost)
    }
    // Never throw into saved truth, cleanup, reuse, or an existing evidence write.
    // A failed metadata encode has an explicit unverified representation.
    var object:[String:Any] {
        do {
            let e=JSONEncoder();e.outputFormatting=[.sortedKeys]
            e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity:"+Infinity",negativeInfinity:"-Infinity",nan:"NaN")
            let data=try e.encode(self)
            guard let value=try JSONSerialization.jsonObject(with:data) as? [String:Any] else {throw CocoaError(.coderInvalidValue)}
            return value
        }catch{return ["schema":schema,"encoding":"unverified","captureAuthority":false]}
    }
}
struct A2GroupAdmissionRefusal:Error,Sendable {let observation:A2GroupNextAdmissionObservation}
@MainActor struct A2GroupNextAdmissionIssue {
    let admission:A2GroupNextLogicalCaptureAdmission,observation:A2GroupNextAdmissionObservation
}
