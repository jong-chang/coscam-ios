import Foundation

// Validated timing observations only; this value grants no clock, transport,
// camera, retry, or optical authority. The current policy supplies the age limit.
struct A2GroupPlanningTime: Sendable {
    let queryHost: Double, checkedHost: Double, readbackHost: Double
    init?(queryHost: Double, checkedHost: Double, readbackHost: Double, maximumReadbackAge: Double) {
        let expiryHost=readbackHost + maximumReadbackAge
        guard queryHost.isFinite, checkedHost.isFinite, readbackHost.isFinite, expiryHost.isFinite,
              maximumReadbackAge.isFinite, maximumReadbackAge > 0,
              readbackHost >= 0, readbackHost <= queryHost, queryHost <= checkedHost,
              checkedHost < expiryHost else { return nil }
        self.queryHost=queryHost; self.checkedHost=checkedHost; self.readbackHost=readbackHost
    }
}
