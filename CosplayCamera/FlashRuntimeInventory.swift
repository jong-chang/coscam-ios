#if DEBUG && COSCAM_INTERNAL_TOOLS
import AVFoundation
import ObjectiveC
import SwiftUI

// Development-only name/signature inventory. Never invoke a discovered method,
// read instance storage, replace an implementation, or open a capture session.
enum FlashRuntimeInventory {
    static let requested = CameraDeveloperTools.arguments.contains("--cos-cam-inventory-flash-runtime")

    private static func relevant(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["flash", "strobe", "willbegin", "willcapture", "resolv", "capturestart",
                "capturetime", "notification", "delegate"].contains { lower.contains($0) }
    }

    private static func methods(_ type: AnyClass) -> [[String: String]] {
        var count: UInt32 = 0
        guard let list = class_copyMethodList(type, &count) else { return [] }
        defer { free(list) }
        return (0..<Int(count)).compactMap { index in
            let method = list[index]
            let name = NSStringFromSelector(method_getName(method))
            guard relevant(name) else { return nil }
            return ["name": name, "types": method_getTypeEncoding(method).map { String(cString: $0) } ?? ""]
        }.sorted { $0["name", default: ""] < $1["name", default: ""] }
    }

    private static func describeClass(_ name: String) -> [String: Any] {
        guard let type = NSClassFromString(name) else { return ["name": name, "loaded": false] }
        var chain: [[String: Any]] = []
        var current: AnyClass? = type
        while let cls = current, NSStringFromClass(cls) != "NSObject", chain.count < 8 {
            chain.append(["class": NSStringFromClass(cls), "methods": methods(cls)])
            current = class_getSuperclass(cls)
        }
        return ["name": name, "loaded": true,
                "image": class_getImageName(type).map { String(cString: $0) } ?? "",
                "instanceMethodChain": chain,
                "classMethods": object_getClass(type).map { methods($0) } ?? []]
    }

    private static func describeProtocol(_ name: String) -> [String: Any] {
        guard let proto = NSProtocolFromString(name) else { return ["name": name, "loaded": false] }
        var entries: [[String: Any]] = []
        for required in [true, false] {
            var count: UInt32 = 0
            guard let list = protocol_copyMethodDescriptionList(proto, required, true, &count) else { continue }
            for index in 0..<Int(count) {
                let method = list[index]
                guard let selector = method.name else { continue }
                let label = NSStringFromSelector(selector)
                if relevant(label) {
                    entries.append(["name": label, "required": required,
                                    "types": method.types.map { String(cString: $0) } ?? ""])
                }
            }
            free(list)
        }
        return ["name": name, "loaded": true, "methods": entries]
    }

    static func write() throws -> URL {
        // Referencing the public class makes the framework's linkage explicit;
        // this does not instantiate an AVCapturePhotoOutput or camera device.
        _ = AVCapturePhotoOutput.self
        let classNames = ["AVCapturePhotoOutput", "AVCapturePhotoOutputInternal", "AVCapturePhotoRequest",
                          "AVCapturePhotoSettings", "AVCaptureResolvedPhotoSettings", "AVCaptureDevice",
                          "FigCaptureSession", "FigCaptureSessionProxy", "FigCaptureSource", "FigCaptureStillImageSettings",
                          "BWFigCaptureSession", "BWFigVideoCaptureDevice", "BWFigVideoCaptureStream",
                          "BWStillImageCaptureCoordinator", "CAMCaptureEngine", "CAMFlashCommand"]
        let protocolNames = ["AVCapturePhotoCaptureDelegate", "AVCapturePhotoCaptureDelegate_Private",
                             "BWFigVideoCaptureStreamDelegate", "BWStillImageCaptureCoordinatorDelegate",
                             "CAMCaptureEngineDelegate"]
        let report: [String: Any] = [
            "kind": "readOnlyLoadedRuntimeInventory", "createdAt": ISO8601DateFormatter().string(from: Date()),
            "systemVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "cameraSessionStarted": false, "photoRequested": false, "flashRequested": false,
            "privateMethodsInvoked": false, "implementationReplaced": false,
            "limitation": "Names and type signatures only. Absence means not found in this process. Presence proves neither callback delivery nor pre-flash timing.",
            "classes": classNames.map(describeClass), "protocols": protocolNames.map(describeProtocol)
        ]
        let destination = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("flash-runtime-inventory.json")
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: destination, options: .atomic)
        return destination
    }
}

struct FlashRuntimeInventoryView: View {
    @State private var result = "内部通知の定義を確認しています"
    @State private var started = false
    var body: some View {
        VStack(spacing: 20) {
            Text("開発用の読み取り確認").font(.headline)
            Text(result)
            Text("撮影・発光は行いません").foregroundStyle(.secondary)
        }.padding().task {
            guard !started else { return }
            started = true
            do { _ = try FlashRuntimeInventory.write(); result = "確認結果を保存しました" }
            catch { result = "確認結果を保存できませんでした：\(error.localizedDescription)" }
        }
    }
}
#endif
