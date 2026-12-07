/// Signing and sync identity values are protocol data, never translated display labels.
enum SSHCloudEnvironment: String, Sendable {
    case development = "Development"
    case production = "Production"

    static func forMacBundleID(_ bundleID: String?) -> Self? {
        switch bundleID {
        case "io.mamahuhu.ion.debug": .development
        case "io.mamahuhu.ion": .production
        default: nil
        }
    }
}
