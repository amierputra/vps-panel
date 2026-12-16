// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "VPSPanel",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/ajaxjiang96/lucide-swift.git", from: "0.9.48"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0"),
    ],
    targets: [
        .target(name: "VPSCore"),
        .executableTarget(
            name: "VPSPanel",
            dependencies: ["VPSCore", .product(name: "LucideSwift", package: "lucide-swift"),
                .product(name: "SwiftTerm", package: "SwiftTerm")]
        ),
        // Xcode-free stand-in for a test target: `swift run selfcheck`.
        .executableTarget(name: "selfcheck", dependencies: ["VPSCore"]),
    ],
    swiftLanguageModes: [.v5]
)
