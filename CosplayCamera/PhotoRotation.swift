import CoreGraphics

/// Editing geometry is stored in the EXIF-normalized original frame.
enum PhotoRotation {
    static func turns(_ value: Int) -> Int { (value % 4 + 4) % 4 }
    static func displayOffset(_ source: CGPoint, turns value: Int) -> CGPoint {
        switch turns(value) {
        case 1: return CGPoint(x: -source.y, y: source.x)
        case 2: return CGPoint(x: -source.x, y: -source.y)
        case 3: return CGPoint(x: source.y, y: -source.x)
        default: return source
        }
    }
    static func sourceOffset(_ display: CGPoint, turns value: Int) -> CGPoint {
        displayOffset(display, turns: -turns(value))
    }
    /// Preview tap points use a bottom-left origin, as do the saved depth maps.
    static func sourcePoint(_ display: CGPoint, turns value: Int) -> CGPoint {
        switch turns(value) {
        case 1: return CGPoint(x: 1 - display.y, y: display.x)
        case 2: return CGPoint(x: 1 - display.x, y: 1 - display.y)
        case 3: return CGPoint(x: display.y, y: 1 - display.x)
        default: return display
        }
    }
    static func displayedCrop(_ source: PhotoCrop?, turns value: Int) -> PhotoCrop? {
        guard let source else { return nil }
        let offset = displayOffset(CGPoint(x: source.x, y: source.y), turns: value)
        return PhotoCrop(ratio: turns(value) % 2 == 0 ? source.ratio : 1 / source.ratio,
                         zoom: source.zoom, x: offset.x, y: offset.y)
    }
    /// The same swap converts display choices to original-frame storage and back.
    static func cropChoice(_ choice: String, turns value: Int) -> String {
        guard turns(value) % 2 == 1 else { return choice }
        let swaps = ["4:5":"5:4", "5:4":"4:5", "16:9":"9:16", "9:16":"16:9"]
        return swaps[choice] ?? choice
    }
    static func displayRect(_ source: CGRect, size: CGSize, turns value: Int) -> CGRect {
        switch turns(value) {
        case 1: return CGRect(x: size.height - source.maxY, y: source.minX, width: source.height, height: source.width)
        case 2: return CGRect(x: size.width - source.maxX, y: size.height - source.maxY, width: source.width, height: source.height)
        case 3: return CGRect(x: source.minY, y: size.width - source.maxX, width: source.height, height: source.width)
        default: return source
        }
    }
}

/// Rotation is a common operation, not a copy of the first photo's orientation.
struct PhotoEditPatch: Equatable {
    var color = PhotoColorPatch()
    var rotationDelta = 0
    mutating func rotateClockwise() { rotationDelta = PhotoRotation.turns(rotationDelta + 1) }
    func applying(to base: PhotoAdjustment, id: String) -> PhotoAdjustment {
        var value = color.applying(to: base, id: id)
        let turns = PhotoRotation.turns(value.rotationTurns + rotationDelta)
        value.rotationQuarterTurns = turns == 0 ? nil : turns
        return value.normalized
    }
}
