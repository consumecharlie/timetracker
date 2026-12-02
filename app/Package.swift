// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TimeTracker",
    platforms: [.macOS(.v14)],
    targets: [
        // Recording, timeline, ClickUp, Claude, matching. No UI.
        .target(name: "TimeTrackerCore", path: "Sources/TimeTrackerCore"),
        // The menu bar app.
        .executableTarget(name: "TimeTracker", dependencies: ["TimeTrackerCore"], path: "Sources/TimeTracker"),
        // Self-checks for the core logic (runs without Xcode: `swift run tt-selftest`).
        .executableTarget(name: "tt-selftest", dependencies: ["TimeTrackerCore"], path: "Sources/tt-selftest"),
    ]
)
