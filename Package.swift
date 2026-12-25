// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AgentIsland",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "AgentIsland"),
        // The hook helper: Darwin only, so it starts fast. It shares no code with the app.
        .executableTarget(name: "agent-island-hook"),
        // The power helper: the only part that runs as root. It shares no code with the app.
        .executableTarget(name: "agent-island-power"),
        .testTarget(name: "AgentIslandTests", dependencies: ["AgentIsland", "agent-island-hook", "agent-island-power"]),
    ]
)
