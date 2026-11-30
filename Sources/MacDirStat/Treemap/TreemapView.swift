import SwiftUI

struct TreemapView: View {
    let root: FileNode
    let selectedNode: FileNode?
    let onSelect: (FileNode) -> Void
    let onDrillDown: (FileNode) -> Void
    let onTrash: (FileNode) -> Void
    let sizeMetric: SizeMetric
    let treeVersion: Int
    let isBusy: Bool
    @Environment(AppState.self) private var appState
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var items: [TreemapItem] = []
    @State private var hoveredItemID: Int?
    /// Item index by node, so the shared selection maps to its rectangle without a search.
    @State private var itemIndexByNode: [ObjectIdentifier: Int] = [:]
    /// Each folder's smallerItems item, which itemIndexByNode leaves out since it shares the folder's node.
    @State private var smallerItemsByFolder: [ObjectIdentifier: Int] = [:]
    @State private var lastSize: CGSize = .zero
    @State private var zoomScale: CGFloat = 1.0
    @State private var panOffset: CGPoint = .zero
    @State private var showLabels: Bool = true
    @State private var labelDebounce: Task<Void, Never>?
    /// Key of this view's layout in AppState.layoutTasks.
    @State private var layoutID = UUID()

    private var hoveredItem: TreemapItem? {
        guard let id = hoveredItemID, items.indices.contains(id) else { return nil }
        return items[id]
    }

    /// The selected node's rectangle; the block it was folded into; or its nearest ancestor's, when
    /// it sits inside a closed folder. The shown folder itself has none.
    static func selectedItemID(of selected: FileNode?, shown root: FileNode, items: [ObjectIdentifier: Int],
                               smallerItems: [ObjectIdentifier: Int]) -> Int? {
        var node = selected
        while let current = node, current !== root {
            if let index = items[ObjectIdentifier(current)] { return index }
            // Only open folders lay out children, so a block in the parent means it holds this one.
            if let parent = current.parent, let block = smallerItems[ObjectIdentifier(parent)] { return block }
            node = current.parent
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
        GeometryReader { geometry in
            ZStack {
                // Base treemap — only redraws when items change
                TreemapBaseCanvas(
                    items: items,
                    zoomScale: zoomScale,
                    panOffset: panOffset,
                    showLabels: showLabels,
                    sizeMetric: sizeMetric,
                    colorMode: appState.colorMode,
                    contrast: contrast
                )

                TreemapSelectionOverlay(
                    items: items,
                    selectedItemID: Self.selectedItemID(of: selectedNode, shown: root, items: itemIndexByNode,
                                                        smallerItems: smallerItemsByFolder),
                    zoomScale: zoomScale,
                    panOffset: panOffset
                )

                // Lightweight hover overlay — redraws only the single highlight rect
                TreemapHoverOverlay(
                    items: items,
                    hoveredItemID: hoveredItemID,
                    zoomScale: zoomScale,
                    panOffset: panOffset
                )
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoveredItemID = hitTestID(at: screenToContent(location))
                case .ended:
                    hoveredItemID = nil
                }
            }
            .onTapGesture(count: 2) { location in
                if let item = hitTestItem(at: screenToContent(location)),
                   let target = drillDownTarget(for: item.node) {
                    onDrillDown(target)
                }
            }
            .onTapGesture(count: 1) { location in
                if let item = hitTestItem(at: screenToContent(location)) {
                    onSelect(item.node)
                }
            }
            .contextMenu {
                Group {
                    if let item = hoveredItem {
                        Button("Reveal in Finder", systemImage: "arrow.right.circle") {
                            FileActions.revealInFinder(item.node)
                        }
                        Button("Copy Path", systemImage: "doc.on.doc") {
                            FileActions.copyPath(item.node)
                        }
                        if let target = drillDownTarget(for: item.node) {
                            Divider()
                            Button("Drill Down into \(target.name)", systemImage: "square.grid.2x2") {
                                onDrillDown(target)
                            }
                        }
                        // A smallerItems item's node is its folder, often the shown one: not for trashing.
                        if item.node.parent != nil, !item.isSmallerItems {
                            Divider()
                            MoveToTrashButton(node: item.node, isBusy: isBusy, action: onTrash)
                        }
                    }
                }
                .labelStyle(.titleAndIcon) // macOS menus show only titles without it
            }
            .overlay {
                ZoomPanOverlay(
                    onZoom: { factor, center in
                        performZoom(by: factor, centeredAt: center, viewSize: geometry.size)
                    },
                    onPanDelta: { dx, dy in
                        panOffset.x += dx
                        panOffset.y += dy
                        clampPan(viewSize: geometry.size)
                        suppressLabelsDuringInteraction()
                    },
                    onMiddleClick: { location in
                        performZoom(by: 0.5, centeredAt: location, viewSize: geometry.size)
                    }
                )
            }
            .onChange(of: geometry.size) { _, newSize in
                recomputeLayout(size: newSize)
            }
            .onAppear {
                recomputeLayout(size: geometry.size)
            }
            .onChange(of: root.id) {
                zoomScale = 1.0
                panOffset = .zero
                recomputeLayout(size: geometry.size)
            }
            .onChange(of: sizeMetric) {
                recomputeLayout(size: geometry.size)
            }
            .onChange(of: treeVersion) {
                recomputeLayout(size: geometry.size)
            }
            .onChange(of: appState.detailLevel) {
                recomputeLayout(size: geometry.size)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))

        TreemapStatusBar(item: hoveredItem, sizeMetric: sizeMetric)
        }
        .focusedSceneValue(\.zoomInAction) {
            let center = CGPoint(x: lastSize.width / 2, y: lastSize.height / 2)
            performZoom(by: 0.3, centeredAt: center, viewSize: lastSize)
        }
        .focusedSceneValue(\.zoomOutAction) {
            let center = CGPoint(x: lastSize.width / 2, y: lastSize.height / 2)
            performZoom(by: -0.3, centeredAt: center, viewSize: lastSize)
        }
        .focusedSceneValue(\.resetZoomAction) {
            zoomScale = 1.0
            panOffset = .zero
        }
    }

    private func screenToContent(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: (point.x - panOffset.x) / zoomScale,
            y: (point.y - panOffset.y) / zoomScale
        )
    }

    private func performZoom(by factor: CGFloat, centeredAt point: CGPoint, viewSize: CGSize) {
        let oldScale = zoomScale
        let newScale = max(1.0, min(oldScale * (1 + factor), 50.0))
        guard newScale != oldScale else { return }

        // Keep the point under cursor fixed in screen space
        let contentPoint = CGPoint(
            x: (point.x - panOffset.x) / oldScale,
            y: (point.y - panOffset.y) / oldScale
        )
        zoomScale = newScale
        panOffset = CGPoint(
            x: point.x - contentPoint.x * newScale,
            y: point.y - contentPoint.y * newScale
        )
        clampPan(viewSize: viewSize)
        suppressLabelsDuringInteraction()
    }

    private func suppressLabelsDuringInteraction() {
        showLabels = false
        labelDebounce?.cancel()
        labelDebounce = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            showLabels = true
        }
    }

    private func clampPan(viewSize: CGSize) {
        let contentWidth = viewSize.width * zoomScale
        let contentHeight = viewSize.height * zoomScale
        panOffset.x = min(0, max(viewSize.width - contentWidth, panOffset.x))
        panOffset.y = min(0, max(viewSize.height - contentHeight, panOffset.y))
    }

    private func hitTestID(at point: CGPoint) -> Int? {
        hitTestItem(at: point)?.id
    }

    /// Items are drawn in order, so the last one containing the point is the deepest one on top.
    private func hitTestItem(at point: CGPoint) -> TreemapItem? {
        items.last { $0.rect.contains(point: point) }
    }

    /// Folders drill into themselves. Files, which cover most of the treemap, drill into the
    /// folder that contains them, unless that folder is already the one shown.
    private func drillDownTarget(for node: FileNode) -> FileNode? {
        let target = node.isDirectory ? node : node.parent
        return target === root ? nil : target
    }

    private func recomputeLayout(size: CGSize) {
        guard size.width > 0 && size.height > 0 else { return }
        lastSize = size

        let metric = sizeMetric
        let level = appState.detailLevel
        let previous = appState.layoutTasks[layoutID]
        previous?.cancel()
        appState.layoutTasks[layoutID] = Task.detached { [root] in
            // One layout per view reads the tree at a time, so replace(_:with:) only waits for the last.
            await previous?.value
            guard !Task.isCancelled else { return }
            let engine = TreemapLayoutEngine()
            let bounds = TreemapRect(x: 0, y: 0, width: Double(size.width), height: Double(size.height))
            let newItems = engine.layout(root: root, in: bounds, sizeMetric: metric,
                                         detailLevel: level, overrides: [:])
            // A smallerItems item shares its folder's node, so it goes in a map of its own.
            var index: [ObjectIdentifier: Int] = [:], smaller: [ObjectIdentifier: Int] = [:]
            index.reserveCapacity(newItems.count)
            for item in newItems {
                if case .smallerItems = item.kind {
                    smaller[ObjectIdentifier(item.node)] = item.id
                } else {
                    index[ObjectIdentifier(item.node)] = item.id
                }
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                items = newItems
                itemIndexByNode = index
                smallerItemsByFolder = smaller
            }
        }
    }
}

/// Heavy canvas that renders all treemap items with fills and labels.
/// Extracted as a separate view so SwiftUI skips re-rendering it when only
/// the hovered item changes.
private struct TreemapBaseCanvas: View {
    let items: [TreemapItem]
    let zoomScale: CGFloat
    let panOffset: CGPoint
    let showLabels: Bool
    let sizeMetric: SizeMetric
    let colorMode: TreemapColorMode
    let contrast: ColorSchemeContrast

    var body: some View {
        Canvas { context, size in
            let renderer = TreemapRenderer(
                items: items,
                zoomScale: zoomScale,
                panOffset: panOffset,
                showLabels: showLabels,
                sizeMetric: sizeMetric,
                colorMode: colorMode,
                contrast: contrast
            )
            renderer.draw(in: &context, size: size)
        }
    }
}

/// Lightweight overlay that draws only the hover highlight rectangle.
/// Re-renders on every hover change but only paints a single translucent rect.
private struct TreemapHoverOverlay: View {
    let items: [TreemapItem]
    let hoveredItemID: Int?
    let zoomScale: CGFloat
    let panOffset: CGPoint

    var body: some View {
        Canvas { context, _ in
            guard let hoveredID = hoveredItemID,
                  let item = items.first(where: { $0.id == hoveredID }) else { return }
            let rect = TreemapRenderer.screenRect(of: item.rect, zoomScale: zoomScale, panOffset: panOffset,
                                                  scale: context.environment.displayScale)
            context.fill(TreemapRenderer.outline(of: item, in: rect), with: .color(.white.opacity(0.25)))
        }
        .allowsHitTesting(false)
    }
}

private struct TreemapSelectionOverlay: View {
    let items: [TreemapItem]
    let selectedItemID: Int?
    let zoomScale: CGFloat
    let panOffset: CGPoint

    var body: some View {
        Canvas { context, size in
            guard let id = selectedItemID, items.indices.contains(id) else { return }
            let item = items[id]
            let rect = TreemapRenderer.screenRect(of: item.rect, zoomScale: zoomScale, panOffset: panOffset,
                                                  scale: context.environment.displayScale)
            // A smaller-items block stands for its folder but isn't it, so it dims nothing. A folder
            // outside the zoomed-in view isn't dimmed around either, or the whole view would go dark.
            if item.node.isDirectory && !item.isSmallerItems && rect.intersects(CGRect(origin: .zero, size: size)) {
                var outside = Path(CGRect(origin: .zero, size: size))
                outside.addPath(TreemapRenderer.outline(of: item, in: rect))
                context.fill(outside, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
            }
            context.stroke(TreemapRenderer.outline(of: item, in: rect, inset: 1), with: .color(.white), lineWidth: 2)
        }
        .allowsHitTesting(false)
    }
}

/// Status bar showing hovered item path and size.
/// Extracted as a separate view so changes only redraw this text, not the canvases.
private struct TreemapStatusBar: View {
    let item: TreemapItem?
    let sizeMetric: SizeMetric

    var body: some View {
        HStack(spacing: 0) {
            if let item {
                let (label, size) = switch item.kind {
                case .smallerItems(let count, let size): ("\(count.formatted()) smaller items in \(item.node.path)", size)
                default: (item.node.path, item.node.size(for: sizeMetric))
                }
                Text(verbatim: label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                Text(ByteFormatter.string(from: size))
                    .monospacedDigit()
            } else {
                Text(" ")
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }
}
