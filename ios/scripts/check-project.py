#!/usr/bin/env python3
"""Linux（CI・サブPC）でもできる軽い点検。ビルドの代わりにはならない。

- ios/project.yml が YAML として読め、各ターゲットの sources が実在する
- 依存の版を固定する ios/Package.resolved が、ローカルパッケージの exact: と合っている
- 各ターゲットが iPhone 専用（TARGETED_DEVICE_FAMILY はターゲットに書かないと効かない）
- 取り込んだ MIT ライセンスのコードの出典表記が残っている
- API キーらしき文字列がソースに入っていない（Windows 版の windows/ も見る）
- サーバーで認識する API（音声が端末の外へ出る経路）が Swift に入っていない
- キーボード拡張が認識モデルのダウンロードを始めない
- かな漢字変換の設定が、iOS だけオンになる打ち間違い補正を切っている（評価の CLI も見る）
- 整形・「声で直す」・固有名詞の判定のプロンプトが、評価した eval/prompts/ のファイルと同じ

  python3 ios/scripts/check-project.py
"""
import json
import pathlib
import re
import sys
import textwrap

try:
    import yaml
except ImportError:  # サブPCに PyYAML が無い場合
    sys.exit("PyYAML がありません: python3 -m pip install pyyaml（または apt install python3-yaml）")

IOS = pathlib.Path(__file__).resolve().parent.parent
errors = []

spec = yaml.safe_load((IOS / "project.yml").read_text(encoding="utf-8"))
targets = spec.get("targets") or {}
if not targets:
    errors.append("project.yml に targets がありません")
for name, target in targets.items():
    base = (target.get("settings") or {}).get("base") or {}
    if str(base.get("TARGETED_DEVICE_FAMILY")) != "1":
        errors.append(f'ターゲット {name} の settings.base に TARGETED_DEVICE_FAMILY: "1" がありません')
    for source in target.get("sources") or []:
        path = source if isinstance(source, str) else source.get("path", "")
        if not (IOS / path).is_dir():
            errors.append(f"ターゲット {name} の sources が見つかりません: ios/{path}")

pins = {pin["location"]: pin["state"].get("version")
        for pin in json.loads((IOS / "Package.resolved").read_text(encoding="utf-8"))["pins"]}
for name, package in (spec.get("packages") or {}).items():
    manifest = IOS / package.get("path", "") / "Package.swift"
    if not package.get("path") or not manifest.is_file():
        errors.append(f"packages の {name} は、版を固定するローカルパッケージ（path:）にしてください")
        continue
    text = manifest.read_text(encoding="utf-8")
    dependencies = re.findall(r'\.package\(url:\s*"([^"]+)"', text)
    exact = dict(re.findall(r'\.package\(url:\s*"([^"]+)",\s*exact:\s*"([^"]+)"', text))
    for url in dependencies:
        if url not in exact or pins.get(url) != exact[url]:
            errors.append(f"ios/Package.resolved の版が {name} の Package.swift の exact: と違います: {url}")

capture = IOS / "Keyboard" / "WebAudioCapture.swift"
if capture.exists() and "stephancill/ios-keyboard-dictation" not in capture.read_text(encoding="utf-8"):
    errors.append("WebAudioCapture.swift の出典表記（MIT License）が消えています")

secret = re.compile(r"sk-ant-[A-Za-z0-9_-]{10,}")
secret_suffixes = {".swift", ".plist", ".yml", ".md", ".entitlements", ".cs", ".csproj", ".json"}
for path in [*IOS.rglob("*"), *(IOS.parent / "windows").rglob("*")]:
    # bin・obj はビルドの出力
    if path.suffix in secret_suffixes and path.is_file() and not {"bin", "obj"} & set(path.parts):
        if secret.search(path.read_text(encoding="utf-8", errors="ignore")):
            errors.append(f"API キーらしき文字列があります: {path.relative_to(IOS.parent)}")

server_recognition = re.compile(
    r"recognitionTask|SFSpeechRecognizer\s*\(|SFSpeech(AudioBuffer|URL)RecognitionRequest|DictationTranscriber")
for path in IOS.rglob("*.swift"):
    text = path.read_text(encoding="utf-8")
    relative = path.relative_to(IOS)
    if server_recognition.search(text):
        errors.append(f"端末の外で認識しうる API があります: ios/{relative}")
    if relative.parts[0] in {"Keyboard", "Shared"} and "assetInstallationRequest" in text:
        errors.append(f"キーボード拡張でモデルをダウンロードしようとしています: ios/{relative}")

# 指定しないと iOS だけオンになり、Mac の評価では気付けない（#358）
for path in [*IOS.rglob("*.swift"), IOS.parent / "eval" / "kana" / "Sources" / "kana-bench" / "main.swift"]:
    text = path.read_text(encoding="utf-8")
    if text.count("ConvertRequestOptions(") != text.count("needTypoCorrection: false"):
        errors.append(f"ConvertRequestOptions に needTypoCorrection: false がありません: {path.relative_to(IOS.parent)}")

polisher = (IOS / "Shared" / "TextPolisher.swift").read_text(encoding="utf-8")
for constant, name in {"talkPrompt": "rules", "memoPrompt": "memo", "issuePrompt": "issue",
                       "editPrompt": "edit", "properPrompt": "proper"}.items():
    evaluated = (IOS.parent / "eval" / "prompts" / f"{name}.txt").read_text(encoding="utf-8").strip()
    embedded = re.search(rf'static let {constant} = """\n(.*?)\n[ \t]*"""', polisher, re.S)
    if not embedded or textwrap.dedent(embedded.group(1)).strip() != evaluated:
        errors.append(f"TextPolisher.swift の {constant} が eval/prompts/{name}.txt と違います")

if errors:
    print("\n".join(f"NG: {e}" for e in errors))
    sys.exit(1)
print(f"OK（ターゲット {len(targets)} 件）")
