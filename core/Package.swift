// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SmartPrompterCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "SmartPrompterCore", targets: ["SmartPrompterCore"])
    ],
    targets: [
        .target(name: "SmartPrompterCore"),
        .testTarget(name: "SmartPrompterCoreTests", dependencies: ["SmartPrompterCore"]),
    ]
)
