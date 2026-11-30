import SwiftUI

struct TreemapRenderer {
    let items: [TreemapItem]
    let hoveredItemID: Int?
    let zoomScale: CGFloat
    let panOffset: CGPoint
    let showLabels: Bool
    let sizeMetric: SizeMetric

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let viewport = CGRect(origin: .zero, size: size)
        let stripHeight = TreemapMetrics.titleHeight * zoomScale
        // Resolved once per draw instead of once per item.
        let baseColors = FileCategory.allCases.map { $0.color.resolve(in: .init()) }

        for item in items {
            // Transform layout coordinates to screen coordinates
            let screenRect = CGRect(
                x: panOffset.x + item.rect.x * zoomScale,
                y: panOffset.y + item.rect.y * zoomScale,
                width: item.rect.width * zoomScale,
                height: item.rect.height * zoomScale
            )

            // Viewport culling — skip items entirely off-screen
            guard screenRect.intersects(viewport) else { continue }

            // Fill: files by category; folders and smaller-items blocks in the gray of Other,
            // as folders were before. Darker the deeper they sit.
            let path = Path(roundedRect: screenRect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 1)
            let category = item.kind == .file ? item.node.category : .other
            context.fill(path, with: .color(Self.darkened(baseColors[category.index], depth: item.depth)))

            // Border
            context.stroke(path, with: .color(.black.opacity(0.3)), lineWidth: 0.5)

            // Hover highlight
            if item.id == hoveredItemID {
                context.fill(path, with: .color(.white.opacity(0.25)))
            }

            switch item.kind {
            case .openFolder, .closedFolder:
                guard item.hasTitleStrip else { break }
                // The title strip: a darker band along the top with the folder's name and size.
                let strip = CGRect(x: screenRect.minX + 0.5, y: screenRect.minY + 0.5,
                                   width: screenRect.width - 1, height: min(stripHeight, screenRect.height) - 0.5)
                context.fill(Path(strip), with: .color(.black.opacity(0.25)))
                if showLabels && screenRect.width > 40 {
                    let size = ByteFormatter.string(from: item.node.size(for: sizeMetric))
                    let text = Text(verbatim: "\(item.node.name) · \(size)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white)
                    context.draw(text, in: CGRect(x: strip.minX + 3, y: strip.minY + (strip.height - 13) / 2,
                                                  width: strip.width - 6, height: 13))
                }

            case .smallerItems(let count, let total):
                // Says what it gathered, never the folder's name.
                if showLabels && screenRect.width > 60 && screenRect.height > 16 {
                    let text = Text(verbatim: "\(count.formatted()) smaller items · \(ByteFormatter.string(from: total))")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.85))
                    context.draw(text, in: CGRect(x: screenRect.minX + 3, y: screenRect.minY + 2,
                                                  width: screenRect.width - 6, height: min(screenRect.height - 4, 16)))
                }

            case .file:
                drawLabels(item.node, in: screenRect, context)
            }
        }
    }

    /// Name, and size when there's room. Font stays at 10pt regardless of zoom; labels are
    /// suppressed during active zoom/pan for smooth rendering.
    private func drawLabels(_ node: FileNode, in screenRect: CGRect, _ context: GraphicsContext) {
        if showLabels && screenRect.width > 60 && screenRect.height > 16 {
            let labelRect = CGRect(
                x: screenRect.minX + 3,
                y: screenRect.minY + 2,
                width: screenRect.width - 6,
                height: min(screenRect.height - 4, 16)
            )
            let text = Text(node.name)
                .font(.system(size: 10))
                .foregroundColor(.white)
            context.draw(text, in: labelRect)
        }

        // Size label for larger rects
        if showLabels && screenRect.width > 80 && screenRect.height > 32 {
            let sizeRect = CGRect(
                x: screenRect.minX + 3,
                y: screenRect.minY + 16,
                width: screenRect.width - 6,
                height: 14
            )
            let sizeText = Text(ByteFormatter.string(from: node.size(for: sizeMetric)))
                .font(.system(size: 9))
                .foregroundColor(.white.opacity(0.7))
            context.draw(sizeText, in: sizeRect)
        }
    }

    private static func darkened(_ base: Color.Resolved, depth: Int) -> Color {
        let darkenFactor = max(0.5, 1.0 - Double(depth) * 0.08)
        return Color(red: Double(base.red) * darkenFactor,
                     green: Double(base.green) * darkenFactor,
                     blue: Double(base.blue) * darkenFactor)
    }
}
