import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @State private var coordinator: ScanCoordinator?
    /// The scanned volume's usage for the status bar.
    @State private var volumeSummary = ""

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
                                isBusy: appState.busyID != nil,
                                volumeSummary: volumeSummary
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
                // Esc selects the folder the treemap shows, which clears the selection ring and dimming.
                appState.selectedNode = root
            }
        }
        .toolbar { toolbar }
        // Read again after each scan, rescan or trash, so the free space doesn't go stale.
        .task(id: VolumeSummaryKey(root: appState.rootNode.map(ObjectIdentifier.init), version: appState.treeVersion)) {
            let path = appState.rootNode?.path
            volumeSummary = await Task.detached { path.map(Self.volumeSummary) ?? "" }.value
        }
        .onAppear {
            if coordinator == nil {
                coordinator = ScanCoordinator(appState: appState)
            }
        }
        .background {
            // ⌘= beside the View menu's ⌘+, which AppKit matches only with Shift held.
            Button("", action: appState.moreDetail)
                .keyboardShortcut("=")
                .disabled(!appState.canMoreDetail)
                .hidden()
        }
        .focusedSceneValue(\.openFolderAction, openFolder)
        .focusedSceneValue(\.rescanAction, canRescan ? { rescan(everything: $0) } : nil)
    }

    private struct VolumeSummaryKey: Equatable {
        let root: ObjectIdentifier?
        let version: Int
    }

    /// "Macintosh HD · 782 GB used · 81.9 GB free" for the volume holding `path`.
    nonisolated private static func volumeSummary(for path: String) -> String {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys),
              let name = values.volumeName, let total = values.volumeTotalCapacity,
              let free = values.volumeAvailableCapacityForImportantUsage else { return "" }
        let used = ByteFormatter.string(from: Int64(total) - free)
        return "\(name) · \(used) used · \(ByteFormatter.string(from: free)) free"
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        // Always there, only disabled, and Rescan's tooltip never changes: adding, removing or
        // retitling an item lays the whole toolbar out again on every navigation.
        ToolbarItem(placement: .navigation) {
            Button("Back", systemImage: "chevron.left") {
                if isWelcomeOverData { showTreemap() } else { appState.navigateUp() }
            }
            .help("Back")
            .disabled(!isWelcomeOverData && (!appState.hasTree || appState.treemapRoot?.parent == nil))
        }

        ToolbarItem(placement: .navigation) {
            Menu {
                Button("Open Folder...") { openFolder() }
            } label: {
                Label("New Scan", systemImage: "internaldrive")
            } primaryAction: {
                selectAndScan()
            }
            .help("Choose a drive or folder to scan")
        }

        ToolbarItem(placement: .navigation) {
            Button("Rescan", systemImage: "arrow.clockwise") {
                rescan(everything: NSEvent.modifierFlags.contains(.option))
            }
            .help("Rescan the shown folder (⌥ for everything)")
            .disabled(!canRescan)
        }

        ToolbarItem(placement: .primaryAction) {
            ControlGroup {
                Button("Less Detail", systemImage: "minus") { appState.lessDetail() }
                    .help("Less Detail")
                    .disabled(!appState.canLessDetail)
                Button("More Detail", systemImage: "plus") { appState.moreDetail() }
                    .help("More Detail")
                    .disabled(!appState.canMoreDetail)
            } label: {
                Label("Detail", systemImage: "square.grid.3x3")
            }
        }

        ToolbarItem(placement: .primaryAction) {
            Picker("Color", selection: Bindable(appState).colorMode) {
                Label("Color by Type", systemImage: "square.grid.2x2").help("Color by Type").tag(TreemapColorMode.type)
                Label("Color by Folder", systemImage: "folder").help("Color by Folder").tag(TreemapColorMode.folder)
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .disabled(!appState.hasTree)
        }

        ToolbarItem(placement: .primaryAction) {
            Toggle("Show Folders", systemImage: "rectangle.3.group", isOn: Bindable(appState).showsFolders)
                .help("Show Folders")
                .disabled(!appState.hasTree)
        }

        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("Size", selection: Bindable(appState).sizeMetric) {
                    ForEach(SizeMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Label(appState.sizeMetric.rawValue, systemImage: appState.sizeMetric.systemImage)
            }
            .help("Size Metric: \(appState.sizeMetric.rawValue)")
            .accessibilityLabel("Size Metric")
            .accessibilityValue(appState.sizeMetric.rawValue)
            .disabled(!appState.hasTree)
        }

        ToolbarItem(placement: .primaryAction) {
            Button("Inspector", systemImage: "sidebar.right", action: appState.toggleInspector)
                .help(appState.showInspector ? "Hide Inspector" : "Show Inspector")
        }
    }

    private var canRescan: Bool {
        appState.scanStatus == .completed && appState.busyID == nil
    }

    /// Rescans the folder the treemap shows, or the whole scan when it shows the root or `everything` is set.
    private func rescan(everything: Bool) {
        guard let root = appState.rootNode, let shown = appState.treemapRoot else { return }
        if everything || shown === root {
            coordinator?.startScan(path: root.path)
        } else {
            coordinator?.rescan(shown)
        }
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

                    let isLast = index == breadcrumbs.count - 1
                    Button {
                        onNavigate(node)
                    } label: {
                        Text(node.displayName)
                            .font(.caption)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .foregroundStyle(isLast ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .background(isLast ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.quaternary),
                                        in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(node.path)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .background(.bar)
    }
}

// MARK: - Focused Values for Menu Commands

struct OpenFolderActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct ResetZoomActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct RescanActionKey: FocusedValueKey {
    typealias Value = (_ everything: Bool) -> Void
}

extension FocusedValues {
    var openFolderAction: (() -> Void)? {
        get { self[OpenFolderActionKey.self] }
        set { self[OpenFolderActionKey.self] = newValue }
    }

    var resetZoomAction: (() -> Void)? {
        get { self[ResetZoomActionKey.self] }
        set { self[ResetZoomActionKey.self] = newValue }
    }

    /// Rescans the front window's shown folder, or everything when passed `true`.
    var rescanAction: ((_ everything: Bool) -> Void)? {
        get { self[RescanActionKey.self] }
        set { self[RescanActionKey.self] = newValue }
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
