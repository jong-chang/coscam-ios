import Foundation

// The new group record never overwrites the historical one/two-lamp keys.
// A corrupt new record is an error, never permission to fall back to two lamps.
@MainActor final class A2GroupSelectionStore {
    static let key = "flash.a2.groupSelection.v1"
    static let legacyKeys = ["flash.a2.selected", "flash.a2.deviceID", "flash.a2.deviceName",
                             "flash.a2.secondaryDeviceID", "flash.a2.secondaryDeviceName"]
    struct Access {
        let read: @MainActor (String) -> Any?
        let write: @MainActor (String, Data) -> Void
    }
    enum Failure: Error, Equatable { case malformedGroup, wrongGroupType, invalidLegacy }
    enum State {
        case disabled
        case legacy(A2GroupSelection)
        case group(Envelope)
        case invalid(Failure)
    }
    struct Envelope: Codable, Equatable, Sendable {
        static let schema = "coscam-a2-group-preferences-v1"
        let enabled: Bool
        let selection: A2GroupSelection
        private enum CodingKeys: String, CodingKey { case schema, enabled, selection }
        private struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue=stringValue }
            init?(intValue: Int) { return nil }
        }
        init(enabled: Bool, selection: A2GroupSelection) throws {
            try selection.validate(); self.enabled=enabled; self.selection=selection
        }
        init(from decoder: Decoder) throws {
            let raw=try decoder.container(keyedBy: Key.self)
            guard Set(raw.allKeys.map(\.stringValue)) == Set(["schema","enabled","selection"]) else {
                throw Failure.malformedGroup
            }
            let c=try decoder.container(keyedBy: CodingKeys.self)
            guard try c.decode(String.self,forKey:.schema)==Self.schema else { throw Failure.malformedGroup }
            try self.init(enabled:c.decode(Bool.self,forKey:.enabled),selection:c.decode(A2GroupSelection.self,forKey:.selection))
        }
        func encode(to encoder: Encoder) throws {
            var c=encoder.container(keyedBy:CodingKeys.self)
            try c.encode(Self.schema,forKey:.schema);try c.encode(enabled,forKey:.enabled)
            try c.encode(selection,forKey:.selection)
        }
    }
    private let access: Access
    private let legacySelectionID: UUID
    init(access: Access, legacySelectionID: UUID = UUID()) {
        self.access=access; self.legacySelectionID=legacySelectionID
    }
    convenience init(defaults: UserDefaults = .standard) {
        self.init(access:.init(read:{ defaults.object(forKey:$0) },write:{ defaults.set($1,forKey:$0) }))
    }
    func load() -> State {
        if let object=access.read(Self.key) {
            guard let bytes=object as? Data else { return .invalid(.wrongGroupType) }
            do { return .group(try JSONDecoder().decode(Envelope.self,from:bytes)) }
            catch { return .invalid(.malformedGroup) }
        }
        guard let selected=access.read(Self.legacyKeys[0]) else { return .disabled }
        guard let selected=selected as? Bool else { return .invalid(.invalidLegacy) }
        guard selected else { return .disabled }
        guard let primary=access.read(Self.legacyKeys[1]) as? String, let id=UUID(uuidString:primary),
              let name=access.read(Self.legacyKeys[2]) as? String else { return .invalid(.invalidLegacy) }
        var peers=[A2GroupPeer(role:0,deviceID:id,name:name)]
        let secondaryID=access.read(Self.legacyKeys[3]), secondaryName=access.read(Self.legacyKeys[4])
        if secondaryID != nil || secondaryName != nil {
            guard let value=secondaryID as? String,let id=UUID(uuidString:value),let name=secondaryName as? String else {
                return .invalid(.invalidLegacy)
            }
            peers.append(.init(role:1,deviceID:id,name:name))
        }
        do { return .legacy(try .init(selectionID:legacySelectionID,expectedCount:peers.count,peers:peers)) }
        catch { return .invalid(.invalidLegacy) }
    }
    func activeSelection() throws -> A2GroupSelection? {
        switch load() {
        case .disabled: return nil
        case .legacy(let selection): return selection
        case .group(let record): return record.enabled ? record.selection : nil
        case .invalid(let reason): throw reason
        }
    }
    // Called only for an explicit user selection/enable action, never by load.
    // It can replace an invalid new record only with a fully validated roster.
    @discardableResult func save(_ selection:A2GroupSelection,enabled:Bool) throws -> Data {
        let envelope=try Envelope(enabled:enabled,selection:selection)
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let bytes=try encoder.encode(envelope)
        guard try JSONDecoder().decode(Envelope.self,from:bytes)==envelope else { throw Failure.malformedGroup }
        access.write(Self.key,bytes)
        guard let stored=access.read(Self.key) as? Data,stored==bytes,
              try JSONDecoder().decode(Envelope.self,from:stored)==envelope else { throw Failure.malformedGroup }
        return bytes
    }
}
