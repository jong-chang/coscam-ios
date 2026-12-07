import Foundation

enum A2OpticalShutter: Int, Codable, Sendable {
    case quarter = 4, fifteenth = 15, thirtieth = 30, sixtieth = 60, oneTwentyFive = 125, twoFifty = 250
    var exposureSeconds: Double { 1 / Double(rawValue) }
    var readbackTolerance: Double { self == .quarter ? 0.001 : (rawValue >= 125 ? 0.00005 : 0.0001) }
    /// Map UI shutter denominator (e.g. 30 => 1/30) onto the optical catalog.
    static func fromUIDenominator(_ value: Double) -> A2OpticalShutter? {
        let rounded = Int(value.rounded())
        return A2OpticalShutter(rawValue: rounded)
    }
}
// Experimental catalog: v1 fixed100/3200, v2 WB100/5600, v3 ISO200/3200. This value is a request,
// not a qualification of outdoor operation or a measurement of optical timing.
// Construction cannot enable a new ISO/WB/power through a defaulted call site.
struct A2ExposureProfile: Codable, Equatable, Sendable {
    let shutter: A2OpticalShutter
    let iso: Double
    let whiteBalanceKelvin: Float
    let whiteBalanceTint: Float
    let nominalAperture: Double
    let flashPower: String
    let researchEnvelope: Bool
    // R22v4 usability-first (N-light group only). Transient run-local hint: never
    // encoded, never part of profile identity (==), never set by 1/2-light paths.
    private(set) var usability: A2UsabilityRelaxation? = nil
    func withUsability(_ value: A2UsabilityRelaxation?) -> Self {
        var copy = self; copy.usability = (value?.isRelaxing == true && !researchEnvelope) ? value : nil; return copy
    }
    /// Identity excludes `usability`: catalog admission, accepts() and evidence decoding are unchanged.
    static func == (l: Self, r: Self) -> Bool {
        l.shutter == r.shutter && l.iso == r.iso && l.whiteBalanceKelvin == r.whiteBalanceKelvin &&
        l.whiteBalanceTint == r.whiteBalanceTint && l.nominalAperture == r.nominalAperture &&
        l.flashPower == r.flashPower && l.researchEnvelope == r.researchEnvelope
    }
    // Explicit default for existing ordinary callers: no parameter expansion.
    static let referenceFixed = legacy(shutter: .thirtieth)
    static let ordinary = referenceFixed
    static func legacy(shutter: A2OpticalShutter) -> Self {
        .init(shutter: shutter, iso: 100, whiteBalanceKelvin: 3200,
              whiteBalanceTint: 0, nominalAperture: 2.2, flashPower: "M1/128")
    }
    static func experimentalOrdinary(iso: Double = 100, temperature: Double) -> Self? {
        // R22v3: keep prior catalog; warm/UI path uses usableOrdinary for broader user settings.
        guard (iso == 100 && (temperature == 3200 || temperature == 5600)) ||
              (iso == 200 && temperature == 3200) else {return nil}
        return .init(shutter:.thirtieth,iso:iso,whiteBalanceKelvin:Float(temperature),
                     whiteBalanceTint:0,nominalAperture:2.2,flashPower:"M1/128")
    }
    /// User-selected ISO/SS/WB for ordinary warm/flash-sync capture. Sync physics
    /// (clock thresholds) are unchanged; this only stops forcing legacy 100/1/30.
    static func usableOrdinary(shutter: A2OpticalShutter, iso: Double, temperature: Double) -> Self? {
        let allowedISO: Set<Double> = [100, 200, 400, 800]
        let allowedTemp: Set<Double> = [3200, 5600]
        let allowedShutter: Set<A2OpticalShutter> = [.fifteenth, .thirtieth, .sixtieth, .oneTwentyFive, .twoFifty]
        guard allowedISO.contains(iso), allowedTemp.contains(temperature), allowedShutter.contains(shutter) else { return nil }
        return .init(shutter:shutter,iso:iso,whiteBalanceKelvin:Float(temperature),
                     whiteBalanceTint:0,nominalAperture:2.2,flashPower:"M1/128")
    }
    static func researchOrdinary(iso:Double,temperature:Double) -> Self? {
        guard iso.isFinite, temperature.isFinite, A2ResearchEnvelope.isoDomain.contains(iso),
              A2ResearchEnvelope.kelvinDomain.contains(temperature), Double(Float(iso)) == iso,
              Double(Float(temperature)) == temperature else {return nil}
        return .init(shutter:.thirtieth,iso:iso,whiteBalanceKelvin:Float(temperature),
            whiteBalanceTint:0,nominalAperture:2.2,flashPower:"M1/128",researchEnvelope:true)
    }
    var requiresWBApplicationObservation: Bool { researchEnvelope } // R22v3: 5600 uses lock+gain readback like 3200
    var requiresISOExposureAssessment: Bool { researchEnvelope || iso == 200 }
    var profileVersion: Int {
        if researchEnvelope { return 4 }
        if isLegacyEnvelope { return 1 }
        // Preserve historical markers: 5600 was v2 (when observation was required);
        // ISO200@3200 and broader usableOrdinary remain v3. Do not key readiness on version.
        if whiteBalanceKelvin == 5600 { return 2 }
        return 3
    }
    var isAdmittedEnvelope: Bool {
        if researchEnvelope {
            return self == Self.researchOrdinary(iso:iso,temperature:Double(whiteBalanceKelvin))
        }
        if isLegacyEnvelope { return true }
        if self == Self.experimentalOrdinary(temperature:5600) ||
           self == Self.experimentalOrdinary(iso:200,temperature:3200) { return true }
        // R22v3 usable ordinary catalog (user ISO/SS/WB).
        return self == Self.usableOrdinary(shutter:shutter,iso:iso,temperature:Double(whiteBalanceKelvin))
    }
    private init(shutter: A2OpticalShutter, iso: Double, whiteBalanceKelvin: Float,
                 whiteBalanceTint: Float, nominalAperture: Double, flashPower: String, researchEnvelope:Bool=false) {
        self.shutter=shutter; self.iso=iso; self.whiteBalanceKelvin=whiteBalanceKelvin
        self.whiteBalanceTint=whiteBalanceTint; self.nominalAperture=nominalAperture; self.flashPower=flashPower;self.researchEnvelope=researchEnvelope
    }
    // v1 records can only describe this legacy envelope. Evidence decoding
    // cannot construct an unqualified control value before camera preparation.
    enum CodingKeys: String, CodingKey { case shutter, iso, whiteBalanceKelvin, whiteBalanceTint, nominalAperture, flashPower, profileVersion, researchEnvelope }
    init(from decoder: Decoder) throws {
        let c=try decoder.container(keyedBy:CodingKeys.self)
        self.init(shutter:try c.decode(A2OpticalShutter.self,forKey:.shutter),
            iso:try c.decode(Double.self,forKey:.iso),
            whiteBalanceKelvin:try c.decode(Float.self,forKey:.whiteBalanceKelvin),
            whiteBalanceTint:try c.decode(Float.self,forKey:.whiteBalanceTint),
            nominalAperture:try c.decode(Double.self,forKey:.nominalAperture),
            flashPower:try c.decode(String.self,forKey:.flashPower),researchEnvelope:try c.decodeIfPresent(Bool.self,forKey:.researchEnvelope) ?? false)
        let version=try c.decodeIfPresent(Int.self,forKey:.profileVersion) ?? 1
        guard isAdmittedEnvelope, version == profileVersion else {
            throw DecodingError.dataCorrupted(.init(codingPath:decoder.codingPath,
                debugDescription:"Unadmitted A2 v1 exposure profile"))
        }
    }
    func encode(to encoder: Encoder) throws {
        var c=encoder.container(keyedBy:CodingKeys.self)
        try c.encode(shutter,forKey:.shutter);try c.encode(iso,forKey:.iso)
        try c.encode(whiteBalanceKelvin,forKey:.whiteBalanceKelvin);try c.encode(whiteBalanceTint,forKey:.whiteBalanceTint)
        try c.encode(nominalAperture,forKey:.nominalAperture);try c.encode(flashPower,forKey:.flashPower)
        if !isLegacyEnvelope {try c.encode(profileVersion,forKey:.profileVersion)}
        if researchEnvelope {try c.encode(true,forKey:.researchEnvelope)}
    }
    struct Enforcement: Codable, Equatable, Sendable {
        let exposureAndISO: String, aperture: String, whiteBalance: String, flashPower: String
        let wbSetByA2: Bool, selectedFrameSettingsVerified: Bool
    }
    static func enforcement(ordinary: Bool) -> Enforcement {
        .init(exposureAndISO:"setterAndDeviceReadback_notSelectedFrameProof",
            aperture:ordinary ? "savedActualSetterAndNominalReadback" : "savedActualSetter_nominalNotChecked",
            whiteBalance:ordinary ? "lockedGainReadbackOnly" : "notCheckedByDiagnosticEnvelope",
            flashPower:"knownM1over128CommandAndACK_notValueReadbackOrRechargeProof",
            wbSetByA2:false, selectedFrameSettingsVerified:false)
    }
    var isLegacyEnvelope: Bool { !researchEnvelope && self == .legacy(shutter: shutter) }
    var researchRequest:A2ResearchEnvelope.Request {
        .init(iso:iso,kelvin:Double(whiteBalanceKelvin),tint:Double(whiteBalanceTint),
            shutterDenominator:Double(shutter.rawValue),aperture:nominalAperture,nativeZoom:1,
            lens:"main",rawChoice:"bayer",quality:"speed",flashPower:flashPower,exposureAuto:false,whiteBalanceAuto:false)
    }
    func exposureMatches(_ actual: Double) -> Bool {
        // R22v7: a non-main lens may cap the requested duration slightly below the request (v6 device: 超広角/望遠
        // read back 0.032991 s for 1/30, 1.03% short). Accept at most 2% (0.03 EV) shorter, never longer than the
        // request's own tolerance. Main keeps the exact readback tolerance.
        if let u = usability, u.lens != .main {
            let requested = shutter.exposureSeconds
            return actual.isFinite && actual <= requested + shutter.readbackTolerance && actual >= requested * Self.nonMainExposureFloorRatio
        }
        return abs(actual-shutter.exposureSeconds) <= shutter.readbackTolerance
    }
    static let nonMainExposureFloorRatio = 0.98
    func isoMatches(_ actual: Double) -> Bool { abs(actual-iso) <= 3 }
    func apertureMatches(_ actual: Double) -> Bool {
        // R22v4: a non-main lens is compared with its own fixed aperture read at Take start.
        if let u = usability, u.lens != .main { return actual.isFinite && u.lensAperture.isFinite && abs(actual-u.lensAperture) <= 0.06 }
        return actual.isFinite && abs(actual-nominalAperture) <= 0.06
    }
    // Keep Float arithmetic and the AL R3 inclusive gain tolerances unchanged.
    static func whiteBalanceGainMatches(actual: Float, expected: Float, maximum: Float) -> Bool {
        actual.isFinite && expected.isFinite && expected >= 1 && expected <= maximum &&
            abs(actual-expected) <= max(0.002, expected*0.001)
    }
}

// A setter observation in host time. It is not proof of the selected RAW's gains.
struct A2WBApplicationObservation: Codable, Equatable, Sendable {
    let generation: UUID
    let deviceID: String, formatKey: String
    let kelvin: Float
    let appliedHost: Double, callbackHost: Double
    let redGain: Float, greenGain: Float, blueGain: Float
    func temporalStatus(raw: Bool, photoPTS: Double?) -> String {
        guard raw, let photoPTS, photoPTS.isFinite, appliedHost.isFinite else {return "unverified"}
        return photoPTS >= appliedHost ? "notEarlierThanAppliedBuffer_notGainProof" : "predatesAppliedBuffer"
    }
    func matches(profile: A2ExposureProfile) -> Bool {
        profile.whiteBalanceKelvin == kelvin && appliedHost.isFinite && callbackHost.isFinite &&
        appliedHost <= callbackHost && appliedHost > 0 &&
        [redGain,greenGain,blueGain].allSatisfy { $0.isFinite && $0 >= 1 }
    }
}

enum A2APISchedule: String, Codable, Sendable {
    case fixedDelay, nextPreviewBoundary, nearestPreviewBoundary
    var usesPreviewBoundary: Bool { self == .nextPreviewBoundary || self == .nearestPreviewBoundary }
}

enum A2TakeAnchor: String, Codable, Sendable { case willCapture, preAPI }
enum A2APIDelay: Int, Codable, CaseIterable, Sendable {
    case zero = 0, ms30 = 30, ms60 = 60, ms90 = 90, ms120 = 120, ms150 = 150
    var seconds: Double { Double(rawValue) / 1000 }
}
enum A2CaptureEntry: String, Codable, Sendable { case diagnostic, ordinary }
struct A2OpticalConfiguration: Equatable, Sendable {
    let entrySource: A2CaptureEntry
    let runID: UUID
    let referenceOnly: Bool
    let exposureProfile: A2ExposureProfile
    let wbApplication: A2WBApplicationObservation?
    let ordinaryProfilePermit: A2OrdinaryProfilePermit?
    let shutter: A2OpticalShutter
    let takeAnchor: A2TakeAnchor
    let apiDelay: A2APIDelay
    let observePreview: Bool
    let apiSchedule: A2APISchedule
    let phaseBand: A2PhaseBand?
    let comparisonPermitID: UUID?
    let emissionPermit: A2EmissionComparisonPermit?
    let rawChoice: String?
    let takeTagMode: A2TakeTagMode
    init(runID: UUID, referenceOnly: Bool, shutter: A2OpticalShutter, takeAnchor: A2TakeAnchor,
         apiDelay: A2APIDelay, observePreview: Bool, rawChoice: String? = nil, takeTagMode: A2TakeTagMode = .connectionClock, apiSchedule: A2APISchedule = .fixedDelay, phaseBand: A2PhaseBand? = nil, entrySource: A2CaptureEntry = .diagnostic, comparisonPermitID: UUID? = nil, emissionPermit: A2EmissionComparisonPermit? = nil, exposureProfile: A2ExposureProfile? = nil, wbApplication: A2WBApplicationObservation? = nil, ordinaryProfilePermit: A2OrdinaryProfilePermit? = nil) {
        self.entrySource = entrySource; self.comparisonPermitID = comparisonPermitID; self.emissionPermit = emissionPermit
        self.runID = runID; self.referenceOnly = referenceOnly; self.shutter = shutter
        self.exposureProfile = exposureProfile ?? (entrySource == .ordinary ? .referenceFixed : .legacy(shutter: shutter)); self.wbApplication = wbApplication; self.ordinaryProfilePermit = ordinaryProfilePermit
        self.takeAnchor = takeAnchor; self.apiDelay = apiDelay; self.observePreview = observePreview
        self.rawChoice = rawChoice; self.takeTagMode = takeTagMode; self.apiSchedule = apiSchedule; self.phaseBand = phaseBand
    }
    var expectedTake: Bool { emissionPermit.map { $0.mask.expectedCount > 0 } ?? !referenceOnly }
}

enum A2UIComparison: String, CaseIterable, Identifiable, Sendable {
    case proRAWReference, proRAWFlash, bayerReference, bayerFlash, bayerFlash90, bayerFlash150, proRAWProjected78, bayerProjected78, bayerProjected78API90, bayerProjected78API60, bayerProjected78API90Preview, bayerReferenceAPI90Preview, bayerProjected78API90Boundary, bayerProjected78API90Nearest, bayerProjected78API90EarlyBand, bayerProjected78API90LateBand, bayerProjected78API90CentralBand
    var id: String { rawValue }
    var takeTagMode: A2TakeTagMode {
        self == .proRAWProjected78 || self == .bayerProjected78 || self == .bayerProjected78API90 || self == .bayerProjected78API60 || self == .bayerProjected78API90Preview || (self == .bayerProjected78API90Boundary || self == .bayerProjected78API90Nearest || phaseBand != nil) ? .projectedDevicePlus78 : .connectionClock
    }
    static var availableCases: [Self] {
        if A2ProjectedTakeComparison.enabled { return allCases.filter { $0 != .bayerFlash90 && $0 != .bayerFlash150 } }
        return allCases.filter { $0.takeTagMode == .connectionClock && !$0.observePreview }
    }
    var phaseBand: A2PhaseBand? { self == .bayerProjected78API90EarlyBand ? .early : self == .bayerProjected78API90LateBand ? .late : self == .bayerProjected78API90CentralBand ? .central : nil }
    var apiSchedule: A2APISchedule {
        switch self {
        case .bayerProjected78API90Boundary: .nextPreviewBoundary
        case .bayerProjected78API90Nearest, .bayerProjected78API90EarlyBand, .bayerProjected78API90LateBand, .bayerProjected78API90CentralBand: .nearestPreviewBoundary
        default: .fixedDelay
        }
    }
    var observePreview: Bool { self == .bayerProjected78API90Preview || self == .bayerReferenceAPI90Preview || self == .bayerProjected78API90Boundary || self == .bayerProjected78API90Nearest || phaseBand != nil }
    var referenceOnly: Bool { self == .proRAWReference || self == .bayerReference || self == .bayerReferenceAPI90Preview }
    var rawChoice: String { self == .proRAWReference || self == .proRAWFlash || self == .proRAWProjected78 ? "pro-jpeg" : "bayer" }
    var apiDelay: A2APIDelay {
        switch self {
        case .bayerFlash90, .bayerProjected78API90, .bayerProjected78API90Preview, .bayerReferenceAPI90Preview, .bayerProjected78API90Boundary, .bayerProjected78API90Nearest, .bayerProjected78API90EarlyBand, .bayerProjected78API90LateBand, .bayerProjected78API90CentralBand: .ms90
        case .bayerProjected78API60: .ms60
        case .bayerFlash150: .ms150
        default: .ms120
        }
    }
    var title: String {
        switch self {
        case .proRAWReference: "ProRAW参照（発光なし）"
        case .proRAWFlash: A2ProjectedTakeComparison.enabled ? "ProRAW発光（従来接続時計）" : "ProRAW発光"
        case .bayerReference: "Bayer参照（発光なし）"
        case .bayerFlash: A2ProjectedTakeComparison.enabled ? "Bayer発光（従来接続時計）" : "Bayer発光"
        case .bayerFlash90: "Bayer発光（90 ms）"
        case .bayerFlash150: "Bayer発光（150 ms）"
        case .proRAWProjected78: "ProRAW発光（投影時計+78 ms仮説）"
        case .bayerProjected78: "Bayer発光（投影+78 ms・API待ち120 ms）"
        case .bayerProjected78API90: "Bayer発光（投影+78 ms・API待ち90 ms）"
        case .bayerProjected78API60: "Bayer発光（投影+78 ms・API待ち60 ms）"
        case .bayerProjected78API90Preview: "Bayer発光（投影+78 ms・API待ち90 ms・preview ON）"
        case .bayerReferenceAPI90Preview: "Bayer参照（発光なし・API待ち90 ms・preview ON）"
        case .bayerProjected78API90Boundary: "Bayer発光（投影+78 ms・API90 ms下限→次PTS境界）"
        case .bayerProjected78API90Nearest: "Bayer発光（投影+78 ms・API名目90 ms中心→最近傍PTS）"
        case .bayerProjected78API90EarlyBand: "Bayer発光（投影+78 ms・API最近傍90・早い帯74–77 ms）"
        case .bayerProjected78API90LateBand: "Bayer発光（投影+78 ms・API最近傍90・遅い帯103–106 ms）"
        case .bayerProjected78API90CentralBand: "Bayer発光（投影+78 ms・API最近傍90・中央帯85–92 ms）"
        }
    }
}
// Explicit internal comparison capability. The old early-clock flag remains
// non-firing only; mixing the two flags grants no optical comparison capability.
enum A2ProjectedTakeComparison {
    static var enabled: Bool {
#if DEBUG && COSCAM_INTERNAL_TOOLS && COSCAM_A2_OPTICAL_UI
        CameraDeveloperTools.arguments.contains("--cos-cam-a2-projected-take-comparison") &&
            !CameraDeveloperTools.arguments.contains("--cos-cam-a2-early-clock-callbacks")
#else
        false
#endif
    }
    static func accepts(_ c: A2OpticalConfiguration) -> Bool {
        let additionalBayerDelay = !c.referenceOnly && c.rawChoice == "bayer" &&
            c.takeTagMode == .projectedDevicePlus78 && (c.apiDelay == .ms90 || c.apiDelay == .ms60)
        let previewPair = c.observePreview && c.rawChoice == "bayer" && c.apiDelay == .ms90 &&
            (c.referenceOnly ? c.takeTagMode == .connectionClock : c.takeTagMode == .projectedDevicePlus78)
        return enabled && A2OpticalUserInterface.accepts(c) && c.shutter == .thirtieth &&
            c.takeAnchor == .preAPI && (previewPair || (!c.observePreview && (c.apiDelay == .ms120 || additionalBayerDelay))) &&
            (c.rawChoice == "pro-jpeg" || c.rawChoice == "bayer") &&
            (!c.referenceOnly || c.takeTagMode == .connectionClock) &&
            (c.apiSchedule == .fixedDelay || (previewPair && !c.referenceOnly && c.takeTagMode == .projectedDevicePlus78))
    }
}

// An explicit selected-target/tap capability, independent of diagnostic flags.
// Only this exact immutable profile is available through ordinary entry.
enum A2OrdinaryCapture {
    static func configuration(runID: UUID, profile:A2ExposureProfile = .referenceFixed, wbApplication:A2WBApplicationObservation? = nil, ordinaryProfilePermit:A2OrdinaryProfilePermit? = nil) -> A2OpticalConfiguration {
        .init(runID:runID,referenceOnly:false,shutter:.thirtieth,takeAnchor:.preAPI,apiDelay:.ms90,
              observePreview:true,rawChoice:"bayer",takeTagMode:.projectedDevicePlus78,
              apiSchedule:.nearestPreviewBoundary,phaseBand:.central,entrySource:.ordinary,exposureProfile:profile,wbApplication:wbApplication,ordinaryProfilePermit:ordinaryProfilePermit)
    }
    static func accepts(_ c:A2OpticalConfiguration) -> Bool {
        !c.exposureProfile.researchEnvelope && c.exposureProfile.isAdmittedEnvelope && c.shutter == .thirtieth &&
        (c.exposureProfile.requiresWBApplicationObservation ? c.wbApplication?.matches(profile:c.exposureProfile) == true : c.wbApplication == nil) &&
        (c.ordinaryProfilePermit.map { $0.matches(runID:c.runID,profile:c.exposureProfile,wb:c.wbApplication,expectedCount:1) } ?? c.exposureProfile.isLegacyEnvelope) &&
        c == configuration(runID:c.runID,profile:c.exposureProfile,wbApplication:c.wbApplication,ordinaryProfilePermit:c.ordinaryProfilePermit)
    }
    static func settingsRejection(mainLens:Bool,zoom:Double,format:String,rawChoice:String,mode:Int,
                                  shutter:Double,iso:Double,aperture:Double,whiteBalanceAuto:Bool,temperature:Double,tracking:Bool) -> String? {
        // R22v3b: usableOrdinary owns UI shutter. experimentalOrdinary is 1/30-only alias —
        // never let it win over a non-1/30 UI shutter (that forced rows2-5 back to 1/30).
        let shutterCase = A2OpticalShutter.fromUIDenominator(shutter)
        let profile: A2ExposureProfile? = {
            if let shutterCase, let usable = A2ExposureProfile.usableOrdinary(shutter:shutterCase,iso:iso,temperature:temperature) {
                return usable
            }
            // Only when UI shutter is exactly 1/30 (or unmapped) allow experimental 1/30 alias.
            if shutterCase == nil || shutterCase == .thirtieth {
                return A2ExposureProfile.experimentalOrdinary(iso:iso,temperature:temperature)
            }
            return nil
        }()
        guard let profile else {
            return "A2のISO/SS/WB組み合わせを確認してください（ISO100/200/400/800・SS15/30/60/125/250・WB3200/5600）"
        }
        if !mainLens || !zoom.isFinite || abs(zoom-1)>=0.001 {return "A2は主カメラ1倍で撮影してください"}
        if format != "raw" || rawChoice != "bayer" {return "A2は保存形式をBayer RAWにしてください"}
        if mode != 2 { return "A2は手動露出にしてください（手動露出以外は未検証です）" }
        if shutter != Double(profile.shutter.rawValue) {
            return "シャッター速度がA2カタログと一致しません（UI=\(Int(shutter.rounded())) / profile=1/\(profile.shutter.rawValue)）"
        }
        if !profile.apertureMatches(aperture) { return "A2は指定絞りf/2.2の条件のみ使用できます（他の絞り値は未検証です）" }
        if whiteBalanceAuto { return "A2はホワイトバランスのオートをOFFにしてください" }
        if temperature != Double(profile.whiteBalanceKelvin) { return "A2のWBは3200 Kまたは5600 Kのみです" }
        if tracking {return "A2は追跡をOFFにしてください"}
        return nil
    }
    /// R22v4 usability-first (owner policy) for the N-light (3+) group shutter only.
    /// Removes the 絞り優先 / WBオート / 超広角 / 望遠 usability guards. The catalog,
    /// Bayer RAW, lens-native 1×, tracking OFF and all sync physics stay unchanged.
    /// Non-relaxed inputs return exactly the v3c catalog profile (usability == nil).
    static func usabilityFirstNGroup(_ input: A2UsabilityInput) -> (profile: A2ExposureProfile?, rejection: String?) {
        let verdict = A2UsabilityFirstPolicy.decide(input)
        guard let decision = verdict.decision else { return (nil, verdict.rejection ?? A2UsabilityFirstPolicy.catalogMessage) }
        guard let shutter = A2OpticalShutter(rawValue: decision.shutterDenominator),
              let base = A2ExposureProfile.usableOrdinary(shutter: shutter, iso: decision.iso, temperature: decision.kelvin) else {
            return (nil, A2UsabilityFirstPolicy.catalogMessage)
        }
        return (base.withUsability(decision.relaxation), nil)
    }
}

// Selected two-peer ordinary capture has its own exact profile. The single
// peer profile above and explicit comparison capability below stay separate.
// This is a bounded empirical phase choice, not optical synchronization proof.
enum A2OrdinaryDualCapture {
    static func configuration(runID: UUID, profile:A2ExposureProfile = .referenceFixed, wbApplication:A2WBApplicationObservation? = nil, ordinaryProfilePermit:A2OrdinaryProfilePermit? = nil) -> A2OpticalConfiguration {
        .init(runID:runID,referenceOnly:false,shutter:.thirtieth,takeAnchor:.preAPI,apiDelay:.ms90,
              observePreview:true,rawChoice:"bayer",takeTagMode:.projectedDevicePlus78,
              apiSchedule:.nearestPreviewBoundary,phaseBand:.early,entrySource:.ordinary,exposureProfile:profile,wbApplication:wbApplication,ordinaryProfilePermit:ordinaryProfilePermit)
    }
    static func accepts(_ c:A2OpticalConfiguration) -> Bool {
        !c.exposureProfile.researchEnvelope && c.exposureProfile.isAdmittedEnvelope && c.shutter == .thirtieth &&
        (c.exposureProfile.requiresWBApplicationObservation ? c.wbApplication?.matches(profile:c.exposureProfile) == true : c.wbApplication == nil) &&
        (c.ordinaryProfilePermit.map { $0.matches(runID:c.runID,profile:c.exposureProfile,wb:c.wbApplication,expectedCount:2) } ?? c.exposureProfile.isLegacyEnvelope) &&
        c == configuration(runID:c.runID,profile:c.exposureProfile,wbApplication:c.wbApplication,ordinaryProfilePermit:c.ordinaryProfilePermit)
    }
}

// Immutable shutter-time selection; the two first connections bind once.
// A request is counted only immediately before its irreversible primary write.
struct A2OrdinaryDualRunBinding {
    let runID: UUID, primaryID: UUID, secondaryID: UUID
    private(set) var primaryConnection: UUID?
    private(set) var secondaryConnection: UUID?
    private(set) var primaryRequests = 0
    init?(runID: UUID, primaryID: UUID, secondaryID: UUID) {
        guard primaryID != secondaryID else { return nil }
        self.runID = runID; self.primaryID = primaryID; self.secondaryID = secondaryID
    }
    func matchesSelection(runID: UUID, primaryID: UUID?, secondaryID: UUID?) -> Bool {
        self.runID == runID && self.primaryID == primaryID && self.secondaryID == secondaryID
    }
    mutating func bindPrimary(runID: UUID, deviceID: UUID, connection: UUID) -> Bool {
        guard self.runID == runID, primaryID == deviceID, primaryConnection == nil, primaryRequests == 0 else { return false }
        primaryConnection = connection; return true
    }
    mutating func bindSecondary(runID: UUID, deviceID: UUID, connection: UUID) -> Bool {
        guard self.runID == runID, secondaryID == deviceID, secondaryConnection == nil, primaryRequests == 0 else { return false }
        secondaryConnection = connection; return true
    }
    func matchesConnections(runID: UUID, primaryID: UUID, primaryConnection: UUID,
                            secondaryID: UUID, secondaryConnection: UUID) -> Bool {
        matchesSelection(runID: runID, primaryID: primaryID, secondaryID: secondaryID) &&
            self.primaryConnection == primaryConnection && self.secondaryConnection == secondaryConnection
    }
    mutating func recordPrimaryRequest(runID: UUID, connection: UUID) -> Bool {
        guard self.runID == runID, primaryConnection == connection,
              secondaryConnection != nil, primaryRequests == 0 else { return false }
        primaryRequests = 1; return true
    }
}

// Preparation may observe a transient clock window until its fixed limit.
// A transient on one peer must never hide a terminal failure on the other.
enum A2ProjectionPreparationPolicy {
    static func isTransient(_ reason: String) -> Bool {
        ["projection_warming", "projection_stale", "projection_unstableResidual", "projection_delayedHandler",
         "secondary_projection_warming", "secondary_projection_stale", "secondary_projection_unstableResidual",
         "secondary_projection_delayedHandler"].contains(reason)
    }
    static func combinedReason(primary: String, secondary: String?) -> String {
        let failures = [primary, secondary ?? "usable"].filter { $0 != "usable" }
        return failures.first(where: { !isTransient($0) }) ?? failures.first ?? "usable"
    }
}

// A separate, memory-only capability. Ordinary acceptance above stays exact.
// Arming performs no connection, camera, clock, power or Take operation.
struct A2DualPhasePermit: Equatable, Sendable {
    static let armingLifetime: Double = 60
    let runID: UUID, primaryID: UUID, secondaryID: UUID
    let band: A2PhaseBand
    let armedHost: Double, expiresHost: Double
    init?(runID: UUID, primaryID: UUID, secondaryID: UUID, band: A2PhaseBand, at host: Double) {
        guard primaryID != secondaryID, band == .early || band == .central,
              host.isFinite, (host + Self.armingLifetime).isFinite else { return nil }
        self.runID=runID; self.primaryID=primaryID; self.secondaryID=secondaryID
        self.band=band; armedHost=host; expiresHost=host+Self.armingLifetime
    }
    var configuration: A2OpticalConfiguration {
        .init(runID:runID,referenceOnly:false,shutter:.thirtieth,takeAnchor:.preAPI,apiDelay:.ms90,
              observePreview:true,rawChoice:"bayer",takeTagMode:.projectedDevicePlus78,
              apiSchedule:.nearestPreviewBoundary,phaseBand:band,entrySource:.ordinary,comparisonPermitID:runID)
    }
    var title: String { band == .early ? "早い帯 74–77 ms" : "中央帯 85–92 ms" }
}
struct A2DualPhaseAuthorization: Sendable {
    private(set) var armed: A2DualPhasePermit?
    private(set) var active: A2DualPhasePermit?
    private(set) var primaryConnection: UUID?
    mutating func arm(_ permit: A2DualPhasePermit) -> Bool {
        guard active == nil else { return false }
        armed=permit; primaryConnection=nil; return true
    }
    // The shutter consumes once. Repeated validation never consumes again.
    // The 60 s expiry applies before the tap; existing connection deadlines own the run.
    mutating func consume(primaryID: UUID?, secondaryID: UUID?, at host: Double,
                          foreground: Bool) -> A2DualPhasePermit? {
        guard let permit=armed else { return nil }
        armed=nil
        guard active == nil, foreground, host.isFinite,
              host >= permit.armedHost, host < permit.expiresHost,
              primaryID == permit.primaryID, secondaryID == permit.secondaryID else { return nil }
        active=permit; primaryConnection=nil; return permit
    }
    // The run's first fresh connection is expected. A replacement is not.
    mutating func bindPrimary(runID: UUID, deviceID: UUID, connection: UUID) -> Bool {
        guard let active, active.runID == runID, active.primaryID == deviceID,
              primaryConnection == nil else { return false }
        primaryConnection=connection; return true
    }
    func accepts(_ configuration: A2OpticalConfiguration, primaryID: UUID?, secondaryID: UUID?,
                 connection: UUID) -> Bool {
        guard let active, configuration == active.configuration,
              primaryID == active.primaryID, secondaryID == active.secondaryID else { return false }
        return primaryConnection == nil || primaryConnection == connection
    }
    mutating func clearArmed() { armed=nil }
    mutating func invalidate() { armed=nil; active=nil; primaryConnection=nil }
}

// A separate one-tap emission comparison. The selected physical A/B identities
// never change meaning; OFF still prepares both peers and the same early grid.
// Its exact shared-early profile permits one fresh camera preparation only
// before any sender, group admission, Take permit/request or API entry. The
// original run, mask, connections and deadline remain unchanged; no shot retry.
enum A2EmissionMask: String, Codable, CaseIterable, Sendable {
    case off, a, b, ab
    var includesPrimary: Bool { self == .a || self == .ab }
    var includesSecondary: Bool { self == .b || self == .ab }
    var expectedCount: Int { (includesPrimary ? 1 : 0) + (includesSecondary ? 1 : 0) }
    var title: String {
        switch self {
        case .off: "OFF（送信0）"
        case .a: "Aのみ（送信1）"
        case .b: "Bのみ（送信1）"
        case .ab: "AB（送信2）"
        }
    }
}
struct A2EmissionComparisonPermit: Codable, Equatable, Sendable {
    static let armingLifetime: Double = 60
    let runID: UUID, primaryID: UUID, secondaryID: UUID
    let mask: A2EmissionMask
    let armedHost: Double, expiresHost: Double
    let researchAdmission:A2ResearchEnvelope.Admission?
    let researchProfile:A2ExposureProfile?
    let researchWBApplication:A2WBApplicationObservation?
    init?(runID: UUID, primaryID: UUID, secondaryID: UUID, mask: A2EmissionMask, at host: Double) {
        guard primaryID != secondaryID, host.isFinite,
              (host + Self.armingLifetime).isFinite else { return nil }
        self.runID=runID; self.primaryID=primaryID; self.secondaryID=secondaryID
        self.mask=mask; armedHost=host; expiresHost=host+Self.armingLifetime
        researchAdmission=nil;researchProfile=nil;researchWBApplication=nil
    }
    init?(research admission:A2ResearchEnvelope.Admission,profile:A2ExposureProfile,wb:A2WBApplicationObservation,at host:Double) {
        guard admission.isStructurallyValid,profile.researchEnvelope,profile.isAdmittedEnvelope,
              admission.matchesWBApplication(wb,profile:profile),wb.callbackHost <= host,
              admission.validates(currentIdentity:admission.snapshot.identity,currentGeneration:admission.snapshot.generation,now:host) else {return nil}
        let expiration=min(host+Self.armingLifetime,admission.snapshot.observedHost+admission.maximumAgeSeconds)
        guard expiration.isFinite,expiration > host else {return nil}
        runID=admission.runID;primaryID=admission.peerIDs[0];secondaryID=admission.peerIDs[1]
        mask=admission.mask == .off ? .off : .ab;armedHost=host
        expiresHost=expiration
        researchAdmission=admission;researchProfile=profile;researchWBApplication=wb
    }
    var structurallyValid:Bool {
        if let a=researchAdmission,let p=researchProfile,let wb=researchWBApplication {
            return A2EmissionComparisonPermit(research:a,profile:p,wb:wb,at:armedHost) == self
        }
        return researchAdmission == nil && researchProfile == nil && researchWBApplication == nil &&
            A2EmissionComparisonPermit(runID:runID,primaryID:primaryID,secondaryID:secondaryID,mask:mask,at:armedHost) == self
    }
    var configuration: A2OpticalConfiguration {
        .init(runID:runID,referenceOnly:false,shutter:.thirtieth,takeAnchor:.preAPI,apiDelay:.ms90,
              observePreview:true,rawChoice:"bayer",takeTagMode:.projectedDevicePlus78,
              apiSchedule:.nearestPreviewBoundary,phaseBand:.early,entrySource:.ordinary,
              emissionPermit:self,exposureProfile:researchProfile,wbApplication:researchWBApplication)
    }
    var title: String { (researchAdmission == nil ? "共通早い帯・" : "研究可変条件・") + mask.title }
}
struct A2EmissionComparisonAuthorization: Sendable {
    private(set) var armed: A2EmissionComparisonPermit?
    private(set) var active: A2EmissionComparisonPermit?
    private(set) var primaryConnection: UUID?
    private(set) var secondaryConnection: UUID?
    var connectionsBound: Bool { primaryConnection != nil && secondaryConnection != nil && primaryConnection != secondaryConnection }
    mutating func arm(_ permit: A2EmissionComparisonPermit) -> Bool {
        guard active == nil,permit.structurallyValid else { return false }
        armed=permit; primaryConnection=nil; secondaryConnection=nil; return true
    }
    mutating func consume(primaryID: UUID?, secondaryID: UUID?, at host: Double,
                          foreground: Bool) -> A2EmissionComparisonPermit? {
        guard let permit=armed else { return nil }
        armed=nil
        guard active == nil, permit.structurallyValid, foreground, host.isFinite,
              host >= permit.armedHost, host < permit.expiresHost,
              primaryID == permit.primaryID, secondaryID == permit.secondaryID else { return nil }
        active=permit; primaryConnection=nil; secondaryConnection=nil; return permit
    }
    mutating func bindPrimary(runID: UUID, deviceID: UUID, connection: UUID) -> Bool {
        guard let active, active.runID == runID, active.primaryID == deviceID,
              primaryConnection == nil, secondaryConnection != connection else { return false }
        primaryConnection=connection; return true
    }
    mutating func bindSecondary(runID: UUID, deviceID: UUID, connection: UUID) -> Bool {
        guard let active, active.runID == runID, active.secondaryID == deviceID,
              secondaryConnection == nil, primaryConnection != connection else { return false }
        secondaryConnection=connection; return true
    }
    func accepts(_ configuration: A2OpticalConfiguration, primaryID: UUID?, secondaryID: UUID?,
                 connection: UUID, secondaryConnection: UUID? = nil) -> Bool {
        guard let active, active.structurallyValid, configuration == active.configuration,
              primaryID == active.primaryID, secondaryID == active.secondaryID,
              primaryConnection == nil || primaryConnection == connection else { return false }
        if let secondaryConnection { return self.secondaryConnection == secondaryConnection && connection != secondaryConnection }
        return true
    }
    mutating func clearArmed() { armed=nil }
    mutating func invalidate() { armed=nil; active=nil; primaryConnection=nil; secondaryConnection=nil }
}

enum A2RAWSelection {
    static func matches(requested: String?, bayer: Bool, proRAW: Bool) -> Bool {
        guard let requested else { return true } // Legacy non-UI trial retains its prior format.
        switch requested {
        case "bayer": return bayer && !proRAW
        case "pro-jpeg": return proRAW && !bayer
        default: return false
        }
    }
}

// The UI build has no launch-triggered A2 authority. A fresh foreground tap
// creates one immutable experiment; cancellation/cleanup never re-arms it.
enum A2OpticalUserInterface {
    static var compiledIn: Bool {
#if DEBUG && COSCAM_INTERNAL_TOOLS && COSCAM_A2_OFFICIAL_TRANSPORT && COSCAM_A2_OPTICAL_ONCE && COSCAM_A2_OPTICAL_UI
        true
#else
        false
#endif
    }
    static func configuration(runID: UUID, comparison: A2UIComparison = .proRAWFlash) -> A2OpticalConfiguration {
        A2OpticalConfiguration(runID: runID, referenceOnly: comparison.referenceOnly, shutter: .thirtieth,
            takeAnchor: .preAPI, apiDelay: comparison.apiDelay, observePreview: comparison.observePreview, rawChoice: comparison.rawChoice, takeTagMode: comparison.takeTagMode, apiSchedule: comparison.apiSchedule, phaseBand: comparison.phaseBand)
    }
    static func accepts(_ condition: A2OpticalConfiguration) -> Bool {
        A2UIComparison.availableCases.contains { configuration(runID: condition.runID, comparison: $0) == condition }
    }
}

struct A2UIOneShotAuthorization: Sendable {
    enum Phase: String, Sendable { case idle, authorized, connecting, finishing, blocked }
    private(set) var phase: Phase = .idle
    private(set) var configuration: A2OpticalConfiguration?
    private(set) var blockedRunID: UUID?
    mutating func begin(runID: UUID, foreground: Bool, cameraReady: Bool,
                        restorationPending: Bool, comparison: A2UIComparison = .proRAWFlash) -> A2OpticalConfiguration? {
        guard phase == .idle, foreground, cameraReady, !restorationPending else { return nil }
        let condition = A2OpticalUserInterface.configuration(runID: runID, comparison: comparison)
        configuration = condition; phase = .authorized
        return condition
    }
    mutating func beginOrdinary(runID:UUID,foreground:Bool,cameraReady:Bool,restorationPending:Bool,dualSelected:Bool=false,profile:A2ExposureProfile = .referenceFixed,wbApplication:A2WBApplicationObservation? = nil,ordinaryProfilePermit:A2OrdinaryProfilePermit? = nil) -> A2OpticalConfiguration? {
        guard phase == .idle,foreground,cameraReady,!restorationPending else {return nil}
        guard !profile.researchEnvelope,profile.isAdmittedEnvelope,profile.shutter == .thirtieth,
              (profile.requiresWBApplicationObservation ? wbApplication?.matches(profile:profile) == true : wbApplication == nil),
              (ordinaryProfilePermit.map { $0.matches(runID:runID,profile:profile,wb:wbApplication,expectedCount:dualSelected ? 2 : 1) } ?? profile.isLegacyEnvelope) else {return nil}
        let condition=dualSelected ? A2OrdinaryDualCapture.configuration(runID:runID,profile:profile,wbApplication:wbApplication,ordinaryProfilePermit:ordinaryProfilePermit) : A2OrdinaryCapture.configuration(runID:runID,profile:profile,wbApplication:wbApplication,ordinaryProfilePermit:ordinaryProfilePermit)
        configuration=condition;phase = .authorized;return condition
    }
    mutating func beginPhaseComparison(_ permit: A2DualPhasePermit, foreground: Bool,
                                       cameraReady: Bool, restorationPending: Bool) -> A2OpticalConfiguration? {
        guard phase == .idle, foreground, cameraReady, !restorationPending else { return nil }
        let condition=permit.configuration
        configuration=condition; phase = .authorized; return condition
    }
    mutating func beginEmissionComparison(_ permit: A2EmissionComparisonPermit, foreground: Bool,
                                          cameraReady: Bool, restorationPending: Bool) -> A2OpticalConfiguration? {
        guard phase == .idle, foreground, cameraReady, !restorationPending,permit.structurallyValid else { return nil }
        let condition=permit.configuration
        configuration=condition; phase = .authorized; return condition
    }
    mutating func startConnection(runID: UUID) -> Bool {
        guard phase == .authorized, configuration?.runID == runID else { return false }
        phase = .connecting; return true
    }
    func isCurrent(_ condition: A2OpticalConfiguration) -> Bool {
        configuration == condition && (phase == .authorized || phase == .connecting)
    }
    mutating func invalidate(runID: UUID) {
        guard configuration?.runID == runID else { return }
        phase = .finishing
    }
    mutating func finish(runID: UUID, restorationVerified: Bool) {
        guard configuration?.runID == runID else { return }
        configuration = nil; phase = restorationVerified ? .idle : .blocked
        blockedRunID = restorationVerified ? nil : runID
    }
    // Retires this exact blocked UI run only. Transport/camera/restoration and
    // durable parent receipts are proved by the caller; no capture is granted.
    // Future replay/consumption history on this value is preserved.
    mutating func retireKnownNoPhotoBlocked(runID: UUID, durableUIReceiptHash: String) -> Bool {
        guard phase == .blocked, configuration == nil, blockedRunID == runID,
              durableUIReceiptHash.utf8.count == 64,
              durableUIReceiptHash.utf8.allSatisfy({(48...57).contains($0) || (97...102).contains($0)}) else {return false}
        blockedRunID=nil;phase = .idle;return true
    }
}

enum A2OpticalLaunch {
    static var configuration: A2OpticalConfiguration? {
#if DEBUG && COSCAM_INTERNAL_TOOLS && COSCAM_A2_OFFICIAL_TRANSPORT && COSCAM_A2_OPTICAL_ONCE
        return A2OpticalUserInterface.compiledIn ? nil : parseConfiguration(CameraDeveloperTools.arguments)
#else
        return nil
#endif
    }
    static var runID: UUID? { configuration?.runID }
    static func parse(_ arguments: [String]) -> UUID? { parseConfiguration(arguments)?.runID }
    static func parseConfiguration(_ arguments: [String]) -> A2OpticalConfiguration? {
        let required = ["--cos-cam-check-a2-official-clock", "--cos-cam-a2-initial-time-once",
                        "--cos-cam-check-a2-optical-once", "--cos-cam-a2-low-power-confirmed"]
        let referenceFlag = "--cos-cam-a2-reference-no-take"
        let preAPIFlag = "--cos-cam-a2-take-pre-api"
        let previewFlag = "--cos-cam-a2-observe-preview"
        let allowed = required + [referenceFlag, preAPIFlag, previewFlag, "--cos-cam-show-diagnostics"]
        guard required.allSatisfy(arguments.contains),
              arguments.filter({ $0 == referenceFlag }).count <= 1,
              arguments.filter({ $0 == preAPIFlag }).count <= 1,
              arguments.filter({ $0 == previewFlag }).count <= 1,
              !arguments.contains(where: { $0.hasPrefix("--cos-cam-") && !allowed.contains($0) }),
              !arguments.contains(where: { $0.hasPrefix("--a2-prepare-run-id") }) else { return nil }
        let prefix = "--a2-optical-run-id="
        let ids = arguments.filter { $0.hasPrefix(prefix) }
        guard ids.count == 1, let runID = UUID(uuidString: String(ids[0].dropFirst(prefix.count))) else { return nil }
        let shutterPrefix = "--a2-optical-shutter="
        let shutterArgs = arguments.filter { $0.hasPrefix("--a2-optical-shutter") }
        guard shutterArgs.count <= 1 else { return nil }
        let shutter: A2OpticalShutter
        if let argument = shutterArgs.first {
            guard argument.hasPrefix(shutterPrefix),
                  ["4", "15", "30", "60"].contains(String(argument.dropFirst(shutterPrefix.count))),
                  let value = Int(argument.dropFirst(shutterPrefix.count)), let parsed = A2OpticalShutter(rawValue: value) else { return nil }
            shutter = parsed
        } else { shutter = .quarter }
        let delayPrefix = "--a2-optical-api-delay-ms="
        let delays = arguments.filter { $0.hasPrefix("--a2-optical-api-delay") }
        guard delays.count <= 1 else { return nil }
        let delay: A2APIDelay
        if let argument = delays.first {
            let text = String(argument.dropFirst(delayPrefix.count))
            guard argument.hasPrefix(delayPrefix), A2APIDelay.allCases.map({ String($0.rawValue) }).contains(text),
                  let value = Int(text), let parsed = A2APIDelay(rawValue: value) else { return nil }
            delay = parsed
        } else { delay = .zero }
        let anchor: A2TakeAnchor = arguments.contains(preAPIFlag) ? .preAPI : .willCapture
        guard anchor == .preAPI || delay == .zero else { return nil }
        return A2OpticalConfiguration(runID: runID, referenceOnly: arguments.contains(referenceFlag), shutter: shutter,
            takeAnchor: anchor, apiDelay: delay, observePreview: arguments.contains(previewFlag))
    }
    static func consume(_ runID: UUID, in folder: URL) throws -> Bool {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let marker = folder.appendingPathComponent("consumed-" + runID.uuidString)
        do {
            try Data("A2 diagnostic once; automatic retry forbidden\n".utf8).write(to: marker, options: .withoutOverwriting)
            return true
        } catch let error as CocoaError where error.code == .fileWriteFileExists { return false }
    }
}

// A separate non-firing entry. Mixed optical/preparation flags authorize neither.
// Its ID is consumed only in A2PrepareOnly/, never in A2OpticalOnce/.
enum A2PreparationLaunch {
    static var runID: UUID? {
#if DEBUG && COSCAM_INTERNAL_TOOLS && COSCAM_A2_OFFICIAL_TRANSPORT && COSCAM_A2_OPTICAL_ONCE
        return A2OpticalUserInterface.compiledIn ? nil : parse(CameraDeveloperTools.arguments)
#else
        return nil
#endif
    }
    static func parse(_ arguments: [String]) -> UUID? {
        let required = ["--cos-cam-check-a2-official-clock", "--cos-cam-a2-initial-time-once",
                        "--cos-cam-check-a2-prepare-only"]
        guard required.allSatisfy(arguments.contains),
              !arguments.contains(where: { $0.hasPrefix("--cos-cam-") && !required.contains($0) && $0 != "--cos-cam-show-diagnostics" }),
              !arguments.contains(where: { $0.hasPrefix("--a2-optical-") }) else { return nil }
        let prefix = "--a2-prepare-run-id="
        let ids = arguments.filter { $0.hasPrefix(prefix) }
        guard ids.count == 1 else { return nil }
        return UUID(uuidString: String(ids[0].dropFirst(prefix.count)))
    }
}

enum A2OpticalSaveFailure: String {
    case takeNotSent, unexpectedTake, referenceNotVerified, missingAsset, normalCompletionFailed
    static func evaluate(takeSent: Bool, assetID: String?, normalCompletion: Bool?,
                         expectedTake: Bool = true, referenceObserved: Bool = false, transportTakeWrites: Int? = nil) -> Self? {
        if expectedTake {
            if !takeSent { return .takeNotSent }
        } else {
            if takeSent || transportTakeWrites.map({ $0 > 0 }) == true { return .unexpectedTake }
            if !referenceObserved || transportTakeWrites != 0 { return .referenceNotVerified }
        }
        if assetID?.isEmpty != false { return .missingAsset }
        if normalCompletion != true { return .normalCompletionFailed }
        return nil
    }
    var message: String {
        switch self {
        case .takeNotSent: return "Takeを送信できませんでした。取得済み写真は保持します"
        case .unexpectedTake: return "対照条件にTake送信が混入しました。取得済み写真は保持します"
        case .referenceNotVerified: return "対照条件のTake抑止を検証できません。取得済み写真は保持します"
        case .missingAsset: return "写真保存を確認できません。取得済み診断原本は保持します"
        case .normalCompletionFailed: return "写真はPhotosに追加されましたが、通常保存の後続検証またはセット記録が失敗しました"
        }
    }
}

// A syntax observation only. The two fields are *hypothesized* packed BCD
// microseconds; neither field is treated as an exposure or emission timestamp.
struct A2FFE1Observation: Codable, Equatable, Sendable {
    let firstBCDValue: UInt64
    let secondBCDValue: UInt64
    let encodingHypothesis = "two big-endian packed-BCD fields; microsecond units unverified"
    static func parse(_ data: Data) -> Self? {
        let bytes = [UInt8](data)
        guard bytes.count == 19, bytes[0] == 0xA1, bytes[1] == 0xB2 else { return nil }
        var crc: UInt8 = 0
        for byte in bytes.dropLast() {
            crc ^= byte
            for _ in 0..<8 { crc = crc & 1 == 0 ? crc >> 1 : (crc >> 1) ^ 0x8C }
        }
        guard crc == bytes.last else { return nil }
        func bcd(_ range: Range<Int>) -> UInt64? {
            var number: UInt64 = 0
            for index in range {
                let upper = bytes[index] >> 4, lower = bytes[index] & 15
                guard upper <= 9, lower <= 9 else { return nil }
                number = number * 100 + UInt64(upper) * 10 + UInt64(lower)
            }
            return number
        }
        guard let first = bcd(2..<10), let second = bcd(10..<18) else { return nil }
        return Self(firstBCDValue: first, secondBCDValue: second)
    }
}

struct A2TakeOnceGate: Sendable {
    let connection: UUID
    let deadlineHost: Double
    private(set) var photoID: Int64?
    private(set) var attempted = false
    private(set) var cancelled = false
    mutating func bind(photoID: Int64) -> Bool {
        guard self.photoID == nil, !cancelled, photoID > 0 else { return false }
        self.photoID = photoID; return true
    }
    mutating func consume(photoID: Int64, connection: UUID, callbackHost: Double, now: Double,
                          foreground: Bool, cameraReadbackValid: Bool) -> Bool {
        guard self.connection == connection, self.photoID == photoID, !attempted, !cancelled else { return false }
        // A failed attempt never becomes eligible on a subsequent callback.
        attempted = true
        return foreground && cameraReadbackValid && callbackHost.isFinite && now.isFinite &&
            callbackHost >= 0 && now >= callbackHost && now - callbackHost < 0.050 && now < deadlineHost
    }
    mutating func cancel() { cancelled = true }
}

// Exact commands independently associated with the official UI's M and 1/128
// selections. A4/A1 are acknowledgments, not setting-value readback.
struct A2LowPowerPreparation: Sendable {
    enum Phase: String, Sendable { case idle, needsMode, awaitingMode, needsPower, awaitingPower, prepared, failed }
    private(set) var phase: Phase = .idle
    private(set) var connection: UUID?
    private var requestedHost: Double?
    private var deadlineHost: Double?
    static let manualCommand = Data([0xA0, 0x04, 0x01, 0x93])
    static let powerCommand = Data([0xA0, 0x01, 0x46, 0xA9])
    // R23v2: the power stage may send another A2GroupPowerLevel frame (A0 01 v crc).
    // Default = the exact v7 1/128 constant. The A1 acknowledgment rule is unchanged.
    let selectedPowerCommand: Data
    init(powerCommand: Data = A2LowPowerPreparation.powerCommand) { selectedPowerCommand = powerCommand }
    // The one-second budget starts with preparation, including capacity wait.
    mutating func request(connection: UUID, now: Double) -> Bool {
        guard phase == .idle, now.isFinite, now >= 0 else { return false }
        self.connection = connection; requestedHost = nil; deadlineHost = now + 1
        phase = .needsMode; return true
    }
    mutating func requestMode(connection: UUID, now: Double) -> Data? {
        guard self.connection == connection, phase == .needsMode, now.isFinite,
              let deadlineHost, now >= deadlineHost - 1, now < deadlineHost else { return nil }
        requestedHost = now; phase = .awaitingMode; return Self.manualCommand
    }
    mutating func begin(connection: UUID, now: Double) -> Data? {
        guard request(connection: connection, now: now) else { return nil }
        return requestMode(connection: connection, now: now)
    }
    mutating func receive(_ data: Data, connection: UUID, host: Double, processedHost: Double? = nil) -> Bool {
        let handled = processedHost ?? host
        guard self.connection == connection, let requestedHost, let deadlineHost,
              host.isFinite, handled.isFinite, host >= requestedHost, host < deadlineHost,
              handled >= host, handled < deadlineHost else { return false }
        if phase == .awaitingMode, data == Data([0xA4]) { phase = .needsPower; return true }
        if phase == .awaitingPower, data == Data([0xA1]) { phase = .prepared; return true }
        return false
    }
    mutating func requestPower(connection: UUID, now: Double) -> Data? {
        guard self.connection == connection, phase == .needsPower, now.isFinite,
              let requestedHost, now >= requestedHost, let deadlineHost, now < deadlineHost else { return nil }
        self.requestedHost = now; phase = .awaitingPower; return selectedPowerCommand
    }
    func ready(connection: UUID) -> Bool { self.connection == connection && phase == .prepared }
    mutating func cancel() { phase = .failed }
}

// Passive observations only. No permit, phase, retry, scheduling or readiness
// decision reads this recorder. Optional observations stay unknown in JSON.
// A capacity wait span joins observed checks; it does not measure continuous
// controller backpressure, radio transmission, recharge or optical output.
struct A2LowPowerPreparationDiagnostics: Sendable {
    enum Command: String, Sendable { case mode, power }
    enum CapacitySource: String, Sendable { case sendGate, ackFollowupProbe }
    private struct Stage: Sendable {
        var capacityChecks = 0, unavailableChecks = 0, writeRequests = 0
        var sendGateChecks = 0, sendGateUnavailableChecks = 0, ackProbeChecks = 0, ackProbeUnavailableChecks = 0
        var firstUnavailableHost: Double?, lastUnavailableHost: Double?, availableAfterWaitHost: Double?
        var writeRequestedHost: Double?, writeReturnedHost: Double?
        var writeRequestedHostScope: String?
        var ackCallbackHost: Double?, ackHandledHost: Double?
        func evidence(terminated: Bool) -> [String: Any] {
            let span = firstUnavailableHost.flatMap { first in
                availableAfterWaitHost.map { ($0 - first) * 1000 }
            }
            return ["capacityCheckCount": capacityChecks, "capacityUnavailableCheckCount": unavailableChecks,
                "sendGateCheckCount": sendGateChecks, "sendGateUnavailableCheckCount": sendGateUnavailableChecks,
                "ackFollowupProbeCheckCount": ackProbeChecks, "ackFollowupProbeUnavailableCheckCount": ackProbeUnavailableChecks,
                "firstUnavailableHost": firstUnavailableHost as Any? ?? NSNull(),
                "lastUnavailableHost": lastUnavailableHost as Any? ?? NSNull(),
                "firstAvailableAfterWaitHost": availableAfterWaitHost as Any? ?? NSNull(),
                "capacityWaitObservation": capacityChecks == 0 ? "notChecked" : firstUnavailableHost == nil ? "notObserved" :
                    availableAfterWaitHost != nil ? "resolved" : terminated ? "unresolved" : "pending",
                "observedCapacityWaitSpanMs": span as Any? ?? NSNull(),
                "writeRequests": writeRequests,
                "writeRequestedHost": writeRequestedHost as Any? ?? NSNull(),
                "writeRequestedHostScope": writeRequestedHostScope as Any? ?? NSNull(),
                "writeReturnedHost": writeReturnedHost as Any? ?? NSNull(),
                "ackCallbackHost": ackCallbackHost as Any? ?? NSNull(),
                "ackHandledHost": ackHandledHost as Any? ?? NSNull()]
        }
    }
    private var connection: UUID?
    private var requestedHost: Double?, deadlineHost: Double?
    private var completedCallbackHost: Double?, completedHandledHost: Double?
    private var terminalHost: Double?, terminalReason: String?
    private var mode = Stage(), power = Stage()

    mutating func start(connection: UUID, requestedHost: Double, deadlineHost: Double) {
        self = Self()
        guard requestedHost.isFinite, deadlineHost.isFinite, deadlineHost > requestedHost else { return }
        self.connection = connection; self.requestedHost = requestedHost; self.deadlineHost = deadlineHost
    }
    private func accepts(_ connection: UUID, at host: Double) -> Bool {
        self.connection == connection && terminalHost == nil && host.isFinite &&
            requestedHost.map { host >= $0 } == true
    }
    private mutating func update(_ command: Command, _ body: (inout Stage) -> Void) {
        switch command { case .mode: body(&mode); case .power: body(&power) }
    }
    mutating func capacity(_ command: Command, connection: UUID, available: Bool, at host: Double,
                           source: CapacitySource = .sendGate) {
        guard accepts(connection, at: host) else { return }
        update(command) { stage in
            stage.capacityChecks += 1
            switch source {
            case .sendGate:
                stage.sendGateChecks += 1; if !available { stage.sendGateUnavailableChecks += 1 }
            case .ackFollowupProbe:
                stage.ackProbeChecks += 1; if !available { stage.ackProbeUnavailableChecks += 1 }
            }
            if !available {
                stage.unavailableChecks += 1
                if stage.firstUnavailableHost == nil { stage.firstUnavailableHost = host }
                stage.lastUnavailableHost = host
            } else if stage.firstUnavailableHost != nil, stage.availableAfterWaitHost == nil {
                stage.availableAfterWaitHost = host
            }
        }
    }
    mutating func wrote(_ command: Command, connection: UUID, requestedHost: Double, returnedHost: Double,
                        requestedHostScope: String = "existingPermitDecisionHost; not HCI or optical pulse") {
        guard accepts(connection, at: requestedHost), returnedHost.isFinite, returnedHost >= requestedHost else { return }
        update(command) { stage in
            stage.writeRequests += 1
            if stage.writeRequestedHost == nil {
                stage.writeRequestedHost = requestedHost; stage.writeReturnedHost = returnedHost
                stage.writeRequestedHostScope = requestedHostScope
            }
        }
    }
    mutating func acknowledged(_ command: Command, connection: UUID, callbackHost: Double, handledHost: Double) {
        guard accepts(connection, at: callbackHost), handledHost.isFinite, handledHost >= callbackHost else { return }
        update(command) { stage in
            if stage.ackCallbackHost == nil {
                stage.ackCallbackHost = callbackHost; stage.ackHandledHost = handledHost
            }
        }
        if command == .power, completedCallbackHost == nil {
            completedCallbackHost = callbackHost; completedHandledHost = handledHost
        }
    }
    mutating func stopped(connection: UUID, reason: String, at host: Double) {
        guard accepts(connection, at: host) else { return }
        terminalHost = host; terminalReason = reason
    }
    var evidence: [String: Any] {
        ["schema": "coscam-a2-low-power-command-observations-v1",
         "connection": connection?.uuidString as Any? ?? NSNull(),
         "requestedHost": requestedHost as Any? ?? NSNull(), "deadlineHost": deadlineHost as Any? ?? NSNull(),
         "completedCallbackHost": completedCallbackHost as Any? ?? NSNull(),
         "completedHandledHost": completedHandledHost as Any? ?? NSNull(),
         "terminalHost": terminalHost as Any? ?? NSNull(), "terminalReason": terminalReason as Any? ?? NSNull(),
         "outcome": completedCallbackHost != nil ? "acknowledged" : terminalHost != nil ? "stoppedBeforeACK" :
             connection != nil ? "pending" : "notStarted",
         "mode": mode.evidence(terminated: terminalHost != nil), "power": power.evidence(terminated: terminalHost != nil),
         "capacityWaitMeaning": "first unavailable check to first later available check; continuous unavailable duration unknown",
         "capacityObservationHostScope": "existing enclosing evaluation host; not an exact timestamp of the capacity property read",
         "readinessMeaning": "ordered mode/power ACKs only; setting readback, recharge and optical output unknown",
         "rechargeReady": NSNull(), "settingsACKIsReadback": false]
    }
}

// Result persistence is fallible and never overwrites a previous run result.
enum A2OpticalResultStore {
    static func write(_ result: [String: Any], in folder: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: folder.appendingPathComponent("result.json"), options: .withoutOverwriting)
    }
}

// Immutable pre-Take evidence. Only the dedicated observer can supply the
// completed samples; future frames may invalidate this grid, never refit it.
struct A2CompletedPreviewFrame: Codable, Equatable, Sendable {
    let pts: Double, sourceCallbackHost: Double, completedHost: Double
    let pixelFormat: UInt32
    let width: Int, height: Int
}
struct A2FrameBoundarySnapshot: Codable, Equatable, Sendable {
    let observerID: UUID
    let sampledHost: Double
    let startedHost: Double
    let clockIdentity: String
    let period: Double
    let frames: [A2CompletedPreviewFrame]
    var referencePTS: Double { frames.last?.pts ?? .nan }
    func validForFreeze(at now: Double) -> Bool {
        guard frames.count == 6, now.isFinite, sampledHost.isFinite, startedHost.isFinite, !clockIdentity.isEmpty, now >= sampledHost, sampledHost >= startedHost,
              period.isFinite, (0.013...0.101).contains(period), let first = frames.first, let last = frames.last,
              now - last.sourceCallbackHost < 0.15, last.sourceCallbackHost - last.pts < 0.25,
              frames.allSatisfy({ f in
                  [f.pts, f.sourceCallbackHost, f.completedHost].allSatisfy(\.isFinite) &&
                  f.pts >= startedHost && f.pts <= f.sourceCallbackHost && f.sourceCallbackHost <= f.completedHost && f.completedHost <= sampledHost &&
                  f.pixelFormat == first.pixelFormat && f.width == first.width && f.height == first.height &&
                  f.width >= 64 && f.height >= 64
              }) else { return false }
        return zip(frames, frames.dropFirst()).allSatisfy { a,b in
            b.pts > a.pts && b.sourceCallbackHost > a.sourceCallbackHost && b.completedHost >= a.completedHost &&
            abs((b.pts-a.pts)-period) <= max(0.001,period*0.05)
        }
    }
}
struct A2FrameBoundaryPlan: Codable, Equatable, Sendable {
    let snapshot: A2FrameBoundarySnapshot
    let nominalDueHost: Double, boundaryHost: Double
    let cycleIndex: Int
    let schedule: A2APISchedule
    // The tie rule is numerical, not evidence that the later frame contains light.
    let halfTieSelectedLater: Bool
    let takeWriteRequestedHost: Double?
    init?(snapshot: A2FrameBoundarySnapshot, nominalDueHost: Double, now: Double, deadlineHost: Double,
          schedule: A2APISchedule = .nextPreviewBoundary, takeWriteRequestedHost: Double? = nil) {
        guard schedule.usesPreviewBoundary, snapshot.validForFreeze(at: now), nominalDueHost.isFinite, deadlineHost.isFinite,
              nominalDueHost >= now, nominalDueHost > snapshot.referencePTS else { return nil }
        if let written = takeWriteRequestedHost, !written.isFinite || written > now { return nil }
        let position = (nominalDueHost-snapshot.referencePTS)/snapshot.period
        var cycle = schedule == .nearestPreviewBoundary ? position.rounded(.toNearestOrAwayFromZero) : ceil(position)
        guard cycle.isFinite, cycle >= 1, cycle <= 32 else { return nil }
        var boundary = snapshot.referencePTS + cycle*snapshot.period
        let halfTie = schedule == .nearestPreviewBoundary && position-floor(position) == 0.5
        if schedule == .nextPreviewBoundary {
            // Preserve the previous ceil policy, including its numerical rounding guard.
            if boundary < nominalDueHost { cycle += 1; boundary = snapshot.referencePTS + cycle*snapshot.period }
            guard boundary >= nominalDueHost, boundary-nominalDueHost < snapshot.period+1e-9 else { return nil }
        } else {
            // One host-clock Double ULP covers only final grid arithmetic rounding;
            // it is not a timing tolerance, phase fitting band, or physical error bound.
            let roundingULP = max(nominalDueHost.ulp, boundary.ulp)
            guard boundary > now, abs(cycle-position) <= 0.5,
                  abs(boundary-nominalDueHost) <= snapshot.period/2 + roundingULP else { return nil }
        }
        guard boundary.isFinite, boundary-now <= 0.25, boundary < deadlineHost-1 else { return nil }
        self.snapshot=snapshot; self.nominalDueHost=nominalDueHost; boundaryHost=boundary; cycleIndex=Int(cycle)
        self.schedule=schedule; halfTieSelectedLater=halfTie; self.takeWriteRequestedHost=takeWriteRequestedHost
    }
    // Attach a real request receipt without recalculating geometry, cycle,
    // rounding or observer snapshot. OFF keeps this absent.
    func recordingTakeWriteReceipt(_ written: Double?) -> Self {
        Self(committed: self, written: written)
    }
    private init(committed: Self, written: Double?) {
        snapshot = committed.snapshot; nominalDueHost = committed.nominalDueHost
        boundaryHost = committed.boundaryHost; cycleIndex = committed.cycleIndex
        schedule = committed.schedule; halfTieSelectedLater = committed.halfTieSelectedLater
        takeWriteRequestedHost = written
    }
    func invocationAllowed(at host: Double) -> Bool {
        host.isFinite && host >= boundaryHost && host-boundaryHost < min(0.050,snapshot.period)
    }
    var values: [String:Double] {
        var result = ["nominalDueHost":nominalDueHost,"boundaryHost":boundaryHost,
         "boundaryAdjustmentMs":(boundaryHost-nominalDueHost)*1000,
         "boundaryReferencePTS":snapshot.referencePTS,"boundaryPeriodMs":snapshot.period*1000,
         "boundaryCycleIndex":Double(cycleIndex),"boundarySnapshotHost":snapshot.sampledHost,
         "boundaryLastCompletedHost":snapshot.frames.last?.completedHost ?? .nan,
         "boundaryAPIWindowMs":min(0.050,snapshot.period)*1000]
        if schedule == .nextPreviewBoundary {
            result["boundaryAdditionalWaitMs"] = (boundaryHost-nominalDueHost)*1000
        } else {
            result["boundaryNominalIsCenter"] = 1
            result["boundaryHalfTieSelectedLater"] = halfTieSelectedLater ? 1 : 0
            result["boundaryArithmeticULPMs"] = max(nominalDueHost.ulp,boundaryHost.ulp)*1000
        }
        if let written = takeWriteRequestedHost {
            result["boundaryTakeWriteRequestedHost"] = written
            result["boundaryTargetMinusTakeMs"] = (boundaryHost-written)*1000
            result["boundaryNominalMinusTakeMs"] = (nominalDueHost-written)*1000
        }
        return result
    }
}

struct A2BoundaryCameraState: Codable, Equatable, Sendable {
    let values: [String:Double]
    let labels: [String:String]
    var finite: Bool { values.values.allSatisfy(\.isFinite) }
    func agrees(with other: Self, diagnostic: A2AdmissionFailureRecorder? = nil) -> Bool {
        guard finite else { diagnostic?("frozenStateFinite",values,[:],[:]); return false }
        guard other.finite else { diagnostic?("currentStateFinite",other.values,[:],[:]); return false }
        guard labels == other.labels else {
            if let diagnostic {
                let key=labels.keys.sorted().first { labels[$0] != other.labels[$0] } ?? other.labels.keys.sorted().first { labels[$0] != other.labels[$0] } ?? "unknown"
                diagnostic("stateLabelMatches",[:],[:],["field":key,"expected":labels[key] ?? "missing","actual":other.labels[key] ?? "missing"])
            }
            return false
        }
        guard Set(values.keys) == Set(other.values.keys) else { diagnostic?("stateValueKeysMatch",[:],[:],[:]); return false }
        return values.allSatisfy { key, value in
            guard let actual = other.values[key] else { diagnostic?("stateValuePresent",[:],[:],["field":key]); return false }
            // Preserve the existing 1/30 A2 readback / preparation tolerances.
            // Identity, mode, format, cadence, WB and focus remain exact.
            let tolerance: Double
            switch key {
            case "exposure": tolerance = 0.0001
            case "iso": tolerance = 3
            case "aperture": tolerance = 0.06
            case "zoom": tolerance = 0.001
            default: tolerance = 0
            }
            let valid=abs(actual-value) <= tolerance
            if !valid { diagnostic?("stateValueMatches",["expected":value,"actual":actual,"absoluteDifference":abs(actual-value),"tolerance":tolerance],[:],["field":key]) }
            return valid
        }
    }
}

// Constructed only after a failed predicate. Values come from that evaluation,
// never a fresh camera read. Nonfinite values remain explicit JSON-safe labels.
typealias A2AdmissionFailureRecorder = (String, [String:Double], [String:Bool], [String:String]) -> Void
struct A2AdmissionFailure: Codable, Equatable, Sendable {
    let predicate: String
    let recordedHost: Double
    let mainAdmissionCheckedHost: Double
    let valueOrigin: String
    let laterPredicatesEvaluated: Bool
    let values: [String:Double]
    let flags: [String:Bool]
    let labels: [String:String]
    init(predicate: String, recordedHost: Double, mainAdmissionCheckedHost: Double,
         values: [String:Double] = [:], flags: [String:Bool] = [:], labels: [String:String] = [:]) {
        self.predicate=predicate; self.recordedHost=recordedHost; self.mainAdmissionCheckedHost=mainAdmissionCheckedHost
        valueOrigin="predicateInputs"; laterPredicatesEvaluated=false; self.values=values.filter { $0.value.isFinite }; self.flags=flags
        var safeLabels=labels
        for (key,value) in values where !value.isFinite { safeLabels["nonFinite_"+key]=String(value) }
        self.labels=safeLabels
    }
}

// Pre-Take selection only. No optical observation or post-Take origin enters it.
enum A2PhaseBand: String, Codable, CaseIterable, Sendable {
    case early, late, central
    var lowerSeconds: Double { self == .early ? 0.074 : self == .late ? 0.103 : 0.085 }
    var upperSeconds: Double { self == .early ? 0.077 : self == .late ? 0.106 : 0.092 }
    func contains(seconds: Double) -> Bool { seconds.isFinite && seconds >= lowerSeconds && seconds <= upperSeconds }
    func reachable(period: Double) -> Bool { period.isFinite && lowerSeconds > 0.090-period/2 && upperSeconds < 0.090+period/2 }
}
struct A2PhaseGatePlan: Codable, Equatable, Sendable {
    let snapshot:A2FrameBoundarySnapshot
    let band: A2PhaseBand
    let evaluationHost: Double, originalReadbackHost: Double, limitHost: Double
    let hypotheticalBoundaryHost: Double, plannedWakeHost: Double?
    // Optional so old saved plans remain decodable. This is the planned
    // camera opportunity, never an early-selected wire target.
    let plannedCycleIndex: Int?, plannedBoundaryHost: Double?, windowExitHost: Double?
    init?(snapshot: A2FrameBoundarySnapshot, band: A2PhaseBand, at host: Double, readbackHost: Double, deadlineHost: Double) {
        let limit=readbackHost+0.040
        guard host.isFinite, readbackHost.isFinite, host >= readbackHost, host < limit, band.reachable(period:snapshot.period),
              let prediction=A2FrameBoundaryPlan(snapshot:snapshot,nominalDueHost:host+0.090,now:host,deadlineHost:deadlineHost,schedule:.nearestPreviewBoundary) else { return nil }
        let wake: Double?
        let plannedCycle: Int?, plannedBoundary: Double?, windowExit: Double?
        if band.contains(seconds:prediction.boundaryHost-host) {
            wake=nil; plannedCycle=nil; plannedBoundary=nil; windowExit=nil
        }
        else {
            // q decreases with host time: the temporal entrance is the UPPER
            // band limit (77/106/92ms). No center correction or band widening.
            let cycle=ceil((host+band.upperSeconds-snapshot.referencePTS)/snapshot.period)
            let entry=snapshot.referencePTS+cycle*snapshot.period-band.upperSeconds
            guard cycle.isFinite, cycle >= 1, cycle <= 32, entry.isFinite, entry > host, entry < limit,
                  A2FrameBoundaryPlan(snapshot:snapshot,nominalDueHost:entry+0.090,now:entry,deadlineHost:deadlineHost,schedule:.nearestPreviewBoundary) != nil else { return nil }
            wake=entry; plannedCycle=Int(cycle)
            plannedBoundary=snapshot.referencePTS+cycle*snapshot.period
            windowExit=plannedBoundary.map { $0-band.lowerSeconds }
        }
        plannedCycleIndex=plannedCycle; plannedBoundaryHost=plannedBoundary; windowExitHost=windowExit
        self.snapshot=snapshot; self.band=band; evaluationHost=host; originalReadbackHost=readbackHost;limitHost=limit
        hypotheticalBoundaryHost=prediction.boundaryHost;plannedWakeHost=wake
    }
    var values:[String:Double] {
        var result=["phaseGateEvaluationHost":evaluationHost,"phaseGateHypotheticalNominalHost":evaluationHost+0.090,
            "phaseGateHypotheticalBoundaryHost":hypotheticalBoundaryHost,"phaseGateHypotheticalDelayMs":(hypotheticalBoundaryHost-evaluationHost)*1000,
            "phaseBandLowerMs":band.lowerSeconds*1000,"phaseBandUpperMs":band.upperSeconds*1000,
            "phaseGateReadbackHost":originalReadbackHost,"phaseGateLimitHost":limitHost,
            "phaseGateWaitRequested":plannedWakeHost == nil ? 0:1,"phaseGateWaitCount":0,"phaseGateDidSleep":0,"phaseGateDidWake":0]
        if let wake=plannedWakeHost {result["phaseGatePlannedWakeHost"]=wake;result["phaseGatePlannedWaitMs"]=(wake-evaluationHost)*1000}
        if let cycle=plannedCycleIndex {result["phaseGatePlannedCycleIndex"]=Double(cycle)}
        if let boundary=plannedBoundaryHost {result["phaseGatePlannedBoundaryHost"]=boundary}
        if let exit=windowExitHost {result["phaseGateWindowExitHost"]=exit}
        return result
    }
}
// A late pre-sender camera opportunity, not a send permit or selected wire
// target. Live owner/role/counter state is checked again by the adapter and
// capture lock. Decoded or copied observations carry no authority by themselves.
struct A2PrePhaseMissObservation: Codable, Equatable, Sendable {
    let witnessID: UUID
    let runID: UUID, photoID: Int64, cameraGeneration: UUID
    let sessionID: UUID, shotOrdinal: Int, epoch: Int
    let primary: A2OrdinarySession.PeerBinding, secondary: A2OrdinarySession.PeerBinding
    let primaryRoleToken: UUID, secondaryRoleToken: UUID
    let baseline: A2OrdinarySession.Counters
    let plan: A2PhaseGatePlan
    let actualWakeHost: Double, checkedHost: Double
    let captureDeadlineHost: Double, secondaryDeadlineHost: Double
    let continuousOrdinalCeiling:Int?
    let continuousOwnerSessionID:UUID?
    init?(runID: UUID, photoID: Int64, cameraGeneration: UUID,
          shot: A2OrdinarySession.Shot, epoch: Int, plan: A2PhaseGatePlan,
          actualWakeHost: Double, checkedHost: Double,
          captureDeadlineHost: Double, secondaryDeadlineHost: Double) {
        self.init(runID:runID,photoID:photoID,cameraGeneration:cameraGeneration,shot:shot,epoch:epoch,plan:plan,
            actualWakeHost:actualWakeHost,checkedHost:checkedHost,captureDeadlineHost:captureDeadlineHost,
            secondaryDeadlineHost:secondaryDeadlineHost,maximumOrdinal:A2OrdinarySession.maximumShots,ownerSession:nil)
    }
#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
    init?(runID:UUID,photoID:Int64,cameraGeneration:UUID,shot:A2OrdinarySession.Shot,epoch:Int,plan:A2PhaseGatePlan,
        actualWakeHost:Double,checkedHost:Double,captureDeadlineHost:Double,secondaryDeadlineHost:Double,
        ownerProjection:A2ContinuousRoleProjection) {
        guard ownerProjection.permit==shot.primaryPermit else {return nil}
        self.init(runID:runID,photoID:photoID,cameraGeneration:cameraGeneration,shot:shot,epoch:epoch,plan:plan,
            actualWakeHost:actualWakeHost,checkedHost:checkedHost,captureDeadlineHost:captureDeadlineHost,
            secondaryDeadlineHost:secondaryDeadlineHost,maximumOrdinal:ownerProjection.maximumOrdinal,ownerSession:ownerProjection.permit.sessionID)
    }
#endif
    private init?(runID: UUID, photoID: Int64, cameraGeneration: UUID,
          shot: A2OrdinarySession.Shot, epoch: Int, plan: A2PhaseGatePlan,
          actualWakeHost: Double, checkedHost: Double,
          captureDeadlineHost: Double, secondaryDeadlineHost: Double,maximumOrdinal:Int,ownerSession:UUID?) {
        guard shot.runID == runID,maximumOrdinal>0,ownerSession==nil || ownerSession==shot.sessionID else { return nil }
        continuousOrdinalCeiling=ownerSession == nil ? nil:maximumOrdinal;continuousOwnerSessionID=ownerSession
        witnessID=UUID(); self.runID=runID; self.photoID=photoID; self.cameraGeneration=cameraGeneration
        sessionID=shot.sessionID; shotOrdinal=shot.ordinal; self.epoch=epoch
        primary=shot.primaryPermit.peer; secondary=shot.secondaryPermit.peer
        primaryRoleToken=shot.primaryPermit.token; secondaryRoleToken=shot.secondaryPermit.token
        baseline=shot.baseline; self.plan=plan; self.actualWakeHost=actualWakeHost; self.checkedHost=checkedHost
        self.captureDeadlineHost=captureDeadlineHost; self.secondaryDeadlineHost=secondaryDeadlineHost
        guard validLateMiss(at: checkedHost) else { return nil }
    }
    func matches(_ shot: A2OrdinarySession.Shot) -> Bool {
        runID == shot.runID && sessionID == shot.sessionID && shotOrdinal == shot.ordinal &&
            primary == shot.primaryPermit.peer && secondary == shot.secondaryPermit.peer &&
            primaryRoleToken == shot.primaryPermit.token && secondaryRoleToken == shot.secondaryPermit.token &&
            baseline == shot.baseline && (continuousOwnerSessionID == nil || continuousOwnerSessionID==shot.sessionID)
    }
    func validLateMiss(at host: Double) -> Bool {
        guard epoch == 1, (1...(continuousOrdinalCeiling ?? A2OrdinarySession.maximumShots)).contains(shotOrdinal), baseline.valid,
              primary.deviceID != secondary.deviceID, primary.generation != secondary.generation,
              primaryRoleToken != secondaryRoleToken, plan.band == .early,
              let cycle=plan.plannedCycleIndex, let boundary=plan.plannedBoundaryHost,
              let entry=plan.plannedWakeHost, let exit=plan.windowExitHost,
              [host,actualWakeHost,checkedHost,captureDeadlineHost,secondaryDeadlineHost,boundary,entry,exit].allSatisfy(\.isFinite),
              plan.limitHost == plan.originalReadbackHost+0.040,
              host >= checkedHost, checkedHost >= actualWakeHost, actualWakeHost >= entry,
              plan.evaluationHost < entry, entry < exit, checkedHost > exit,
              host >= plan.originalReadbackHost, host < plan.limitHost,
              host < captureDeadlineHost-1, host < secondaryDeadlineHost-1,
              boundary-checkedHost < plan.band.lowerSeconds,
              !plan.band.contains(seconds: boundary-checkedHost),
              plan.snapshot.validForFreeze(at: host),
              let original=A2PhaseGatePlan(snapshot: plan.snapshot, band: plan.band,
                at: plan.evaluationHost, readbackHost: plan.originalReadbackHost,
                deadlineHost: captureDeadlineHost), original == plan,
              (1...32).contains(cycle), boundary == plan.snapshot.referencePTS+Double(cycle)*plan.snapshot.period,
              entry == boundary-plan.band.upperSeconds, exit == boundary-plan.band.lowerSeconds else { return false }
        return true
    }
}

struct A2PhaseBandActual: Codable, Equatable, Sendable {
    let band:A2PhaseBand
    let takeWriteRequestedHost:Double, delayOriginHost:Double, targetHost:Double
    let targetMinusTakeMs:Double
    let reached:Bool
    init(band:A2PhaseBand,writeHost:Double,delayOrigin:Double,targetHost:Double) {
        self.band=band;takeWriteRequestedHost=writeHost;delayOriginHost=delayOrigin;self.targetHost=targetHost
        targetMinusTakeMs=(targetHost-writeHost)*1000;reached=band.contains(seconds:targetHost-writeHost)
    }
}

// An operation report, never a claim of physical illumination or synchronization.
struct A2OrdinaryCaptureOutcome: Codable, Equatable, Sendable {
    let takeSent:Bool,apiStarted:Bool,photosSaved:Bool,originalVerified:Bool,bandReached:Bool
    let restored:Bool,finalized:Bool,nextShotReady:Bool,failureFree:Bool
    var operationSucceeded:Bool { failureFree && takeSent && apiStarted && photosSaved && originalVerified && bandReached && restored && finalized }
}

// Comparison completion never reinterprets the legacy ordinary takeSent flag.
struct A2EmissionComparisonOutcome: Codable, Equatable, Sendable {
    let expectedMask: A2EmissionMask
    let planSatisfied: Bool
    let actualTakeWriteRequests: Int
    let apiStarted: Bool, photosSaved: Bool, originalVerified: Bool, bandReached: Bool
    let restored: Bool, finalized: Bool, nextShotReady: Bool, failureFree: Bool
    var operationSucceeded: Bool {
        failureFree && planSatisfied && actualTakeWriteRequests == expectedMask.expectedCount &&
        apiStarted && photosSaved && originalVerified && bandReached && restored && finalized
    }
}

// Shared immutable WB-source binding used by both permit and Preview constructors.
extension A2ResearchEnvelope.Admission {
    func matchesWBApplication(_ value:A2WBApplicationObservation?,profile:A2ExposureProfile)->Bool {
        guard let wb=value,profile.researchEnvelope,isStructurallyValid,request == profile.researchRequest,
              wb.matches(profile:profile),wb.deviceID == snapshot.identity.deviceID,
              wb.formatKey == snapshot.identity.whiteBalanceFormatKey,
              wb.generation == snapshot.identity.whiteBalanceGeneration,wb.callbackHost <= snapshot.observedHost else {return false}
        return zip([wb.redGain,wb.greenGain,wb.blueGain],[Float(gains.red),Float(gains.green),Float(gains.blue)]).allSatisfy {
            A2ExposureProfile.whiteBalanceGainMatches(actual:$0.0,expected:$0.1,maximum:Float(snapshot.maxWBGain))
        }
    }
}

// Reused verbatim from the frozen AP Research Envelope R3 pure capability model.
// Kept in this owned policy file; do not add a second duplicate declaration.

// Pure research admission only. No API call, camera ownership, clock precision,
// optical qualification, command permit or one-shot consumption is supplied here.
enum A2ResearchEnvelope {
    static let isoDomain = 25.0...6400.0 // Application policy, not hardware limits.
    static let kelvinDomain = 2000.0...10000.0
    static let maximumCapabilityAgeSeconds = 60.0 // Not clock/optical precision.

    struct Identity: Codable, Equatable, Sendable {
        let deviceID, physicalLens: String
        let isVirtual: Bool
        let formatKey, clockKey, pipelineKey, candidateFingerprint: String
        let whiteBalanceGeneration: UUID
        let whiteBalanceFormatKey: String
        var isValid: Bool {
            [deviceID, physicalLens, formatKey, clockKey, pipelineKey, candidateFingerprint, whiteBalanceFormatKey]
                .allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }
    struct Request: Codable, Equatable, Sendable {
        let iso, kelvin, tint, shutterDenominator, aperture, nativeZoom: Double
        let lens, rawChoice, quality, flashPower: String
        let exposureAuto, whiteBalanceAuto: Bool
        var exposureSeconds: Double { 1 / shutterDenominator }
        var isFinite: Bool {
            [iso, kelvin, tint, shutterDenominator, aperture, nativeZoom, exposureSeconds]
                .allSatisfy(\.isFinite) && iso > 0 && kelvin > 0 &&
                shutterDenominator > 0 && aperture > 0 && nativeZoom > 0
        }
    }
    struct Gains: Codable, Equatable, Sendable {
        let red, green, blue: Double
        func isValid(maximum: Double) -> Bool {
            maximum.isFinite && maximum >= 1 &&
                [red, green, blue].allSatisfy { $0.isFinite && $0 >= 1 && $0 <= maximum }
        }
    }
    struct Snapshot: Codable, Equatable, Sendable {
        let identity: Identity
        let generation: UUID
        let observedHost: Double
        let minISO, maxISO, minDuration, maxDuration, minAperture, maxAperture, maxWBGain: Double
        let jointAperture: Double // Actual Float API parameter preserved by setter, not nominal UI f-number.
        let manualExposureSupported, lockedWBGainsSupported, bayerSupported: Bool
        // A supported result is useful only for the exact request it evaluated.
        let jointRequest: Request?
        let jointSupported: Bool
        var hasValidBounds: Bool {
            func ordered(_ low: Double, _ high: Double) -> Bool {
                low.isFinite && high.isFinite && low > 0 && low <= high
            }
            return ordered(minISO, maxISO) && ordered(minDuration, maxDuration) &&
                ordered(minAperture, maxAperture) && jointAperture.isFinite && jointAperture > 0 &&
                Float(jointAperture).isFinite && maxWBGain.isFinite && maxWBGain >= 1 &&
                max(minISO, isoDomain.lowerBound) <= min(maxISO, isoDomain.upperBound)
        }
        var isoIntersection: ClosedRange<Double>? {
            guard hasValidBounds else { return nil }
            return max(minISO, isoDomain.lowerBound)...min(maxISO, isoDomain.upperBound)
        }
    }
    enum Failure: String, Codable, Equatable, Sendable {
        case nonfiniteRequest, transformedRequest, invalidIdentity, staleIdentityOrGeneration
        case invalidBounds, staleSnapshot, unsupportedAPI, outsidePolicyOrCapability
        case invalidGains, absentJointSupport, invalidPeers
    }
    enum Decision: Codable, Equatable, Sendable {
        case admittedResearch
        case requiresTimingQualification
        case rejected(Failure)
    }
    static func timingCompatible(_ request: Request) -> Bool {
        request.lens == "main" && request.nativeZoom == 1 && request.rawChoice == "bayer" &&
            request.quality == "speed" && request.shutterDenominator == 30 &&
            request.aperture == 2.2 && request.flashPower == "M1/128" &&
            !request.exposureAuto && !request.whiteBalanceAuto
    }
    static func assess(request: Request, delivered: Request, gains: Gains, snapshot: Snapshot,
                       currentIdentity: Identity, currentGeneration: UUID,
                       now: Double, maximumAge: Double) -> Decision {
        guard request.isFinite, delivered.isFinite else { return .rejected(.nonfiniteRequest) }
        guard request == delivered else { return .rejected(.transformedRequest) }
        guard snapshot.identity.isValid, currentIdentity.isValid else { return .rejected(.invalidIdentity) }
        guard snapshot.identity == currentIdentity, snapshot.generation == currentGeneration,
              request.lens == snapshot.identity.physicalLens else { return .rejected(.staleIdentityOrGeneration) }
        guard snapshot.hasValidBounds else { return .rejected(.invalidBounds) }
        guard now.isFinite, now >= 0, maximumAge.isFinite, maximumAge > 0, maximumAge <= maximumCapabilityAgeSeconds,
              snapshot.observedHost.isFinite, snapshot.observedHost >= 0,
              snapshot.observedHost <= now, now - snapshot.observedHost <= maximumAge else {
            return .rejected(.staleSnapshot)
        }
        // This result grants no authority even when the API supports the values.
        guard !snapshot.identity.isVirtual, timingCompatible(request) else { return .requiresTimingQualification }
        guard snapshot.manualExposureSupported, snapshot.lockedWBGainsSupported,
              snapshot.bayerSupported else { return .rejected(.unsupportedAPI) }
        guard let iso = snapshot.isoIntersection, iso.contains(request.iso),
              kelvinDomain.contains(request.kelvin), request.tint == 0,
              (snapshot.minDuration...snapshot.maxDuration).contains(request.exposureSeconds),
              // Canonicalize the actual API parameter to native Float precision.
              // Request.aperture is the old nominal2.2 class, not a claim the
              // hardware setter was asked to change to literal Double2.2.
              (snapshot.minAperture...snapshot.maxAperture).contains(Double(Float(snapshot.jointAperture))),
              abs(snapshot.jointAperture-request.aperture) <= 0.06 else {
            return .rejected(.outsidePolicyOrCapability)
        }
        guard gains.isValid(maximum: snapshot.maxWBGain) else { return .rejected(.invalidGains) }
        guard snapshot.jointSupported, snapshot.jointRequest == request else { return .rejected(.absentJointSupport) }
        return .admittedResearch
    }
    static func appliedISOMatches(requested: Double, actual: Double) -> Bool {
        requested.isFinite && actual.isFinite && requested > 0 && actual > 0 && abs(requested - actual) <= 3
    }
    enum Mask: String, Codable, Equatable, Sendable { case off, ab }
    struct Admission: Codable, Equatable, Sendable {
        let runID: UUID
        let mask: Mask
        let peerIDs: [UUID]
        let request: Request
        let snapshot: Snapshot
        let gains: Gains
        let nonce: UUID
        let maximumAgeSeconds: Double
        private init(runID: UUID, mask: Mask, peerIDs: [UUID], request: Request,
                     snapshot: Snapshot, gains: Gains, nonce: UUID, maximumAgeSeconds: Double) {
            self.runID = runID; self.mask = mask; self.peerIDs = peerIDs; self.request = request
            self.snapshot = snapshot; self.gains = gains; self.nonce = nonce
            self.maximumAgeSeconds = maximumAgeSeconds
        }
        static func issue(runID: UUID, mask: Mask, peerIDs: [UUID], request: Request,
                          delivered: Request, gains: Gains, snapshot: Snapshot,
                          currentIdentity: Identity, currentGeneration: UUID, now: Double,
                          maximumAge: Double, nonce: UUID = UUID()) -> Self? {
            guard peerIDs.count == 2, Set(peerIDs).count == 2,
                  assess(request: request, delivered: delivered, gains: gains, snapshot: snapshot,
                         currentIdentity: currentIdentity, currentGeneration: currentGeneration,
                         now: now, maximumAge: maximumAge) == .admittedResearch else { return nil }
            return .init(runID: runID, mask: mask, peerIDs: peerIDs, request: request,
                         snapshot: snapshot, gains: gains, nonce: nonce, maximumAgeSeconds: maximumAge)
        }
        var isStructurallyValid: Bool {
            peerIDs.count == 2 && Set(peerIDs).count == 2 &&
                assess(request: request, delivered: request, gains: gains, snapshot: snapshot,
                       currentIdentity: snapshot.identity, currentGeneration: snapshot.generation,
                       now: snapshot.observedHost, maximumAge: maximumAgeSeconds) == .admittedResearch
        }
        // A matcher is not live freshness, identity or nonce-consumption proof.
        func matches(runID: UUID, mask: Mask, peerIDs: [UUID], request: Request) -> Bool {
            isStructurallyValid && self.runID == runID && self.mask == mask &&
                self.peerIDs == peerIDs && self.request == request
        }
        func validates(currentIdentity: Identity, currentGeneration: UUID, now: Double) -> Bool {
            isStructurallyValid && assess(request: request, delivered: request, gains: gains,
                snapshot: snapshot, currentIdentity: currentIdentity, currentGeneration: currentGeneration,
                now: now, maximumAge: maximumAgeSeconds) == .admittedResearch
        }
        enum CodingKeys: String, CodingKey { case runID, mask, peerIDs, request, snapshot, gains, nonce, maximumAgeSeconds }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(runID: try c.decode(UUID.self, forKey: .runID), mask: try c.decode(Mask.self, forKey: .mask),
                peerIDs: try c.decode([UUID].self, forKey: .peerIDs), request: try c.decode(Request.self, forKey: .request),
                snapshot: try c.decode(Snapshot.self, forKey: .snapshot), gains: try c.decode(Gains.self, forKey: .gains),
                nonce: try c.decode(UUID.self, forKey: .nonce), maximumAgeSeconds: try c.decode(Double.self, forKey: .maximumAgeSeconds))
            guard isStructurallyValid else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Invalid research capability admission"))
            }
        }
    }
}


// One normal user tap, not a comparison/research permit or capture authority.
// Actual camera observations and caller ownership remain required at every write.
struct A2OrdinaryProfilePermit: Codable, Equatable, Sendable {
    let runID: UUID
    let nonce: UUID
    let ordinal: UInt64
    let profile: A2ExposureProfile
    let wbApplication: A2WBApplicationObservation?
    let selectedIDs: [UUID] // Canonical caller selection order; never discovery order.
    let intentRevision: UUID
    let whiteBalanceGeneration: UUID
    let issuedHost: Double

    var structurallyValid: Bool {
        guard ordinal > 0, issuedHost.isFinite, issuedHost >= 0,
              (1...2).contains(selectedIDs.count), Set(selectedIDs).count == selectedIDs.count,
              !profile.researchEnvelope, profile.isAdmittedEnvelope, profile.shutter == .thirtieth else { return false }
        if profile.requiresWBApplicationObservation {
            guard let wbApplication, wbApplication.matches(profile: profile),
                  wbApplication.generation == whiteBalanceGeneration,
                  !wbApplication.deviceID.isEmpty, !wbApplication.formatKey.isEmpty,
                  wbApplication.callbackHost <= issuedHost else { return false }
        } else if wbApplication != nil { return false }
        return true
    }

    func matches(runID: UUID, profile: A2ExposureProfile, wb: A2WBApplicationObservation?, expectedCount: Int) -> Bool {
        structurallyValid && self.runID == runID && self.profile == profile &&
            wbApplication == wb && selectedIDs.count == expectedCount
    }
    var grantsCaptureAuthority: Bool { false }
    var selectedFrameWhiteBalanceVerified: Bool { false }
}

// Pure value state: keep one instance inside the caller's serialized owner.
// The 60-second capability lifetime is unrelated to the separate Take/readback
// 40-ms checks. Neither this lease nor its host tests establish physical timing.
struct A2OrdinaryProfileLease: Sendable {
    enum Phase: String, Codable, Sendable { case intent, execution, readback, cancelled }
    struct Execution: Equatable, Sendable {
        let cameraEpoch: [UUID]
        let ownerGeneration: UUID
    }
    struct Readback: Equatable, Sendable {
        let state: A2BoundaryCameraState
        let host: Double
        let preparedGeneration: UUID
    }
    static let maximumCapabilityAgeSeconds = 60.0
    private(set) var active: A2OrdinaryProfilePermit?
    private(set) var phase: Phase?
    private(set) var nextOrdinal: UInt64 = 1
    private(set) var execution: Execution?
    private(set) var readback: Readback?

    init() {}

    mutating func mint(runID: UUID, profile: A2ExposureProfile, wbApplication: A2WBApplicationObservation?,
        selectedIDs: [UUID], intentRevision: UUID, whiteBalanceGeneration: UUID, at host: Double) -> A2OrdinaryProfilePermit? {
        guard active == nil else { return nil }
        let (next, overflow) = nextOrdinal.addingReportingOverflow(1)
        guard !overflow else { return nil }
        let permit = A2OrdinaryProfilePermit(runID: runID, nonce: UUID(), ordinal: nextOrdinal,
            profile: profile, wbApplication: wbApplication, selectedIDs: selectedIDs,
            intentRevision: intentRevision, whiteBalanceGeneration: whiteBalanceGeneration, issuedHost: host)
        guard permit.structurallyValid else { return nil }
        active = permit; phase = .intent; execution = nil; readback = nil; nextOrdinal = next
        return permit
    }

    mutating func bindExecution(_ permit: A2OrdinaryProfilePermit, cameraEpoch: [UUID], ownerGeneration: UUID) -> Bool {
        guard owns(permit), phase == .intent, execution == nil, cameraEpoch.count == 3 else { return false }
        execution = .init(cameraEpoch: cameraEpoch, ownerGeneration: ownerGeneration); phase = .execution
        return true
    }

    mutating func bindReadback(_ permit: A2OrdinaryProfilePermit, state: A2BoundaryCameraState, at host: Double,
        cameraEpoch: [UUID], ownerGeneration: UUID) -> Bool {
        guard owns(permit), phase == .execution, readback == nil,
              execution == .init(cameraEpoch: cameraEpoch, ownerGeneration: ownerGeneration), cameraEpoch.count == 3,
              fresh(permit, at: host), Self.matchesReadback(state, permit: permit),
              let label = state.labels["exposureGeneration"], let generation = UUID(uuidString: label) else { return false }
        readback = .init(state: state, host: host, preparedGeneration: generation); phase = .readback
        return true
    }

    func current(_ permit: A2OrdinaryProfilePermit, selectedIDs: [UUID], intentRevision: UUID,
        whiteBalanceGeneration: UUID, cameraEpoch: [UUID], ownerGeneration: UUID,
        at host: Double, requireReadback: Bool) -> Bool {
        guard owns(permit), phase != .cancelled, fresh(permit, at: host),
              selectedIDs == permit.selectedIDs, intentRevision == permit.intentRevision,
              whiteBalanceGeneration == permit.whiteBalanceGeneration, cameraEpoch.count == 3,
              execution == .init(cameraEpoch: cameraEpoch, ownerGeneration: ownerGeneration) else { return false }
        if let readback {
            guard phase == .readback, readback.host.isFinite, readback.host >= permit.issuedHost,
                  host >= readback.host, (host - readback.host).nextUp <= Self.maximumCapabilityAgeSeconds else { return false }
        } else if requireReadback { return false }
        return true
    }

    @discardableResult mutating func cancel(runID: UUID) -> Bool {
        guard active?.runID == runID else { return false }
        phase = .cancelled // Retain owner, observations and ordinal until durable cleanup.
        return true
    }

    @discardableResult mutating func finish(_ permit: A2OrdinaryProfilePermit, durable: Bool, restored: Bool) -> Bool {
        guard owns(permit), phase != .intent, durable, restored else { return false }
        release(); return true
    }

    // Positive serialized state observation, not an inferred lack of photos.
    func isUnentered(_ permit:A2OrdinaryProfilePermit) -> Bool {
        owns(permit) && phase == .intent && execution == nil && readback == nil
    }

    @discardableResult mutating func abandonUnentered(_ permit: A2OrdinaryProfilePermit) -> Bool {
        guard owns(permit), phase == .intent, execution == nil, readback == nil else { return false }
        release(); return true
    }

    private func owns(_ permit: A2OrdinaryProfilePermit) -> Bool {
        permit.structurallyValid && active == permit && permit.ordinal < nextOrdinal
    }
    private func fresh(_ permit: A2OrdinaryProfilePermit, at host: Double) -> Bool {
        host.isFinite && host >= permit.issuedHost &&
            (host - permit.issuedHost).nextUp <= Self.maximumCapabilityAgeSeconds
    }
    private mutating func release() { active = nil; phase = nil; execution = nil; readback = nil }

    // The camera-queue producer supplies expected gains from the exact requested
    // Kelvin/tint conversion. This checks actual readback, not selected RAW gains.
    private static func matchesReadback(_ state: A2BoundaryCameraState, permit: A2OrdinaryProfilePermit) -> Bool {
        let p = permit.profile
        guard state.finite, let iso = state.values["iso"], p.isoMatches(iso),
              let exposure = state.values["exposure"], p.exposureMatches(exposure),
              let aperture = state.values["aperture"], p.apertureMatches(aperture),
              let zoom = state.values["zoom"], abs(zoom - 1) <= 0.001,
              state.values["whiteBalanceKelvin"] == Double(p.whiteBalanceKelvin),
              state.values["whiteBalanceTint"] == Double(p.whiteBalanceTint),
              let maximum = state.values["maximumWBGain"], maximum >= 1, Float(maximum).isFinite else { return false }
        let keys = [("redGain", "expectedRedGain"), ("greenGain", "expectedGreenGain"), ("blueGain", "expectedBlueGain")]
        for (actualKey, expectedKey) in keys {
            guard let actual = state.values[actualKey], let expected = state.values[expectedKey],
                  A2ExposureProfile.whiteBalanceGainMatches(actual: Float(actual), expected: Float(expected), maximum: Float(maximum)) else { return false }
        }
        if let wb = permit.wbApplication {
            guard state.labels["device"] == wb.deviceID else { return false }
            for (key, expected) in zip(["redGain", "greenGain", "blueGain"], [wb.redGain, wb.greenGain, wb.blueGain]) {
                guard let actual = state.values[key], A2ExposureProfile.whiteBalanceGainMatches(
                    actual: Float(actual), expected: expected, maximum: Float(maximum)) else { return false }
            }
        }
        return true
    }
}

// R22V4-USABILITY-BEGIN (Foundation-only; sliced verbatim by HostTest-v1/slice_usability.py)
/// What the N-light shutter was allowed to relax for one Take. Never coded/persisted.
struct A2UsabilityRelaxation: Equatable, Sendable {
    enum Lens: String, Sendable, CaseIterable { case main, ultraWide, telephoto }
    let lens: Lens
    /// UI mode is 自動/絞り優先: ISO/SS come from the live meter, snapped to the catalog,
    /// applied as a manual exposure for this one shot and restored afterwards.
    let meteredExposure: Bool
    /// UI WB is auto: camera WB stays automatic (no locked-gain proof for this shot).
    let whiteBalanceAuto: Bool
    /// Actual fixed aperture of the selected physical lens, read at Take start.
    let lensAperture: Double
    var isRelaxing: Bool { lens != .main || meteredExposure || whiteBalanceAuto }
}
struct A2UsabilityInput: Equatable, Sendable {
    var lens: A2UsabilityRelaxation.Lens
    var zoom: Double
    var format: String
    var rawChoice: String
    var mode: Int                 // 0 自動, 1 絞り優先, 2 手動
    var shutterDenominator: Double
    var iso: Double
    var aperture: Double
    var whiteBalanceAuto: Bool
    var temperature: Double
    var tracking: Bool
    var meteredISO: Double
    var meteredDuration: Double   // seconds
    var meteredKelvin: Double
    var lensAperture: Double
}
struct A2UsabilityDecision: Equatable, Sendable {
    let shutterDenominator: Int
    let iso: Double
    let kelvin: Double
    let relaxation: A2UsabilityRelaxation
}
enum A2UsabilityCatalog {
    // Must equal A2ExposureProfile.usableOrdinary (host test checks the source).
    static let isos: [Double] = [100, 200, 400, 800]
    static let shutterDenominators: [Int] = [15, 30, 60, 125, 250]
    static let kelvins: [Double] = [3200, 5600]
    /// Log-space nearest (one stop = equal distance). Ties keep the earlier (lower ISO / slower SS) entry.
    private static func nearest(_ value: Double, in values: [Double]) -> Double? {
        guard value.isFinite, value > 0 else { return nil }
        var best: Double?, bestDistance = Double.infinity
        for candidate in values {
            let distance = abs(log(value / candidate))
            if distance < bestDistance - 1e-12 { best = candidate; bestDistance = distance }
        }
        return best
    }
    static func nearestISO(_ metered: Double) -> Double? { nearest(metered, in: isos) }
    static func nearestShutterDenominator(durationSeconds: Double) -> Int? {
        guard durationSeconds.isFinite, durationSeconds > 0 else { return nil }
        return nearest(1 / durationSeconds, in: shutterDenominators.map(Double.init)).map { Int($0) }
    }
    /// WB auto: nearest of 3200/5600 K in mired (perceptual) space.
    static func nearestKelvin(_ metered: Double) -> Double? {
        guard metered.isFinite, metered > 0 else { return nil }
        return kelvins.min { abs(1e6/$0 - 1e6/metered) < abs(1e6/$1 - 1e6/metered) }
    }
}
enum A2UsabilityFirstPolicy {
    static let catalogMessage = "A2のISO/SS/WB組み合わせを確認してください（ISO100/200/400/800・SS15/30/60/125/250・WB3200/5600）"
    static func decide(_ i: A2UsabilityInput) -> (decision: A2UsabilityDecision?, rejection: String?) {
        let metered = i.mode != 2
        let shutter: Int?, iso: Double?
        if metered {
            shutter = A2UsabilityCatalog.nearestShutterDenominator(durationSeconds: i.meteredDuration)
            iso = A2UsabilityCatalog.nearestISO(i.meteredISO)
            if shutter == nil || iso == nil { return (nil, "自動露出の測光値を確認できません。少し待ってから撮影してください") }
        } else {
            let rounded = i.shutterDenominator.isFinite ? Int(i.shutterDenominator.rounded()) : nil
            shutter = rounded.flatMap { A2UsabilityCatalog.shutterDenominators.contains($0) && Double($0) == i.shutterDenominator ? $0 : nil }
            iso = A2UsabilityCatalog.isos.contains(i.iso) ? i.iso : nil
        }
        let kelvin: Double?
        if i.whiteBalanceAuto {
            kelvin = A2UsabilityCatalog.nearestKelvin(i.meteredKelvin)
            if kelvin == nil { return (nil, "WBオートの色温度を確認できません。少し待ってから撮影してください") }
        } else {
            kelvin = A2UsabilityCatalog.kelvins.contains(i.temperature) ? i.temperature : nil
        }
        guard let shutter, let iso, let kelvin else { return (nil, catalogMessage) }
        // Every camera is captured at its own native 1×; digital crop is not offered for A2.
        if !i.zoom.isFinite || abs(i.zoom-1) >= 0.001 { return (nil, "A2はズーム1×で撮影してください（どのカメラも等倍のみ）") }
        if i.format != "raw" || i.rawChoice != "bayer" { return (nil, "A2は保存形式をBayer RAWにしてください") }
        if i.lens == .main {
            if !(i.aperture.isFinite && abs(i.aperture-2.2) <= 0.06) { return (nil, "A2は指定絞りf/2.2の条件のみ使用できます（他の絞り値は未検証です）") }
        } else if !(i.lensAperture.isFinite && i.lensAperture > 0) {
            return (nil, "このカメラの実絞りを確認できません")
        }
        if i.tracking { return (nil, "A2は追跡をOFFにしてください") }
        let relaxation = A2UsabilityRelaxation(lens: i.lens, meteredExposure: metered, whiteBalanceAuto: i.whiteBalanceAuto,
                                               lensAperture: i.lens == .main ? 2.2 : i.lensAperture)
        return (.init(shutterDenominator: shutter, iso: iso, kelvin: kelvin, relaxation: relaxation), nil)
    }
}
// R22V4-USABILITY-END
