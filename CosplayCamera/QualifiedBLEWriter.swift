import Foundation
import CoreBluetooth

// This is the final side-effect boundary. It cannot wrap ExternalFlash.emit(),
// which publishes coolingDown before writing and could synchronously reenter.
@MainActor enum QualifiedBLEWriter {
    static func write(permit: QualifiedCommandPermit, fence: QualifiedTimingFence,
                      actualFlash: QualifiedFlashState, radio: CBPeripheral,
                      endpoint: CBCharacteristic, payload: Data, clock: () -> Double,
                      markActualCommand: (Double) -> Void) -> QualifiedActionResult {
        guard radio.state == .connected, radio.canSendWriteWithoutResponse,
              endpoint.properties.contains(.writeWithoutResponse) else { return .invalidated }
        return fence.consumeCommand(permit, actualFlash: actualFlash, clock: clock) {
            let invocationHost = clock()
            radio.writeValue(payload, for: endpoint, type: .withoutResponse)
            markActualCommand(invocationHost)
        }
    }
}
