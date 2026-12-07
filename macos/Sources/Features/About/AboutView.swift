import SwiftUI

struct AboutView: View {
    @Environment(\.openURL) var openURL
    @State private var isShowingOpenSourceLicenses = false

    private let productURL = URL(string: "https://ion.mamahuhu.io")
    private let docsURL = URL(string: "https://ion.mamahuhu.io/docs")

    /// Read the commit from the bundle.
    private var build: String? { Bundle.main.infoDictionary?["CFBundleVersion"] as? String }
    private var commit: String? { Bundle.main.infoDictionary?["GhosttyCommit"] as? String }
    private var version: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }

    private enum VersionConfig {
        case stable(version: String)
        case tip(commit: String?)
        case other(String)
        case none

        init(version: String?) {
            guard let version else { self = .none; return }
            if version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil {
                self = .stable(version: version)
                return
            }
            if version.range(of: #"^[0-9a-f]{7,40}$"#, options: .regularExpression) != nil {
                self = .tip(commit: version)
                return
            }
            self = .other(version)
        }

        var url: URL? {
            switch self {
            case .stable(let version):
                let slug = version.replacingOccurrences(of: ".", with: "-")
                return URL(string: "https://ion.mamahuhu.io/docs/release-notes/\(slug)")
            default:
                return nil
            }
        }
    }

    private var versionConfig: VersionConfig { VersionConfig(version: version) }

    private var copyright: String? { Bundle.main.infoDictionary?["NSHumanReadableCopyright"] as? String }

    // This creates a background style similar to the Apple "About My Mac" Window
    private struct VisualEffectBackground: NSViewRepresentable {
        let material: NSVisualEffectView.Material
        let blendingMode: NSVisualEffectView.BlendingMode
        let isEmphasized: Bool

        init(material: NSVisualEffectView.Material,
             blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
             isEmphasized: Bool = false) {
            self.material = material
            self.blendingMode = blendingMode
            self.isEmphasized = isEmphasized
        }

        func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
            nsView.material = material
            nsView.blendingMode = blendingMode
            nsView.isEmphasized = isEmphasized
        }

        func makeNSView(context: Context) -> NSVisualEffectView {
            let visualEffect = NSVisualEffectView()
            visualEffect.autoresizingMask = [.width, .height]
            return visualEffect
        }
    }

    private var fallbackIcon: some View {
        Image("AppIconImage")
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(height: 128)
    }

    var body: some View {
        VStack(alignment: .center) {
            #if os(macOS)
            if let delegate = NSApp.delegate as? AppDelegate {
                CurrentAppIconView(delegate: delegate)
                    .frame(height: 128)
            } else {
                fallbackIcon
            }
            #else
            fallbackIcon
            #endif

            VStack(alignment: .center, spacing: 32) {
                VStack(alignment: .center, spacing: 8) {
                    Text("Ion")
                        .bold()
                        .font(.title)
                    Text(L10n.tr("Local-first engineering terminal \nfor developers and teams."))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .font(.caption)
                        .tint(.secondary)
                        .opacity(0.8)
                }
                .textSelection(.enabled)

                VStack(spacing: 2) {
                    switch versionConfig {
                    case .stable(let version):
                        PropertyRow(label: L10n.tr("Version"), text: version, url: versionConfig.url)
                    case .tip:
                        PropertyRow(label: L10n.tr("Version"), text: "Tip Release")
                    case .other(let v):
                        PropertyRow(label: L10n.tr("Version"), text: v)
                    case .none:
                        EmptyView()
                    }
                    if let build {
                        PropertyRow(label: L10n.tr("Build"), text: build)
                    }
                    if let commit, commit != "" {
                        PropertyRow(label: L10n.tr("Commit"), text: commit)
                    }
                }
                .frame(maxWidth: .infinity)

                HStack(spacing: 8) {
                    if let url = docsURL {
                        Button(L10n.tr("Docs")) {
                            openURL(url)
                        }
                    }
                    if let url = productURL {
                        Button(L10n.tr("Website")) {
                            openURL(url)
                        }
                    }
                    Button(L10n.tr("Open Source Licenses")) {
                        isShowingOpenSourceLicenses = true
                    }
                }

                if let copy = self.copyright {
                    Text(copy)
                        .font(.caption)
                        .textSelection(.enabled)
                        .tint(.secondary)
                        .opacity(0.8)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.top, 8)
        .padding(32)
        .frame(minWidth: 256)
        .sheet(isPresented: $isShowingOpenSourceLicenses) {
            OpenSourceLicensesView()
        }
        .background(VisualEffectBackground(material: .underWindowBackground).ignoresSafeArea())
    }

    private struct PropertyRow: View {
        private let label: String
        private let text: String
        private let url: URL?

        init(label: String, text: String, url: URL? = nil) {
            self.label = label
            self.text = text
            self.url = url
        }

        @ViewBuilder private var textView: some View {
            Text(text)
                .frame(width: 125, alignment: .leading)
                .padding(.leading, 2)
                .tint(.secondary)
                .opacity(0.8)
                .monospaced()
        }

        var body: some View {
            HStack(spacing: 4) {
                Text(label)
                    .frame(width: 126, alignment: .trailing)
                    .padding(.trailing, 2)
                if let url {
                    Link(destination: url) {
                        textView
                    }
                } else {
                    textView
                }
            }
            .font(.callout)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct OpenSourceLicensesView: View {
    @Environment(\.dismiss) private var dismiss

    private let notices: String = {
        guard let url = Bundle.main.url(
            forResource: "OpenSourceLicenses",
            withExtension: "txt"
        ) else {
            return L10n.tr("The open source notices resource is missing.")
        }

        return (try? String(contentsOf: url, encoding: .utf8))
            ?? L10n.tr("The open source notices resource could not be read.")
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.tr("Open Source Licenses"))
                    .font(.headline)
                Spacer()
                Button(L10n.tr("Done")) {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()

            Divider()

            ScrollView {
                Text(notices)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .textSelection(.enabled)
            }
        }
        .frame(minWidth: 640, minHeight: 480)
    }
}

struct AboutView_Previews: PreviewProvider {
    static var previews: some View {
        AboutView()
    }
}
