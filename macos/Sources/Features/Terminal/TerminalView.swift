import SwiftUI
import Combine
import GhosttyKit
import os

/// This delegate is notified of actions and property changes regarding the terminal view. This
/// delegate is optional and can be used by a TerminalView caller to react to changes such as
/// titles being set, cell sizes being changed, etc.
protocol TerminalViewDelegate: AnyObject {
    /// Called when the currently focused surface changed. This can be nil.
    func focusedSurfaceDidChange(to: Ghostty.SurfaceView?)

    /// The URL of the pwd should change.
    func pwdDidChange(to: URL?)

    /// The cell size changed.
    func cellSizeDidChange(to: NSSize)

    /// Perform an action. At the time of writing this is only triggered by the command palette.
    func performAction(_ action: String, on: Ghostty.SurfaceView)

    /// A split tree operation
    func performSplitAction(_ action: TerminalSplitOperation)
}

/// The view model is a required implementation for TerminalView callers. This contains
/// the main state between the TerminalView caller and SwiftUI. This abstraction is what
/// allows AppKit to own most of the data in SwiftUI.
protocol TerminalViewModel: ObservableObject {
    /// The tree of terminal surfaces (splits) within the view. This is mutated by TerminalView
    /// and children. This should be @Published.
    var surfaceTree: SplitTree<Ghostty.SurfaceView> { get set }

    /// The command palette state.
    var commandPaletteIsShowing: Bool { get set }

    /// Visibility of the remote files panel, shared with AppKit menu actions.
    var remoteFilesVisible: Bool { get set }
    var remoteFilesSurface: Ghostty.SurfaceView? { get }
    var remoteFilesTerminalLabel: String? { get }
    var remoteFilesTransferScope: SFTPTabTransferScope { get }
    func toggleRemoteFiles(_ sender: Any?)
    var remoteFilesPanelWidth: Double { get set }
    var remoteFilesUsesTitlebarControls: Bool { get }
    func rememberRemoteFilesPanelWidth(_ width: Double)

    /// The update overlay should be visible.
    var updateOverlayIsVisible: Bool { get }
}

/// The main terminal view. This terminal view supports splits.
struct TerminalView<ViewModel: TerminalViewModel>: View {
    @ObservedObject var ghostty: Ghostty.App

    // The required view model
    @ObservedObject var viewModel: ViewModel

    // An optional delegate to receive information about terminal changes.
    weak var delegate: (any TerminalViewDelegate)?

    /// The most recently focused surface, equal to `focusedSurface` when it is non-nil.
    private var lastFocusedSurface: Weak<Ghostty.SurfaceView>? {
        viewModel.remoteFilesSurface.map { Weak($0) }
    }
    @ObservedObject private var sshSessions = SSHSessionManager.shared
    @StateObject private var fileBrowsers = SFTPBrowserStore()
    @ObservedObject private var fileTasks = SFTPTransferQueue.shared
    @State private var filePanelWidth = 380.0
    @State private var filePanelDragStart: Double?

    private var sshSession: SSHSession? {
        guard let surface = lastFocusedSurface?.value else { return nil }
        return sshSessions.session(for: surface.id)
    }

    // This seems like a crutch after switching from SwiftUI to AppKit lifecycle.
    @FocusState private var focused: Bool

    private var fileToolbar: SFTPToolbarPresentation {
        SFTPToolbarPresentation(surfaceIDs: Set(viewModel.surfaceTree.map(\.id)),
            sessions: sshSessions.sessions, jobs: fileTasks.jobs, batches: fileTasks.batches,
            panelVisible: viewModel.remoteFilesVisible, selectedSurfaceID: lastFocusedSurface?.value?.id)
    }

    private var remoteFilesToolbar: some View {
        SFTPTerminalToolbarView(presentation: fileToolbar, showTransfers: {
            SFTPTransferWindowController.show(queue: fileTasks, session: nil, tabScope: viewModel.remoteFilesTransferScope)
        }, toggleFiles: { viewModel.toggleRemoteFiles(nil) })
    }

    // Various state values sent back up from the currently focused terminals.
    @FocusedValue(\.ghosttySurfaceView) private var focusedSurface
    @FocusedValue(\.ghosttySurfacePwd) private var surfacePwd
    @FocusedValue(\.ghosttySurfaceCellSize) private var cellSize

    // The pwd of the focused surface as a URL
    private var pwdURL: URL? {
        guard let surfacePwd, surfacePwd != "" else { return nil }
        return URL(fileURLWithPath: surfacePwd)
    }

    private var terminalContent: some View {
        TerminalSplitTreeView(
            tree: viewModel.surfaceTree,
            action: { delegate?.performSplitAction($0) })
        .environmentObject(ghostty)
        .ghosttyLastFocusedSurface(lastFocusedSurface)
        .focused($focused)
        .onAppear { self.focused = true }
        .onChange(of: focusedSurface) { newValue in
            // We want to keep track of our last focused surface so even if
            // we lose focus we keep this set to the last non-nil value.
            if newValue != nil {
                self.delegate?.focusedSurfaceDidChange(to: newValue)
            }
        }
        .onChange(of: pwdURL) { newValue in
            self.delegate?.pwdDidChange(to: newValue)
        }
        .onChange(of: cellSize) { newValue in
            guard let size = newValue else { return }
            self.delegate?.cellSizeDidChange(to: size)
        }
        .frame(idealWidth: lastFocusedSurface?.value?.initialSize?.width,
               idealHeight: lastFocusedSurface?.value?.initialSize?.height)
    }

    private var remotePanel: some View {
        Group {
            if let session = sshSession {
                SFTPBrowserView(model: fileBrowsers.model(for: session), terminalLabel: viewModel.remoteFilesTerminalLabel, close: { viewModel.toggleRemoteFiles(nil) })
                    .id(session.id)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(L10n.tr("Remote files")).font(.headline)
                        Spacer()
                        Button { viewModel.toggleRemoteFiles(nil) } label: { Image(systemName: "sidebar.right") }
                            .help(L10n.tr("Hide remote files (⌘⇧B)")).accessibilityLabel(L10n.tr("Hide remote files"))
                    }
                    if let label = viewModel.remoteFilesTerminalLabel {
                        Text(label).font(.caption).foregroundColor(.secondary)
                    }
                    Text(L10n.tr("The selected terminal has no SSH connection. Select an SSH terminal to browse its files."))
                        .font(.callout).foregroundColor(.secondary)
                    Spacer(minLength: 0)
                }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
    }

    var body: some View {
        switch ghostty.readiness {
        case .loading:
            Text(L10n.tr("Loading"))
        case .error:
            ErrorView()
        case .ready:
            ZStack {
                VStack(spacing: 0) {
                    // If we're running in debug mode we show a warning so that users
                    // know that performance will be degraded.
                    if Ghostty.info.mode == GHOSTTY_BUILD_MODE_DEBUG || Ghostty.info.mode == GHOSTTY_BUILD_MODE_RELEASE_SAFE {
                        DebugBuildWarningView()
                    }

                    GeometryReader { geometry in
                        let stacked = SFTPPanelLayout.stacked(available: geometry.size.width)
                        let panelWidth = SFTPPanelLayout.width(preferred: filePanelWidth, available: geometry.size.width)
                        let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                        layout {
                            terminalContent.frame(maxWidth: .infinity, maxHeight: .infinity)
                            if viewModel.remoteFilesVisible {
                                Color(nsColor: .windowBackgroundColor)
                                    .frame(width: stacked ? nil : 8, height: stacked ? 1 : nil)
                                    .overlay(alignment: stacked ? .center : .leading) {
                                        Rectangle().fill(Color(nsColor: .separatorColor))
                                            .frame(width: stacked ? nil : 1, height: stacked ? 1 : nil)
                                    }
                                    .contentShape(Rectangle())
                                    .onHover { inside in
                                        guard !stacked else { return }
                                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                                    }
                                    .gesture(DragGesture(coordinateSpace: .global)
                                        .onChanged { value in
                                            guard !stacked else { return }
                                            if filePanelDragStart == nil { filePanelDragStart = panelWidth }
                                            filePanelWidth = SFTPPanelLayout.width(
                                                preferred: (filePanelDragStart ?? panelWidth) - value.translation.width,
                                                available: geometry.size.width)
                                        }
                                        .onEnded { _ in
                                            filePanelDragStart = nil
                                            viewModel.rememberRemoteFilesPanelWidth(filePanelWidth)
                                        })
                                    .onTapGesture(count: 2) {
                                        filePanelWidth = 380
                                        viewModel.rememberRemoteFilesPanelWidth(filePanelWidth)
                                    }
                                    .help(L10n.tr("Drag to resize the remote files panel."))
                                    .accessibilityLabel(L10n.tr("Remote files panel width"))
                                    .accessibilityAdjustableAction { direction in
                                        filePanelWidth += direction == .increment ? 20 : -20
                                        filePanelWidth = SFTPPanelLayout.width(preferred: filePanelWidth, available: geometry.size.width)
                                        viewModel.rememberRemoteFilesPanelWidth(filePanelWidth)
                                    }
                                remotePanel
                                    .frame(width: stacked ? nil : panelWidth)
                                    .frame(maxHeight: stacked ? geometry.size.height * 0.65 : .infinity)
                            }
                        }
                    }
                }
                // Ignore safe area to extend up in to the titlebar region if we have the "hidden" titlebar style
                .ignoresSafeArea(.container, edges: ghostty.config.macosTitlebarStyle == .hidden ? .top : [])

                if let surfaceView = lastFocusedSurface?.value {
                    TerminalCommandPaletteView(
                        surfaceView: surfaceView,
                        isPresented: $viewModel.commandPaletteIsShowing,
                        ghosttyConfig: ghostty.config,
                        updateViewModel: (NSApp.delegate as? AppDelegate)?.updateViewModel) { action in
                        self.delegate?.performAction(action, on: surfaceView)
                    }
                }

                // Show update information above all else.
                if viewModel.updateOverlayIsVisible {
                    UpdateOverlay()
                }
            }
            .frame(maxWidth: .greatestFiniteMagnitude, maxHeight: .greatestFiniteMagnitude)
            .overlay(alignment: .topTrailing) {
                if !viewModel.remoteFilesUsesTitlebarControls && !viewModel.remoteFilesVisible {
                    remoteFilesToolbar.padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .padding(6)
                }
            }
            .onAppear { filePanelWidth = viewModel.remoteFilesPanelWidth }
            .onChange(of: viewModel.remoteFilesPanelWidth) { filePanelWidth = $0 }
            .onReceive(lastFocusedSurface?.value?.$remoteDirectoryReport.eraseToAnyPublisher() ??
                       Empty<SFTPDirectoryReport?, Never>().eraseToAnyPublisher()) { report in
                guard let session = sshSession, let report, report.sessionID == session.id else { return }
                fileBrowsers.model(for: session).receiveTerminalDirectory(report)
            }
            .onChange(of: sshSessions.sessions) { fileBrowsers.reconcile($0) }
            .onChange(of: viewModel.remoteFilesVisible) { visible in
                if !visible { fileBrowsers.suspendBrowsing() }
            }
            .onDisappear { fileBrowsers.suspendBrowsing() }
        }
    }
}

private struct UpdateOverlay: View {
    var body: some View {
        if let appDelegate = NSApp.delegate as? AppDelegate {
            VStack {
                Spacer()

                HStack {
                    Spacer()
                    UpdatePill(model: appDelegate.updateViewModel)
                        .padding(.bottom, 9)
                        .padding(.trailing, 9)
                }
            }
        }
    }
}

struct DebugBuildWarningView: View {
    @State private var isPopover = false

    var body: some View {
        HStack {
            Spacer()

            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.yellow)

            Text(L10n.tr("You're running a debug build of Ion! Performance will be degraded."))
                .padding(.all, 8)
                .popover(isPresented: $isPopover, arrowEdge: .bottom) {
                    Text("""
                    Debug builds of Ghostty are very slow and you may experience
                    performance problems. Debug builds are only recommended during
                    development.
                    """)
                    .padding(.all)
                }

            Spacer()
        }
        .background(Color(.windowBackgroundColor))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.tr("Debug build warning"))
        .accessibilityValue(L10n.tr("Debug builds of Ion are very slow and you may experience performance problems. Debug builds are only recommended during development."))
        .accessibilityAddTraits(.isStaticText)
        .onTapGesture {
            isPopover = true
        }
    }
}
