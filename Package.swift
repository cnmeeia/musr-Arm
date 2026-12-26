// swift-tools-version: 6.2
// xtool build (Linux, no Xcode). TailScope.xcodeproj / project.yml stay for Xcode/XcodeGen on a Mac.
import PackageDescription

let package = Package(
    name: "TailScope",
    platforms: [.iOS(.v26)],
    products: [.library(name: "TailScope", targets: ["TailScope"])],
    targets: [
        .target(
            name: "TailScope",
            path: "TailScope",
            exclude: ["Assets.xcassets"], // 图标走 xtool.yml 的 iconPath（Linux 无 actool 全量目录编译）
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
