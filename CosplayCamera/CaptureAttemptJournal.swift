import Foundation
import CoreMedia

// Passive, fail-open diagnostics. Never performs a camera/BLE/Photos operation.
// Caller timestamps are host-clock seconds; photo PTS may precede the request.
final class CaptureAttemptJournal: @unchecked Sendable {
    enum Stage: String, Codable {
        case planned, admissionRejected, deferred, sequenceStarted, captureEntry
        case sequenceCaptureInvoked, abortedBeforeCapture, cancellationRequested, sequenceComplete
        case settingsApplied, request, cameraReadback, pipelineReadback, photoReadback, captureConfiguration
        case apiInvocation, apiReturn, preparation, shutterNotice, endNotice
        case bleWriteRequested, photoTimestamp, photosSaveStarted, photosSaved, photosSaveFailed
        case saveWithheld, operationCompleted, finishRequested, finishApplied, generationRetired, recoveryRequested, recoveryState
        case timingEvidence, flashConnection
    }
    struct Event: Codable {
        let schema = "coscam-capture-attempt-event-v1"
        let timeDomain = "host-monotonic"
        let timeUnit = "seconds"
        let sessionID: UUID
        let sequence: UInt64
        let stage: Stage
        let attemptID: UUID?
        let sequenceID: UUID?
        let host: Double
        let recordedHost: Double
        let values: [String: Double]
        let flags: [String: Bool]
        let labels: [String: String]
    }
    struct Health: Codable {
        let schema = "coscam-capture-attempt-health-v1"
        let sessionID: UUID
        var submitted = 0
        var persisted = 0
        var dropped = 0
        var pending = 0
        var bytes = 0
        var disabled = false
        var lastFailure: String?
        var generationBindingsEvicted = 0
        // R25: earlier sessions removed (oldest first) so this session keeps journaling
        // under the byte cap instead of disabling itself on old files.
        var rotatedSessions = 0
        var rotatedFiles = 0
        var rotatedBytes = 0
        var rotationFailures = 0
    }
    static let shared = CaptureAttemptJournal()
    private let lock = NSLock()
    private let io = DispatchQueue(label: "camera.attempt-journal", qos: .utility)
    private let root: URL
    private let clock: () -> Double
    private let maxBytes: Int, maxPending: Int
    private let sessionID = UUID()
    private var health: Health
    private var nextSequence: UInt64 = 0
    private var bindings: [UUID: UUID] = [:]
    private var bindingOrder: [UUID] = []
    private var handle: FileHandle?
    private var initialized = false
    private var ownedSizes: [String: Int] = [:] // IO queue only; includes all health receipts
    // IO queue only. Earlier sessions' owned files (journal + per-session receipt), oldest first.
    private var previousSessions: [(id: UUID, files: [String])] = []
    private static let healthHeadroomBytes = 4096
    private var healthJobPending = false
    private var persistedObserver: ((Event) -> Void)?
    private static let numericKeys: Set<String> = ["ordinal", "expectedShots", "timerSeconds",
        "exposureSeconds", "iso", "aperture", "zoom", "appliedHost", "callbackHost",
        "minimumFrameDuration", "maximumFrameDuration", "whiteBalanceTemperature",
        "powerStops", "photoUniqueID", "retainedAttempts", "photoPTSSamples", "photosSaveSamples",
        "requestToPhotoMedianMs", "requestToPhotoP95Ms", "requestToSaveMedianMs", "readbackHost", "postAPIReadbackDelayMs", "metadataCount", "characteristicProperties", "errorCode", "authResponseFields", "authRequestHost",
        // A2 bounded transport receipts: host time and finite counters only.
        "generatedHost", "timeWriteCount", "numericNotifications", "rejectedNotifications",
        "regressingDeviceValues", "replacedPendingResponses", "expiredResponses",
        "syncWrites", "timeWrites", "takeWrites", "initialTimeWrites", "notificationsCoalescedIntoInitialTime",
        "backpressureObservations",
        // A2 shadow: decoded clock numbers, finite host times and bounded counters only.
        "a2ClockAnyArrivalAgeMs", "a2ClockDeviceAtQueryMs", "a2ClockDistinctAgeMs",
        "a2ClockDistinctTotal", "a2ClockDuplicates", "a2ClockEndpointRatePPM",
        "a2ClockHandlerLagMaxMs", "a2ClockInvalidSamples", "a2ClockLastCallbackHost",
        "a2ClockLastDistinctHost", "a2ClockLastHandledHost", "a2ClockNominalUnitsPerSecond",
        "a2ClockObservedPhaseMs", "a2ClockOffsetMs", "a2ClockPhoneAtQueryMs",
        "a2ClockQueryHost", "a2ClockRegressions", "a2ClockResidualP95Ms",
        "a2ClockResidualSpanMs", "a2ClockSentTagMinusDeviceMs", "a2ClockSentTagMinusPhoneMs",
        "a2ClockSentTagMs", "a2ClockShadowDropped", "a2ClockTagHost",
        "a2ClockWindowCount", "a2ClockWindowSpanMs", "a2ClockWriteRequestedHost",
        "a2ClockWriteReturnedHost"]
    private static let flagKeys: Set<String> = ["success", "ready", "busy", "controlsReady",
        "whiteBalanceReady", "recovering", "paused", "readbackValidated", "flashEnabled",
        "flashConnected", "flashFixed", "optical", "independent", "saveUnlit", "whiteBalanceAuto",
        "zeroShutterLag", "responsiveCapture", "manualExposure", "adjustingExposure", "adjustingFocus",
        "whiteBalanceLocked", "focusLocked", "qualifiedEvidenceMatches", "receiverSchedulingEligible",
        "cameraStudyQualified", "traceHealthy", "plannedAttemptObserved", "nominalPressure", "nominalThermal", "readbackReady", "validUTF8", "legacyPWOKPrefix", "suffixIsASCIIDigits", "recognizedHeartbeatShape", "terminalWhitespace", "containsNUL", "transformedTokenShape", "timeWindowMatches",
        "boundedNonFiring", "clockOriginVerified", "opticalSynchronizationVerified",
        "initialTimeOnce", "unsolicitedInitialTime", "recognizedA2FFE1",
        "a2ClockShadowOnly", "a2ClockProjectionUsable", "a2ClockPhysicalAccuracyVerified", "a2ClockDeliveryLatencyUnknown"]
    private static let labelKeys: Set<String> = ["source", "reason", "selectedLens", "format",
        "rawChoice", "exposureMode", "recoveryEvent", "timeDomain", "timeUnit", "quality", "configurationGeneration", "photoUniqueID",
        "evidenceStatus", "conditionFingerprint", "readbackPhase", "studyLimit", "evidenceScope", "diagnosticRevision", "diagnosticScope", "connectionPhase", "connectionRoute", "peripheralID", "endpointUUID", "errorDomain", "probePhase", "a2DiagnosticPlan"]

    init(root: URL? = nil, maxBytes: Int = 16_777_216, maxPending: Int = 512,
         clock: @escaping () -> Double = { CMClockGetTime(CMClockGetHostTimeClock()).seconds }) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CaptureAttemptJournal-v1", isDirectory: true)
        self.maxBytes = max(0, maxBytes); self.maxPending = max(1, maxPending); self.clock = clock
        health = Health(sessionID: sessionID)
    }
    @discardableResult func begin(sequenceID: UUID? = nil, ordinal: Int = 1, expectedShots: Int = 1,
                                 labels: [String: String] = [:], values: [String: Double] = [:],
                                 flags: [String: Bool] = [:]) -> UUID {
        let attempt = UUID()
        var v = values; v["ordinal"] = Double(ordinal); v["expectedShots"] = Double(expectedShots)
        record(.planned, attempt: attempt, sequenceID: sequenceID, values: v, flags: flags, labels: labels)
        return attempt
    }
    func bind(generation: UUID, attempt: UUID) {
        lock.lock(); defer { lock.unlock() }
        if bindings[generation] == nil { bindingOrder.append(generation) }
        bindings[generation] = attempt
        if bindingOrder.count > 2048 {
            bindings.removeValue(forKey: bindingOrder.removeFirst()); health.generationBindingsEvicted += 1
        }
    }
    func attempt(for generation: UUID?) -> UUID? {
        guard let generation else { return nil }
        lock.lock(); defer { lock.unlock() }; return bindings[generation]
    }
    // Observer runs after a successful write on the existing utility IO queue.
    // It only enqueues passive work; never executes on capture/BLE deadlines.
    func observePersistedEvents(_ observer: @escaping (Event) -> Void) {
        lock.lock(); persistedObserver = observer; lock.unlock()
    }
    func record(_ stage: Stage, attempt: UUID? = nil, sequenceID: UUID? = nil,
                host: Double? = nil, values: [String: Double] = [:], flags: [String: Bool] = [:],
                labels: [String: String] = [:]) {
        let received = clock(), observed = host ?? received
        lock.lock()
        health.submitted += 1
        guard received.isFinite, received >= 0, observed.isFinite, observed >= 0,
              health.pending < maxPending, !health.disabled else {
            health.dropped += 1
            if !healthJobPending {
                healthJobPending = true
                io.async { self.writeHealth(); self.lock.lock(); self.healthJobPending = false; self.lock.unlock() }
            }
            lock.unlock(); return
        }
        nextSequence += 1; health.pending += 1
        let event = Event(sessionID: sessionID, sequence: nextSequence, stage: stage,
            attemptID: attempt, sequenceID: sequenceID, host: observed, recordedHost: received,
            values: values.filter { Self.numericKeys.contains($0.key) && $0.value.isFinite },
            flags: flags.filter { Self.flagKeys.contains($0.key) },
            labels: labels.filter { Self.labelKeys.contains($0.key) }.mapValues { String($0.prefix(96)) })
        io.async { self.write(event) }
        lock.unlock()
    }
    private func write(_ event: Event) {
        defer {
            lock.lock(); health.pending -= 1; lock.unlock()
            writeHealth()
        }
        do {
            try initializeStore()
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            var data = try encoder.encode(event); data.append(0x0A)
            let needed = data.count + 2048
            lock.lock(); let disabled = health.disabled, bytes = health.bytes; lock.unlock()
            var canWrite = !disabled && bytes + needed <= maxBytes
            // R25: at the cap, drop earlier sessions before giving up. Only this session's
            // own size can still disable the journal.
            if !disabled, !canWrite, maxBytes >= needed { canWrite = rotate(untilAtMost: maxBytes - needed) }
            lock.lock()
            if !canWrite { health.disabled = true; if health.lastFailure == nil { health.lastFailure = "capacity" }; health.dropped += 1 }
            lock.unlock()
            guard canWrite else { return }
            if handle == nil {
                let file = root.appendingPathComponent("capture-attempt-session-\(sessionID.uuidString).jsonl")
                guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                handle = try FileHandle(forWritingTo: file)
            }
            try handle?.write(contentsOf: data)
            let name = "capture-attempt-session-\(sessionID.uuidString).jsonl"
            ownedSizes[name, default: 0] += data.count
            lock.lock(); health.bytes = ownedSizes.values.reduce(0, +); health.persisted += 1
            let observer = persistedObserver; lock.unlock()
            observer?(event)
        } catch {
            lock.lock(); health.disabled = true; if health.lastFailure == nil { health.lastFailure = "io" }; health.dropped += 1; lock.unlock()
        }
    }
    private func initializeStore() throws {
        guard !initialized else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))
        var earlier: [UUID: (newest: Date, files: [String])] = [:]
        for file in files {
            let name = file.lastPathComponent
            let owned = (name.hasPrefix("capture-attempt-session-") && file.pathExtension == "jsonl") ||
                (name.hasPrefix("capture-attempt-health") && file.pathExtension == "json")
            guard owned else { continue }
            let resource = try file.resourceValues(forKeys: keys)
            ownedSizes[name] = resource.fileSize ?? 0
            // Only files that name a whole earlier session are rotation candidates; the
            // shared latest receipt and this session's own files never are.
            if let id = Self.sessionID(inFileName: name), id != sessionID {
                let date = resource.contentModificationDate ?? .distantPast
                var entry = earlier[id] ?? (date, [])
                entry.newest = max(entry.newest, date); entry.files.append(name)
                earlier[id] = entry
            }
        }
        previousSessions = earlier.map { (id: $0.key, newest: $0.value.newest, files: $0.value.files.sorted()) }
            .sorted { $0.newest != $1.newest ? $0.newest < $1.newest : $0.id.uuidString < $1.id.uuidString }
            .map { (id: $0.id, files: $0.files) }
        lock.lock(); health.bytes = ownedSizes.values.reduce(0, +); lock.unlock()
        initialized = true
        // R25: start each session with at most half of the cap held by earlier sessions.
        _ = rotate(untilAtMost: maxBytes / 2)
    }
    // "capture-attempt-session-<UUID>.jsonl" / "capture-attempt-health-<UUID>.json" -> UUID.
    static func sessionID(inFileName name: String) -> UUID? {
        for (prefix, suffix) in [("capture-attempt-session-", ".jsonl"), ("capture-attempt-health-", ".json")] {
            guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count else { continue }
            return UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(suffix.count)))
        }
        return nil
    }
    // IO queue only. Removes whole earlier sessions, oldest first, until the owned bytes
    // are <= limit or no earlier session is left. Returns whether the limit is met.
    // A file that cannot be removed stays counted (its session is not retried).
    private func rotate(untilAtMost limit: Int) -> Bool {
        var total = ownedSizes.values.reduce(0, +)
        var sessions = 0, removedFiles = 0, bytes = 0, failures = 0
        while total > limit, !previousSessions.isEmpty {
            let oldest = previousSessions.removeFirst()
            var removedAny = false
            for name in oldest.files {
                let url = root.appendingPathComponent(name)
                do { try FileManager.default.removeItem(at: url) } catch {
                    guard !FileManager.default.fileExists(atPath: url.path) else { failures += 1; continue }
                }
                let size = ownedSizes.removeValue(forKey: name) ?? 0
                total -= size; bytes += size; removedFiles += 1; removedAny = true
            }
            if removedAny { sessions += 1 }
        }
        lock.lock()
        health.bytes = total
        health.rotatedSessions += sessions; health.rotatedFiles += removedFiles
        health.rotatedBytes += bytes; health.rotationFailures += failures
        lock.unlock()
        return total <= limit
    }
    private func writeHealth() {
        do {
            try initializeStore()
            // R25: keep room for both receipts by rotating earlier sessions first.
            if maxBytes >= Self.healthHeadroomBytes, ownedSizes.values.reduce(0, +) > maxBytes - Self.healthHeadroomBytes {
                _ = rotate(untilAtMost: maxBytes - Self.healthHeadroomBytes)
            }
            for name in ["capture-attempt-health-\(sessionID.uuidString).json", "capture-attempt-health.json"] {
                lock.lock(); var snapshot = health; lock.unlock()
                let before = ownedSizes.values.reduce(0, +) - (ownedSizes[name] ?? 0)
                var data = try JSONEncoder().encode(snapshot)
                // Account for the receipt's own byte count, including digit growth.
                for _ in 0..<4 {
                    snapshot.bytes = before + data.count
                    data = try JSONEncoder().encode(snapshot)
                }
                let projected = before + data.count
                guard projected <= maxBytes else {
                    lock.lock(); health.disabled = true
                    if health.lastFailure == nil { health.lastFailure = "capacity" }
                    lock.unlock(); continue
                }
                try data.write(to: root.appendingPathComponent(name), options: .atomic)
                ownedSizes[name] = data.count
                lock.lock(); health.bytes = projected; lock.unlock()
            }
        } catch {
            // Missing/stale receipts cannot certify completeness. The camera
            // remains unaffected even when no health file can be persisted.
            lock.lock(); health.disabled = true
            if health.lastFailure == nil { health.lastFailure = "healthIO" }
            lock.unlock()
        }
    }
    func flushForTesting() { io.sync {} }
    func healthSnapshot() -> Health { lock.lock(); defer { lock.unlock() }; return health }
    deinit { try? handle?.close() }
}
