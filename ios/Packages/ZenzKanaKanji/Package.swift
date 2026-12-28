// swift-tools-version: 6.1
import PackageDescription

// 変換ライブラリを、ニューラル変換（zenz）を CPU だけで動かす trait 付きで取り込むためのパッケージ（#248）。
// XcodeGen の packages では trait を指定できないので、ここで指定する。版を上げるときは実機で確かめる
let package = Package(
    name: "ZenzKanaKanji",
    platforms: [.iOS(.v16)],
    products: [.library(name: "ZenzKanaKanji", targets: ["ZenzKanaKanji"])],
    dependencies: [
        // かな漢字変換（MIT License。同梱の辞書は Apache-2.0）
        .package(url: "https://github.com/azooKey/AzooKeyKanaKanjiConverter", exact: "0.11.2",
                 traits: ["ZenzaiCPU"]),
    ],
    targets: [
        .target(
            name: "ZenzKanaKanji",
            dependencies: [.product(name: "KanaKanjiConverterModuleWithDefaultDictionary",
                                    package: "AzooKeyKanaKanjiConverter")],
            swiftSettings: [.interoperabilityMode(.Cxx), .swiftLanguageMode(.v5)]
        ),
    ]
)
