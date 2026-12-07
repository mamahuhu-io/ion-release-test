import AppKit
import SwiftUI

/// Shared AppKit semantic surfaces; system appearance and contrast resolve the colors.
@MainActor
enum AuxiliaryWindowStyle {
    static var contentBackground: Color { Color(nsColor: .windowBackgroundColor) }
    static var groupBackground: Color { Color(nsColor: .controlBackgroundColor) }
    static var fieldBackground: Color { Color(nsColor: .textBackgroundColor) }
    static var separator: Color { Color(nsColor: .separatorColor) }
}

/// Match NavigationSplitView's native sidebar and selection materials in custom columns.
struct AuxiliarySidebarMaterial: NSViewRepresentable {
    var selection = false
    var emphasized = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = selection ? .selection : .sidebar
        view.blendingMode = selection ? .withinWindow : .behindWindow
        view.state = .followsWindowActiveState
        view.isEmphasized = emphasized
    }
}

private struct AuxiliarySurface: ViewModifier {
    let field: Bool
    let cornerRadius: CGFloat
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        content
            .background(field ? AuxiliaryWindowStyle.fieldBackground : AuxiliaryWindowStyle.groupBackground,
                        in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(AuxiliaryWindowStyle.separator, lineWidth: 1 / max(1, displayScale)))
    }
}

extension View {
    func auxiliarySurface(field: Bool = false, cornerRadius: CGFloat = 10) -> some View {
        modifier(AuxiliarySurface(field: field, cornerRadius: cornerRadius))
    }
}

/// Delegate rendering and interaction states to the platform's standard buttons.
struct AuxiliaryActionButtonStyle: PrimitiveButtonStyle {
    let primary: Bool
    var height: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if primary { Button(configuration).buttonStyle(.borderedProminent) } else { Button(configuration).buttonStyle(.bordered) }
        }
        .controlSize(.regular)
        .frame(height: height)
    }
}

/// Updates native appearances without replacing hosting views or operation models.
@MainActor
final class WindowAppearanceCoordinator {
    static let shared = WindowAppearanceCoordinator()

    enum Policy: String { case automatic = "auto", system, light, dark }
    private final class Binding {
        weak var window: NSWindow?
        weak var source: NSWindow?
        let surfaceID: UUID?
        init(_ window: NSWindow, source: NSWindow?, surfaceID: UUID?) {
            self.window = window; self.source = source === window ? nil : source; self.surfaceID = surfaceID
        }
    }

    var terminalWindow: ((UUID) -> NSWindow?)?
    private var policy: Policy = .automatic
    private var applicationAppearance: NSAppearance?
    private let bindings = NSMapTable<NSWindow, Binding>.weakToStrongObjects()
    private var sheetObserver: NSObjectProtocol?

    init(observeSheets: Bool = true) {
        if observeSheets {
            sheetObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self, let window = notification.object as? NSWindow, let parent = window.sheetParent else { return }
                    self.bind(window, source: parent)
                }
            }
        }
    }

    func configure(mode: String?, applicationAppearance: NSAppearance?) {
        policy = mode.flatMap(Policy.init(rawValue:)) ?? .system
        self.applicationAppearance = applicationAppearance
        refresh()
    }

    /// Surface ownership is fixed; becoming key in a different terminal never rebinds a popup.
    func bind(_ window: NSWindow, surfaceID: UUID? = nil, source: NSWindow? = nil) {
        let binding = Binding(window, source: source, surfaceID: surfaceID)
        bindings.setObject(binding, forKey: window)
        apply(binding)
    }

    func refresh() {
        for binding in bindings.objectEnumerator()?.allObjects as? [Binding] ?? [] { apply(binding) }
    }

    private func apply(_ binding: Binding, visited: Set<ObjectIdentifier> = []) {
        guard let window = binding.window, !visited.contains(ObjectIdentifier(window)) else { return }
        let source = binding.surfaceID.flatMap { terminalWindow?($0) } ?? binding.source
        if let source, let parentBinding = bindings.object(forKey: source) {
            apply(parentBinding, visited: visited.union([ObjectIdentifier(window)]))
        }
        let appearance: NSAppearance?
        switch policy {
        case .automatic:
            if let source, source !== window {
                appearance = source.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]).flatMap(NSAppearance.init(named:))
            } else { appearance = applicationAppearance }
        case .light: appearance = NSAppearance(named: .aqua)
        case .dark: appearance = NSAppearance(named: .darkAqua)
        case .system: appearance = nil
        }
        setAppearance(appearance, on: window)
    }

    private func setAppearance(_ appearance: NSAppearance?, on window: NSWindow) {
        if window.appearance?.name != appearance?.name { window.appearance = appearance }
        for sheet in window.sheets { setAppearance(appearance, on: sheet) }
    }

    /// Capture the source before runModal/begin makes the dialog itself the key window.
    static func prepareModal(_ window: NSWindow, surfaceID: UUID? = nil) {
        shared.bind(window, surfaceID: surfaceID, source: surfaceID == nil ? NSApp.keyWindow : nil)
    }

    deinit { if let sheetObserver { NotificationCenter.default.removeObserver(sheetObserver) } }
}

/// Shared chrome for the two configuration windows. This changes window
/// capabilities without replacing their views, models, or appearance bindings.
@MainActor
enum AuxiliaryWindowChrome {
    static let settingsSize = NSSize(width: 860, height: 600)
    static let hostsSize = NSSize(width: 1000, height: 650)

    /// Full-height columns with only the native close control over the sidebar.
    /// Empty background remains draggable when the window caption is hidden.
    static func applyToHostManager(_ window: NSWindow) {
        apply(to: window, contentSize: hostsSize)
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
    }

    static func apply(to window: NSWindow, contentSize: NSSize) {
        window.styleMask.remove([.resizable, .miniaturizable])
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = true
        window.collectionBehavior.remove([.fullScreenPrimary, .fullScreenAuxiliary])
        window.collectionBehavior.insert(.fullScreenNone)
        window.toolbarStyle = .unifiedCompact
        window.isReleasedWhenClosed = false
        for kind in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isEnabled = false
            window.standardWindowButton(kind)?.isHidden = true
        }
        window.contentMinSize = contentSize
        window.contentMaxSize = contentSize
        window.setContentSize(contentSize)
    }
}

/// Operation windows resize their content, while short decision sheets stay compact.
@MainActor
enum SFTPWindowChrome {
    enum Role: CaseIterable { case transfers, synchronization, text, confirmation }

    static func apply(to window: NSWindow, role: Role) {
        let resizable = role != .confirmation
        let minimizable = role == .transfers || role == .text
        let fullScreen = role == .text
        if resizable { window.styleMask.insert(.resizable) } else { window.styleMask.remove(.resizable) }
        if minimizable { window.styleMask.insert(.miniaturizable) } else { window.styleMask.remove(.miniaturizable) }
        window.collectionBehavior.remove([.fullScreenPrimary, .fullScreenAuxiliary, .fullScreenNone])
        window.collectionBehavior.insert(fullScreen ? .fullScreenPrimary : .fullScreenNone)
        for (button, visible) in [(NSWindow.ButtonType.miniaturizeButton, minimizable), (.zoomButton, fullScreen)] {
            window.standardWindowButton(button)?.isEnabled = visible
            window.standardWindowButton(button)?.isHidden = !visible
        }
    }

    static func syncControlsHeight(measured: CGFloat, available: CGFloat) -> CGFloat {
        min(measured, max(150, min(300, available * 0.38)))
    }
}

/// SwiftUI sheets own separate windows; change their capabilities only after attachment.
private struct SFTPFixedSheetChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.configureSheet() }

    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureSheet()
        }

        func configureSheet() {
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window, window.sheetParent != nil else { return }
                SFTPWindowChrome.apply(to: window, role: .confirmation)
            }
        }
    }
}

/// Keep navigation controls visually separate from the grouped SSH commands.
@MainActor
struct AuxiliarySidebarToolbar: ToolbarContent {
    @Binding var visibility: NavigationSplitViewVisibility
    let sidebarName: String

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            toggle.sharedBackgroundVisibility(.hidden)
        } else {
            toggle
        }
    }

    private var toggle: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                withAnimation {
                    visibility = visibility == .detailOnly ? .all : .detailOnly
                }
            } label: {
                Label(actionTitle, systemImage: "sidebar.left")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 14, weight: .regular))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("s", modifiers: [.control, .command])
            .help(actionTitle + " (⌃⌘S)")
            .accessibilityValue(visibility == .detailOnly ? L10n.tr("Collapsed") : L10n.tr("Expanded"))
        }
    }

    private var actionTitle: String {
        (visibility == .detailOnly ? L10n.tr("Show ") : L10n.tr("Hide ")) + sidebarName
    }
}

extension View {
    func fixedSFTPSheetChrome() -> some View {
        background(SFTPFixedSheetChrome().frame(width: 0, height: 0))
    }

    /// NavigationSplitView installs its default toggle in the sidebar column.
    /// Remove it there, rather than on the outer split view or detail column.
    @ViewBuilder
    func removingDefaultSidebarToggle() -> some View {
        if #available(macOS 14.0, *) {
            toolbar(removing: .sidebarToggle)
        } else {
            self
        }
    }
}
