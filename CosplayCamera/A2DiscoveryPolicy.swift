import Foundation

// A name selects a bounded diagnostic route, never authorizes normal control.
// The observed A2 advertisement (1812/FFC0) is not a control protocol.
enum FlashConnectionRoute: String, Codable, Sendable {
    case existingTrigger, a2StagedDiagnostic
    static func forName(_ name: String) -> Self {
        let normalized = name.uppercased().replacingOccurrences(of: "–", with: " ")
            .replacingOccurrences(of: "—", with: " ").replacingOccurrences(of: "-", with: " ")
        let words = normalized.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return words.first == "A2" || Array(words.prefix(2)) == ["GODOX", "A2"] ? .a2StagedDiagnostic : .existingTrigger
    }
    var permitsExistingAuthentication: Bool { self == .existingTrigger }
    static func forNames(_ names: [String]) -> Self {
        names.contains { forName($0) == .a2StagedDiagnostic } ? .a2StagedDiagnostic : .existingTrigger
    }
    static func discoveryEligible(name: String, advertisedServices: [String]) -> Bool {
        forName(name) == .a2StagedDiagnostic || name.uppercased().hasPrefix("GD") ||
            name.lowercased().contains("godox") || advertisedServices.contains("FFF0") || advertisedServices.contains("FEC0")
    }
}

struct A2ServiceInventory: Encodable, Sendable {
    struct Characteristic: Codable, Equatable, Sendable {
        let uuid: String
        let propertiesRaw: UInt
    }
    let schema = "coscam-a2-gatt-metadata-v1"
    let isControlProtocolVerified = false
    private(set) var services: [String: [Characteristic]] = [:]
    private(set) var pending = Set<String>()
    private(set) var invalid = false
    private(set) var started = false
    mutating func discoveredServices(_ uuids: [String]) {
        guard !started else { invalid = true; return }
        started = true
        let names = uuids.map { $0.uppercased() }
        guard !names.isEmpty, names.count <= 64, Set(names).count == names.count else { invalid = true; return }
        pending = Set(names)
        services = Dictionary(uniqueKeysWithValues: names.map { ($0, []) })
    }
    mutating func discoveredCharacteristics(service: String, values: [Characteristic]) {
        let key = service.uppercased()
        guard started, !invalid, pending.contains(key), values.count <= 128,
              Set(values.map { $0.uuid.uppercased() }).count == values.count else { invalid = true; return }
        services[key] = values.sorted { $0.uuid < $1.uuid }
        pending.remove(key)
    }
    var complete: Bool { started && !invalid && !services.isEmpty && pending.isEmpty }
    // No writes, reads of values, notification actions or authentication result
    // can be produced by this inventory regardless of reported UUID/properties.
}

// A bounded notification-only diagnostic. Never authenticates, responds to
// a notification, configures power, or returns a vendor command.
struct A2PassiveSubscriptionProbe: Sendable {
    enum Phase: String, Sendable { case idle, awaitingFFF4, awaitingFEC8, observing, finished, failed, cancelled }
    private(set) var phase: Phase = .idle
    private(set) var notificationCount = 0
    let maximumNotifications = 32
    var active: Bool { [.awaitingFFF4, .awaitingFEC8, .observing].contains(phase) }
    var nextSubscription: String? { phase == .awaitingFFF4 ? "FFF4" : phase == .awaitingFEC8 ? "FEC8" : nil }
    mutating func start(notificationCapable: Set<String>) -> Bool {
        guard phase == .idle, notificationCapable.isSuperset(of: ["FFF4", "FEC8"]) else { phase = .failed; return false }
        phase = .awaitingFFF4; return true
    }
    mutating func subscribed(_ uuid: String, success: Bool) -> Bool {
        guard let expected = nextSubscription, expected == uuid, success else { phase = .failed; return false }
        phase = uuid == "FFF4" ? .awaitingFEC8 : .observing
        return true
    }
    mutating func received(_ uuid: String) -> Bool {
        guard active, ["FFF4", "FEC8"].contains(uuid) else { return false }
        notificationCount += 1
        if notificationCount >= maximumNotifications { phase = .finished }
        return true
    }
    mutating func finishObservation() -> Bool {
        guard phase == .observing else { return false }
        phase = .finished; return true
    }
    mutating func fail() { phase = .failed }
    mutating func cancel() { if active { phase = .cancelled } }
}

struct A2AuthenticationObservation: Sendable {
    enum Plan: String, Sendable { case authenticationOnly, authenticationAndSync }
    // A single build condition; never persisted as a user preference.
    let plan: Plan
    private(set) var requestSent = false
    private(set) var syncRequested = false
    private(set) var requestHost: Double?
    private(set) var requestConnection: UUID?
    mutating func markAuthenticationRequest(host: Double, connection: UUID) -> Bool {
        guard !requestSent, host.isFinite, host >= 0 else { return false }
        requestSent = true; requestHost = host; requestConnection = connection; return true
    }
    func isResponseAfterRequest(host: Double, connection: UUID) -> Bool {
        guard requestSent, let requestHost, requestConnection == connection,
              host.isFinite, host >= requestHost else { return false }
        return true
    }
    mutating func permitsSync(after metadata: ResponseMetadata, receivedHost: Double, connection: UUID) -> Bool {
        guard plan == .authenticationAndSync, isResponseAfterRequest(host: receivedHost, connection: connection), !syncRequested,
              metadata.legacyPWOKPrefix, metadata.suffixIsASCIIDigits, metadata.fieldCount == 2 else { return false }
        syncRequested = true; return true
    }
    struct ResponseMetadata: Encodable, Sendable {
        let byteCount: Int
        let validUTF8: Bool
        let legacyPWOKPrefix: Bool
        let suffixIsASCIIDigits: Bool
        let fieldCount: Int
        init(_ data: Data) {
            byteCount = data.count
            guard data.count <= 512, let text = String(data: data, encoding: .utf8) else {
                validUTF8 = false; legacyPWOKPrefix = false; suffixIsASCIIDigits = false; fieldCount = 0; return
            }
            validUTF8 = true; legacyPWOKPrefix = text.hasPrefix("PWOK,")
            fieldCount = text.split(separator: ",", omittingEmptySubsequences: false).count
            let suffix = text.dropFirst(5)
            suffixIsASCIIDigits = legacyPWOKPrefix && !suffix.isEmpty && suffix.utf8.allSatisfy { (48...57).contains($0) }
        }
    }
}

// Independent interoperability check of a publicly described transformed time
// token. Diagnostic evidence only: not an A2 specification or a control grant.
// Values decoded below remain local temporaries and are never persisted.
struct A2LegacyResponseCheck: Encodable, Sendable {
    let terminalWhitespace: Bool
    let containsNUL: Bool
    let transformedTokenShape: Bool
    let timeWindowMatches: Bool
    init(_ data: Data, unixSeconds: Double) {
        guard data.count <= 512, let text = String(data: data, encoding: .utf8) else {
            terminalWhitespace = false; containsNUL = false
            transformedTokenShape = false; timeWindowMatches = false; return
        }
        let canonical = text.trimmingCharacters(in: .whitespacesAndNewlines)
        terminalWhitespace = text != canonical
        containsNUL = data.contains(0)
        let fields = canonical.split(separator: ",", omittingEmptySubsequences: false)
        guard !containsNUL, fields.count == 2, fields[0] == "PWOK" else {
            transformedTokenShape = false; timeWindowMatches = false; return
        }
        let units = fields[1].utf16.map(Int.init)
        let headerLength = units.count - 4
        guard headerLength == 1 || headerLength == 2 else {
            transformedTokenShape = false; timeWindowMatches = false; return
        }
        // Header characters carry decimal digits with position-dependent shifts.
        let shifts = headerLength == 1 ? [59] : [71, 59]
        var complement = 0
        for index in 0..<headerLength {
            let digit = units[index] - shifts[index]
            guard (0...9).contains(digit), !(headerLength == 2 && index == 0 && digit == 0) else {
                transformedTokenShape = false; timeWindowMatches = false; return
            }
            complement = complement * 10 + digit
        }
        let selector = 99 - complement
        let substitution = [12, 31, 24, 6, 17, 5, 18, 29, 35, 3]
        let adjustment = substitution[selector / 10] + substitution[selector % 10] + 48
        var invertedTime = 0
        for unit in units.suffix(4) {
            let digit = unit - adjustment
            guard (0...9).contains(digit) else {
                transformedTokenShape = false; timeWindowMatches = false; return
            }
            invertedTime = invertedTime * 10 + digit
        }
        transformedTokenShape = true
        guard unixSeconds.isFinite, unixSeconds >= 0 else { timeWindowMatches = false; return }
        let local = Int(unixSeconds.rounded(.towardZero).truncatingRemainder(dividingBy: 10_000))
        let remote = (10_000 - invertedTime) % 10_000
        let difference = abs(local - remote)
        // Compatibility observation window from the public implementation,
        // not an A2 timing tolerance or optical synchronization guarantee.
        timeWindowMatches = min(difference, 10_000 - difference) <= 20
    }
}
