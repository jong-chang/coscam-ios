import SwiftUI

// The narrow visible track has a 44-point touch target. Values are committed
// when the drag ends, so exposure preparation cannot interrupt the gesture.
// Relative dragging at half speed keeps a touch away from the thumb from
// jumping to a different exposure. Lift and drag again to cover the full range.
struct CameraEdgeSlider: View {
    let title: String
    let value: Double
    let bounds: ClosedRange<Double>
    var vertical = false
    var logarithmic = false
    var color: Color = .white
    var automatic = false
    // nil keeps the existing continuous control. A supplied catalog is selected
    // by index, so every marked position represents a useful camera setting.
    var stepValues: [Double]? = nil
    var quickValues: [Double] = []
    var reversed = false
    var lowerStepTitle = "−"
    var higherStepTitle = "＋"
    var compact = false
    // Only reciprocal-backed shutter values need this tolerance. ISO and WB
    // retain exact numerical neighbors with the default zero tolerance.
    var relativeStepTolerance = 0.0
    // R22v4: locks drag + step buttons only. The direct-select menu stays enabled so a
    // lock that begins while it is open cannot swallow the tap; the caller queues picks.
    var locked = false
    let format: (Double) -> String
    let commit: (Double) -> Void
    @State private var dragState = CameraEdgeDragLifecycle()
    @GestureState private var dragGestureID: UUID? = nil
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.scenePhase) private var scenePhase

    private var scale: CameraSliderScale { CameraSliderScale(bounds: bounds, logarithmic: logarithmic) }
    private var dragSession: CameraEdgeDragSession? {
        dragState.presentationSession(recognizerID: dragGestureID)
    }
    private var steps: [Double] {
        CameraControlSteps.normalized((stepValues ?? []).filter { bounds.contains($0) })
    }
    private func position(of value: Double) -> Double {
        let p: Double
        if stepValues != nil { return CameraEdgeSelection.position(of: value, in: steps, reversed: reversed) }
        else { p = scale.position(of: value) }
        return reversed ? 1 - p : p
    }
    private var shown: Double { dragSession?.shownValue ?? value }
    private func adjacent(higher: Bool) -> Double? {
        if stepValues != nil {
            return CameraEdgeSelection.adjacent(in: steps, to: value, higher: higher,
                relativeTolerance: relativeStepTolerance)
        }
        let p = scale.position(of: value) + (higher ? 0.0125 : -0.0125)
        let next = scale.value(at: p)
        return next == value ? nil : next
    }
    private func stepButton(higher: Bool) -> some View {
        Button {
            if let next = adjacent(higher: higher) { commit(next) }
        } label: {
            Text(higher ? higherStepTitle : lowerStepTitle)
                .font(.system(size: 12, weight: .semibold))
                .frame(minWidth: 44, minHeight: 44)
                .background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).disabled(locked || adjacent(higher: higher) == nil)
            .accessibilityLabel(title + "・" + (higher ? higherStepTitle : lowerStepTitle))
    }
    var body: some View {
        Group {
            if compact {
                caption.frame(minWidth: 44, maxWidth: vertical ? 64 : .infinity, minHeight: 44)
            } else if vertical {
                VStack(spacing: 2) {
                    caption
                    if stepValues != nil { stepButton(higher: !reversed) }
                    track.frame(minHeight: 44).disabled(locked)
                    if stepValues != nil { stepButton(higher: reversed) }
                }
                    .frame(width: 64)
            } else {
                VStack(spacing: 0) {
                    caption
                    HStack(spacing: 2) {
                        if stepValues != nil { stepButton(higher: reversed) }
                        track.frame(minWidth: 44).frame(height: 44).disabled(locked)
                        if stepValues != nil { stepButton(higher: !reversed) }
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .onDisappear { dragState.cancel() }
        .onChange(of: isEnabled) { _, enabled in if !enabled { dragState.cancel() } }
        .onChange(of: locked) { _, now in if now { dragState.cancel() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { dragState.cancel() } }
        .onChange(of: dragGestureID) { _, identity in
            if identity == nil { dragState.recognizerEnded() }
        }
    }
    // R22v5: the direct-select menu is an Equatable leaf keyed on what it shows (+ locked, the
    // only by-value state its commit path captures). A parent re-render with identical content
    // no longer rebuilds an open menu, so a tap in flight is not dropped.
    private var caption: some View {
        Group {
            if stepValues != nil && !steps.isEmpty {
                CameraDirectSelectMenu(model: CameraDirectSelectMenuModel(
                    title: title,
                    captionTitle: title + (automatic && dragSession == nil ? "・A" : ""),
                    captionValue: format(shown),
                    currentValue: value,
                    currentLabel: format(value),
                    quick: quickValues.filter { steps.contains($0) }.map { .init(value: $0, label: format($0)) },
                    steps: steps.map { .init(value: $0, label: format($0)) },
                    locked: locked), commit: commit)
                    .equatable()
            } else { captionLabel }
        }
    }
    private var captionLabel: some View {
        CameraEdgeCaptionLabel(title: title + (automatic && dragSession == nil ? "・A" : ""), value: format(shown))
    }
    private var track: some View {
        GeometryReader { geometry in
            let length = max(1, (vertical ? geometry.size.height : geometry.size.width) - 24)
            let fraction = dragSession?.presentationPosition ?? position(of: value)
            ZStack {
                Capsule().fill(.black.opacity(0.25))
                    .frame(width: vertical ? 18 : length, height: vertical ? length : 18)
                Capsule().fill(color.opacity(0.75))
                    .frame(width: vertical ? 3 : length, height: vertical ? length : 3)
                ForEach(0..<5) { index in
                    Capsule().fill(.white.opacity(0.6))
                        .frame(width: vertical ? 9 : 2, height: vertical ? 2 : 9)
                        .offset(x: vertical ? 0 : (Double(index) / 4 - 0.5) * length,
                                y: vertical ? (0.5 - Double(index) / 4) * length : 0)
                }
                Circle().fill(color).frame(width: 18, height: 18)
                    .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .offset(x: vertical ? 0 : (fraction - 0.5) * length,
                            y: vertical ? (0.5 - fraction) * length : 0)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 3)
                    .updating($dragGestureID) { _, identity, _ in
                        if identity == nil { identity = UUID() }
                    }
                    .onChanged { gesture in
                        guard let identity = dragGestureID else { dragState.cancel(); return }
                        let movement = vertical ? -gesture.translation.height : gesture.translation.width
                        dragState.update(gestureID: identity, translation: movement,
                            allowed: isEnabled && scenePhase == .active) {
                            CameraEdgeDragSession(value: value, bounds: bounds, logarithmic: logarithmic,
                                steps: stepValues == nil ? nil : steps, reversed: reversed, trackLength: length)
                        }
                    }
                    .onEnded { gesture in
                        // Never derive a new start from the changing automatic
                        // readout, and never synthesize a session for a tap.
                        let movement = vertical ? -gesture.translation.height : gesture.translation.width
                        if let next = dragState.finish(translation: movement,
                            allowed: isEnabled && scenePhase == .active) { commit(next) }
                    })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue((automatic ? "自動、" : "") + format(shown))
        .accessibilityAdjustableAction { direction in
            let higher = (direction == .increment) != reversed
            if let next = adjacent(higher: higher) { commit(next) }
        }
    }
}

struct CameraEdgeCaptionLabel: View {
    let title: String
    let value: String
    var body: some View {
        VStack(spacing: 2) {
            Text(title).font(.system(size: 10, weight: .semibold))
            Text(value).font(.system(size: 12, weight: .semibold, design: .monospaced))
        }.lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 4).padding(.vertical, 4)
            .frame(minWidth: 44, minHeight: 44)
            .background(.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 8))
    }
}

// R22v5: everything the open menu renders, plus `locked` (captured by value in the caller's
// commit closure). Equal models => SwiftUI skips the body => the presented menu is not rebuilt.
struct CameraDirectSelectMenuModel: Equatable {
    struct Choice: Equatable { let value: Double; let label: String }
    let title: String
    let captionTitle: String
    let captionValue: String
    let currentValue: Double
    let currentLabel: String
    let quick: [Choice]
    let steps: [Choice]
    let locked: Bool
    // NaN-safe: an unchanged NaN readout must not count as a change (NaN != NaN).
    static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.captionTitle == b.captionTitle && a.captionValue == b.captionValue &&
            !CameraReadoutPublication.changed(a.currentValue, b.currentValue) && a.currentLabel == b.currentLabel &&
            a.quick == b.quick && a.steps == b.steps && a.locked == b.locked
    }
}

struct CameraDirectSelectMenu: View, Equatable {
    let model: CameraDirectSelectMenuModel
    let commit: (Double) -> Void
    static func == (a: Self, b: Self) -> Bool { a.model == b.model }
    private func choice(_ c: CameraDirectSelectMenuModel.Choice) -> some View {
        Button { commit(c.value) } label: {
            if !CameraReadoutPublication.changed(c.value, model.currentValue) { Label(c.label, systemImage: "checkmark") }
            else { Text(c.label) }
        }
    }
    var body: some View {
        Menu {
            if !model.quick.isEmpty {
                Section("よく使う値") {
                    ForEach(model.quick.indices, id: \.self) { i in choice(model.quick[i]) }
                }
            }
            Section("選べる値") {
                ForEach(model.steps.indices, id: \.self) { i in choice(model.steps[i]) }
            }
        } label: { CameraEdgeCaptionLabel(title: model.captionTitle, value: model.captionValue) }
            .accessibilityLabel(model.title + "を直接選択")
            .accessibilityValue(model.currentLabel)
            .accessibilityHint("よく使う値、または選べる値の一覧を開きます")
    }
}

// R22v5: publish a camera readout only when it changed. NaN → NaN is "unchanged".
enum CameraReadoutPublication {
    static func changed(_ old: Double, _ new: Double) -> Bool {
        if old.isNaN && new.isNaN { return false }
        return old != new
    }
}

// Selection behavior is shared by touch and local interaction tests. An
// off-grid current value remains untouched until a drag crosses a choice.
enum CameraEdgeSelection {
    static func canonical(_ value: Double, in values: [Double], relativeTolerance: Double) -> Double {
        guard let nearest = CameraControlSteps.nearest(in: values, to: value),
              equivalent(value, nearest, relativeTolerance: relativeTolerance) else { return value }
        return nearest
    }
    static func adjacent(in values: [Double], to current: Double, higher: Bool, relativeTolerance: Double) -> Double? {
        guard current.isFinite, current > 0 else { return nil }
        let candidates = CameraControlSteps.normalized(values).filter {
            (higher ? $0 > current : $0 < current) &&
                !equivalent($0, current, relativeTolerance: relativeTolerance)
        }
        return higher ? candidates.first : candidates.last
    }
    private static func equivalent(_ a: Double, _ b: Double, relativeTolerance: Double) -> Bool {
        a == b || (relativeTolerance.isFinite && relativeTolerance > 0 && a.isFinite && b.isFinite &&
            abs(a - b) <= max(abs(a), abs(b)) * relativeTolerance)
    }
    static func position(of value: Double, in values: [Double], reversed: Bool) -> Double {
        let values = CameraControlSteps.normalized(values)
        guard let i = CameraControlSteps.nearestIndex(in: values, to: value) else { return 0.5 }
        let p = values.count > 1 ? Double(i) / Double(values.count - 1) : 0.5
        return reversed ? 1 - p : p
    }
    static func selected(at position: Double, in values: [Double], reversed: Bool) -> Double? {
        let values = CameraControlSteps.normalized(values)
        guard !values.isEmpty, position.isFinite else { return nil }
        let p = min(max(position, 0), 1)
        let t = reversed ? 1 - p : p
        return values[Int((t * Double(values.count - 1)).rounded())]
    }
    static func dragCommit(from start: Double, to end: Double, in values: [Double], reversed: Bool) -> Double? {
        guard let before = selected(at: start, in: values, reversed: reversed),
              let after = selected(at: end, in: values, reversed: reversed), before != after else { return nil }
        return after
    }
}

// A persistent snapshot survives GestureState resets and changing auto-metered
// values. Its preview and final commit share the same original value/catalog.
struct CameraEdgeDragSession {
    let originalValue: Double
    let startPosition: Double
    private let bounds: ClosedRange<Double>
    private let logarithmic: Bool
    private let steps: [Double]?
    private let reversed: Bool
    private let trackLength: Double
    private(set) var position: Double

    init(value: Double, bounds: ClosedRange<Double>, logarithmic: Bool,
         steps: [Double]?, reversed: Bool, trackLength: Double) {
        self.originalValue = value; self.bounds = bounds; self.logarithmic = logarithmic
        self.steps = steps; self.reversed = reversed; self.trackLength = max(1, trackLength)
        let start: Double
        if let steps { start = CameraEdgeSelection.position(of: value, in: steps, reversed: reversed) }
        else {
            let p = CameraSliderScale(bounds: bounds, logarithmic: logarithmic).position(of: value)
            start = reversed ? 1 - p : p
        }
        self.startPosition = start; self.position = start
    }
    mutating func update(translation: Double) {
        guard translation.isFinite else { return }
        position = min(max(startPosition + translation / trackLength * 0.5, 0), 1)
    }
    var commitValue: Double? {
        if let steps { return CameraEdgeSelection.dragCommit(from: startPosition, to: position, in: steps, reversed: reversed) }
        guard position != startPosition else { return nil }
        let next = CameraSliderScale(bounds: bounds, logarithmic: logarithmic).value(at: reversed ? 1 - position : position)
        return next == originalValue ? nil : next
    }
    var shownValue: Double { commitValue ?? originalValue }
    // Only the presentation snaps. Relative drag calculations retain their
    // continuous position and the original frozen catalog/start value.
    var presentationPosition: Double {
        guard let steps else { return position }
        return CameraEdgeSelection.position(of: shownValue, in: steps, reversed: reversed)
    }
}

// Cancelling an active drag retires that entire gesture, even if controls or
// the scene become active again before its final cumulative translation.
// GestureState resets on recognizer completion/cancellation. Its identity also
// distinguishes the next gesture if an onEnded or reset notification is omitted.
struct CameraEdgeDragLifecycle {
    private(set) var session: CameraEdgeDragSession?
    private(set) var cancelledUntilEnd = false
    private(set) var gestureID: UUID?

    // A pending normal end may retain its commit snapshot after GestureState
    // resets. Only the currently recognized gesture may present that snapshot.
    func presentationSession(recognizerID identity: UUID?) -> CameraEdgeDragSession? {
        guard let identity, gestureID == identity else { return nil }
        return session
    }

    mutating func cancel() {
        guard session != nil else { return } // Idle disabling cannot poison a new gesture.
        cancelledUntilEnd = true
        session = nil
    }
    mutating func recognizerEnded() {
        gestureID = nil
        // Preserve an uncancelled final session for an onEnded callback that
        // arrives after GestureState's reset. Cancelled sessions are already nil.
        if cancelledUntilEnd { session = nil }
        cancelledUntilEnd = false
    }
    mutating func update(gestureID identity: UUID, translation: Double, allowed: Bool,
                         makeSession: () -> CameraEdgeDragSession) {
        if gestureID != identity {
            // A distinct recognized gesture is a new boundary, never merely a
            // re-enable of the current gesture's cumulative translation.
            gestureID = identity; session = nil; cancelledUntilEnd = false
        }
        guard allowed else {
            // An actual callback proves a gesture exists, even before its first
            // permitted session. Re-enabling must not restart this translation.
            cancelledUntilEnd = true; session = nil; return
        }
        guard !cancelledUntilEnd else { return }
        var current = session ?? makeSession()
        current.update(translation: translation)
        session = current
    }
    mutating func finish(translation: Double, allowed: Bool) -> Double? {
        defer { session = nil; cancelledUntilEnd = false; gestureID = nil }
        guard allowed, !cancelledUntilEnd, var current = session else { return nil }
        current.update(translation: translation)
        return current.commitValue
    }
}
