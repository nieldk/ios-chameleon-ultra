// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ChameleonKit",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "ChameleonKit", targets: ["ChameleonKit"])],
    targets: [
        .target(name: "CMfcCrypto"),
        // Capstone 4.0.2, ARM (Thumb-2) backend only -- vendored from the
        // same src/3rdparty/capstone tree as the Sailfish app (BSD-3,
        // licenses under ChameleonKit/THIRD_PARTY_LICENSES), trimmed to the
        // exact file set harbour-chameleon-ultra.pro compiles: core (cs.c,
        // MCInst.c, MCInstrDesc.c, MCRegisterInfo.c, SStream.c, utils.c) plus
        // arch/ARM/*.c. Every other architecture keeps only its Module.h
        // stub (a handful of prototypes cs.c's arch table #includes
        // unconditionally but, gated by CAPSTONE_HAS_ARM below, never calls)
        // rather than that architecture's own multi-megabyte tables.
        .target(
            name: "CCapstoneARM",
            cSettings: [.define("CAPSTONE_HAS_ARM"), .define("CAPSTONE_USE_SYS_DYN_MEM")]
        ),
        .target(name: "ChameleonKit", dependencies: ["CMfcCrypto", "CCapstoneARM"]),
        .testTarget(name: "ChameleonKitTests", dependencies: ["ChameleonKit"]),
    ]
)
