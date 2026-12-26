// swift-tools-version: 6.4
// SPDX-FileCopyrightText: 2026 PangMo5 and contributors
// SPDX-License-Identifier: AGPL-3.0-only

import PackageDescription

let macOSDeploymentTarget = "27.0"
let macOSSDKVersion = "27.3"
let swiftSettings: [SwiftSetting] = [.defaultIsolation(nil)]

/// Record the pinned SDK independently of the linker's inherited SDKROOT.
let linkerSettings: [LinkerSetting] = [.unsafeFlags([
  "-Xlinker",
  "-platform_version",
  "-Xlinker",
  "macos",
  "-Xlinker",
  macOSDeploymentTarget,
  "-Xlinker",
  macOSSDKVersion,
])]

let serialization: [Target.Dependency] = [
  .product(name: "Serialization", package: "swift-serialization"),
  .product(name: "SerializationJSON", package: "swift-serialization"),
]

let package = Package(
  name: "tatara.nvim",
  platforms: [.macOS(macOSDeploymentTarget)],
  products: [.executable(name: "tatara", targets: ["TataraCLI"])],
  dependencies: [
    .package(url: "https://github.com/swiftlang/swift-serialization.git", .upToNextMinor(from: "0.1.2")),
    .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2"),
    .package(url: "https://github.com/swiftlang/swift-subprocess", from: "1.0.3"),
    .package(url: "https://github.com/pointfreeco/sqlite-data", from: "1.13.0"),
  ],
  targets: [
    .binaryTarget(name: "TataraFFF", path: "ThirdParty/FFFBridge/TataraFFF.xcframework"),
    .target(
      name: "TataraCore",
      dependencies: serialization + ["TataraFFF"],
      path: "TataraCore/Sources",
      swiftSettings: swiftSettings,
    ),
    .target(
      name: "TataraKit",
      dependencies: serialization + ["TataraCore"],
      path: "TataraKit/Sources",
      swiftSettings: swiftSettings,
    ),
    .target(
      name: "TataraSystem",
      dependencies: serialization + ["TataraCore", "TataraKit", .product(name: "Subprocess", package: "swift-subprocess")],
      path: "TataraSystem/Sources",
      swiftSettings: swiftSettings,
    ),
    .target(
      name: "TataraGitHub",
      dependencies: serialization + ["TataraCore", "TataraKit", "TataraSystem"],
      path: "TataraGitHub/Sources",
      swiftSettings: swiftSettings,
    ),
    .target(
      name: "TataraPersistence",
      dependencies: serialization + ["TataraCore", "TataraKit", .product(name: "SQLiteData", package: "sqlite-data")],
      path: "TataraPersistence/Sources",
      swiftSettings: swiftSettings,
    ),
    .target(
      name: "TataraBridge",
      dependencies: serialization + ["TataraCore", "TataraKit", "TataraSystem", "TataraGitHub", "TataraPersistence"],
      path: "TataraBridge/Sources",
      swiftSettings: swiftSettings,
    ),
    .executableTarget(
      name: "TataraCLI",
      dependencies: [
        "TataraBridge",
        "TataraCore",
        "TataraSystem",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ],
      path: "TataraCLI/Sources",
      swiftSettings: swiftSettings,
      linkerSettings: linkerSettings,
    ),
    .testTarget(
      name: "TataraTests",
      dependencies: serialization + [
        "TataraCore",
        "TataraKit",
        "TataraSystem",
        "TataraGitHub",
        "TataraPersistence",
        "TataraBridge",
      ],
      path: "TataraTests/Sources",
      swiftSettings: swiftSettings,
      linkerSettings: linkerSettings,
    ),
  ],
  swiftLanguageModes: [.v6],
)
