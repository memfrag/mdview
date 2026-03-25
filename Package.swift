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
            exclude: [
                "marked.min.js",
                "highlight.min.js",
                "github.min.css",
                "github-dark.min.css"
            ],
            linkerSettings: [
                .linkedFramework("WebKit")
            ]
        )
    ]
)
