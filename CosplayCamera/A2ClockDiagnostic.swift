import Foundation

// Explicit non-firing UI run. No camera, Photos, settings, or Bluetooth API.
// The report preserves observation coordinates; it never grants Take authority.
final class A2ClockDiagnostic: @unchecked Sendable {
    enum CallbackMode: String, Codable, Sendable { case main, earlySerialSnapshotMainWrite }
    enum Kind: String, Codable { case connectionBound, transportStarted, notification, syncWrite, timeWrite }
    struct Event: Codable {
        let sequence: Int, kind: Kind, host: Double, connection: UUID
        let values: [String: Double]
    }
    struct Completion: Sendable {
        let runID: UUID
        let report: URL?
        let complete: Bool
        let message: String
    }
    struct Report: Codable {
        let schema = "coscam-a2-nonfiring-clock-v1"
        let callbackMode: CallbackMode
        let runID: UUID, selectedPeripheral: UUID
        let startedHost: Double, finishedHost: Double
        let connection: UUID?
        let stop: String
        let clockDomain = "CoreMedia host monotonic seconds; device tags nominal milliseconds"
        let observationOnly = true
        let coordinateValidated = false
        let physicalClockAccuracyVerified = false
        let hypothesisTakeEnabled = false
        let permitsCameraAPI = false
        let permitsSettingsCommands = false
        let complete: Bool, dropped: Int, invalidClockEvents: Int, storageFailure: Bool
        let transportCounters: [String: Int]
        let events: [Event]
    }
    static let maximumEvents = 1200
    static let maximumPending = 64
    static let maximumEventBytes = 1_048_576
    static let maximumRootBytes = 16_777_216 // Refuse a new run; never delete old evidence.
    let callbackMode: CallbackMode
    let runID: UUID, selectedPeripheral: UUID, startedHost: Double, folder: URL
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var connection: UUID?
    private var closed = false, pending = 0, submitted = 0, dropped = 0, invalidClockEvents = 0
    private var events: [Event] = [], bytes = 0, storageFailed = false
    private let handle: FileHandle

    init(runID: UUID, selectedPeripheral: UUID, host: Double, root: URL? = nil,
         callbackMode: CallbackMode = .main,
         queue: DispatchQueue = DispatchQueue(label: "a2.clock-diagnostic", qos: .utility)) throws {
        guard host.isFinite, host >= 0 else { throw CocoaError(.coderInvalidValue) }
        let root = root ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("A2ClockDiagnostic-v1", isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: root.path) {
            guard (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
        }
        if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]) {
            var total = 0
            for case let file as URL in enumerator {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
                if values.isRegularFile == true { total += values.fileSize ?? 0 }
                guard total + 2 * Self.maximumEventBytes + 32_768 <= Self.maximumRootBytes else { throw CocoaError(.fileWriteOutOfSpace) }
            }
        }
        folder = root.appendingPathComponent(runID.uuidString, isDirectory: true)
        guard !fm.fileExists(atPath: folder.path) else { throw CocoaError(.fileWriteFileExists) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let eventsURL = folder.appendingPathComponent("events.jsonl")
        try Data().write(to: eventsURL, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: eventsURL)
        self.runID = runID; self.selectedPeripheral = selectedPeripheral; startedHost = host; self.queue = queue
        self.callbackMode = callbackMode
        // A crash leaves an explicit incomplete run, never a fabricated completion.
        let opening = ["schema": "coscam-a2-clock-open-v1", "runID": runID.uuidString,
                       "coordinateValidated": "false", "hypothesisTakeEnabled": "false", "callbackMode": callbackMode.rawValue]
        try JSONEncoder().encode(opening).write(to: folder.appendingPathComponent("opened.json"), options: .withoutOverwriting)
    }
    @discardableResult func bind(connection: UUID, host: Double) -> Bool {
        lock.lock()
        guard !closed, self.connection == nil, host.isFinite, host >= startedHost else { lock.unlock(); return false }
        self.connection = connection; lock.unlock()
        append(.connectionBound, connection: connection, host: host, values: [:]); return true
    }
    func transportStarted(connection: UUID, originHost: Double, host: Double, deadline: Double) {
        append(.transportStarted, connection: connection, host: host,
            values: ["connectionOriginHost": originHost, "deadlineHost": deadline])
    }
    func notification(connection: UUID, value: UInt32?, callbackHost: Double, handledHost: Double, accepted: Bool, counted: Bool) {
        var values = ["callbackHost": callbackHost, "accepted": accepted ? 1.0 : 0.0, "countedNumeric": counted ? 1.0 : 0.0]
        if let value { values["deviceTagMs"] = Double(value) }
        append(.notification, connection: connection, host: handledHost, values: values)
    }
    func write(connection: UUID, command: A2OfficialTransportSession.Command, payload: Data,
               generatedHost: Double, requestedHost: Double, returnedHost: Double,
               projection: A2ClockProjection?) {
        let suffix = "," + command.rawValue
        guard let text = String(data: payload, encoding: .ascii), text.hasSuffix(suffix),
              let tag = A2OfficialNotification.clockMilliseconds(Data(text.dropLast(suffix.count).utf8)) else { return }
        let kind: Kind
        switch command { case .sync: kind = .syncWrite; case .time: kind = .timeWrite }
        append(kind, connection: connection, host: requestedHost,
            values: ["sentTagMs": Double(tag), "generatedHost": generatedHost, "writeReturnedHost": returnedHost],
            projection: projection)
    }
    private func append(_ kind: Kind, connection: UUID, host: Double, values: [String: Double],
                        projection: A2ClockProjection? = nil) {
        lock.lock()
        guard !closed, self.connection == connection else { lock.unlock(); return }
        guard host.isFinite, host >= startedHost, host - startedHost <= 31,
              values.values.allSatisfy(\.isFinite) else { invalidClockEvents += 1; lock.unlock(); return }
        guard submitted < Self.maximumEvents, pending < Self.maximumPending else { dropped += 1; lock.unlock(); return }
        submitted += 1; pending += 1; let sequence = submitted
        // Enqueue is inside the admission lock: close cannot overtake an accepted event.
        queue.async { [self] in
            defer { lock.lock(); pending -= 1; lock.unlock() }
            var fields = values
            if let projection {
                let snapshot = projection.snapshot(at: host)
                fields.merge(snapshot.values) { _, new in new }
                fields["projectionLocallyUsable"] = snapshot.usable ? 1 : 0
            }
            let event = Event(sequence: sequence, kind: kind, host: host, connection: connection, values: fields)
            do {
                var data = try JSONEncoder().encode(event); data.append(10)
                guard bytes + data.count <= Self.maximumEventBytes else { storageFailed = true; return }
                try handle.write(contentsOf: data)
                bytes += data.count; events.append(event)
            } catch { storageFailed = true }
        }
        lock.unlock()
    }
    func close(stop: A2OfficialTransportSession.Stop?, statistics: A2OfficialTransportSession.Statistics,
               host: Double, completion: @escaping @Sendable (Completion) -> Void) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        let connection = connection, dropped = dropped, invalidClockEvents = invalidClockEvents, submitted = submitted
        queue.async { [self] in
            let counters = ["syncWrites": statistics.syncWrites, "timeWrites": statistics.timeWrites,
                "takeWrites": statistics.takeWrites, "initialTimeWrites": statistics.initialTimeWrites, "numericNotifications": statistics.numericNotifications,
                "rejectedNotifications": statistics.rejectedNotifications, "regressingDeviceValues": statistics.regressingDeviceValues,
                "expiredResponses": statistics.expiredResponses, "backpressureObservations": statistics.backpressureObservations]
            let writesMatch = events.filter { $0.kind == .syncWrite }.count == statistics.syncWrites &&
                events.filter { $0.kind == .timeWrite }.count == statistics.timeWrites
            let allAcceptedEventsPersisted = events.count == submitted
            let notificationsMatch = events.filter { $0.kind == .notification && $0.values["countedNumeric"] == 1 }.count == statistics.numericNotifications
            let transportComplete = stop == .deadline && statistics.syncWrites == 1 && statistics.initialTimeWrites == 1 &&
                statistics.numericNotifications >= 10 && statistics.takeWrites == 0
            let validHost = host.isFinite && host >= startedHost
            var savedURL: URL?
            let complete = transportComplete && validHost && writesMatch && notificationsMatch && allAcceptedEventsPersisted && dropped == 0 && invalidClockEvents == 0 && !storageFailed
            do {
                try handle.synchronize(); try handle.close()
                let report = Report(callbackMode: callbackMode, runID: runID, selectedPeripheral: selectedPeripheral, startedHost: startedHost,
                    finishedHost: validHost ? host : startedHost, connection: connection, stop: stop?.rawValue ?? "beforeTransport",
                    complete: complete, dropped: dropped, invalidClockEvents: invalidClockEvents,
                    storageFailure: storageFailed, transportCounters: counters, events: events)
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(report)
                guard data.count <= Self.maximumEventBytes + 16_384 else { throw CocoaError(.fileWriteOutOfSpace) }
                let url = folder.appendingPathComponent("report.json")
                try data.write(to: url, options: .withoutOverwriting)
                guard try Data(contentsOf: url) == data else { throw CocoaError(.fileReadCorruptFile) }
                savedURL = url
            } catch { storageFailed = true }
            let verified = complete && savedURL != nil && !storageFailed
            let message = savedURL == nil ? "時計記録の保存に失敗しました。照合は未実施です" :
                verified ? "時計記録を保存しました。HCI照合・同期確認は未実施です" : "中断または欠損のある時計記録を保存しました。照合は未実施です"
            completion(Completion(runID: runID, report: savedURL, complete: verified, message: message))
        }
        lock.unlock()
    }
    deinit { try? handle.close() }
}
