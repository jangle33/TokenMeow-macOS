// swift-tools-version: 6.0
import PackageDescription
import Foundation

// Resolve at build time only. No package resolution or process invocation at runtime.
let prefix = ProcessInfo.processInfo.environment["ZSTD_PREFIX"]
    ?? ["/opt/homebrew/opt/zstd", "/usr/local/opt/zstd", "/usr/local"]
        .first { FileManager.default.fileExists(atPath: $0 + "/lib/libzstd.a") }
guard let prefix else { fatalError("Set ZSTD_PREFIX to the installation containing include/zstd.h and lib/libzstd.a") }

let package = Package(
    name: "TokenMeow",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TokenMeowCore", targets: ["TokenMeowCore"]),
        .executable(name: "TokenMeow", targets: ["TokenMeow"])
    ],
    targets: [
        .target(name: "CUsage",
                cSettings: [.unsafeFlags(["-I", prefix + "/include"])],
                linkerSettings: [.linkedLibrary("sqlite3"), .unsafeFlags(["-Xlinker", prefix + "/lib/libzstd.a"])]),
        .target(name: "TokenMeowCore", dependencies: ["CUsage"]),
        .executableTarget(name: "TokenMeow", dependencies: ["TokenMeowCore"]),
        .testTarget(name: "TokenMeowCoreTests", dependencies: ["TokenMeowCore", "CUsage"]),
        .testTarget(name: "TokenMeowTests", dependencies: ["TokenMeow", "TokenMeowCore"])
    ]
)
