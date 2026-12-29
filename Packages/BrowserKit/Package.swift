// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BrowserKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "BrowserCore", targets: ["BrowserCore"]),
        .library(name: "Suggest", targets: ["Suggest"]),
        .library(name: "BrowserEngine", targets: ["BrowserEngine"]),
        .library(name: "WebKitEngine", targets: ["WebKitEngine"]),
        .library(name: "Extensibility", targets: ["Extensibility"]),
        .library(name: "ChatKit", targets: ["ChatKit"]),
        .library(name: "Sync", targets: ["Sync"]),
        .library(name: "Account", targets: ["Account"]),
        .library(name: "SyncWiring", targets: ["SyncWiring"]),
    ],
    dependencies: [
        // Clerk's Swift SDK, for the optional Browsa account (Account target only). Pinned exactly;
        // see docs/superpowers/plans/2026-12-01-account.md for why 1.x.
        .package(url: "https://github.com/clerk/clerk-ios", exact: "1.7.3"),
    ],
    targets: [
        // Pure Swift + Foundation. No UIKit/WebKit so it can be unit-tested anywhere.
        .target(
            name: "Suggest",
            resources: [.copy("Resources/seed-sites.json")]
        ),
        .testTarget(name: "SuggestTests", dependencies: ["Suggest"]),

        // WebKit + models. Depends on Suggest for the history/favourites stores it feeds.
        .target(
            name: "BrowserCore",
            dependencies: [
                "Suggest",
                "BrowserEngine",
            ],
            resources: [
                .copy("Resources/blocklist.json"),
                .copy("Resources/autoconsent.js"),
                .copy("Resources/autoconsent-frames.js"),
                .copy("Resources/autoconsent-LICENSE.txt"),
                .copy("Resources/Readability.js"),
                .copy("Resources/Readability-LICENSE.txt"),
            ]
        ),
        .testTarget(name: "BrowserCoreTests", dependencies: ["BrowserCore"]),

        // The engine-neutral page API the Mac app is written against. No WebKit here, so a
        // Chromium (CEF) engine can sit beside WebKit later. See docs/engines.md.
        .target(name: "BrowserEngine"),

        // WKWebView behind BrowserEngine. macOS for now; iOS still uses BrowserCore's TabSession.
        .target(
            name: "WebKitEngine",
            dependencies: ["BrowserEngine", "BrowserCore"],
            resources: [.copy("Resources/extension-compat.js"), .copy("Resources/extension-content-compat.js"),
                        .copy("Resources/extension-diagnostics.js"), .copy("Resources/call-audio.js"),
                        .copy("Resources/call-audio-apm.wasm")]
        ),
        .testTarget(name: "WebKitEngineTests", dependencies: ["WebKitEngine"]),

        // Extensions, plugins, Margin notes and the agent (MCP) toolbox. Foundation only, no
        // engine, so it's testable on its own. See docs/extensibility.md.
        .target(name: "Extensibility"),
        .testTarget(name: "ExtensibilityTests", dependencies: ["Extensibility"]),

        // Chat's parts that don't need the app: each AI's message format, tool calls, connectors (MCP over
        // HTTP, with sign-in), skills and schedules. Foundation only.
        .target(name: "ChatKit", dependencies: ["Extensibility"]),
        .testTarget(name: "ChatKitTests", dependencies: ["ChatKit"]),

        // Browsa Sync's client: records, change detection, merging and the socket. No UI and no app
        // code, so both apps share it. See docs/superpowers/plans/2026-11-30-sync-client-core.md.
        .target(name: "Sync", dependencies: ["BrowserCore", "Suggest"], exclude: ["README.md"]),
        .testTarget(name: "SyncTests", dependencies: ["Sync"]),

        // The optional Browsa account (email code sign-in with Clerk), used only by Sync. Clerk sits behind
        // the AccountBackend protocol; only ClerkBackend.swift imports it. See docs/account.md.
        .target(name: "Account", dependencies: [.product(name: "ClerkKit", package: "clerk-ios")]),
        // Sync only to prove the token provider maps a lost session to SyncClient.SessionLost.
        .testTarget(name: "AccountTests", dependencies: ["Account", "Sync"]),

        // Connects the sync client to an app: starts and stops it with the account, feeds the status line,
        // keeps backups, sends navigations and history. Both apps share it. See docs/sync.md.
        .target(name: "SyncWiring", dependencies: ["Sync", "Account", "BrowserCore"]),
        .testTarget(name: "SyncWiringTests", dependencies: ["SyncWiring"]),
    ]
)
