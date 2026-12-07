#if DEBUG && COSCAM_INTERNAL_TOOLS
import AVFoundation
import Foundation
import ImageIO
import ObjectiveC

// Passive, launch-gated delivery probe. It neither invokes a private API nor
// changes any system implementation. Ordinary captures use CameraModel itself.
final class EarlyCaptureCallbackProbe: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    static let timingStudy = CameraDeveloperTools.arguments.contains("--cos-cam-check-internal-flash-timing")
    static let requested = timingStudy || CameraDeveloperTools.arguments.contains("--cos-cam-check-early-notification")
    static let internalFlashOn = CameraDeveloperTools.arguments.contains("--cos-cam-probe-internal-on")
    static let timingSequence = [false, true, true, false, true, false, false, true, false, true, true, false]
    static func flashOn(index: Int) -> Bool {
        timingStudy ? timingSequence.indices.contains(index - 1) && timingSequence[index - 1] : internalFlashOn
    }
    static func completeTrace(folder: URL, id: Int64, internalOn: Bool) -> Bool {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("early-\(id).json")),
              let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let config = report["configuration"] as? [String: Any],
              config["internalFlashRequested"] as? Bool == internalOn,
              (config["uniqueID"] as? NSNumber)?.int64Value == id,
              (config["qualityPrioritization"] as? NSNumber)?.intValue == AVCapturePhotoOutput.QualityPrioritization.speed.rawValue,
              config["proRAWEnabled"] as? Bool == true,
              let events = report["events"] as? [[String: Any]],
              events.allSatisfy({ ($0["uniqueID"] as? NSNumber)?.int64Value == id && (($0["error"] as? String) ?? "").isEmpty }) else { return false }
        for name in ["request", "captureAPIReturned", "willBegin", "willCapture", "didCapture", "processed", "finished"] {
            guard events.filter({ $0["event"] as? String == name }).count == 1 else { return false }
        }
        guard let request = events.first(where: { $0["event"] as? String == "request" }),
              let device = request["device"] as? [String: Any],
              let exposure = device["exposure"] as? Double, abs(exposure - 1.0 / 30) <= 0.05 / 30,
              let iso = device["iso"] as? Double, abs(iso - 100) <= 3,
              let zoom = device["zoom"] as? Double, abs(zoom - 1) < 0.001,
              device["exposureMode"] as? Int == AVCaptureDevice.ExposureMode.custom.rawValue,
              device["whiteBalanceMode"] as? Int == AVCaptureDevice.WhiteBalanceMode.locked.rawValue,
              !internalOn || device["flashAvailable"] as? Bool == true,
              let processed = events.first(where: { $0["event"] as? String == "processed" }),
              processed["rawPhoto"] as? Bool == true,
              processed["rawWidth"] as? Int == 4032, processed["rawHeight"] as? Int == 3024,
              processed["photoHostTime"] is NSNumber,
              events.filter({ ["willBegin", "willCapture"].contains($0["event"] as? String ?? "") })
                .allSatisfy({ $0["resolvedFlashEnabled"] as? Bool == internalOn }) else { return false }
        return true
    }
    private weak var downstream: CameraModel?
    private weak var device: AVCaptureDevice?
    private var observations: [NSKeyValueObservation] = []
    private let clock: CMClock?
    private let folder: URL
    private let id: Int64
    private let writer = DispatchQueue(label: "camera.early-callback-probe")
    private var events: [[String: Any]] = []
    private let configuration: [String: Any]

    init(downstream: CameraModel, settings: AVCapturePhotoSettings, clock: CMClock?,
         folder: URL, output: AVCapturePhotoOutput, device: AVCaptureDevice?) {
        self.downstream = downstream
        self.device = device
        self.clock = clock
        self.folder = folder
        id = settings.uniqueID
        configuration = ["uniqueID": settings.uniqueID, "internalFlashRequested": settings.flashMode == .on,
                         "proRAWEnabled": output.isAppleProRAWEnabled,
                         "rawPixelFormat": settings.rawPhotoPixelFormatType,
                         "qualityPrioritization": settings.photoQualityPrioritization.rawValue,
                         "maximumPhotoWidth": output.maxPhotoDimensions.width,
                         "maximumPhotoHeight": output.maxPhotoDimensions.height,
                         "zeroShutterLag": output.isZeroShutterLagEnabled,
                         "responsiveCapture": output.isResponsiveCaptureEnabled,
                         "exposureAtRequest": device?.exposureDuration.seconds ?? 0,
                         "isoAtRequest": device?.iso ?? 0,
                         "apertureAtRequest": device?.lensAperture ?? 0]
        super.init()
        let selector = #selector(captureOutput(_:willBeginCaptureBeforeResolvingSettingsForUniqueID:))
        let encoding = class_getInstanceMethod(Self.self, selector).flatMap(method_getTypeEncoding).map { String(cString: $0) } ?? ""
        append("delegateReady", extra: ["responds": responds(to: selector), "typeEncoding": encoding])
        if Self.timingStudy, let device {
            observations = [
                device.observe(\.exposureDuration, options: [.new]) { [weak self] _, _ in self?.append("exposureChanged") },
                device.observe(\.iso, options: [.new]) { [weak self] _, _ in self?.append("isoChanged") },
                device.observe(\.deviceWhiteBalanceGains, options: [.new]) { [weak self] _, _ in self?.append("whiteBalanceChanged") }
            ]
        }
    }

    func requested() { append("request") }
    func returned() { append("captureAPIReturned") }

    private func append(_ name: String, photoID: Int64? = nil, at entryHost: Double? = nil, extra: [String: Any] = [:]) {
        // Read the common clock before queueing or downstream/UI processing.
        let host = entryHost ?? CaptureTiming.now
        var row = extra
        row["event"] = name; row["host"] = host; row["uniqueID"] = photoID ?? id
        if Self.timingStudy, let device {
            let gains = device.deviceWhiteBalanceGains
            row["device"] = ["exposure": device.exposureDuration.seconds, "iso": Double(device.iso),
                "aperture": Double(device.lensAperture), "zoom": Double(device.videoZoomFactor),
                "exposureMode": device.exposureMode.rawValue, "whiteBalanceMode": device.whiteBalanceMode.rawValue,
                "wbRed": Double(gains.redGain), "wbGreen": Double(gains.greenGain), "wbBlue": Double(gains.blueGain),
                "flashAvailable": device.isFlashAvailable, "thermalState": ProcessInfo.processInfo.thermalState.rawValue] as [String: Any]
            row["snapshotEndHost"] = CaptureTiming.now
        }
        let entry = row
        writer.async { self.events.append(entry); self.persist() }
    }

    private func persist() {
        let report: [String: Any] = ["kind": "passiveEarlyCaptureDelivery", "configuration": configuration,
                                   "events": events, "limitation": "Callback delivery only; neither physical flash time nor synchronization success."]
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: folder.appendingPathComponent("early-\(id).json"), options: .atomic)
        } catch { NSLog("EARLY_CAPTURE_PROBE write failed: %@", error.localizedDescription) }
    }

    // Current CameraUI method metadata: v32@0:8@16q24, verified against its
    // implementation address and the shared selector/type pool. This is not a
    // physical flash event and contains no scheduled timestamp.
    @objc(captureOutput:willBeginCaptureBeforeResolvingSettingsForUniqueID:)
    func captureOutput(_ output: AVCapturePhotoOutput, willBeginCaptureBeforeResolvingSettingsForUniqueID uniqueID: Int64) {
        append("earlyBeforeResolving", photoID: uniqueID)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willBeginCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        append("willBegin", photoID: resolvedSettings.uniqueID, extra: ["resolvedFlashEnabled": resolvedSettings.isFlashEnabled])
        downstream?.photoOutput(output, willBeginCaptureFor: resolvedSettings)
    }
    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        append("willCapture", photoID: resolvedSettings.uniqueID, extra: ["resolvedFlashEnabled": resolvedSettings.isFlashEnabled])
        downstream?.photoOutput(output, willCapturePhotoFor: resolvedSettings)
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        append("didCapture", photoID: resolvedSettings.uniqueID)
        downstream?.photoOutput(output, didCapturePhotoFor: resolvedSettings)
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let entryHost = CaptureTiming.now
        let exif = photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        append("processed", photoID: photo.resolvedSettings.uniqueID, at: entryHost, extra: [
            "error": error?.localizedDescription ?? "", "rawPhoto": photo.isRawPhoto,
            "rawWidth": photo.resolvedSettings.rawPhotoDimensions.width,
            "rawHeight": photo.resolvedSettings.rawPhotoDimensions.height,
            "photoHostTime": CaptureTiming.photoTime(photo.timestamp, clock: clock) ?? NSNull(),
            "exifExposure": exif[kCGImagePropertyExifExposureTime as String] ?? NSNull(),
            "exifISO": exif[kCGImagePropertyExifISOSpeedRatings as String] ?? NSNull(),
            "exifFlash": exif[kCGImagePropertyExifFlash as String] ?? NSNull()])
        downstream?.photoOutput(output, didFinishProcessingPhoto: photo, error: error)
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        append("finished", photoID: resolvedSettings.uniqueID, extra: ["error": error?.localizedDescription ?? ""])
        observations.forEach { $0.invalidate() }; observations.removeAll()
        downstream?.photoOutput(output, didFinishCaptureFor: resolvedSettings, error: error)
    }
}
#endif
