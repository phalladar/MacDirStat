import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @State private var coordinator: ScanCoordinator?
    @FocusedValue(\.zoomInAction) private var zoomIn
    @FocusedValue(\.zoomOutAction) private var zoomOut
    @FocusedValue(\.resetZoomAction) private var resetZoom

    var body: some View {
        @Bindable var state = appState

        NavigationSplitView {
            if appState.rootNode != nil {
                DirectoryTreeView(
                    onRescan: { node in coordinator?.rescan(node) },
                    onTrash: { node in coordinator?.moveToTrash(node) }
                )
                    .navigationSplitViewColumnWidth(min: 200, ideal: 300, max: 400)
            } else {
                EmptyState(title: "No Scan", systemImage: "internaldrive",
                           description: "Choose a drive or folder to see what takes up space.")
            }
        } detail: {
            ZStack {
                switch appState.scanStatus {
                case .idle:
                    WelcomeView(
                        returnName: appState.rootNode.map { URL(fileURLWithPath: $0.path).lastPathComponent },
                        onReturn: showTreemap
                    ) { path in
                        coordinator?.startScan(path: path)
                    }
                    .transition(.opacity)

                case let .scanning(fileCount, byteCount, currentPath):
                    ScanProgressView(
                        fileCount: fileCount,
                        byteCount: byteCount,
                        currentPath: currentPath
                    ) {
                        coordinator?.cancel()
                        appState.scanStatus = .idle
                    }

                case .completed:
                    if let treemapRoot = appState.treemapRoot {
                        VStack(spacing: 0) {
                            // Breadcrumb bar
                            BreadcrumbBar(
                                breadcrumbs: appState.breadcrumbs,
                                onNavigate: { node in
                                    appState.navigateTo(breadcrumb: node)
                                }
                            )

                            if let root = appState.rootNode, !appState.isIncompleteBannerDismissed,
                               root.unscannedDirectoryCount > 0 || root.totalUnavailableEntryCount > 0 {
                                IncompleteScanBanner(root: root) {
                                    coordinator?.startScan(path: root.path)
                                }
                            }

                            // Treemap
                            TreemapView(
                                root: treemapRoot,
                                selectedNode: appState.selectedNode,
                                onSelect: { node in
                                    appState.selectedNode = node
                                },
                                onDrillDown: { node in
                                    appState.drillDown(to: node)
                                },
                                onTrash: { node in
                                    coordinator?.moveToTrash(node)
                                },
                                sizeMetric: appState.sizeMetric,
                                treeVersion: appState.treeVersion,
                                isBusy: appState.busyID != nil
                            )
                        }
                    }

                case let .error(message):
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.red)
                        Text("Scan Error")
                            .font(.title2.bold())
                        Text(message)
                            .foregroundStyle(.secondary)
                        Button("Try Again") {
                            appState.reset()
                        }
                    }
                }
            }
        }
        .inspector(isPresented: $state.showInspector) {
            if let selected = appState.selectedNode {
                DetailPanelView(node: selected, sizeMetric: appState.sizeMetric, treeVersion: appState.treeVersion)
                    .inspectorColumnWidth(min: 250, ideal: 300, max: 400)
            } else {
                EmptyState(title: "No Selection", systemImage: "info.circle",
                           description: "Select a folder or file to see its details.")
            }
        }
        .onExitCommand {
            if isWelcomeOverData {
                showTreemap()
            } else if let root = appState.treemapRoot {
                // Esc selects the folder the treemap shows, which clears the selection dimming.
                appState.selectedNode = root
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    if let path = appState.rootNode?.path {
                        coordinator?.startScan(path: path)
                    }
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .disabled(appState.rootNode == nil)

                Button {
                    selectAndScan()
                } label: {
                    Label("Scan Drive", systemImage: "internaldrive.fill")
                }

                SizeMetricPicker(sizeMetric: $state.sizeMetric) {
                    if appState.scanStatus == .idle, appState.rootNode != nil {
                        appState.scanStatus = .completed
                    }
                }

                Button {
                    zoomIn?()
                } label: {
                    Label("Zoom In", systemImage: "plus.magnifyingglass")
                }
                .disabled(zoomIn == nil)

                Button {
                    zoomOut?()
                } label: {
                    Label("Zoom Out", systemImage: "minus.magnifyingglass")
                }
                .disabled(zoomOut == nil)

                Button {
                    resetZoom?()
                } label: {
                    Label("Reset Zoom", systemImage: "1.magnifyingglass")
                }
                .disabled(resetZoom == nil)

                Button {
                    // On macOS 27, animating the inspector beside the treemap's .contextMenu
                    // loops AppKit's constraint pass until it throws. Toggle without animation.
                    withTransaction(\.disablesAnimations, true) { appState.showInspector.toggle() }
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                }
            }

            ToolbarItem(placement: .navigation) {
                if isWelcomeOverData || appState.treemapRoot?.parent != nil {
                    Button {
                        if isWelcomeOverData { showTreemap() } else { appState.navigateUp() }
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                }
            }
        }
        .onAppear {
            if coordinator == nil {
                coordinator = ScanCoordinator(appState: appState)
            }
        }
        .focusedSceneValue(\.openFolderAction, {
            openFolder()
        })
    }

    /// The welcome screen is showing while a scanned tree is still loaded.
    private var isWelcomeOverData: Bool {
        appState.scanStatus == .idle && appState.rootNode != nil
    }

    private func showTreemap() {
        appState.scanStatus = .completed
    }

    private func selectAndScan() {
        coordinator?.cancel()
        appState.scanStatus = .idle
    }

    private func openFolder() {
        if let path = FolderPicker.chooseFolder() {
            coordinator?.startScan(path: path)
        }
    }
}

// MARK: - Size Metric Picker

struct SizeMetricPicker: View {
    @Binding var sizeMetric: SizeMetric
    var onTap: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(SizeMetric.allCases, id: \.self) { metric in
                Button {
                    sizeMetric = metric
                    onTap()
                } label: {
                    Text(metric.rawValue)
                        .font(.body)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(metric.rawValue)
                .accessibilityAddTraits(sizeMetric == metric ? .isSelected : [])
                .background(sizeMetric == metric ? Color.accentColor.opacity(0.2) : Color.clear)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
    }
}

// MARK: - Breadcrumb Bar

struct BreadcrumbBar: View {
    let breadcrumbs: [FileNode]
    let onNavigate: (FileNode) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(breadcrumbs.enumerated()), id: \.element.id) { index, node in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    Button {
                        onNavigate(node)
                    } label: {
                        Text(node.name)
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(index == breadcrumbs.count - 1 ? .primary : .secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }
}

// MARK: - Focused Value for Menu Commands

struct OpenFolderActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct ZoomInActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct ZoomOutActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct ResetZoomActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var openFolderAction: (() -> Void)? {
        get { self[OpenFolderActionKey.self] }
        set { self[OpenFolderActionKey.self] = newValue }
    }

    var zoomInAction: (() -> Void)? {
        get { self[ZoomInActionKey.self] }
        set { self[ZoomInActionKey.self] = newValue }
    }

    var zoomOutAction: (() -> Void)? {
        get { self[ZoomOutActionKey.self] }
        set { self[ZoomOutActionKey.self] = newValue }
    }

    var resetZoomAction: (() -> Void)? {
        get { self[ResetZoomActionKey.self] }
        set { self[ResetZoomActionKey.self] = newValue }
    }
}

// MARK: - Empty State

/// A column with nothing to show, as quiet as a line of secondary text: a small icon, the title
/// at body size, and a caption.
private struct EmptyState: View {
    let title: String, systemImage: String, description: String

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage).font(.title3)
            Text(title)
            Text(description).font(.caption).foregroundStyle(.tertiary)
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
