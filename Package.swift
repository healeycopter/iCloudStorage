// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "iCloudSpaceFinder",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "iCloudSpaceFinder",
            path: "iCloudSpaceFinder"
        ),
        .testTarget(
            name: "iCloudSpaceFinderTests",
            dependencies: ["iCloudSpaceFinder"],
            path: "Tests/iCloudSpaceFinderTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
