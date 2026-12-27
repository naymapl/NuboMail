// swift-tools-version: 5.10
// The mail engine of NuboMail: IMAP, SMTP, the local store and everything about reading and
// building messages. Pure Swift on top of what macOS ships (Network, SQLite, Security).
import PackageDescription

let package = Package(
	name: "NuboCore",
	platforms: [.macOS(.v14)],
	products: [.library(name: "NuboCore", type: .static, targets: ["NuboCore"])],
	targets: [
		.target(name: "NuboCore", swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))], linkerSettings: [.linkedLibrary("sqlite3")]),
		.testTarget(name: "NuboCoreTests", dependencies: ["NuboCore"], exclude: ["server.py"]),
	]
)
