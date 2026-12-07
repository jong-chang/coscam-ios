import Photos

enum PhotoAssetOrder {
    /// Creation time also keeps merged shooting sets chronological. Ties and missing
    /// dates retain newest-first capture order without changing stored asset IDs.
    static func newestFirst(_ assets: [PHAsset], captureOrder: [String]) -> [PHAsset] {
        var positions: [String: Int] = [:]
        for (index, id) in captureOrder.enumerated() { positions[id] = index }
        return assets.sorted {
            let left = $0.creationDate ?? .distantPast
            let right = $1.creationDate ?? .distantPast
            if left != right { return left > right }
            return (positions[$0.localIdentifier] ?? -1) > (positions[$1.localIdentifier] ?? -1)
        }
    }
}
