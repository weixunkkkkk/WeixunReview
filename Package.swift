// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "WeixunReview",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ReviewCore"),
        .executableTarget(name: "WeixunReview", dependencies: ["ReviewCore"], exclude: ["Resources"]),
        .executableTarget(name: "ReviewCoreTests", dependencies: ["ReviewCore"], path:"Tests/ReviewCoreTests")
    ]
)
