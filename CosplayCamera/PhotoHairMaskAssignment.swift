import Foundation
import CoreGraphics

/// Retain only hair components connected to a detected head. Shared components are
/// divided conservatively; ambiguous boundaries are left untouched, never double tinted.
enum PhotoHairMaskAssignment {
    static func masks(confidence: [UInt8], width: Int, height: Int, faces: [CGRect]) -> [[UInt8]] {
        guard width > 0, height > 0, width <= 512, height <= 512,
              confidence.count == width * height, !faces.isEmpty else { return [] }
        var output = faces.map { _ in [UInt8](repeating: 0, count: confidence.count) }
        var visited = [Bool](repeating: false, count: confidence.count)
        let seeds = faces.map { box in
            CGRect(x: box.minX - box.width * 0.55, y: box.minY + box.height * 0.35,
                   width: box.width * 2.1, height: box.height * 1.4)
        }
        func point(_ i: Int) -> CGPoint {
            CGPoint(x: (CGFloat(i % width) + 0.5) / CGFloat(width), y: 1 - (CGFloat(i / width) + 0.5) / CGFloat(height))
        }
        for start in confidence.indices where !visited[start] && confidence[start] >= 24 {
            var component = [start], cursor = 0
            visited[start] = true
            var owners = Set<Int>()
            while cursor < component.count {
                let i = component[cursor]; cursor += 1
                let p = point(i)
                for (owner, seed) in seeds.enumerated() where seed.contains(p) { owners.insert(owner) }
                let x = i % width, y = i / width
                for next in [x > 0 ? i - 1 : -1, x + 1 < width ? i + 1 : -1,
                             y > 0 ? i - width : -1, y + 1 < height ? i + width : -1] {
                    if next >= 0 && !visited[next] && confidence[next] >= 24 {
                        visited[next] = true; component.append(next)
                    }
                }
            }
            guard !owners.isEmpty else { continue }
            if owners.count == 1, let owner = owners.first {
                for i in component { output[owner][i] = confidence[i] }
                continue
            }
            for i in component {
                let p = point(i)
                let ranked = owners.map { owner -> (Int, CGFloat) in
                    let box = faces[owner]
                    let dx = (p.x - box.midX) / max(0.01, box.width)
                    let dy = (p.y - box.maxY) / max(0.01, box.height * 2)
                    return (owner, hypot(dx, dy))
                }.sorted { $0.1 < $1.1 }
                let best = ranked[0], next = ranked[1]
                let certainty = min(1, max(0, (next.1 - best.1 - 0.15) / 0.4))
                output[best.0][i] = UInt8((Double(confidence[i]) * Double(certainty)).rounded())
            }
        }
        return output
    }
}
