// swift-tools-version: 6.2
import PackageDescription

// Clonewell's domain logic, shared by the app and its privileged helper.
// The app and the helper themselves are built by Clonewell.xcodeproj (see project.yml).
//
//   ClonewellCore   Models, the copy engine (scan, plan, copy, safety archive, prune, verify),
//                   schedules, stores, volume inspection and the helper's XPC protocol.
//                   Foundation and Darwin only: no interface code.
//   clonewell-cli   A small command-line front end to the same engine, used by the tests and
//                   for headless acceptance runs on disk images. It is not shipped in the app.
let package = Package(
    name: "Clonewell",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "ClonewellCore", targets: ["ClonewellCore"]),
        .executable(name: "clonewell-cli", targets: ["ClonewellCLI"]),
    ],
    targets: [
        .target(
            name: "ClonewellCore",
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")],
            linkerSettings: [.linkedFramework("DiskArbitration"), .linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "ClonewellCLI",
            dependencies: ["ClonewellCore"]
        ),
        .testTarget(
            name: "ClonewellCoreTests",
            dependencies: ["ClonewellCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
