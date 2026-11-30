import Foundation
import Testing
@testable import MacDirStat

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Test func squarifyInvariants() {
    let bounds = TreemapRect(x: 10, y: 20, width: 1200, height: 800)
    var generator = SeededGenerator(state: 42)
    for _ in 0..<200 {
        let count = Int.random(in: 1...500, using: &generator)
        var sizes = (0..<count).map { _ in Double.random(in: 1...1e9, using: &generator) }
        sizes.sort(by: >)
        let total = sizes.reduce(0, +)
        sizes = sizes.map { $0 / total * bounds.area }

        let rects = TreemapLayoutEngine.squarify(sizes: sizes, in: bounds)
        #expect(rects.count == count)
        let eps = 1e-6
        for (rect, size) in zip(rects, sizes) {
            #expect(rect.x >= bounds.x - eps && rect.y >= bounds.y - eps)
            #expect(rect.x + rect.width <= bounds.x + bounds.width + eps)
            #expect(rect.y + rect.height <= bounds.y + bounds.height + eps)
            #expect(abs(rect.area - size) <= eps * size)
        }
        // Sweep by x so overlap checks stay near-linear.
        let order = rects.indices.sorted { rects[$0].x < rects[$1].x }
        for (n, i) in order.enumerated() {
            for j in order[(n + 1)...] {
                if rects[j].x >= rects[i].x + rects[i].width { break }
                let a = rects[i], b = rects[j]
                let w: Double = min(a.x + a.width, b.x + b.width) - b.x
                let h: Double = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
                #expect(w * h <= eps * bounds.area)
            }
        }
    }
}

