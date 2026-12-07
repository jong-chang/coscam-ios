#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
import Foundation
// Explicit finite RESEARCH envelope, not manufacturer limits or recharge/rate
// qualification. Created before the first ordinary await and never extended.
struct A2ContinuousResearchScope: Equatable, Sendable {
    let sessionID:UUID, originalColdStartedHost:Double, physicalDeadlineHost:Double
    static let maximumIntents=8, maximumWritesPerRole=16384, maintenancePerIntent=512, idleMaintenance=512
    static let lifetime=120.0,intentLifetime=15.0,idleLifetime=8.0
    init?(sessionID:UUID,at host:Double) {
        guard host.isFinite,host>=0,(host+Self.lifetime).isFinite else {return nil}
        self.sessionID=sessionID;originalColdStartedHost=host;physicalDeadlineHost=host+Self.lifetime
    }
}
#endif
