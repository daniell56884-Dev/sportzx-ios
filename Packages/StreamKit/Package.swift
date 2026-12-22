// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "StreamKit",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "StreamKit", targets: ["StreamKit"]),
    ],
    targets: [
        .target(name: "StreamKit"),
        .testTarget(name: "StreamKitTests", dependencies: ["StreamKit"],
                    resources: [.copy("Fixtures")]),
    ]
)
