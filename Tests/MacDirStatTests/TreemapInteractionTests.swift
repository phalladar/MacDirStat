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

@Test func chevronRegion() {
    let node = FileNode(inode: 1, name: "Library", isDirectory: true)
    let open = TreemapItem(id: 0, node: node, rect: TreemapRect(x: 100, y: 50, width: 200, height: 120),
                           depth: 1, kind: .openFolder, branch: 0)
    #expect(isOnChevron(CGPoint(x: 105, y: 55), of: open))
    // In the title strip, past the chevron.
    #expect(!isOnChevron(CGPoint(x: 120, y: 60), of: open))
    // At 4× the glyph keeps its screen size, so the chevron is 4 layout points wide.
    #expect(isOnChevron(CGPoint(x: 103, y: 55), of: open, zoomScale: 4))
    #expect(!isOnChevron(CGPoint(x: 105, y: 55), of: open, zoomScale: 4))
    // Below the 18 pt strip, inside the frame.
    #expect(!isOnChevron(CGPoint(x: 105, y: 70), of: open))

    // Files have no title strip, and neither do closed folders too small for a title.
    let file = TreemapItem(id: 1, node: FileNode(inode: 2, name: "a", isDirectory: false),
                           rect: open.rect, depth: 1, kind: .file, branch: 0)
    #expect(!isOnChevron(CGPoint(x: 105, y: 55), of: file))
    let small = TreemapItem(id: 2, node: node, rect: TreemapRect(x: 100, y: 50, width: 50, height: 30),
                            depth: 1, kind: .closedFolder, branch: 0)
    #expect(!isOnChevron(CGPoint(x: 105, y: 55), of: small))
}

@MainActor @Test func emptyFolderOffersNoDrillDown() {
    let root = FileNode(inode: 1, name: "root", isDirectory: true)
    let empty = FileNode(inode: 2, name: "empty", isDirectory: true, ownSize: 4096, allocatedSize: 4096)
    let full = FileNode(inode: 3, name: "full", isDirectory: true)
    let file = FileNode(inode: 4, name: "a", isDirectory: false, ownSize: 10, allocatedSize: 10)
    root.addChild(empty)
    root.addChild(full)
    full.addChild(file)
    root.computeAggregates()
    #expect(TreemapView.drillDownTarget(for: empty, shown: root, sizeMetric: .allocatedSize) == nil)
    #expect(TreemapView.drillDownTarget(for: full, shown: root, sizeMetric: .allocatedSize) === full)
    #expect(TreemapView.drillDownTarget(for: file, shown: root, sizeMetric: .allocatedSize) === full)
}
