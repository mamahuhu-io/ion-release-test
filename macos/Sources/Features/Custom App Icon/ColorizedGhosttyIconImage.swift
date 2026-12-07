import SwiftUI

#if os(macOS)
/// Observe configuration changes while About is open, including custom -> default.
struct CurrentAppIconView: View {
    @ObservedObject var delegate: AppDelegate
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ghosttyIconImage()
            .resizable()
            .aspectRatio(contentMode: .fit)
            .id(colorScheme)
    }
}
#endif

extension View {
    /// Returns the ghostty icon to use for views.
    func ghosttyIconImage() -> Image {
        #if os(macOS)
        // If we have a specific icon set, then use that
        if let delegate = NSApplication.shared.delegate as? AppDelegate,
           let nsImage = delegate.appIcon {
            return Image(nsImage: nsImage)
        }

        // Use the same image as the application's default Dock tile. The
        // delegate updates it for custom icons and resets it for system icons.
        if let nsImage = NSApp.applicationIconImage {
            return Image(nsImage: nsImage)
        }

        // Ask for this running application's icon, never another installed copy.
        if let icon = NSRunningApplication.current.icon {
            return Image(nsImage: icon)
        }

        #endif

        // Fall back to a static representation
        return Image("AppIconImage")
    }
}
