// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "SigningMP3Codec", platforms: [.iOS(.v18), .macOS(.v13)],
 products: [.library(name: "SigningMP3Codec", type: .dynamic, targets: ["SigningMP3Codec"])],
 targets: [.target(name: "SigningMP3Codec",
 cSettings: [.define("HAVE_CONFIG_H"), .headerSearchPath("."), .headerSearchPath("include"),
 .headerSearchPath("libmp3lame")], linkerSettings: [.linkedLibrary("m")])])
