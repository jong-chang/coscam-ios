import Foundation

// R31: which phone and which iOS the ordinary A2 capture path may run on.
//
// The machine is an exact match. The iOS part is a floor: the path was observed on
// iOS 27.0.1 (24A446) and every later iOS is accepted, so the phone can be updated.
// The build string is recorded in the evidence and is not checked; an unreadable
// build is recorded as empty.
//
// This limits execution; it does not certify optical synchronization. After an iOS
// update the other camera guards in a2OrdinaryCameraValid (physical input, format,
// RAW, cadence, white balance) still check the capture pipeline on every shot.
enum A2OrdinaryHardwareEnvelope {
    static let machine = "iPhone19,7"
    static let minimumOS = (major: 27, minor: 0, patch: 1)
    static let observedBuild = "24A446"

    static func accepts(machine: String, major: Int, minor: Int, patch: Int) -> Bool {
        guard machine == self.machine else { return false }
        if major != minimumOS.major { return major > minimumOS.major }
        if minor != minimumOS.minor { return minor > minimumOS.minor }
        return patch >= minimumOS.patch
    }

    static func evidence(machine: String, major: Int, minor: Int, patch: Int, build: String) -> [String: Any] {
        ["schema": "coscam-r31-hardware-os-v1", "machine": machine,
         "os": "\(major).\(minor).\(patch)", "build": build, "buildReadable": !build.isEmpty,
         "minimumOS": "\(minimumOS.major).\(minimumOS.minor).\(minimumOS.patch)",
         "observedBuild": observedBuild,
         "sameAsObserved": major == minimumOS.major && minor == minimumOS.minor &&
             patch == minimumOS.patch && build == observedBuild,
         "accepted": accepts(machine: machine, major: major, minor: minor, patch: patch)]
    }
}
