import SwiftUI

struct ThirdPartyLicenses: View {
    private var mediaPipe: String {
        guard let url = Bundle.main.url(forResource: "MediaPipe-LICENSE", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "ライセンス情報を読み込めませんでした。" }
        let depth = Bundle.main.url(forResource: "DepthAnything-LICENSE", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        return text + "\n\n" + depth
    }
    var body: some View {
        ScrollView {
            Text(mediaPipe).font(.footnote).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
        }.navigationTitle("ライセンス").navigationBarTitleDisplayMode(.inline)
    }
}
