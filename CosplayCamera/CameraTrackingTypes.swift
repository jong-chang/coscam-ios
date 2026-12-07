import SwiftUI
import AVFoundation
import Photos
import ImageIO
import CoreMotion
import Vision
import GoogleSignIn
import UniformTypeIdentifiers

struct TrackingGrayFrame {
    let width: Int
    let height: Int
    let pixels: [UInt8]
}

struct TrackingReference {
    private static let side = 16
    private let pattern: [Float]
    private let energy: Float
    private let initialSize: CGSize

    init?(frame: TrackingGrayFrame, rect: CGRect) {
        guard let values = Self.samples(frame, rect: rect) else { return nil }
        let mean = values.reduce(0, +) / Float(values.count)
        let centered = values.map { $0 - mean }
        let energy = centered.reduce(0) { $0 + $1 * $1 }
        guard energy / Float(values.count) > 36 else { return nil }
        pattern = centered
        self.energy = energy
        initialSize = rect.size
    }

    private static func samples(_ frame: TrackingGrayFrame, rect: CGRect) -> [Float]? {
        guard rect.minX >= 0, rect.minY >= 0, rect.maxX <= 1.000001, rect.maxY <= 1.000001,
              rect.width * CGFloat(frame.width) >= 8, rect.height * CGFloat(frame.height) >= 8 else { return nil }
        var values = [Float]()
        values.reserveCapacity(side * side)
        for y in 0..<side {
            for x in 0..<side {
                var total: Float = 0
                for sy: CGFloat in [0.25, 0.75] {
                    for sx: CGFloat in [0.25, 0.75] {
                        let fx = max(0, min(CGFloat(frame.width - 1),
                            (rect.minX + rect.width * (CGFloat(x) + sx) / CGFloat(side)) * CGFloat(frame.width) - 0.5))
                        let fy = max(0, min(CGFloat(frame.height - 1),
                            (rect.minY + rect.height * (CGFloat(y) + sy) / CGFloat(side)) * CGFloat(frame.height) - 0.5))
                        let px = Int(fx), py = Int(fy)
                        let nx = min(frame.width - 1, px + 1), ny = min(frame.height - 1, py + 1)
                        let dx = Float(fx - CGFloat(px)), dy = Float(fy - CGFloat(py))
                        let top = Float(frame.pixels[py * frame.width + px]) * (1-dx) + Float(frame.pixels[py * frame.width + nx]) * dx
                        let bottom = Float(frame.pixels[ny * frame.width + px]) * (1-dx) + Float(frame.pixels[ny * frame.width + nx]) * dx
                        total += top * (1-dy) + bottom * dy
                    }
                }
                values.append(total / 4)
            }
        }
        return values
    }

    func score(_ frame: TrackingGrayFrame, rect: CGRect) -> Float {
        guard let values = Self.samples(frame, rect: rect) else { return -1 }
        var sum: Float = 0, squares: Float = 0, dot: Float = 0
        for i in values.indices {
            let value = values[i]
            sum += value; squares += value * value; dot += value * pattern[i]
        }
        let variance = max(0, squares - sum * sum / Float(values.count))
        guard variance / Float(values.count) > 36 else { return -1 }
        return dot / sqrt(energy * variance)
    }

    func trackingScore(_ frame: TrackingGrayFrame, rect: CGRect) -> Float {
        var best = score(frame, rect: rect)
        // Vision can tighten its box around the object; compare the original selection
        // around that center too, rather than treating a new box shape as a new object.
        for scale: CGFloat in [0.85, 1, 1.2] {
            let size = CGSize(width: initialSize.width * scale, height: initialSize.height * scale)
            let aligned = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                 width: size.width, height: size.height)
            best = max(best, score(frame, rect: aligned))
        }
        return best
    }

    func locate(in frame: TrackingGrayFrame, expectedSize: CGSize) -> CGRect? {
        var candidates: [(Float, CGRect)] = []
        // Search both the last reliable scale and the original selection.
        var bases = [expectedSize]
        if abs(expectedSize.width - initialSize.width) > initialSize.width * 0.08 ||
            abs(expectedSize.height - initialSize.height) > initialSize.height * 0.08 {
            bases.append(initialSize)
        }
        var searchedSizes = Set<String>()
        for base in bases {
            for scale: CGFloat in [0.7, 0.85, 1, 1.2, 1.45] {
                let w = Int(base.width * CGFloat(frame.width) * scale)
                let h = Int(base.height * CGFloat(frame.height) * scale)
                guard w >= 8, h >= 8, w <= frame.width, h <= frame.height else { continue }
                guard searchedSizes.insert("\(w)x\(h)").inserted else { continue }
                let step = max(2, min(w, h) / 10)
                for y in stride(from: 0, through: frame.height - h, by: step) {
                    for x in stride(from: 0, through: frame.width - w, by: step) {
                        let rect = CGRect(x: CGFloat(x) / CGFloat(frame.width), y: CGFloat(y) / CGFloat(frame.height),
                                          width: CGFloat(w) / CGFloat(frame.width), height: CGFloat(h) / CGFloat(frame.height))
                        let similarity = score(frame, rect: rect)
                        if similarity > 0.65 { candidates.append((similarity, rect)) }
                    }
                }
            }
        }
        guard var best = candidates.max(by: { $0.0 < $1.0 }) else { return nil }
        let coarse = best.1
        for dy in -3...3 {
            for dx in -3...3 {
                let rect = coarse.offsetBy(dx: CGFloat(dx) / CGFloat(frame.width), dy: CGFloat(dy) / CGFloat(frame.height))
                let value = score(frame, rect: rect)
                if value > best.0 { best = (value, rect) }
            }
        }
        guard best.0 >= 0.82 else { return nil }
        // Similar-looking objects elsewhere are ambiguous; do not jump to one.
        let rival = candidates.filter {
            abs($0.1.midX - best.1.midX) > best.1.width * 0.6 ||
            abs($0.1.midY - best.1.midY) > best.1.height * 0.6
        }.map { $0.0 }.max() ?? -1
        guard best.0 - rival >= 0.08 else { return nil }
        return best.1
    }
}
// MARK: - End appearance-based reacquisition

