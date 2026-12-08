// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "EncryptedZip43",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "EncryptedZip43C", targets: ["EncryptedZip43C"])],
    targets: [.target(
        name: "EncryptedZip43C", exclude: ["engine/mz_crypt_apple.c.inc", "engine/mz_crypt_openssl.c.inc"],
        publicHeadersPath: "include",
        cSettings: [
            .headerSearchPath("engine"),
            .define("HAVE_ZLIB"), .define("ZLIB_COMPAT"),
            .define("HAVE_PKCRYPT"), .define("HAVE_WZAES"),
            .define("HAVE_STDINT_H"), .define("HAVE_INTTYPES_H"),
            .define("HAVE_FSEEKO"), .define("_DARWIN_C_SOURCE"),
            .define("_POSIX_C_SOURCE", to: "200809L")
        ],
        linkerSettings: [.linkedLibrary("z"),
                         .linkedFramework("Security", .when(platforms: [.iOS, .macOS])),
                         .linkedFramework("CoreFoundation", .when(platforms: [.iOS, .macOS])),
                         .linkedLibrary("crypto", .when(platforms: [.linux]))]
    )]
)
