import Testing
@testable import MacDirStat

@MainActor
private struct Tree {
    let state = AppState()
    let root, a, b, c, d, file: FileNode

    init() {
        func node(_ id: UInt64, _ name: String, dir: Bool, size: Int64 = 0) -> FileNode {
            FileNode(inode: id, name: name, isDirectory: dir, ownSize: size, allocatedSize: size, category: .other)
        }
        root = node(1, "root", dir: true)
        a = node(2, "a", dir: true)
        b = node(3, "b", dir: true)
        file = node(4, "file", dir: false, size: 10)
        c = node(5, "c", dir: true)
        d = node(6, "d", dir: true)
        root.addChild(a)
        root.addChild(c)
        c.addChild(d)
        a.addChild(b)
        b.addChild(file)
        root.computeAggregates()
        state.setScanCompleted(root: root)
    }
}

@MainActor
struct AppStateTreemapTests {
    @Test func detailClampsToRange() {
        let state = AppState()
        for _ in 0..<10 { state.moreDetail() }
        #expect(state.detailLevel == 8)
        for _ in 0..<10 { state.lessDetail() }
        #expect(state.detailLevel == 1)
    }

    @Test func treeControlsNeedATreeOnScreen() {
        let fresh = AppState()
        #expect(!fresh.hasTree && !fresh.canMoreDetail && !fresh.canLessDetail)
        let t = Tree()
        #expect(t.state.hasTree && t.state.canMoreDetail)
        // The welcome screen over a scanned tree: nothing on screen for them to act on.
        t.state.scanStatus = .idle
        #expect(!t.state.hasTree && !t.state.canMoreDetail && !t.state.canLessDetail)
    }
}
