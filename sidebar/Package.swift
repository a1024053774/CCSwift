// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SessionTree",
    platforms: [.macOS(.v14)],
    targets: [
        // Web holds the panel's page; scripts/build-app.sh copies it into the app.
        .executableTarget(name: "SessionTree", path: "Sources/SessionTree", exclude: ["Web"])
    ]
)
