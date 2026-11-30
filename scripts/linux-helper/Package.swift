// swift-tools-version:5.9
// Manifest used by `scripts/build-linux-helper.sh`, which copies the daemon
// sources (plus the shared protocol / replay / program-status folders) into a
// staging directory next to this file. One module, like the Xcode target.
import PackageDescription

let package = Package(
    name: "treemux-helper",
    dependencies: [
        // `CryptoKit` is Apple-only; on Linux the same API comes from swift-crypto.
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "treemux-helper",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
            ],
            path: "Sources/treemux-helper"
        ),
    ]
)
