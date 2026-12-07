#if COSCAM_A2_CONTINUOUS_OWNER_TRIAL
import Foundation
@preconcurrency import CoreBluetooth
// No write/connect/notify/Sync API exists on this witness. It only retains exact
// retired CB objects and observes didDisconnect or their actual disconnected
// state. cancelPeripheralConnection and UUID rotation are never proof.
final class A2ClosingPairWitness:NSObject,CBCentralManagerDelegate,CBPeripheralDelegate {
    enum Role:Int,CaseIterable {case primary,secondary}
    private struct Entry {
        let device:UUID,generation:UUID?,central:CBCentralManager?,peripheral:CBPeripheral?
        let neverConnected:Bool
        var disconnectedHost:Double?,observation:String?
    }
    private var entries:[Entry?]=[nil,nil]
    var onObservation:(()->Void)?
    @discardableResult func track(role:Role,device:UUID,generation:UUID,central:CBCentralManager,peripheral:CBPeripheral)->Bool {
        dispatchPrecondition(condition:.onQueue(.main))
        guard entries[role.rawValue]==nil,peripheral.identifier==device else {return false}
        var value=Entry(device:device,generation:generation,central:central,peripheral:peripheral,neverConnected:false)
        if peripheral.state == .disconnected {value.disconnectedHost=CaptureTiming.now;value.observation="actualPeripheralStateDisconnected"}
        entries[role.rawValue]=value;central.delegate=self;peripheral.delegate=self;return true
    }
    func recordNoConnectionStarted(role:Role,device:UUID,generation:UUID?,connectRequestCount:Int,knownDidConnect:Bool) {
        dispatchPrecondition(condition:.onQueue(.main))
        guard entries[role.rawValue]==nil,connectRequestCount==0,!knownDidConnect else {return}
        entries[role.rawValue]=Entry(device:device,generation:generation,central:nil,peripheral:nil,neverConnected:true,
            disconnectedHost:CaptureTiming.now,observation:"exactContextHadNoPeripheralAndNoConnectRequest")
    }
    func refreshObservedStates() {
        dispatchPrecondition(condition:.onQueue(.main))
        for i in entries.indices {
            guard var e=entries[i],!e.neverConnected,e.disconnectedHost==nil,
                  e.peripheral?.state == .disconnected else {continue}
            e.disconnectedHost=CaptureTiming.now;e.observation="actualPeripheralStateDisconnected";entries[i]=e
        }
    }
    var pairedDisconnected:Bool {
        dispatchPrecondition(condition:.onQueue(.main));refreshObservedStates()
        return entries.allSatisfy{$0?.disconnectedHost != nil}
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager) { /* state alone is not disconnect proof */ }
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral peripheral:CBPeripheral,error:Error?) {
        let callback=CaptureTiming.now
        DispatchQueue.main.async { [weak self] in
            guard let self else {return}
            for i in self.entries.indices {
                guard var e=self.entries[i],e.central === central,e.peripheral === peripheral,
                      e.device==peripheral.identifier,peripheral.state == .disconnected else {continue}
                e.disconnectedHost=callback;e.observation="actualDidDisconnectCallback";self.entries[i]=e
            }
            self.onObservation?()
        }
    }
    var evidence:[[String:Any]] {
        dispatchPrecondition(condition:.onQueue(.main));refreshObservedStates()
        return Role.allCases.map {r in guard let e=entries[r.rawValue] else {return ["role":r.rawValue,"observed":false]}
            return ["role":r.rawValue,"deviceID":e.device.uuidString,"generation":e.generation?.uuidString as Any? ?? NSNull(),
                "neverConnected":e.neverConnected,"disconnectedHost":e.disconnectedHost as Any? ?? NSNull(),
                "observation":e.observation as Any? ?? NSNull(),"writeAuthority":false]
        }
    }
}
#endif
