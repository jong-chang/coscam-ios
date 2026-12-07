import Foundation
import AVFoundation
import Darwin

// Call on CameraModel.queue AFTER makePhotoSettings and connection rotation.
// This reader never uses @Published camera labels as proof of applied state.
enum QualifiedCameraReadback {
    struct Context {
        let epoch: QualifiedEpoch
        let preparationID: UUID
        let configurationBoundaryHost: Double
        let preparationCompletedHost: Double
        // MainActor snapshot from ExternalFlash, checked again at raw BLE send.
        let requestedPower: Int
        let appliedPower: Int
        let flashPeripheralID: UUID
        let verifiedFlashFirmwareRevision: String?
    }

    private static func codec(_ value: Any?) -> String {
        if let value = value as? AVVideoCodecType { return value.rawValue }
        if let value = value as? String { return value }
        return "unspecified"
    }

    static func semantics(_ settings: AVCapturePhotoSettings) -> QualifiedPhotoSemantics {
        .init(rawFormat: settings.rawPhotoPixelFormatType,
            rawCodec: codec(settings.rawFileFormat?[AVVideoCodecKey]),
            processedCodec: codec(settings.format?[AVVideoCodecKey]),
            quality: settings.photoQualityPrioritization.rawValue,
            width: settings.maxPhotoDimensions.width, height: settings.maxPhotoDimensions.height,
            rawQuality: settings.rawFileFormat?[AVVideoQualityKey] as? Double ?? -1,
            rawThumbnailCodec: codec(settings.rawEmbeddedThumbnailPhotoFormat?[AVVideoCodecKey]),
            rawThumbnailWidth: settings.rawEmbeddedThumbnailPhotoFormat?[AVVideoWidthKey] as? Int ?? 0,
            rawThumbnailHeight: settings.rawEmbeddedThumbnailPhotoFormat?[AVVideoHeightKey] as? Int ?? 0,
            silent: settings.isShutterSoundSuppressionEnabled, flashMode: settings.flashMode.rawValue)
    }

    static func read(device: AVCaptureDevice, session: AVCaptureSession, output: AVCapturePhotoOutput,
                     settings: AVCapturePhotoSettings, context: Context,
                     queue: DispatchQueue, clock: () -> Double) -> QualifiedReadback? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let connection = output.connection(with: .video),
              let formatIndex = device.formats.firstIndex(where: { $0 === device.activeFormat }),
              session.inputs.compactMap({ $0 as? AVCaptureDeviceInput }).contains(where: { $0.device === device }) else { return nil }
        var system = utsname()
        guard uname(&system) == 0 else { return nil }
        let machine = withUnsafeBytes(of: &system.machine) { bytes -> String in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        let format = device.activeFormat
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let gains = device.deviceWhiteBalanceGains
        guard [gains.redGain,gains.greenGain,gains.blueGain].allSatisfy({
            $0.isFinite && $0 >= 1 && $0 <= device.maxWhiteBalanceGain
        }) else { return nil }
        let wb = device.temperatureAndTintValues(for: gains)
        let exact = QualifiedCameraKey.Exact(hardwareMachine: machine,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            deviceUniqueID: device.uniqueID, deviceType: device.deviceType.rawValue,
            activeFormatIndex: formatIndex,
            activeFormatMediaSubtype: CMFormatDescriptionGetMediaSubType(format.formatDescription),
            activeFormatVideoWidth: dimensions.width, activeFormatVideoHeight: dimensions.height,
            photoWidth: output.maxPhotoDimensions.width, photoHeight: output.maxPhotoDimensions.height,
            proRAWEnabled: output.isAppleProRAWEnabled,
            maximumPhotoQuality: output.maxPhotoQualityPrioritization.rawValue,
            rawPixelFormats: output.availableRawPhotoPixelFormatTypes,
            focusMode: device.focusMode.rawValue, whiteBalanceMode: device.whiteBalanceMode.rawValue,
            exposureMode: device.exposureMode.rawValue,
            preparedSettings: output.preparedPhotoSettingsArray.map(semantics), captureSettings: semantics(settings),
            zeroShutterLagEnabled: output.isZeroShutterLagEnabled,
            responsiveCaptureEnabled: output.isResponsiveCaptureEnabled,
            fastCapturePrioritizationEnabled: output.isFastCapturePrioritizationEnabled,
            sessionPreset: session.sessionPreset.rawValue, colorSpace: device.activeColorSpace.rawValue,
            mirrored: connection.isVideoMirrored,
            requestedFlashPower: context.requestedPower, appliedFlashPower: context.appliedPower,
            flashPeripheralID: context.flashPeripheralID,
            flashFirmwareRevision: context.verifiedFlashFirmwareRevision)
        let measured = QualifiedCameraKey.Measured(nativeZoom: Double(device.videoZoomFactor),
            connectionCrop: Double(connection.videoScaleAndCropFactor),
            minimumFrameDuration: device.activeVideoMinFrameDuration.seconds,
            maximumFrameDuration: device.activeVideoMaxFrameDuration.seconds,
            photoRotation: Double(connection.videoRotationAngle),
            exposureDuration: device.exposureDuration.seconds, iso: Double(device.iso),
            aperture: Double(device.lensAperture), whiteBalanceTemperature: Double(wb.temperature),
            whiteBalanceTint: Double(wb.tint), redGain: Double(gains.redGain),
            greenGain: Double(gains.greenGain), blueGain: Double(gains.blueGain))
        return .init(key: .init(exact: exact, measured: measured), epoch: context.epoch,
            preparationID: context.preparationID, configurationBoundaryHost: context.configurationBoundaryHost,
            preparationCompletedHost: context.preparationCompletedHost, host: clock(),
            running: session.isRunning, interrupted: session.isInterrupted,
            zoomRamping: device.isRampingVideoZoom, customExposure: device.exposureMode == .custom,
            lockedWhiteBalance: device.whiteBalanceMode == .locked,
            adjustingExposure: device.isAdjustingExposure, adjustingWhiteBalance: device.isAdjustingWhiteBalance,
            nominalThermal: ProcessInfo.processInfo.thermalState == .nominal,
            nominalPressure: device.systemPressureState.level == .nominal,
            readyForCapture: output.captureReadiness == .ready)
    }
}
