// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CCSwiftSidebar",
    platforms: [.macOS(.v14)],
    targets: [
        // What can be checked without a screen: reading sessions, what needs the person, window fit.
        .target(name: "SidebarCore"),
        // Web holds the panel's page; scripts/bundle-macos.sh copies it into the app.
        .executableTarget(name: "CCSwiftSidebar", dependencies: ["SidebarCore"], exclude: ["Web"]),
        .testTarget(name: "SidebarCoreTests", dependencies: ["SidebarCore"]),
    ]
)
