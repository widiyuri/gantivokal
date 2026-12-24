// swift-tools-version:5.9
import PackageDescription

// ONNX Runtime (MIT) diunduh oleh scripts/build-app.sh ke third_party/onnxruntime
let ort = "\(Context.packageDirectory)/third_party/onnxruntime"
// LAME (LGPL, pustaka dinamis) dibangun oleh scripts/fetch-lame.sh
let lame = "\(Context.packageDirectory)/third_party/lame"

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
        .target(
            name: "GVMp3",
            path: "App/Sources/GVMp3",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-I", "\(lame)/include"])],
            linkerSettings: [.unsafeFlags(["-L\(lame)/lib", "-lmp3lame"])]
        ),
        .executableTarget(
            name: "GantiVokal",
            dependencies: ["GVEngine", "GVMp3"],
            path: "App/Sources/GantiVokal"
        ),
    ],
    cxxLanguageStandard: .cxx17
)
