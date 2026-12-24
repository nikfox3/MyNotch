// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "MyNotch", platforms: [.macOS(.v14)],
  targets: [.executableTarget(name: "MyNotch", path: "Sources/MyNotch")])
