import Foundation
import Combine

/// Owns only the shutter sequence. Every photo still uses the normal capture path.
@MainActor
final class CameraShutterTimer: ObservableObject {
    enum Stage { case idle, countdown, capturing, waiting }
    @Published private(set) var stage = Stage.idle
    @Published private(set) var remaining = 0
    @Published private(set) var shotNumber = 0
    @Published private(set) var totalShots = 1
    @Published private(set) var notice: String?
    var isRunning: Bool { stage != .idle }
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var ledgerAttemptIDs: [UUID] = []
    private var ledgerInvoked = Set<UUID>()
    private var ledgerFinished = Set<UUID>()
    private let journal: CaptureAttemptJournal
    init(journal: CaptureAttemptJournal = .shared) { self.journal = journal }
    var currentLedgerAttemptID: UUID? {
        let index = shotNumber - 1
        return ledgerAttemptIDs.indices.contains(index) ? ledgerAttemptIDs[index] : nil
    }

    func start(seconds: Int, twice: Bool, flashEnabled: Bool, ledgerAttempts: [UUID]? = nil,
               isValid: @escaping @MainActor () -> Bool,
               isReady: @escaping @MainActor () -> Bool,
               capture: @escaping @MainActor (@escaping @MainActor (Bool) -> Void) -> Void) {
        let count = twice ? 2 : 1
        let planned = ledgerAttempts.flatMap { $0.count == count ? $0 : nil } ?? (1...count).map {
            journal.begin(ordinal: $0, expectedShots: count, labels: ["source": "shutterSequence"])
        }
        guard !isRunning, isValid(), isReady() else {
            planned.forEach { journal.record(.admissionRejected, attempt: $0, labels: ["reason": "sequenceAdmission"]) }
            return
        }
        ledgerAttemptIDs = planned; ledgerInvoked.removeAll(); ledgerFinished.removeAll()
        notice = nil
        let token = UUID()
        generation = token
        planned.forEach { journal.record(.sequenceStarted, attempt: $0, sequenceID: token) }
        totalShots = twice ? 2 : 1
        shotNumber = 1
        remaining = [3, 10].contains(seconds) ? seconds : 0
        stage = remaining > 0 ? .countdown : .capturing
        let delay = remaining
        task = Task { [weak self] in
            let started = ContinuousClock.now
            for elapsed in 0..<delay {
                do { try await Task.sleep(until: started.advanced(by: .seconds(elapsed + 1)), clock: .continuous) }
                catch { return }
                guard let self, self.generation == token, !Task.isCancelled else { return }
                guard isValid(), isReady() else { self.stop("撮影準備が変わったため中止しました"); return }
                self.remaining = delay - elapsed - 1
            }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.takePhoto(token: token, flashEnabled: flashEnabled, isValid: isValid, isReady: isReady, capture: capture)
        }
    }

    private func takePhoto(token: UUID, flashEnabled: Bool,
                           isValid: @escaping @MainActor () -> Bool,
                           isReady: @escaping @MainActor () -> Bool,
                           capture: @escaping @MainActor (@escaping @MainActor (Bool) -> Void) -> Void) {
        guard generation == token, isValid(), isReady() else { stop("撮影準備が変わったため中止しました"); return }
        stage = .capturing
        if let attempt = currentLedgerAttemptID {
            ledgerInvoked.insert(attempt)
            journal.record(.sequenceCaptureInvoked, attempt: attempt, sequenceID: token)
        }
        capture { [weak self] success in
            guard let self, self.generation == token, self.stage == .capturing else { return }
            if let attempt = self.currentLedgerAttemptID { self.ledgerFinished.insert(attempt) }
            guard success else { self.cancel(); return } // The camera owns capture/save error messages.
            guard self.shotNumber < self.totalShots else { self.cancel(ledgerCompleted: true); return }
            self.shotNumber += 1
            self.stage = .waiting
            self.task = Task { [weak self] in
                // No flash-capacitor telemetry: wait after SAVE, then also honor
                // radio cooldown and camera/optical readiness before shooting.
                let started = ContinuousClock.now
                let earliest = started.advanced(by: .seconds(flashEnabled ? 3 : 0))
                let deadline = started.advanced(by: .seconds(30))
                var stableSince: ContinuousClock.Instant?
                while !Task.isCancelled {
                    guard let self, self.generation == token else { return }
                    guard isValid() else { self.stop("撮影条件が変わったため2枚目を中止しました"); return }
                    let now = ContinuousClock.now
                    guard now < deadline else { self.stop("準備が整わないため2枚目を中止しました"); return }
                    if now >= earliest && isReady() {
                        if stableSince == nil { stableSince = now }
                        if now - stableSince! >= .milliseconds(500) {
                            self.takePhoto(token: token, flashEnabled: flashEnabled, isValid: isValid, isReady: isReady, capture: capture)
                            return
                        }
                    } else { stableSince = nil }
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                }
            }
        }
    }

    private func stop(_ text: String) { cancel(); notice = text }

    /// Cancels pending shots, never discards a photo already being saved.
    func cancel(ledgerCompleted: Bool = false) {
        for attempt in ledgerAttemptIDs where ledgerCompleted || !ledgerFinished.contains(attempt) {
            let stage: CaptureAttemptJournal.Stage = ledgerCompleted ? .sequenceComplete :
                (ledgerInvoked.contains(attempt) ? .cancellationRequested : .abortedBeforeCapture)
            journal.record(stage, attempt: attempt, sequenceID: generation,
                labels: ["reason": ledgerCompleted ? "sequenceComplete" : "sequenceCancelled"])
        }
        ledgerAttemptIDs.removeAll(); ledgerInvoked.removeAll(); ledgerFinished.removeAll()
        generation = UUID()
        task?.cancel(); task = nil
        remaining = 0; shotNumber = 0; stage = .idle; notice = nil
    }

    deinit { task?.cancel() }
}
