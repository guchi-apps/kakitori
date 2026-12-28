// swift-tools-version: 6.1
import Foundation
import PackageDescription

// アプリと同じ版の変換ライブラリを、ニューラル変換（zenz）も使える形で組み込む。評価専用で、アプリには入らない。
// KANA_TRAIT=ZenzaiCPU にすると、zenz を GPU を使わずに動かす
let trait = ProcessInfo.processInfo.environment["KANA_TRAIT"] ?? "Zenzai"

let package = Package(
    name: "kana-bench",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/azooKey/AzooKeyKanaKanjiConverter", exact: "0.11.2",
                 traits: [.init(stringLiteral: trait)]),
    ],
    targets: [
        .executableTarget(
            name: "kana-bench",
            dependencies: [.product(name: "KanaKanjiConverterModuleWithDefaultDictionary",
                                    package: "AzooKeyKanaKanjiConverter")],
            swiftSettings: [.interoperabilityMode(.Cxx), .swiftLanguageMode(.v5)]
        ),
    ]
)
