import Foundation
// swift-tools-version: 6.0
import PackageDescription

let plugin = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testing: [SwiftSetting] =
  FileManager.default.fileExists(atPath: plugin)
  ? [
    .unsafeFlags(["-Xfrontend", "-plugin-path", "-Xfrontend", plugin])
  ] : []
let package = Package(
  name: "DiskScope", platforms: [.macOS(.v14)],
  targets: [
    .target(name: "DarwinWalk"),
    .target(name: "ScanCore", dependencies: ["DarwinWalk"]),
    .executableTarget(name: "DiskScope", dependencies: ["ScanCore"]),
    .executableTarget(name: "ScanBench", dependencies: ["ScanCore"]),
    .testTarget(
      name: "ScanCoreTests", dependencies: ["ScanCore", "DarwinWalk"], swiftSettings: testing),
  ])
