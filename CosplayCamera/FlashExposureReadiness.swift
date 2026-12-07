import Foundation

// A preparation token cannot be revived by an old device callback. All values
// below are immutable once published; device reads/writes use the camera queue.
struct FlashExposurePreparation: Codable, Equatable {
    let generation: UUID
    let requestedISO: Double
    let requestedExposure: Double
    let actualISO: Double
    let actualExposure: Double
    let aperture: Double
    let zoom: Double
    let requestedHost: Double
    let appliedHost: Double
    let callbackHost: Double
    var measuredFramePeriod: Double? = nil
    // UI mode is retained while metered values are held for one flash capture.
    // Optional for backwards-compatible decoding of previous photographs.
    var meteredMode: Int? = nil
    var exposureBias: Double? = nil
    var meteredISO: Double? = nil
    var meteredExposureSeconds: Double? = nil
    var meteredHost: Double? = nil
    var meteredAperture: Double? = nil

    func matches(exposure: Double, iso: Double, aperture: Double, zoom: Double, manual: Bool) -> Bool {
        manual && abs(exposure - actualExposure) <= actualExposure * 0.05 &&
        abs(iso - actualISO) <= 3 && abs(aperture - self.aperture) <= 0.06 && abs(zoom - self.zoom) <= 0.01
    }
}

struct FlashMeteredValues: Equatable {
    let exposure: Double
    let iso: Double
    let aperture: Double
    let zoom: Double
    var isValid: Bool {
        exposure.isFinite && exposure > 0 && exposure <= 0.1 &&
        iso.isFinite && iso > 0 && aperture.isFinite && aperture > 0 && zoom.isFinite && zoom >= 1
    }
    func agrees(with other: Self) -> Bool {
        isValid && other.isValid && abs(exposure - other.exposure) <= exposure * 0.05 &&
        abs(iso - other.iso) <= max(3, iso * 0.03) && abs(aperture - other.aperture) <= 0.06 && abs(zoom - other.zoom) <= 0.01
    }
    // Freeze the actual metered exposure for this shot. Synchronization must
    // adapt to it; changing duration and compensating ISO changes motion blur.
    func preservingExposure(minimumISO: Double, maximumISO: Double) -> Self? {
        guard isValid, minimumISO.isFinite, maximumISO.isFinite,
              minimumISO > 0, maximumISO >= minimumISO else { return nil }
        guard (minimumISO...maximumISO).contains(iso) else { return nil }
        return self
    }
    func exposureProductAgrees(with other: Self) -> Bool {
        isValid && other.isValid && abs(log2((other.exposure * other.iso / (other.aperture * other.aperture)) /
            (exposure * iso / (aperture * aperture)))) <= 0.05 &&
        abs(aperture - other.aperture) <= 0.06 && abs(zoom - other.zoom) <= 0.01
    }
    static func frameAgeLimit(period: Double) -> Double? {
        guard period.isFinite, period >= 0.0133, period <= 0.101 else { return nil }
        return min(0.095, period - 0.0053)
    }
}

final class FlashExposureReadiness {
    private let lock = NSLock()
    private var generation = UUID()
    private var value: FlashExposurePreparation?
    @discardableResult func invalidate() -> UUID {
        lock.lock(); defer { lock.unlock() }
        generation = UUID(); value = nil; return generation
    }
    func isCurrent(_ token: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }; return generation == token
    }
    @discardableResult func complete(_ preparation: FlashExposurePreparation) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard generation == preparation.generation, value == nil,
              preparation.requestedHost.isFinite, preparation.appliedHost.isFinite,
              preparation.callbackHost.isFinite,
              preparation.appliedHost >= preparation.requestedHost - 1,
              preparation.appliedHost <= preparation.callbackHost + 1 else { return false }
        value = preparation; return true
    }
    var snapshot: FlashExposurePreparation? {
        lock.lock(); defer { lock.unlock() }; return value
    }
}

// A device ISO is a continuous value; this device's ProRAW photo metadata used
// nominal ISO labels in the independent 16-shot reporting study. This checks
// representation consistency, not sensor gain. Never rewrite the photo's EXIF.
enum FlashISORepresentation {
    static func classification(saved: Double?, actual: Double, allowNominal: Bool) -> String? {
        guard let saved, saved.isFinite, actual.isFinite, saved > 0, actual > 0 else { return nil }
        if abs(saved - actual) <= 3 { return "exact" }
        guard allowNominal else { return nil }
        let labels: [Double] = [25,32,40,50,64,80,100,125,160,200,250,320,400,500,640,800,
                               1000,1250,1600,2000,2500,3200,4000,5000,6400,8000,10000,12800]
        guard actual >= labels.first!, actual <= labels.last!,
              let nearest = labels.min(by: { abs(log2($0 / actual)) < abs(log2($1 / actual)) }),
              abs(saved - nearest) < 0.01, abs(log2(saved / actual)) <= 0.17 else { return nil }
        return "nominalThirdStop"
    }
}
