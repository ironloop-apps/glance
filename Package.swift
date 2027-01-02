// swift-tools-version:5.9
// Runs the logic tests on a desktop with `swift test`. The app itself is built from project.yml.
import PackageDescription

let package = Package(
    name: "Glance",
    targets: [
        .target(name: "Glance", path: ".",
                exclude: ["Tests", "UITests", "ShareExtension", "Soak", "docs", "scripts", "README.md", "project.yml",
                          "Shared/BuyAnswerView.swift"],
                sources: ["Shared", "Sources/Findings.swift", "Sources/ServicesStore.swift", "Sources/ActionsStore.swift",
                          "Sources/AIStore.swift", "Sources/BackgroundStore.swift", "Sources/CheckupStore.swift",
                          "Sources/BookPoolStore.swift", "Sources/ProblemStore.swift", "Sources/AskStore.swift",
                          "Sources/HistoryStore.swift", "Sources/Route.swift", "Sources/SampleData.swift",
                          "Sources/SampleServer.swift", "Sources/SamplePhoto.swift"]),
        .testTarget(name: "GlanceTests", dependencies: ["Glance"], path: "Tests"),
    ]
)

#if os(Linux)
package.products.append(.executable(name: "GlanceSoak", targets: ["GlanceSoak"]))
package.targets[0].swiftSettings = [.unsafeFlags(["-enable-testing", "-Onone"], .when(configuration: .release))]
package.targets.append(.executableTarget(name: "GlanceSoak", dependencies: ["Glance"], path: "Soak/Run"))
#endif
