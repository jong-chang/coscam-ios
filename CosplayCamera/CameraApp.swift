import SwiftUI
#if COSCAM_A2_CLOCK_CAUSAL_OBSERVATION && !COSCAM_A2_NORMAL_WARM_SAVED
#error("COSCAM_A2_CLOCK_CAUSAL_OBSERVATION requires COSCAM_A2_NORMAL_WARM_SAVED")
#endif
import AVFoundation
import Photos
import ImageIO
import CoreMotion
import Vision
import GoogleSignIn
import UniformTypeIdentifiers

#if COSCAM_A2_MAIN_CM_UNLIT_DRIVER
#if COSCAM_INTERNAL_TOOLS
#error("The main-CM unlit driver must exclude argv-sensitive internal tools.")
#endif
#if COSCAM_A2_UNLIT_SETTINGS_PROBE
#error("Main-CM unlit driver and standalone settings probe are mutually exclusive.")
#endif
#if !COSCAM_A2_BOUNDED_SESSION_TRIAL || !COSCAM_A2_NATIVE_PAIR_TRIAL || !COSCAM_A2_CONTINUOUS_OWNER_TRIAL
#error("The main-CM unlit driver requires bounded/native-pair/continuous-owner flags.")
#endif
#endif

#if COSCAM_A2_NORMAL_WARM_SAVED
#if COSCAM_A2_MAIN_CM_UNLIT_DRIVER || COSCAM_A2_UNLIT_SETTINGS_PROBE
#error("Normal warm saved capture cannot be built with an unlit research entry.")
#endif
#if !COSCAM_A2_BOUNDED_SESSION_TRIAL || !COSCAM_A2_NATIVE_PAIR_TRIAL || !COSCAM_A2_CONTINUOUS_OWNER_TRIAL
#error("Normal warm saved capture requires the bounded/native-pair/continuous-owner flags.")
#endif
#endif

@main
struct CameraApp: App {
    init() {
        #if COSCAM_A2_NORMAL_WARM_SAVED
        A2GroupNormalRuntimeIdentity.recordStartup()
        #endif
        #if COSCAM_A2_MAIN_CM_UNLIT_DRIVER
        A2MainCMUnlitProcess.initialize(candidate:A2GroupNormalCandidateIdentity.value)
        #endif
    }
    var body: some Scene {
        WindowGroup {
            #if COSCAM_A2_MAIN_CM_UNLIT_DRIVER
            // Compile-time exclusive route. Arguments cannot select ordinary UI.
            CameraView()
            #elseif COSCAM_A2_UNLIT_SETTINGS_PROBE && COSCAM_A2_CONTINUOUS_OWNER_TRIAL
            if A2UnlitProbeLaunch.requested(ProcessInfo.processInfo.arguments) {
                A2UnlitSettingsProbeView()
            } else {
                ordinaryRoot
            }
            #else
            ordinaryRoot
            #endif
        }
    }
    @ViewBuilder private var ordinaryRoot:some View {
            #if DEBUG && COSCAM_INTERNAL_TOOLS
            if CameraDeveloperTools.arguments.contains("--cos-cam-face-validation") {
                PhotoFaceValidation()
            } else if FlashRuntimeInventory.requested {
                FlashRuntimeInventoryView()
            } else if PhotoOriginalExportView.requested {
                PhotoOriginalExportView()
            } else {
                CameraView().onOpenURL { GIDSignIn.sharedInstance.handle($0) }
            }
            #else
            CameraView().onOpenURL { GIDSignIn.sharedInstance.handle($0) }
            #endif
    }
}
