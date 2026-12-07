import Foundation

// Shipping and ordinary debug builds ignore diagnostic launch arguments.
// Internal tools require an explicit, separate build-time opt-in.
enum CameraDeveloperTools {
    static var compiledIn: Bool {
        #if DEBUG && COSCAM_INTERNAL_TOOLS
        return true
        #else
        return false
        #endif
    }
    static var arguments: [String] { compiledIn ? ProcessInfo.processInfo.arguments : [] }
    static var enabled: Bool {
        arguments.contains { argument in
            argument == "--cos-cam-show-diagnostics" ||
            argument.hasPrefix("--cos-cam-run-") ||
            argument.hasPrefix("--cos-cam-confirm-") ||
            argument.hasPrefix("--cos-cam-check-") ||
            argument.hasPrefix("--cos-cam-observe-")
        }
    }
}
