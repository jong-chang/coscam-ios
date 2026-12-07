import SwiftUI

struct CaptureGuidanceCard: View {
    let guidance: CaptureGuidance

    var body: some View {
        if let title = guidance.noticeTitle {
            Text(title)
                .font(.caption.weight(.medium)).lineLimit(2)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.black.opacity(0.72), in: Capsule())
                .foregroundStyle(.white).allowsHitTesting(false)
                .accessibilityIdentifier("captureGuidance")
        }
    }
}
