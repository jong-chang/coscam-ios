#if COSCAM_A2_MAIN_CM_UNLIT_DRIVER
import SwiftUI
import AVFoundation

// Injected CameraView pair only. This body contains no ordinary shutter,
// saver, library reconciliation, probe lane or launch-command dispatcher.
struct A2MainCMUnlitResearchView:View {
    @ObservedObject var camera:CameraModel
    @ObservedObject var flash:ExternalFlash
    @StateObject private var driver=A2MainCMUnlitDriver.shared
    @State private var bound=false
    @Environment(\.scenePhase) private var scene
    var body:some View {
        VStack(spacing:16) {
            Text("多灯の継続準備・発光なし").font(.title2.bold())
            Text("同じ接続で2回準備し、終了を確認します。写真は撮影・保存しません。")
                .font(.subheadline).multilineTextAlignment(.center)
            A2MainCMUnlitPreview(session:camera.session).frame(maxHeight:320)
                .clipShape(RoundedRectangle(cornerRadius:12)).allowsHitTesting(false)
            Text(driver.status).multilineTextAlignment(.center)
                .accessibilityIdentifier("mainCMUnlit.status")
            Text(camera.message).font(.caption).multilineTextAlignment(.center)
            Text(driver.requestedConfigurationStatus).font(.caption).multilineTextAlignment(.center)
                .accessibilityIdentifier("mainCMUnlit.requestedConfiguration")
            Button("起動前のM1/30・ISO100要求を選択") {driver.selectRequestedProfile()}
                .buttonStyle(.bordered).disabled(!bound || !driver.canSelectRequestedProfile)
                .accessibilityIdentifier("mainCMUnlit.selectRequestedProfile")
            HStack {
                Button("2回の準備を開始") {driver.start()}
                    .buttonStyle(.borderedProminent).disabled(!bound || !driver.canStart)
                    .accessibilityIdentifier("mainCMUnlit.start")
                Button("停止して終了確認") {driver.cancel(reason:"explicitStop")}
                    .buttonStyle(.bordered).disabled(!bound || !active)
                    .accessibilityIdentifier("mainCMUnlit.stop")
            }
            Button("記録を確認") {driver.inspect()}.disabled(!bound)
                .accessibilityIdentifier("mainCMUnlit.inspect")
            if let path=driver.receiptPath {Text(path).font(.caption2.monospaced()).textSelection(.enabled)}
            Spacer(minLength:0)
        }.padding(20).foregroundStyle(.white).background(.black)
            .task {bound=driver.prepare(camera:camera,flash:flash);if bound {driver.inspect()}}
            .onChange(of:scene){_,value in if bound {driver.lifecycle(active:value == .active)}}
            .onChange(of:camera.ready){_,_ in if bound {driver.inspect()}}
            .onChange(of:camera.controlsReady){_,_ in if bound {driver.inspect()}}
            .onChange(of:camera.whiteBalanceReady){_,_ in if bound {driver.inspect()}}
            .onChange(of:camera.busy){_,_ in if bound {driver.inspect()}}
            .onChange(of:flash.nGroupBusy){_,_ in if bound {driver.inspect()}}
            .onDisappear {if bound {driver.cancel(reason:"researchViewDisappeared")}}
    }
    private var active:Bool {
        switch driver.stage {
        case .reserving,.startingCamera,.firstIssued,.spacing,.secondIssued,.waitingClosure:return true
        default:return false
        }
    }
}
private struct A2MainCMUnlitPreview:UIViewRepresentable {
    let session:AVCaptureSession
    final class Surface:UIView {
        override class var layerClass:AnyClass {AVCaptureVideoPreviewLayer.self}
        var preview:AVCaptureVideoPreviewLayer {layer as! AVCaptureVideoPreviewLayer}
    }
    func makeUIView(context:Context)->Surface {
        let surface=Surface();surface.preview.videoGravity = .resizeAspect;surface.preview.session=session;return surface
    }
    func updateUIView(_ view:Surface,context:Context) {
        if view.preview.session !== session {view.preview.session=session}
    }
}
#endif
