// swift-tools-version: 6.2
import PackageDescription

/// Layering (each module only knows the ones above it):
///
///   ProcessKit     Runs command line tools. Foundation only.
///   GitgemModel    What the app knows and can do: repos, branches, changes, actions, settings. No I/O.
///   GitKit         Reads and changes repos through the installed git.
///   AgentKit       Claude Code, Codex, Cursor and OpenCode: models, plans, messages, conflicts, session logs.
///   HubKit         GitHub through the installed gh.
///   SystemKit      Editors, terminals, file watching and what is kept between launches.
///   GitgemCore     The live engine that ties the services to the model.
///   GitgemDesign   Colors, icons, buttons and menus.
///   DiffUI         The diff view, in AppKit.
///   GitgemUI       The windows. The app target is only an entry point.
let base: [SwiftSetting] = [.swiftLanguageMode(.v6)]
let mainActor: [SwiftSetting] = base + [.defaultIsolation(MainActor.self)]

let package = Package(
    name: "GitgemKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "GitgemUI", targets: ["GitgemUI"]),
    ],
    targets: [
        .target(name: "ProcessKit", swiftSettings: base),
        .target(name: "GitgemModel", swiftSettings: base),
        .target(name: "GitKit", dependencies: ["GitgemModel", "ProcessKit"], swiftSettings: base),
        .target(name: "AgentKit", dependencies: ["GitgemModel", "ProcessKit"], swiftSettings: base),
        .target(name: "HubKit", dependencies: ["GitgemModel", "ProcessKit"], swiftSettings: base),
        .target(name: "SystemKit", dependencies: ["GitgemModel", "ProcessKit"], swiftSettings: base),
        .target(name: "GitgemCore", dependencies: ["GitgemModel", "ProcessKit", "GitKit", "AgentKit", "HubKit", "SystemKit"], swiftSettings: base),
        .target(name: "GitgemDesign", dependencies: ["GitgemModel"], swiftSettings: mainActor),
        .target(name: "DiffUI", dependencies: ["GitgemModel", "GitgemDesign"], swiftSettings: mainActor),
        .target(name: "GitgemUI", dependencies: ["GitgemModel", "GitgemCore", "GitgemDesign", "DiffUI"], resources: [.copy("AppIcons")], swiftSettings: mainActor),
        // Photographs every screen with demo data, and drives the real app for tests. Not shipped.
        .executableTarget(name: "GitgemDemo", dependencies: ["GitgemUI", "GitgemCore", "GitgemModel", "GitgemDesign", "SystemKit"], resources: [.copy("Data")], swiftSettings: mainActor),

        .testTarget(name: "ProcessKitTests", dependencies: ["ProcessKit"], swiftSettings: base),
        .testTarget(name: "GitgemModelTests", dependencies: ["GitgemModel"], swiftSettings: base),
        .testTarget(name: "GitKitTests", dependencies: ["GitKit", "GitgemModel", "ProcessKit"], swiftSettings: base),
        .testTarget(name: "AgentKitTests", dependencies: ["AgentKit", "GitgemModel", "ProcessKit"], swiftSettings: base),
        .testTarget(name: "HubKitTests", dependencies: ["HubKit", "GitgemModel", "ProcessKit"], swiftSettings: base),
        .testTarget(name: "SystemKitTests", dependencies: ["SystemKit", "GitgemModel", "ProcessKit"], swiftSettings: base),
        .testTarget(name: "GitgemCoreTests", dependencies: ["GitgemCore", "GitgemModel", "GitKit", "AgentKit", "ProcessKit"], swiftSettings: base),
        .testTarget(name: "DiffUITests", dependencies: ["DiffUI", "GitgemDesign", "GitgemModel"], swiftSettings: mainActor),
        .testTarget(name: "GitgemUITests", dependencies: ["GitgemUI", "GitgemDesign", "GitgemModel"], swiftSettings: mainActor),
    ]
)
