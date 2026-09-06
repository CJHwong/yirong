// swift-tools-version:5.9
import PackageDescription

let ortLib = "Vendor/onnxruntime/lib"
// The dylib sits in the source tree during development. Binaries land at
// different depths (.build/<triple>/<config>/ for executables, one .xctest
// bundle deeper for tests), so both layouts get an rpath. A shipped .app
// instead carries the dylib in Contents/Frameworks.
let ortLinker: [LinkerSetting] = [
    .unsafeFlags([
        "-L\(ortLib)", "-lonnxruntime",
        "-Xlinker", "-rpath", "-Xlinker", "@loader_path/../../../\(ortLib)",
        "-Xlinker", "-rpath", "-Xlinker", "@loader_path/../../../../../../\(ortLib)",
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
    ])
]

let package = Package(
    name: "Yirong",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Used to pin dynamic input shapes in downloaded models. A partial ONNX
        // schema is enough: unknown fields round-trip untouched.
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.28.0"),
    ],
    targets: [
        .systemLibrary(name: "COnnxRuntime", path: "Sources/COnnxRuntime"),
        .target(
            name: "FaceSwapKit",
            dependencies: [
                "COnnxRuntime",
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            path: "Sources/FaceSwapKit",
            linkerSettings: ortLinker
        ),
        .testTarget(
            name: "FaceSwapKitTests",
            dependencies: ["FaceSwapKit"],
            path: "Tests/FaceSwapKitTests",
            linkerSettings: ortLinker
        ),
        .executableTarget(
            name: "Yirong",
            dependencies: ["FaceSwapKit"],
            path: "Sources/Yirong",
            linkerSettings: ortLinker
        ),
        .testTarget(
            name: "YirongTests",
            dependencies: ["Yirong"],
            linkerSettings: ortLinker
        ),
        .executableTarget(
            name: "swapvideo",
            dependencies: ["FaceSwapKit"],
            path: "Sources/swapvideo",
            linkerSettings: ortLinker
        ),
        .executableTarget(
            name: "occlprobe",
            dependencies: ["FaceSwapKit"],
            path: "Sources/occlprobe",
            linkerSettings: ortLinker
        ),
        .executableTarget(
            name: "qualityprobe",
            dependencies: ["FaceSwapKit"],
            path: "Sources/qualityprobe",
            linkerSettings: ortLinker
        ),
        .executableTarget(
            name: "modelbench",
            dependencies: ["FaceSwapKit"],
            path: "Sources/modelbench",
            linkerSettings: ortLinker
        ),
        .executableTarget(
            name: "pipebench",
            dependencies: ["FaceSwapKit"],
            path: "Sources/pipebench",
            linkerSettings: ortLinker
        ),
        .executableTarget(
            name: "swapimage",
            dependencies: ["FaceSwapKit"],
            path: "Sources/swapimage",
            linkerSettings: ortLinker
        ),
        .executableTarget(
            name: "fetchmodels",
            dependencies: ["FaceSwapKit"],
            path: "Sources/fetchmodels",
            linkerSettings: ortLinker
        ),
        .executableTarget(
            name: "pinmodel",
            dependencies: ["FaceSwapKit"],
            path: "Sources/pinmodel",
            linkerSettings: ortLinker
        ),
        .executableTarget(
            name: "ortprobe",
            dependencies: ["FaceSwapKit"],
            path: "Sources/ortprobe",
            linkerSettings: ortLinker
        ),
    ]
)
