import Foundation

// Durable user configuration; no shutter action, timer, permit or callback lives
// here. CameraModel normalizes these values against current device capabilities.
struct ForegroundCameraIntent: Equatable, Sendable {
    var lens: String
    var deviceType: String
    var zoom: Double
    var mode: Int
    var shutter: Double
    var iso: Double
    var aperture: Double
    var brightness: Double
    var whiteBalanceAuto: Bool
    var whiteBalanceTemperature: Double
    var format: String
    var rawChoice: String
    var silent: Bool
    var baselineFrameRate: Int?
}
struct ForegroundFlashIntent: Equatable, Sendable {
    var enabled: Bool
    var fixed: Bool
    var optical: Bool
    var stops: Int
}
enum ForegroundControlSelection: Equatable, Sendable {
    case brightness(Double), aperture(Double), mode(Int), shutter(Double), iso(Double), zoom(Double)
    case format(String), raw(String), silent(Bool)
}
enum ForegroundFlashSelection: Sendable {
    case enabled(Bool), fixed(Bool), optical(Bool), stops(Int)
}

// MainActor-owned foreground lifetime is independent of camera/config epochs.
// The historical filename is retained to avoid a project/source-set migration.
struct StartupRecovery {
    struct Token: Equatable, Sendable {
        let id: UUID
        let lifecycle: UUID
        let session: UUID
        let device: UUID
        let deviceType: String
    }
    struct Attempt: Equatable, Sendable {
        let id: UUID
        let token: Token
        let epoch: QualifiedEpoch
        let revision: UUID
        let camera: ForegroundCameraIntent?
    }
    private(set) var desired: Token?
    private(set) var camera: ForegroundCameraIntent?
    private(set) var flash: ForegroundFlashIntent?
    private(set) var revision = UUID()
    private(set) var permissionGranted = false
    private(set) var paused = false
    private(set) var recovering = false
    private(set) var needsReadback = false
    private(set) var queued: Attempt?
    private(set) var publication: Attempt?
    private(set) var publishedEpoch: QualifiedEpoch?
    private(set) var settledEpoch: QualifiedEpoch?
    private(set) var failure: String?
    private(set) var attempts = 0
    private(set) var episodeStarted: Double?
    private(set) var episodeActiveElapsed = 0.0
    static let maximumAttempts = 8
    static let maximumEpisodeSeconds = 30.0 // Recovery bound, not flash timing.

    mutating func begin(epoch: QualifiedEpoch, deviceType: String,
        camera: ForegroundCameraIntent? = nil, flash: ForegroundFlashIntent? = nil,
        now: Double = 0) -> Token {
        let value=Token(id:UUID(),lifecycle:UUID(),session:epoch.session,device:epoch.device,deviceType:deviceType)
        desired=value;self.camera=camera;self.flash=flash;revision=UUID()
        permissionGranted=false;paused=false;recovering=true;needsReadback=true
        queued=nil;publication=nil;publishedEpoch=nil;settledEpoch=nil
        failure=nil;attempts=0;episodeStarted=now;episodeActiveElapsed=0
        return value
    }
    mutating func cancel() {
        desired=nil;permissionGranted=false;paused=false;recovering=false;needsReadback=false
        queued=nil;publication=nil;publishedEpoch=nil;settledEpoch=nil;episodeStarted=nil;episodeActiveElapsed=0
    }
    func matches(_ token:Token,epoch:QualifiedEpoch)->Bool {
        desired==token && token.session==epoch.session && token.device==epoch.device
    }
    private mutating func rebase(epoch:QualifiedEpoch) {
        guard let old=desired else {return}
        let type=camera?.deviceType ?? old.deviceType
        if old.session != epoch.session || old.device != epoch.device || old.deviceType != type {
            desired=Token(id:UUID(),lifecycle:old.lifecycle,session:epoch.session,device:epoch.device,deviceType:type)
        }
    }
    mutating func invalidate(epoch:QualifiedEpoch) {
        guard desired != nil else {return}
        rebase(epoch:epoch)
        if recovering { needsReadback=true;publication=nil;publishedEpoch=nil }
        settledEpoch=nil
        // Keep queued identity until the real queue turn returns; invalidation
        // does not assert AVFoundation has stopped running that turn.
    }
    @discardableResult mutating func update(camera next:ForegroundCameraIntent,epoch:QualifiedEpoch,now:Double,newEpisode:Bool=true)->Bool {
        guard desired != nil,camera != next else {return false}
        camera=next;semanticChanged(epoch:epoch,now:now,newEpisode:newEpisode);return true
    }
    @discardableResult mutating func update(flash next:ForegroundFlashIntent,epoch:QualifiedEpoch,now:Double,newEpisode:Bool=true)->Bool {
        guard desired != nil,flash != next else {return false}
        flash=next;semanticChanged(epoch:epoch,now:now,newEpisode:newEpisode);return true
    }
    @discardableResult mutating func retryCurrentGoal(epoch:QualifiedEpoch,now:Double)->Bool {
        guard desired != nil,failure != nil else {return false}
        semanticChanged(epoch:epoch,now:now);return true
    }
    private mutating func semanticChanged(epoch:QualifiedEpoch,now:Double,newEpisode:Bool=true) {
        revision=UUID();settledEpoch=nil
        // Only accepted user semantics receive a new bounded episode. Derived
        // flash-format normalization cannot extend an active recovery budget.
        if newEpisode {failure=nil;attempts=0;episodeActiveElapsed=0;episodeStarted=recovering && !paused ? now : nil}
        rebase(epoch:epoch)
        if recovering {needsReadback=true;publication=nil;publishedEpoch=nil}
    }
    func remainingSeconds(now:Double)->Double {
        max(0,Self.maximumEpisodeSeconds-episodeActiveElapsed-(episodeStarted.map{now-$0} ?? 0))
    }
    private mutating func setPaused(_ value:Bool,now:Double) {
        guard value != paused else {return}
        if value {if let start=episodeStarted {episodeActiveElapsed += max(0,now-start)};episodeStarted=nil}
        else if recovering && permissionGranted {episodeStarted=now}
        paused=value
    }
    @discardableResult mutating func request(epoch:QualifiedEpoch,paused requestedPause:Bool?=nil,now:Double)->Bool {
        guard desired != nil,failure==nil else {return false}
        rebase(epoch:epoch)
        if !recovering {attempts=0;episodeActiveElapsed=0;episodeStarted=paused ? nil : now}
        recovering=true;needsReadback=true
        if let requestedPause {setPaused(requestedPause,now:now)}
        publication=nil;publishedEpoch=nil;settledEpoch=nil
        return true
    }
    mutating func pause(_ token:Token,epoch:QualifiedEpoch,now:Double=0) {
        guard matches(token,epoch:epoch) else {return}
        setPaused(true,now:now);needsReadback=true;publication=nil;publishedEpoch=nil
    }
    mutating func permission(_ allowed:Bool,token:Token,epoch:QualifiedEpoch,now:Double=0)->Bool {
        guard let current=desired,current.lifecycle==token.lifecycle,
              current.session==epoch.session,current.device==epoch.device else {return false}
        if !allowed {cancel();return true}
        if !permissionGranted {episodeStarted=paused ? nil : now;episodeActiveElapsed=0}
        permissionGranted=true;return true
    }
    mutating func claim(epoch:QualifiedEpoch,now:Double=0)->Attempt? {
        guard let token=desired,matches(token,epoch:epoch),permissionGranted,!paused,
              recovering,needsReadback,failure==nil,queued==nil,publication==nil else {return nil}
        if attempts>=Self.maximumAttempts || remainingSeconds(now:now)<=0 {
            fail("カメラ状態の復帰を確認できませんでした。もう一度操作してください");return nil
        }
        attempts += 1
        let next=Attempt(id:UUID(),token:token,epoch:epoch,revision:revision,camera:camera)
        queued=next;needsReadback=false;return next
    }
    // Every queue attempt returns, even when its owner lost admission. A may
    // retire only its own turn and cannot retire an outstanding B.
    mutating func returned(_ attempt:Attempt,epoch:QualifiedEpoch,valid:Bool)->Bool {
        guard queued==attempt else {return false}
        queued=nil
        guard matches(attempt.token,epoch:epoch),attempt.revision==revision,
              failure==nil,!paused,valid,attempt.epoch==epoch else {
            if desired != nil && failure==nil {needsReadback=true};return false
        }
        publication=attempt;return true
    }
    func mayPublish(_ attempt:Attempt,epoch:QualifiedEpoch)->Bool {
        publication==attempt && matches(attempt.token,epoch:epoch) && attempt.epoch==epoch && attempt.revision==revision && failure==nil
    }
    mutating func complete(_ attempt:Attempt,epoch:QualifiedEpoch)->Bool {
        guard mayPublish(attempt,epoch:epoch) else {return false}
        publication=nil;publishedEpoch=epoch;return true
    }
    mutating func finishSettings(epoch:QualifiedEpoch)->Bool {
        guard let token=desired,matches(token,epoch:epoch),publishedEpoch==epoch,!needsReadback,failure==nil else {return false}
        recovering=false;settledEpoch=epoch;episodeStarted=nil;episodeActiveElapsed=0;return true
    }
    mutating func fail(_ reason:String) {
        guard desired != nil else {return}
        failure=reason;recovering=false;needsReadback=false;publication=nil;publishedEpoch=nil;settledEpoch=nil
        // queued is physical work and remains owned until its receipt returns.
    }
}

// One terminal result for a caller. Timeout/cancel does not release a physical
// configuration lease; a later queue receipt still retires that separate work.
final class CameraStateCompletion<Value: Sendable>: @unchecked Sendable {
    private let lock=NSLock()
    private var body: (@Sendable (Value)->Void)?
    init(_ body:@escaping @Sendable (Value)->Void) {self.body=body}
    @discardableResult func finish(_ value:Value)->Bool {
        lock.lock();let action=body;body=nil;lock.unlock()
        guard let action else {return false};action(value);return true
    }
}
