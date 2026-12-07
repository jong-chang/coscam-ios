import Foundation

// Diagnostic limits, not a hardware capability declaration. No unbounded count,
// high-power train, or HSS. Interoperability field facts; independent encoding.
struct FlashMultiDiagnostic: Codable, Equatable {
    let count: Int
    let hertz: Int
    let stops: Int
    init?(count: Int, hertz: Int, stops: Int = 7) {
        guard (1...60).contains(count), [5, 15, 30].contains(hertz),
              stops == 7, Double(count) / Double(hertz) <= 2 else { return nil }
        self.count = count; self.hertz = hertz; self.stops = stops
    }
    var nominalSeconds: Double { Double(count) / Double(hertz) }
    var globalPayload: [UInt8] {
        [0xF0, 0xA0, 10, 0xFF, 0, 0, 0, 1, UInt8(count), UInt8(hertz), UInt8(stops * 10), 0, 0]
    }
    var groupPayload: [UInt8] { [0xF0, 0xA1, 7, 0x0A, 2, UInt8(stops * 10), 0, 0, 0, 0] }
}
