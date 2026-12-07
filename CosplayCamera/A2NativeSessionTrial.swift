// Isolated proposal. Not installed in Project; no device qualification is implied.
// Same normal app API, separately authorized research entry; never an XCTest/UI tap.
#if COSCAM_A2_NATIVE_PAIR_TRIAL
import Foundation
#if canImport(Combine)
import Combine
#else
protocol ObservableObject: AnyObject {}
@propertyWrapper struct Published<Value> { var wrappedValue: Value }
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct A2NativePairConfiguration: Codable, Equatable {
    var mainLens: Bool
    var zoom: Double
    var format: String
    var rawChoice: String
    var mode: Int
    var shutter: Double
    var iso: Double
    var aperture: Double
    var whiteBalanceAuto: Bool
    var temperature: Double
    var tracking: Bool
    var silent: Bool
    var flashEnabled: Bool
    var fixed: Bool
    var optical: Bool
    var stops: Int
    var primary: UUID?
    var secondary: UUID?
    var comparisonArmed: Bool

    // First startup may project the main camera's physical aperture into the
    // initial logical f/2.2 value. No other field or identity may normalize.
    func matchesFirstStartup(_ requested: Self) -> Bool {
        var ignoringAperture = self
        ignoringAperture.aperture = requested.aperture
        guard ignoringAperture == requested else { return false }
        if aperture == requested.aperture { return true }
        return requested.aperture == 2.2 && aperture.isFinite && abs(aperture - 2.2) <= 0.06
    }

    func rejection(requireExposure: Bool) -> String? {
        if !mainLens || !zoom.isFinite || abs(zoom - 1) >= 0.001 { return "requiresMain1x" }
        if format != "raw" || rawChoice != "bayer" { return "requiresBayerRAW" }
        if !aperture.isFinite || abs(aperture - 2.2) > 0.06 { return "requiresExistingAperture2p2" }
        if whiteBalanceAuto || temperature != 3200 { return "requiresExistingLockedWB3200" }
        if tracking { return "requiresTrackingOff" }
        if silent { return "requiresSilentOff" }
        if !flashEnabled || !fixed || !optical || stops != 7 { return "requiresExistingFlashOnFixedOpticalM128" }
        guard let primary, let secondary, primary != secondary else { return "requiresTwoDistinctSelectedA2" }
        if comparisonArmed { return "comparisonAlreadyArmed" }
        if requireExposure && (mode != 2 || shutter != 30 || iso != 100) { return "requiresManual30ISO100" }
        return nil
    }
}

struct A2NativePairObservation {
    let configuration: A2NativePairConfiguration
    let settingsRevision: UUID
    let normalEntrySerial: UInt64
    let busy: Bool
    let diagnostic: Bool
}

// Captured synchronously at the actual normal completion boundary, before the
// adapter queues delivery. A later poll must never absorb a foreign revision.
struct A2NativePairCompletion {
    let ledgerAttemptID: UUID
    let result: Bool
    let host: Double
    let observation: A2NativePairObservation
    let foreground: Bool
}

// All hooks are synchronous MainActor app observations except the bounded pause.
// The production adapter below calls actual ordinary APIs, never test-shot APIs.
@MainActor struct A2NativePairHooks {
    let prestartRejection: () -> String?
    let uiMayStart: () -> Bool
    let setVolatileExposure: () -> Void
    let observe: () -> A2NativePairObservation
    let readiness: () -> String?
    let makeNormalLedgerAttempt: () -> UUID
    let shootNormally: (UUID, @escaping @MainActor (A2NativePairCompletion) -> Void) -> Void
    let foreground: () -> Bool
    let now: () -> Double
    let pause: (Double) async -> Void
}

struct A2NativePairReport: Encodable {
    struct Call: Encodable {
        let ordinal: Int
        let ledgerAttemptID: UUID
        let intentHost: Double
        let serialBefore: UInt64
        let settingsRevisionBeforeEntry: UUID
        var entryHost: Double?
        var entryReturnHost: Double?
        var callbackHost: Double?
        var idleHost: Double?
        var result: Bool?
        var serialAfter: UInt64?
        var settingsRevisionAfterEntry: UUID?
        var callbackSettingsRevision: UUID?
        var callbackNormalEntrySerial: UInt64?
        var callbackExpectedConfiguration: Bool?
        var callbackForeground: Bool?
        var acceptedCompletionRevision: UUID?
        var acceptedCompletionHost: Double?
        var revisionAdoptionReason: String?
        var rejectedCallbackReason: String?
        var duplicateCallback = false
    }
    let schema = "coscam-a2-native-pair-trial-v4"
    let scope = "own-app normal-entry API research; no UI/physical-button or optical qualification"
    let timeDomain = "host-monotonic-seconds"
    let id: UUID
    let consumedHost: Double
    let maximumCalls = 2
    // Durable setting intent exists in the consume marker before assignment.
    let requestedExposureMode = 2
    let requestedShutterDenominator = 30
    let requestedISO = 100
    let restoresStartupDefaults = false
    let exposureEndPolicy = "explicit trial does not restore startup defaults"
    var phase = "consumedBeforeSettings"
    var terminalReason: String?
    var endHost: Double?
    var expected: A2NativePairConfiguration?
    var originalVolatileExposureMode: Int?
    var originalVolatileShutterDenominator: Double?
    var originalVolatileISO: Double?
    var prestartRequestedAperture: Double?
    var firstReadyObservedAperture: Double?
    var firstReadyHost: Double?
    var settingsRevision: UUID?
    var normalEntryCallCount = 0
    var calls: [Call] = []
}

@MainActor protocol A2NativePairStore: AnyObject {
    // An existing marker OR report is terminal: do not repair, overwrite, or replay.
    func consume(id: UUID, initial: A2NativePairReport) throws
    func write(_ report: A2NativePairReport) throws
}

@MainActor final class A2NativePairDiskStore: A2NativePairStore {
    enum Failure: Error { case consumed, io, oversized }
    private let parent: URL
    private var directory: URL?
    init(parent: URL) { self.parent = parent }
    private func encoded(_ report: A2NativePairReport) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(report)
        guard data.count <= 6144 else { throw Failure.oversized }
        return data
    }
    func consume(id: UUID, initial: A2NativePairReport) throws {
        guard initial.id == id else { throw Failure.io }
        let data = try encoded(initial)
        let target = parent.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        guard try target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw Failure.io }
        let marker = target.appendingPathComponent("consumed.json")
        let report = target.appendingPathComponent("report.json")
        guard !FileManager.default.fileExists(atPath: report.path) else { throw Failure.consumed }
        // O_EXCL creates a process/relaunch consume boundary before the first setting.
        let fd = open(marker.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw errno == EEXIST ? Failure.consumed : Failure.io }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data); try handle.synchronize(); try handle.close()
            // Persist the directory entry too; a failure consumes the ID and denies action.
            let directoryFD = open(target.path, O_RDONLY)
            guard directoryFD >= 0 else { throw Failure.io }
            let syncResult = fsync(directoryFD); close(directoryFD)
            guard syncResult == 0 else { throw Failure.io }
            // Persist newly-created UUID and A2NativePairTrial directory links.
            for linkParent in [parent, parent.deletingLastPathComponent()] {
                let parentFD = open(linkParent.path, O_RDONLY)
                guard parentFD >= 0 else { throw Failure.io }
                let result = fsync(parentFD); close(parentFD)
                guard result == 0 else { throw Failure.io }
            }
            directory = target
            try write(initial)
        } catch { try? handle.close(); throw error }
    }
    func write(_ report: A2NativePairReport) throws {
        guard let directory else { throw Failure.io }
        let url = directory.appendingPathComponent("report.json")
        try encoded(report).write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        do { try handle.synchronize(); try handle.close() }
        catch { try? handle.close(); throw error }
        let fd = open(directory.path, O_RDONLY)
        guard fd >= 0 else { throw Failure.io }
        let result = fsync(fd); close(fd)
        guard result == 0 else { throw Failure.io }
    }
}

@MainActor final class A2NativeSessionTrial: ObservableObject {
    @Published private(set) var ownsUI = false
    @Published private(set) var status = "inactive"
    @Published private(set) var wantsDeferredForegroundStart = false
    private(set) var report: A2NativePairReport?
    private var hooks: A2NativePairHooks?
    private var store: (any A2NativePairStore)?
    private var didPrepare = false
    private var didClaimDeferredForegroundReevaluation = false
    private var didStart = false
    private var stopReason: String?
    private var initialSerial: UInt64 = 0
    private var task: Task<Void, Never>?
    private var inFlight = false
    private var activeAttemptID: UUID?
    private var receiptFailedAfterEntry = false

    // No flags: no hooks invoked, no Documents lookup and no filesystem I/O.
    @discardableResult func prepareBeforeCameraStart(arguments: [String], hooks: A2NativePairHooks,
        storeFactory: () -> any A2NativePairStore) -> Bool {
        // This synchronous gate is used by BOTH view startup paths. An ordinary
        // launch returns before querying any driver hook or modifying its state.
        guard arguments.contains("--cos-cam-authorized-native-pair") else { return true }
        // Preparation is consume-once. Existing product lifecycle startup must
        // pass through even if UIKit still reports inactive on a later callback.
        if didPrepare { return true }
        guard hooks.foreground() else {
            wantsDeferredForegroundStart = true; status = "deferredUntilForeground"
            return false
        }
        wantsDeferredForegroundStart = false
        didPrepare = true
        prepareOptIn(arguments: arguments, hooks: hooks, storeFactory: storeFactory)
        return hooks.foreground()
    }

    // Only a previously deferred explicit FIRST start may consume this one
    // notification reevaluation. No default/start-completed path is admitted.
    func claimDeferredForegroundReevaluation(arguments: [String]) -> Bool {
        guard arguments.contains("--cos-cam-authorized-native-pair"),
              wantsDeferredForegroundStart, !didPrepare,
              !didClaimDeferredForegroundReevaluation else { return false }
        didClaimDeferredForegroundReevaluation = true
        return true
    }

    private func prepareOptIn(arguments: [String], hooks: A2NativePairHooks,
        storeFactory: () -> any A2NativePairStore) {
        let ids = arguments.filter { $0.hasPrefix("--native-pair-id=") }
        guard arguments.filter({ $0 == "--cos-cam-authorized-native-pair" }).count == 1,
              arguments.filter({ $0 == "--native-pair-confirm-m128" }).count == 1,
              !arguments.contains(where: { $0.hasPrefix("--native-pair-") &&
                  $0 != "--native-pair-confirm-m128" && !$0.hasPrefix("--native-pair-id=") }),
              ids.count == 1, let id = UUID(uuidString: String(ids[0].dropFirst("--native-pair-id=".count))) else {
            status = "invalidExplicitArguments"; return
        }
        self.hooks = hooks
        let store = storeFactory(); self.store = store
        report = A2NativePairReport(id: id, consumedHost: hooks.now())
        do { try store.consume(id: id, initial: report!) }
        catch { status = "consumeDenied"; return }
        ownsUI = true
        if arguments.contains(where: { $0.hasPrefix("--cos-cam-") && $0 != "--cos-cam-authorized-native-pair" }) {
            finish("conflictingDiagnosticLaunchArguments"); return
        }
        if !hooks.foreground() { finish("notForegroundBeforeStart"); return }
        if !hooks.uiMayStart() { finish("userInteractionAlreadyActive"); return }
        if let reason = hooks.prestartRejection() { finish(reason); return }
        let before = hooks.observe()
        report?.originalVolatileExposureMode = before.configuration.mode
        report?.originalVolatileShutterDenominator = before.configuration.shutter
        report?.originalVolatileISO = before.configuration.iso
        report?.phase = "originalVolatileExposureBeforeAssignment"
        if !persist() { return }
        if let reason = before.configuration.rejection(requireExposure: false) { finish(reason); return }
        initialSerial = before.normalEntrySerial
        guard initialSerial <= UInt64.max - 2 else { finish("normalEntrySerialExhausted"); return }
        // The only setting assignments made by this driver. No flash, WB, defaults,
        // permission, recovery, session/TTL or budget mutation is available here.
        hooks.setVolatileExposure()
        let expected = hooks.observe().configuration
        if let reason = expected.rejection(requireExposure: true) { finish(reason); return }
        report?.expected = expected; report?.prestartRequestedAperture = expected.aperture
        report?.phase = "preparedBeforeCameraStart"
        if !persist() { return }
        status = "prepared"
    }

    @discardableResult func startAfterCameraStart() -> Task<Void, Never>? {
        guard status == "prepared", !didStart else { return nil }; didStart = true
        let work = Task { @MainActor in await self.execute() }; task = work
        return work
    }

    // Latch only. Never cancels a camera task, cancels this Task, resets a model
    // guard, performs recovery or grants a new admission. Background is terminal.
    func stopNewShots(reason: String = "lifecycleBecameInactive") {
        guard ownsUI else { return }
        if stopReason == nil { stopReason = reason }
        if report?.terminalReason == nil {
            report?.phase = inFlight ? "stopNewShotsAwaitingExistingCompletion" : "stopNewShots"
        }
        _ = persist()
    }

    private func persist() -> Bool {
        guard let report, let store else { return false }
        do { try store.write(report); return true }
        catch {
            status = "receiptWriteFailed"; stopReason = "receiptWriteFailed"
            // If a call is already in flight, retain ownership until a human
            // reviews the durable consumed/intent marker. Never issue another.
            if report.normalEntryCallCount > 0 { receiptFailedAfterEntry = true }
            if !inFlight && !receiptFailedAfterEntry { ownsUI = false }
            return false
        }
    }
    private func finish(_ reason: String, unknown: Bool = false) {
        guard let hooks else { return }
        let outcomeUnknown = unknown || receiptFailedAfterEntry
        report?.phase = outcomeUnknown ? "terminalUnknown" : "terminal"
        report?.terminalReason = reason; report?.endHost = hooks.now()
        status = outcomeUnknown ? "terminalUnknown" : reason
        _ = persist()
        if receiptFailedAfterEntry { report?.phase = "terminalUnknown"; status = "terminalUnknown" }
        if !outcomeUnknown && !receiptFailedAfterEntry && !inFlight { ownsUI = false }
    }
    private func invalidation(expectedRevision: UUID?, allowFirstStartupAperture: Bool = false) -> String? {
        guard let hooks, let expected = report?.expected else { return "missingPreparedState" }
        if let stopReason { return stopReason }
        if !hooks.foreground() { stopReason = "lifecycleBecameInactive"; return stopReason }
        let current = hooks.observe()
        if allowFirstStartupAperture {
            if !current.configuration.matchesFirstStartup(expected) { return "configurationChanged" }
        } else if current.configuration != expected { return "configurationChanged" }
        if current.normalEntrySerial != initialSerial + UInt64(report?.normalEntryCallCount ?? 0) {
            return "normalEntrySerialChanged"
        }
        if let expectedRevision, current.settingsRevision != expectedRevision { return "settingsRevisionChanged" }
        return nil
    }
    private func waitReady(expectedRevision: UUID?, allowFirstStartupAperture: Bool = false) async -> Bool {
        guard let hooks else { return false }
        let deadline = hooks.now() + 30
        while hooks.now() < deadline {
            if let reason = invalidation(expectedRevision: expectedRevision,
                allowFirstStartupAperture: allowFirstStartupAperture) { finish(reason); return false }
            let observed = hooks.observe()
            if hooks.readiness() == nil && !observed.busy && !observed.diagnostic { return true }
            await hooks.pause(0.1)
        }
        finish("ordinaryReadinessTimeout"); return false
    }
    private func receiveCallback(index: Int, completion: A2NativePairCompletion) {
        guard var value = report, value.calls.indices.contains(index) else { return }
        guard completion.ledgerAttemptID == value.calls[index].ledgerAttemptID else {
            stopReason = "completionAttemptMismatch"
            report?.calls[index].rejectedCallbackReason = stopReason
            _ = persist(); return
        }
        if value.calls[index].callbackHost == nil {
            guard inFlight, activeAttemptID == completion.ledgerAttemptID,
                  value.normalEntryCallCount == index + 1 else {
                stopReason = "completionNotCurrentAttempt"
                report?.calls[index].rejectedCallbackReason = stopReason
                _ = persist(); return
            }
            value.calls[index].callbackHost = completion.host
            value.calls[index].result = completion.result
            value.calls[index].callbackSettingsRevision = completion.observation.settingsRevision
            value.calls[index].callbackNormalEntrySerial = completion.observation.normalEntrySerial
            value.calls[index].callbackExpectedConfiguration = completion.observation.configuration == value.expected
            value.calls[index].callbackForeground = completion.foreground
        } else {
            value.calls[index].duplicateCallback = true; stopReason = "duplicateCompletionCallback"
            // A late duplicate cannot retain a successful trial classification.
            // It never reopens a run or authorizes a further call.
            if value.terminalReason == "twoNormalCompletionsObserved" {
                value.terminalReason = "duplicateCompletionCallback"
                status = "duplicateCompletionCallback"
            }
        }
        // Late results remain terminalUnknown: they never reopen a trial or UI.
        if !completion.host.isFinite || completion.host < (value.calls[index].entryHost ?? 0) {
            stopReason = "invalidCompletionHost"
        }
        report = value
        _ = persist()
    }
    private func execute() async {
        guard let hooks, await waitReady(expectedRevision: nil, allowFirstStartupAperture: true) else { return }
        // First ACTUAL ordinary readiness freezes the observed normalized
        // aperture and revision. Every subsequent check is exact, including f/.
        let firstReady = hooks.observe()
        var revision = firstReady.settingsRevision
        report?.expected = firstReady.configuration; report?.settingsRevision = revision
        report?.firstReadyObservedAperture = firstReady.configuration.aperture
        report?.firstReadyHost = hooks.now()
        if !persist() { return }
        for ordinal in 1...2 {
            if ordinal > 1, !(await waitReady(expectedRevision: revision)) { return }
            if let reason = invalidation(expectedRevision: revision) { finish(reason); return }
            guard hooks.readiness() == nil else { finish("readinessChangedAtEntry"); return }
            // The real ordinary journal allocates the ID; this driver never
            // manufactures a successful normal attempt or optical receipt.
            let attempt = hooks.makeNormalLedgerAttempt()
            let index = ordinal - 1
            report?.calls.append(.init(ordinal: ordinal, ledgerAttemptID: attempt,
                intentHost: hooks.now(), serialBefore: hooks.observe().normalEntrySerial,
                settingsRevisionBeforeEntry: revision))
            report?.phase = "callIntentBeforeNormalEntry"
            // A failed intent write means zero additional entry calls.
            if !persist() { return }
            // No suspension between final guard, durable intent and normal call.
            if let reason = invalidation(expectedRevision: revision) { finish(reason); return }
            let entryHost = hooks.now()
            report?.calls[index].entryHost = entryHost
            report?.normalEntryCallCount = ordinal
            inFlight = true; activeAttemptID = attempt
            hooks.shootNormally(attempt) { [weak self] completion in
                self?.receiveCallback(index: index, completion: completion)
            }
            report?.calls[index].entryReturnHost = hooks.now()
            report?.calls[index].serialAfter = hooks.observe().normalEntrySerial
            report?.calls[index].settingsRevisionAfterEntry = hooks.observe().settingsRevision
            report?.phase = "awaitingActualCompletionAndIdle"
            _ = persist() // Even if IO fails, observe the existing call; never cancel it.
            let deadline = entryHost + 40
            var idle = false
            while hooks.now() < deadline {
                if !hooks.foreground(), stopReason == nil { stopReason = "lifecycleBecameInactive" }
                let observed = hooks.observe()
                if report?.calls[index].callbackHost != nil && !observed.busy && !observed.diagnostic {
                    report?.calls[index].idleHost = hooks.now(); idle = true; break
                }
                await hooks.pause(0.1)
            }
            guard idle else { finish("completionOrIdleTimeoutNoReplay", unknown: true); return }
            inFlight = false
            if receiptFailedAfterEntry { finish("receiptWriteFailedAfterEntry", unknown: true); return }
            guard persist() else { return }
            guard report?.calls[index].result == true else { finish("normalCompletionFalse"); return }
            if report?.calls[index].duplicateCallback == true { finish("duplicateCompletionCallback"); return }
            // Core true normal completion already verifies the original qualified
            // owner, restoration, bounded session and persisted ordinary outcome.
            // Permit an owned workflow revision adoption only to its callback-
            // captured revision. Current config/serial/foreground must still match.
            if let reason = invalidation(expectedRevision: nil) { finish(reason); return }
            let current = hooks.observe()
            guard activeAttemptID == attempt,
                  report?.calls[index].callbackExpectedConfiguration == true,
                  report?.calls[index].callbackForeground == true,
                  report?.calls[index].callbackNormalEntrySerial == initialSerial + UInt64(ordinal),
                  let callbackRevision = report?.calls[index].callbackSettingsRevision,
                  current.settingsRevision == callbackRevision else {
                finish("completionBoundaryStateChanged"); return
            }
            revision = callbackRevision
            report?.settingsRevision = revision
            report?.calls[index].acceptedCompletionRevision = revision
            report?.calls[index].acceptedCompletionHost = hooks.now()
            report?.calls[index].revisionAdoptionReason = "ownedNormalCompletionCallbackSnapshotAndIdle"
            activeAttemptID = nil
            if !persist() { return }
            if ordinal == 1 {
                // At least 2 seconds after the actual completion AND idle.
                let notBefore = max(report?.calls[index].callbackHost ?? hooks.now(), hooks.now()) + 2
                while hooks.now() < notBefore {
                    if let reason = invalidation(expectedRevision: revision) { finish(reason); return }
                    await hooks.pause(min(0.1, notBefore - hooks.now()))
                }
            }
        }
        finish("twoNormalCompletionsObserved")
    }
}

#if canImport(UIKit) && !COSCAM_A2_NATIVE_PAIR_TRIAL_FIXTURE
import UIKit
import AVFoundation
import Photos
import CoreBluetooth

extension A2NativeSessionTrial {
    @discardableResult func prepareBeforeCameraStart(camera: CameraModel, flash: ExternalFlash, uiMayStart: @escaping () -> Bool) -> Bool {
        let observe: () -> A2NativePairObservation = {
            .init(configuration: .init(mainLens: camera.selectedLens == .main, zoom: camera.zoom,
                format: camera.photoFormat, rawChoice: camera.rawChoice, mode: camera.exposureChoice,
                shutter: camera.shutter, iso: camera.sensitivity, aperture: camera.aperture,
                whiteBalanceAuto: camera.whiteBalanceAuto, temperature: camera.whiteBalanceTemperature,
                tracking: camera.nativePairTrialTrackingActive, silent: camera.silentShutter,
                flashEnabled: flash.captureEnabled, fixed: flash.fixedProfileEnabled,
                optical: flash.opticalSyncEnabled, stops: flash.stops,
                primary: flash.ordinaryA2Selected ? flash.ordinaryA2DeviceID : nil,
                secondary: flash.ordinaryA2Selected ? flash.ordinaryA2SecondaryDeviceID : nil,
                comparisonArmed: flash.hasArmedA2PhaseComparison || flash.hasPendingA2EmissionComparison),
                settingsRevision: camera.nativePairTrialSettingsRevision,
                normalEntrySerial: camera.nativePairTrialNormalEntrySerial,
                busy: camera.busy, diagnostic: camera.a2DiagnosticRunning)

        }
        let hooks = A2NativePairHooks(prestartRejection: {
            if !flash.boundedOrdinarySessionTrialEnabled { return "boundedOrdinarySessionTrialUnavailable" }
            if AVCaptureDevice.authorizationStatus(for: .video) != .authorized { return "existingCameraAuthorizationUnavailable" }
            let photos = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if photos != .authorized && photos != .limited { return "existingPhotosAuthorizationUnavailable" }
            if CBManager.authorization != .allowedAlways { return "existingBluetoothAuthorizationUnavailable" }
            return camera.nativePairTrialPrestartRejection
        }, uiMayStart: uiMayStart, setVolatileExposure: {
            camera.exposureChoice = 2; camera.shutter = 30; camera.sensitivity = 100
        }, observe: observe, readiness: { camera.ordinaryA2CaptureReadiness(using: flash) },
           makeNormalLedgerAttempt: { camera.makeLedgerAttempts(count: 1, timerSeconds: 0, using: flash)[0] },
           shootNormally: { attempt, completed in
            camera.shootNormally(using: flash, ledgerAttempt: attempt) { result in
                let callbackHost = CaptureTiming.now
                let boundary = A2NativePairCompletion(ledgerAttemptID: attempt, result: result,
                    host: callbackHost, observation: observe(),
                    foreground: UIApplication.shared.applicationState == .active)
                Task { @MainActor in completed(boundary) }
            }
        }, foreground: { UIApplication.shared.applicationState == .active },
           now: { CaptureTiming.now }, pause: { seconds in
            // This unstructured task is never cancelled by the view's .task.
            try? await Task.sleep(nanoseconds: UInt64(max(0.001, seconds) * 1_000_000_000))
        })
        return prepareBeforeCameraStart(arguments: ProcessInfo.processInfo.arguments, hooks: hooks) {
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            return A2NativePairDiskStore(parent: documents.appendingPathComponent("A2NativePairTrial", isDirectory: true))
        }
    }
}
#endif
#endif
