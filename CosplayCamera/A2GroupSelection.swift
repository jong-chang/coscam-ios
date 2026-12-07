import Foundation

// New, isolated group schema. This file does not read/write UserDefaults and
// deliberately has no fallback to the historical one/two-peer preference keys.
enum A2GroupSelectionError: Error, Equatable {
    case unsupportedSchema, unexpectedFields, invalidCount, invalidRoles, duplicateDevice, invalidName
}

struct A2GroupPeer: Equatable, Codable, Sendable {
    let role: Int
    let deviceID: UUID
    let name: String

    init(role: Int, deviceID: UUID, name: String) {
        self.role = role; self.deviceID = deviceID; self.name = name
    }
    private enum CodingKeys: String, CodingKey { case role, deviceID, name }
    init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: A2GroupAnyCodingKey.self)
        guard Set(raw.allKeys.map(\.stringValue)) == Set(["role", "deviceID", "name"]) else {
            throw A2GroupSelectionError.unexpectedFields
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = try c.decode(Int.self, forKey: .role)
        deviceID = try c.decode(UUID.self, forKey: .deviceID)
        name = try c.decode(String.self, forKey: .name)
    }
}

struct A2GroupSelection: Equatable, Codable, Sendable {
    static let schema = "coscam-a2-group-selection-v1"
    let selectionID: UUID
    let expectedCount: Int
    // Order is meaningful: stable roles 0..<N. Never sort, compact missing
    // peers, or silently reduce expectedCount to the number that connected.
    let peers: [A2GroupPeer]

    init(selectionID: UUID, expectedCount: Int, peers: [A2GroupPeer]) throws {
        self.selectionID = selectionID; self.expectedCount = expectedCount; self.peers = peers
        try validate()
    }
    func validate() throws {
        guard expectedCount > 0, peers.count == expectedCount else { throw A2GroupSelectionError.invalidCount }
        guard peers.enumerated().allSatisfy({ $0.offset == $0.element.role }) else {
            throw A2GroupSelectionError.invalidRoles
        }
        guard Set(peers.map(\.deviceID)).count == expectedCount else { throw A2GroupSelectionError.duplicateDevice }
        guard peers.allSatisfy({
            !$0.name.isEmpty && $0.name == $0.name.trimmingCharacters(in: .whitespacesAndNewlines) &&
                $0.name.utf8.count <= 256 && !$0.name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }) else { throw A2GroupSelectionError.invalidName }
    }
    var roleSet: Set<Int> { Set(peers.map(\.role)) }
    var deviceIDs: Set<UUID> { Set(peers.map(\.deviceID)) }
    func peer(role: Int) -> A2GroupPeer? { peers.indices.contains(role) ? peers[role] : nil }

    private enum CodingKeys: String, CodingKey { case schema, selectionID, expectedCount, peers }
    init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: A2GroupAnyCodingKey.self)
        guard Set(raw.allKeys.map(\.stringValue)) == Set(["schema", "selectionID", "expectedCount", "peers"]) else {
            throw A2GroupSelectionError.unexpectedFields
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(String.self, forKey: .schema) == Self.schema else { throw A2GroupSelectionError.unsupportedSchema }
        try self.init(selectionID: c.decode(UUID.self, forKey: .selectionID),
            expectedCount: c.decode(Int.self, forKey: .expectedCount), peers: c.decode([A2GroupPeer].self, forKey: .peers))
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.schema, forKey: .schema); try c.encode(selectionID, forKey: .selectionID)
        try c.encode(expectedCount, forKey: .expectedCount); try c.encode(peers, forKey: .peers)
    }
}

private struct A2GroupAnyCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue; intValue = nil }
    init?(intValue: Int) { stringValue = String(intValue); self.intValue = intValue }
}
