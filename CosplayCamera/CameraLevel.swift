import SwiftUI
import AVFoundation
import Photos
import ImageIO
import CoreMotion
import Vision
import GoogleSignIn
import UniformTypeIdentifiers

final class CameraLevel: ObservableObject {
    @Published var angle = 0.0
    @Published var visible = false
    private let motion = CMMotionManager()
    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 20
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let gravity = data?.gravity else { return }
            self.visible = hypot(gravity.x, gravity.y) > 0.25
            let degrees = atan2(gravity.x, -gravity.y) * 180 / .pi
            self.angle = (degrees + 45).truncatingRemainder(dividingBy: 90) - 45
            if self.angle < -45 { self.angle += 90 }
        }
    }
    func stop() { motion.stopDeviceMotionUpdates(); visible = false }
    deinit { motion.stopDeviceMotionUpdates() }
}

struct FramingGuides: View {
    let grid: Bool
    let level: Bool
    @ObservedObject var motion: CameraLevel
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if grid {
                    Path { path in
                        for fraction in [1.0 / 3, 2.0 / 3] {
                            let x = geometry.size.width * fraction
                            let y = geometry.size.height * fraction
                            path.move(to: CGPoint(x: x, y: 0))
                            path.addLine(to: CGPoint(x: x, y: geometry.size.height))
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: geometry.size.width, y: y))
                        }
                    }.stroke(.white.opacity(0.55), lineWidth: 0.7)
                        .shadow(color: .black.opacity(0.6), radius: 1)
                }
                if level && motion.visible {
                    ZStack {
                        HStack(spacing: 72) {
                            Rectangle().frame(width: 18, height: 2)
                            Rectangle().frame(width: 18, height: 2)
                        }.foregroundStyle(.white)
                        Capsule().fill(abs(motion.angle) < 1 ? Color.yellow : Color.white)
                            .frame(width: 68, height: 3)
                            .rotationEffect(.degrees(motion.angle))
                    }.shadow(color: .black, radius: 2)
                        .accessibilityLabel(abs(motion.angle) < 1 ? "水平です" : "カメラが傾いています")
                }
            }.frame(width: geometry.size.width, height: geometry.size.height)
        }.allowsHitTesting(false)
    }
}

