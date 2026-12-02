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
    /// "Macintosh HD · 782 GB used · 81.9 GB free", shown in the status bar when nothing is hovered.
    let volumeSummary: String
    @Environment(AppState.self) private var appState
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var items: [TreemapItem] = []
    @State private var hoveredItemID: Int?
    /// Item index by node, so the shared selection maps to its rectangle without a search.
    @State private var itemIndexByNode: [ObjectIdentifier: Int] = [:]
    /// Each folder's smallerItems item, which itemIndexByNode leaves out since it shares the folder's node.
    @State private var smallerItemsByFolder: [ObjectIdentifier: Int] = [:]
    @State private var cursor = TreemapCursor()
    @State private var lastSize: CGSize = .zero
    @State private var zoomScale: CGFloat = 1.0
    @State private var panOffset: CGPoint = .zero
    @State private var showLabels: Bool = true
    @State private var labelDebounce: Task<Void, Never>?
    /// Key of this view's layout in AppState.layoutTasks.
    @State private var layoutID = UUID()
    /// From the previous layout to `items`, while it runs; hit testing already uses `items`.
    @State private var transition: TreemapTransition?
    @State private var transitionStart = Date()
    /// Bumped with every new layout, so the selection travels only between items of one layout.
    @State private var layoutGeneration = 0

    private var hoveredItem: TreemapItem? {
        guard let id = hoveredItemID, items.indices.contains(id) else { return nil }
        return items[id]
    }

    private var selection: TreemapSelectionOverlay.Selection? {
        Self.selectedItemID(of: selectedNode, shown: root, items: itemIndexByNode, smallerItems: smallerItemsByFolder).map {
            .init(generation: layoutGeneration, id: $0, dims: Self.dimsAround(items[$0], selected: selectedNode))
        }
    }

    /// Only the selected folder's own frame or block dims the rest; never a smaller-items block
    /// or an ancestor standing in for it, nor a file.
    static func dimsAround(_ item: TreemapItem, selected: FileNode?) -> Bool {
        item.node === selected && item.node.isDirectory && !item.isSmallerItems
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
                // Base treemap — only redraws when items change or a transition runs
                if let transition {
                    // In the tree only while a transition runs, so an idle treemap gets no ticks.
                    TimelineView(.animation) { timeline in
                        let elapsed = timeline.date.timeIntervalSince(transitionStart)
                        let frame = transition.frame(at: TreemapTransition.progress(elapsed: elapsed))
                        baseCanvas(items: frame.map { $0.item.moved(to: $0.rect) }, opacities: frame.map(\.opacity))
                    }
                    .task(id: transitionStart) {
                        try? await Task.sleep(for: .seconds(TreemapTransition.duration))
                        if !Task.isCancelled { self.transition = nil }
                    }
                } else {
                    baseCanvas(items: items, opacities: nil)
                }

                // The selection traces `items`, where a transition ends, and waits there, so a
                // folder's dim stays on while it opens.
                TreemapSelectionOverlay(
                    items: items,
                    selection: selection,
                    zoomScale: zoomScale,
                    panOffset: panOffset
                )
                .equatable()

                // Lightweight hover overlay — redraws only the single highlight rect
                TreemapHoverOverlay(
                    items: items,
                    hoveredItemID: transition == nil ? hoveredItemID : nil,
                    zoomScale: zoomScale,
                    panOffset: panOffset
                )

                // Hidden with the labels while zooming or panning.
                if showLabels, let item = hoveredItem {
                    TreemapTooltipLayer(cursor: cursor, item: item, root: root, sizeMetric: sizeMetric)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    cursor.location = location
                    hoveredItemID = hitTestID(at: screenToContent(location))
                case .ended:
                    hoveredItemID = nil
                }
            }
            .onTapGesture { location in
                click(at: location)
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
                recomputeLayout(size: geometry.size, animated: true)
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
            .onChange(of: appState.showsFolders) {
                recomputeLayout(size: geometry.size)
            }
            .onChange(of: appState.folderOverrides) {
                recomputeLayout(size: geometry.size, animated: true)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))

        TreemapStatusBar(item: hoveredItem, volumeSummary: volumeSummary, sizeMetric: sizeMetric)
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

    private func baseCanvas(items: [TreemapItem], opacities: [Double]?) -> TreemapBaseCanvas {
        TreemapBaseCanvas(
            items: items,
            opacities: opacities,
            zoomScale: zoomScale,
            panOffset: panOffset,
            showLabels: showLabels,
            sizeMetric: sizeMetric,
            colorMode: appState.colorMode,
            contrast: contrast
        )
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
    /// Groups aren't drawn, so the gaps between their blocks hit nothing.
    private func hitTestItem(at point: CGPoint) -> TreemapItem? {
        items.last { $0.kind != .group && $0.rect.contains(point: point) }
    }

    /// Every click of a double click lands here, so a single click acts at once instead of
    /// waiting out the double-click interval. The second click drills into what the first one
    /// hit: opening that folder in place may have put a different item under the cursor.
    private func click(at location: CGPoint) {
        switch NSApp.currentEvent?.clickCount ?? 1 {
        case ...1: // 0 is the mouse-up of a long press
            let point = screenToContent(location)
            // Items laid out before a trash can point at detached nodes; clicking those does nothing.
            guard let item = hitTestItem(at: point), item.node.isInSubtree(of: root) else {
                cursor.clickedNode = nil
                return
            }
            cursor.clickedNode = item.node
            switch item.kind {
            // Only where the layout would open it (room, something inside); elsewhere it just selects.
            case .closedFolder where item.rect.fits(TreemapMetrics.openByHand) && drillDownTarget(for: item.node) != nil:
                appState.setFolderOpen(item.node, true)
                onSelect(item.node)
            case .openFolder where isOnChevron(point, of: item, zoomScale: zoomScale):
                appState.setFolderOpen(item.node, false)
            case .closedFolder, .openFolder, .group, .file, .smallerItems:
                onSelect(item.node) // a smallerItems item's node is the folder that holds them
            }
        case 2:
            // Only on what the first click hit, or inside the folder it opened.
            if let node = cursor.clickedNode,
               hitTestItem(at: screenToContent(location))?.node.isInSubtree(of: node) == true,
               let target = drillDownTarget(for: node) { onDrillDown(target) }
        default:
            break
        }
    }

    private func drillDownTarget(for node: FileNode) -> FileNode? {
        Self.drillDownTarget(for: node, shown: root, sizeMetric: sizeMetric)
    }

    /// Folders drill into themselves. Files, which cover most of the treemap, drill into the
    /// folder that contains them, unless that folder is already the one shown. A folder with
    /// nothing to lay out would show an empty view, so it offers none.
    static func drillDownTarget(for node: FileNode, shown root: FileNode, sizeMetric: SizeMetric) -> FileNode? {
        guard let target = node.isDirectory ? node : node.parent, target !== root,
              target.children.contains(where: { $0.size(for: sizeMetric) > 0 }) else { return nil }
        return target
    }

    /// `animated` is for navigation and opening or closing folders; resizes and metric or detail
    /// changes swap at once, as does everything under Reduce Motion.
    private func recomputeLayout(size: CGSize, animated: Bool = false) {
        guard size.width > 0 && size.height > 0 else { return }

        let animated = animated && !reduceMotion
        lastSize = size

        let metric = sizeMetric
        let level = appState.detailLevel
        let overrides = appState.folderOverrides
        let showsFolders = appState.showsFolders
        let previous = appState.layoutTasks[layoutID]
        previous?.cancel()
        appState.layoutTasks[layoutID] = Task.detached { [root] in
            // One layout per view reads the tree at a time, so replace(_:with:) only waits for the last.
            await previous?.value
            guard !Task.isCancelled else { return }
            let engine = TreemapLayoutEngine()
            let bounds = TreemapRect(x: 0, y: 0, width: Double(size.width), height: Double(size.height))
            let newItems = engine.layout(root: root, in: bounds, sizeMetric: metric,
                                         detailLevel: level, overrides: overrides, showsFolders: showsFolders)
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
                if animated && !items.isEmpty {
                    let now = Date()
                    transition = if let running = transition {
                        TreemapTransition(from: running,
                                          at: TreemapTransition.progress(elapsed: now.timeIntervalSince(transitionStart)),
                                          to: newItems)
                    } else {
                        TreemapTransition(from: items, to: newItems)
                    }
                    transitionStart = now
                } else {
                    transition = nil
                }
                items = newItems
                layoutGeneration &+= 1
                itemIndexByNode = index
                smallerItemsByFolder = smaller
                // The layout can move items under a still cursor, as when a click opens a folder.
                if hoveredItemID != nil { hoveredItemID = hitTestID(at: screenToContent(cursor.location)) }
            }
        }
    }
}

/// On the ▾ or ▸ at the start of a framed folder's title strip. The glyph keeps its screen size
/// at any zoom, so its 16 pt are screen points; `point` is in layout points.
func isOnChevron(_ point: CGPoint, of item: TreemapItem, zoomScale: CGFloat = 1) -> Bool {
    item.hasTitleStrip && item.rect.contains(point: point) && point.y < item.rect.y + TreemapMetrics.titleHeight
        && point.x < item.rect.x + 16 / zoomScale
}

/// Heavy canvas that renders all treemap items with fills and labels.
/// Extracted as a separate view so SwiftUI skips re-rendering it when only
/// the hovered item changes.
private struct TreemapBaseCanvas: View {
    let items: [TreemapItem]
    let opacities: [Double]?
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
                contrast: contrast,
                opacities: opacities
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

/// Status bar showing the hovered item's path and size, or the scanned volume's usage.
/// Extracted as a separate view so changes only redraw this text, not the canvases.
private struct TreemapStatusBar: View {
    let item: TreemapItem?
    let volumeSummary: String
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
                Text(verbatim: volumeSummary.isEmpty ? " " : volumeSummary)
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }
}
