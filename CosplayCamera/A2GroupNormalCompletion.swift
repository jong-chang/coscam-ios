import Foundation

// Delivery of a photo outcome is separate from radio retirement/next-ready.
// All normal-N call sites are MainActor and share one exact run-local instance.
@MainActor final class A2GroupNormalCompletion {
    private var delivered=false
    private let callback:(Bool)->Void
    init(_ callback:@escaping(Bool)->Void) { self.callback=callback }
    func finish(_ photoSucceeded:Bool) {
        guard !delivered else{return}
        delivered=true
        callback(photoSucceeded)
    }
}
