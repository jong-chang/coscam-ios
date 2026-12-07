import Foundation
#if !COSCAM_A2_GROUP_SELECTION_MODEL_HOST_TEST
import SwiftUI
#endif

enum A2GroupSelectionEditError: Error { case minimumThreePeers }

// Unsaved UI draft only. Discovery/RSSI order cannot reorder the saved roster.
// Every explicit edit is committed later with a new selectionID and canonical
// stable role order; this value has no Bluetooth/capture authority.
struct A2GroupSelectionDraft: Equatable, Sendable {
    private(set) var peers: [A2GroupPeer] = []
    init() {}
    init(selection: A2GroupSelection) throws {
        try selection.validate(); peers = selection.peers
    }
    mutating func add(deviceID: UUID, name: String) throws {
        let next = peers + [.init(role: peers.count, deviceID: deviceID, name: name)]
        _ = try A2GroupSelection(selectionID: UUID(), expectedCount: next.count, peers: next)
        peers = next
    }
    @discardableResult mutating func remove(deviceID: UUID) -> Bool {
        guard let index = peers.firstIndex(where: { $0.deviceID == deviceID }) else { return false }
        var next = peers; next.remove(at: index); peers = Self.numbered(next); return true
    }
    @discardableResult mutating func move(deviceID: UUID, direction: Int) -> Bool {
        guard direction == -1 || direction == 1,
              let index = peers.firstIndex(where: { $0.deviceID == deviceID }),
              peers.indices.contains(index + direction) else { return false }
        var next = peers; next.swapAt(index, index + direction); peers = Self.numbered(next); return true
    }
    func selection(selectionID: UUID = UUID()) throws -> A2GroupSelection {
        guard peers.count >= 3 else { throw A2GroupSelectionEditError.minimumThreePeers }
        return try .init(selectionID: selectionID, expectedCount: peers.count, peers: peers)
    }
    private static func numbered(_ values: [A2GroupPeer]) -> [A2GroupPeer] {
        values.enumerated().map { .init(role: $0.offset, deviceID: $0.element.deviceID, name: $0.element.name) }
    }
}

@MainActor enum A2GroupSelectionUIModel {
    static func blocksLegacySelection(_ state: A2GroupSelectionStore.State) -> Bool {
        switch state {
        case .group(let record): return record.enabled
        case .invalid(.malformedGroup), .invalid(.wrongGroupType): return true
        default: return false
        }
    }
    static func initialDraft(_ state: A2GroupSelectionStore.State) -> A2GroupSelectionDraft {
        // A malformed explicit record must never silently become the old pair.
        if case .group(let record) = state,
           let draft = try? A2GroupSelectionDraft(selection: record.selection) { return draft }
        return .init()
    }
    @discardableResult static func save(_ draft: A2GroupSelectionDraft,
        store: A2GroupSelectionStore) throws -> A2GroupSelection {
        let selection = try draft.selection()
        _ = try store.save(selection, enabled: true)
        return selection
    }
    // Valid disabled envelopes retain their roster. Only the explicit recovery
    // button may remove an invalid NEW key; historical one/two-peer keys remain.
    @discardableResult static func turnOffGroup(store: A2GroupSelectionStore,
        removeInvalidNewRecord: () -> Void) throws -> Bool {
        switch store.load() {
        case .group(let record):
            _ = try store.save(record.selection, enabled: false); return true
        case .invalid(.malformedGroup), .invalid(.wrongGroupType):
            removeInvalidNewRecord()
            switch store.load() {
            case .invalid(.malformedGroup), .invalid(.wrongGroupType): throw A2GroupSelectionStore.Failure.malformedGroup
            default: return true
            }
        default: return false
        }
    }
}

#if !COSCAM_A2_GROUP_SELECTION_MODEL_HOST_TEST
@MainActor struct A2GroupSelectionControls: View {
    @ObservedObject var flash: ExternalFlash
    var controlsLocked = false
    var onSelectionChanged: () -> Void = {}
    @State private var draft = A2GroupSelectionDraft()
    @State private var stored: A2GroupSelectionStore.State = .disabled
    @State private var editing = false
    @State private var message: String?
    // R30: stored per-unit lateness (by peripheral name); read only here and once per Take.
    @State private var lateness: (values: [String: UInt32], storedValueValid: Bool) = ([:], true)
    private var store: A2GroupSelectionStore { .init() }
    private var locked: Bool { controlsLocked || flash.nGroupBusy }
    private var candidates: [ExternalFlash.Device] {
        var seen = Set<UUID>()
        return flash.devices.filter {
            FlashConnectionRoute.forName($0.name) == .a2StagedDiagnostic && seen.insert($0.id).inserted
        }
    }
    private var activeSelection: A2GroupSelection? {
        if case .group(let record) = stored, record.enabled { return record.selection }
        return nil
    }
    private var sameActiveDraft: Bool { activeSelection?.peers == draft.peers }
    private var canSave: Bool { !locked && draft.peers.count >= 3 && !sameActiveDraft }

    var body: some View {
        Section {
            savedSummary
            DisclosureGroup("構成を編集", isExpanded: $editing) {
                Text("選択する構成：\(draft.peers.count)台")
                    .font(.caption).accessibilityIdentifier("a2Group.draftCount")
                ForEach(draft.peers, id: \.deviceID) { peer in draftRow(peer) }
                if draft.peers.isEmpty, case .legacy(let old) = stored {
                    Button("保存済みの1・2台を追加") {
                        guard !locked else { return }
                        do { draft = try .init(selection: old); message = nil } catch { show(error) }
                    }.disabled(locked).accessibilityIdentifier("a2Group.copyLegacyDraft")
                }
                if candidates.isEmpty {
                    Text("上の「トリガーを探す」でA2を検索してください。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(candidates.filter { candidate in !draft.peers.contains(where: { $0.deviceID == candidate.id }) }) { device in
                    Button {
                        guard !locked,
                              let current = flash.devices.first(where: { $0.id == device.id && $0.name == device.name }),
                              FlashConnectionRoute.forName(current.name) == .a2StagedDiagnostic else { return }
                        do { try draft.add(deviceID: current.id, name: current.name); message = nil } catch { show(error) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text("\(device.name)を追加")
                            Text("識別子末尾 \(device.id.uuidString.suffix(6))").font(.caption).foregroundStyle(.secondary)
                        }
                    }.disabled(locked).accessibilityIdentifier("a2Group.add." + device.id.uuidString)
                }
                Button("この\(draft.peers.count)台を使う（研究用）") { saveDraft() }
                    .disabled(!canSave).accessibilityIdentifier("a2Group.applySelection")
                if draft.peers.count < 3 { Text("3台以上を選択してから保存してください。").font(.caption).foregroundStyle(.secondary) }
            }.accessibilityIdentifier("a2Group.editor")
            if A2GroupSelectionUIModel.blocksLegacySelection(stored) {
                Button("3台以上の構成を解除して1・2台へ戻す") { turnOff() }
                    .disabled(locked).accessibilityIdentifier("a2Group.disable")
            }
            if let message { Text(message).font(.caption).accessibilityIdentifier("a2Group.selectionMessage") }
        } header: { Text("3台以上のA2（研究用）") } footer: {
            Text("選択した台数すべてを使います。機器が見つからないときも台数を減らしません。選択だけでは接続・発光しません。三灯以上の同期撮影は実機確認が必要です。")
        }
        .onAppear { reload(resetDraft: true) }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in reload(resetDraft: false) }
    }

    @ViewBuilder private var savedSummary: some View {
        switch stored {
        case .group(let record):
            LabeledContent(record.enabled ? "選択中" : "構成は保存済み・使用オフ", value: "\(record.selection.expectedCount)台")
                .accessibilityIdentifier("a2Group.selectedCount")
            if record.enabled {
                ForEach(record.selection.peers, id: \.deviceID) { peer in
                    VStack(alignment: .leading, spacing: 2) {
                        LabeledContent("\(peer.role + 1)台目", value: peer.name)
                            .accessibilityIdentifier("a2Group.selectedRole." + String(peer.role))
                        latenessMenu(peer)
                    }
                }
                Text(lateness.storedValueValid
                     ? "遅れ補正：その灯が遅れて光る分だけ他の灯を遅らせて揃えます（研究用・各撮影の開始時に1回読みます）。"
                     : "遅れ補正の保存値を読めません。補正なしで撮影します。値を選び直してください。")
                    .font(.caption2).foregroundStyle(lateness.storedValueValid ? Color.secondary : Color.orange)
                    .accessibilityIdentifier("a2Group.latenessNote")
                if record.selection.expectedCount < 3 {
                    Text("3台以上の構成を選び直してください。保存済みの1・2台設定へは自動で戻しません。")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        case .invalid(.malformedGroup), .invalid(.wrongGroupType):
            Text("保存したA2構成を読み込めません。撮影を開始せず、選び直して保存するか1・2台の設定へ戻してください。")
                .foregroundStyle(.orange).accessibilityIdentifier("a2Group.invalidSelection")
        case .invalid(.invalidLegacy):
            Text("1・2台の撮影先も未確認です。A2を検索して選択してください。")
                .font(.caption).foregroundStyle(.secondary)
        default:
            Text("3台以上の構成は未選択です。")
                .foregroundStyle(.secondary).accessibilityIdentifier("a2Group.inactiveSelection")
        }
    }

    private func draftRow(_ peer: A2GroupPeer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(peer.role + 1)台目：\(peer.name)")
            Text("識別子末尾 \(peer.deviceID.uuidString.suffix(6))").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("上へ") { guard !locked else { return }; _ = draft.move(deviceID: peer.deviceID, direction: -1) }
                    .disabled(locked || peer.role == 0).accessibilityIdentifier("a2Group.up." + peer.deviceID.uuidString)
                Button("下へ") { guard !locked else { return }; _ = draft.move(deviceID: peer.deviceID, direction: 1) }
                    .disabled(locked || peer.role + 1 == draft.peers.count).accessibilityIdentifier("a2Group.down." + peer.deviceID.uuidString)
                Spacer()
                Button("外す") { guard !locked else { return }; _ = draft.remove(deviceID: peer.deviceID) }
                    .accessibilityIdentifier("a2Group.remove." + peer.deviceID.uuidString).disabled(locked)
            }.buttonStyle(.borderless)
        }
    }
    // A Stepper (not a 17-item menu, which would not fit on screen; R25 lesson). Each step stores at once.
    private func latenessMenu(_ peer: A2GroupPeer) -> some View {
        let current = lateness.values[peer.name] ?? 0
        let binding = Binding<Int>(
            get: { Int(lateness.values[peer.name] ?? 0) },
            set: { value in
                guard !locked, A2GroupR30UnitTiming.valid(value) else { return }
                A2GroupR30UnitTiming.store(name: peer.name, milliseconds: UInt32(value))
                lateness = A2GroupR30UnitTiming.loadAll()
            })
        return Stepper(value: binding, in: 0...Int(A2GroupR30UnitTiming.maximumMilliseconds)) {
            Text(A2GroupR30UnitTiming.shortLabel(current)).font(.caption.monospacedDigit())
        }
        .fixedSize()
        .disabled(locked)
        .accessibilityLabel("\(peer.name)の遅れ補正").accessibilityValue("\(current)ミリ秒")
        .accessibilityIdentifier("a2Group.lateness." + String(peer.role))
    }
    private func reload(resetDraft: Bool) {
        lateness = A2GroupR30UnitTiming.loadAll()
        stored = store.load()
        if resetDraft { draft = A2GroupSelectionUIModel.initialDraft(stored) }
    }
    private func saveDraft() {
        guard canSave else { return }
        do {
            let selected = try A2GroupSelectionUIModel.save(draft, store: store)
            reload(resetDraft: false); message = "\(selected.expectedCount)台の構成を保存しました。接続・発光はしていません。"
            editing = false; onSelectionChanged()
        } catch { reload(resetDraft: false); show(error); onSelectionChanged() }
    }
    private func turnOff() {
        guard !locked else { return }
        do {
            _ = try A2GroupSelectionUIModel.turnOffGroup(store: store) {
                UserDefaults.standard.removeObject(forKey: A2GroupSelectionStore.key)
            }
            reload(resetDraft: false); message = "3台以上の構成を解除しました。保存済みの1・2台設定は保持しています。"
            onSelectionChanged()
        } catch { reload(resetDraft: false); show(error); onSelectionChanged() }
    }
    private func show(_ error: Error) {
        if error is A2GroupSelectionEditError { message = "3台以上を選択してください。" }
        else if let value = error as? A2GroupSelectionError, value == .duplicateDevice { message = "同じA2は一度だけ選択できます。" }
        else { message = "構成の保存を確認できません。撮影を開始せず、選択内容を確認してください。" }
    }
}
#endif
