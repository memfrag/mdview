// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "mdview",
    platforms: [
        .macOS(.v12)
    ],
    targets: [
        .executableTarget(
            name: "mdview",
            path: "Sources",
            resources: [
                .copy("marked.min.js"),
                .copy("highlight.min.js"),
                .copy("github.min.css"),
                .copy("github-dark.min.css")
            ],
            linkerSettings: [
                .linkedFramework("WebKit")
            ]
        )
    ]
)
