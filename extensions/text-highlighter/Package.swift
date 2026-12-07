// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IonTextHighlighter",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "ion-text-highlighter", targets: ["IonTextHighlighter"])],
    dependencies: [.package(path: ".upstream/SwiftHighlight")],
    targets: [
        .target(name: "IonHighlighterCore", dependencies: [.product(name: "SwiftHighlight", package: "SwiftHighlight")]),
        .executableTarget(name: "IonTextHighlighter", dependencies: ["IonHighlighterCore"]),
        .testTarget(name: "IonHighlighterCoreTests", dependencies: ["IonHighlighterCore"])
    ],
    swiftLanguageModes: [.v6]
)
