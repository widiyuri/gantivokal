// swift-tools-version:5.9
import PackageDescription

// ONNX Runtime (MIT) diunduh oleh scripts/build-app.sh ke third_party/onnxruntime
let ort = "\(Context.packageDirectory)/third_party/onnxruntime"

let package = Package(
    name: "GantiVokal",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "GVEngine",
            path: "Engine",
            exclude: ["tools", "CMakeLists.txt"],
            sources: ["src"],
            publicHeadersPath: "include",
            cxxSettings: [.unsafeFlags(["-I", "\(ort)/include", "-O3"])],
            linkerSettings: [.unsafeFlags([
                "-L\(ort)/lib", "-lonnxruntime",
                "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
            ])]
        ),
        .executableTarget(
            name: "GantiVokal",
            dependencies: ["GVEngine"],
            path: "App/Sources/GantiVokal"
        ),
    ],
    cxxLanguageStandard: .cxx17
)
