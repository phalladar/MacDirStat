import Foundation
import Testing
@testable import MacDirStat

@MainActor @Test func selectionFindsTheItemTheBlockOrTheNearestAncestor() {
    // root → big (open) → tiny files folded into a block; root → closed → inner → file.
    let root = FileNode(inode: 1, name: "root", isDirectory: true)
    let big = FileNode(inode: 2, name: "big", isDirectory: true)
    root.addChild(big)
    big.addChild(FileNode(inode: 3, name: "large", isDirectory: false, ownSize: 1_000_000, allocatedSize: 1_000_000))
    for inode in 4...53 { big.addChild(FileNode(inode: UInt64(inode), name: "t\(inode)", isDirectory: false, ownSize: 1, allocatedSize: 1)) }
    let closed = FileNode(inode: 60, name: "closed", isDirectory: true)
    let inner = FileNode(inode: 61, name: "inner", isDirectory: true)
    let deep = FileNode(inode: 62, name: "deep", isDirectory: false, ownSize: 400_000, allocatedSize: 400_000)
    root.addChild(closed)
    closed.addChild(inner)
    inner.addChild(deep)
    root.computeAggregates()

    let items = TreemapLayoutEngine().layout(root: root, in: TreemapRect(x: 0, y: 0, width: 1200, height: 800),
                                             sizeMetric: .allocatedSize, detailLevel: 2, overrides: [:])
    var index: [ObjectIdentifier: Int] = [:], smaller: [ObjectIdentifier: Int] = [:]
    for item in items {
        if item.isSmallerItems { smaller[ObjectIdentifier(item.node)] = item.id } else { index[ObjectIdentifier(item.node)] = item.id }
    }
    func selected(_ node: FileNode) -> TreemapItem? {
        TreemapView.selectedItemID(of: node, shown: root, items: index, smallerItems: smaller).map { items[$0] }
    }
    #expect(selected(big)?.node === big && selected(big)?.kind == .openFolder)
    // A tiny file folded into big's block selects the block.
    #expect(selected(big.children[10])?.isSmallerItems == true)
    // A file inside a closed folder selects its nearest drawn ancestor.
    #expect(selected(deep)?.node === inner && selected(deep)?.kind == .closedFolder)
    // The shown folder isn't drawn.
    #expect(selected(root) == nil)
}
