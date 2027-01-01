// swift-tools-version: 5.9
import PackageDescription

// The iOS mpv plugin already loads a different FFmpeg ABI. Keep the muxer's
// FFmpeg and libdovi in one separate Mach-O image with two-level binding.
let package = Package(
    name: "JellumeDolbyMux",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "JellumeDolbyMux", type: .dynamic, targets: ["JellumeDolbyMux"]),
    ],
    dependencies: [
        .package(url: "https://github.com/mpvkit/MPVKit.git", exact: "1.0.0"),
    ],
    targets: [
        .target(
            name: "JellumeDolbyMux",
            dependencies: [.product(name: "MPVKit", package: "MPVKit")],
            path: "DolbyMux"
        ),
    ]
)
