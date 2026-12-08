// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "TrafficLab",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "TrafficLab", targets: ["TrafficLab"])],
    targets: [
        .executableTarget(
            name: "TrafficLab", path: ".",
            exclude: ["docs", "schemas", "examples", "scripts", "README.md", "README.ko.md", "SECURITY.md", "reference/tests", "reference/requirements-validation.lock", "reference/__pycache__", "Tests", "TrafficLab.app"],
            sources: ["App"],
            resources: [.process("Localization"), .copy("reference/trafficlab"), .copy("reference/probe_addon.py"), .copy("reference/desktop_addon.py"), .copy("reference/mcp_server.py"), .copy("reference/mcp_pair_check.py"), .copy("reference/chrome_mcp.py"), .copy("reference/public_suffix_list.dat"), .copy("reference/public_suffix_list.ABOUT"), .copy("reference/mpl-2.0.LICENSE")]
        ),
        .testTarget(name: "TrafficLabTests", dependencies: ["TrafficLab"], path: "Tests")
    ],
    swiftLanguageVersions: [.v5]
)
