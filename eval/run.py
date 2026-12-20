#!/usr/bin/env python3
"""整形プロンプトとモデルの評価。標準ライブラリだけで動く。

  python3 eval/run.py --dry-run          # API を呼ばず、件数と費用の見積もりを出す
  ANTHROPIC_API_KEY=... python3 eval/run.py

アプリ（#7）は Swift に公式 SDK が無く Messages API を直接呼ぶので、ここも同じ形の HTTP で呼ぶ。
キーは環境変数から読むだけで、出力にもファイルにも書かない。
"""
import argparse
import collections
import datetime
import json
import math
import os
import pathlib
import statistics
import sys
import time
import unicodedata
import urllib.error
import urllib.request

EVAL = pathlib.Path(__file__).resolve().parent
URL = os.environ.get("ANTHROPIC_BASE_URL", "https://api.anthropic.com").rstrip("/") + "/v1/messages"
PROMPTS = ["rules", "rules-examples"]

# 価格は 100 万トークンあたりの USD（入力, 出力）。Haiku 5.5 は 10 万トークンまでの価格。
# Opus 5.5 は thinking を切れないので effort だけを下げる。
MODELS = {
    "opus": {"price": (4.0, 20.0),
             "params": {"model": "claude-opus-5-5", "output_config": {"effort": "low"}}},
    "haiku": {"price": (0.10, 0.50),
              "params": {"model": "claude-haiku-5-5", "output_config": {"effort": "low"},
                         "thinking": {"type": "disabled"}}},
}
MAX_TOKENS = 1024


def load_cases():
    lines = (EVAL / "cases.jsonl").read_text(encoding="utf-8").splitlines()
    return [json.loads(line) for line in lines if line.strip()]


def request_body(model, system, text):
    return {**MODELS[model]["params"], "max_tokens": MAX_TOKENS, "system": system,
            "messages": [{"role": "user", "content": f"<transcript>{text}</transcript>"}]}


def call(body, key):
    request = urllib.request.Request(URL, data=json.dumps(body).encode(), headers={
        "x-api-key": key, "anthropic-version": "2023-06-01", "content-type": "application/json"})
    for attempt in range(4):
        start = time.monotonic()
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                data = json.load(response)
            return data, time.monotonic() - start
        except urllib.error.HTTPError as error:
            if error.code not in (429, 500, 529) or attempt == 3:
                sys.exit(f"API エラー {error.code}: {error.read().decode(errors='replace')[:500]}")
            time.sleep(2 ** attempt * 2)


def loose(text):
    """句読点・記号・空白を無視して比べるための形。"""
    return "".join(c for c in unicodedata.normalize("NFKC", text)
                   if unicodedata.category(c)[0] not in "PZC")


def grade(case, output):
    answers = [case["expected"], *case.get("accept", [])]
    return {
        "exact": output in answers,
        "loose": loose(output) in {loose(a) for a in answers},
        "checks": all(w in output for w in case.get("must", []))
        and not any(w in output for w in case.get("must_not", [])),
    }


def percentile(values, ratio):
    ordered = sorted(values)
    return ordered[max(0, math.ceil(len(ordered) * ratio) - 1)]


def summarize(rows):
    groups = collections.defaultdict(list)
    for row in rows:
        groups[(row["model"], row["prompt"])].append(row)
    lines = ["| モデル | プロンプト | 完全一致 | 句読点を除いて一致 | 必須・禁止語 | 応答時間 中央値 | 応答時間 95% | 1 回の費用 (USD) | 1,000 回の費用 (USD) |",
             "|---|---|---|---|---|---|---|---|---|"]
    for (model, prompt), group in sorted(groups.items()):
        n = len(group)
        rate = lambda k: f"{sum(r[k] for r in group)}/{n}"
        seconds = [r["seconds"] for r in group]
        cost = statistics.mean(r["cost"] for r in group)
        lines.append(f"| {MODELS[model]['params']['model']} | {prompt} | {rate('exact')} | {rate('loose')} "
                     f"| {rate('checks')} | {statistics.median(seconds):.2f} 秒 | {percentile(seconds, 0.95):.2f} 秒 "
                     f"| {cost:.6f} | {cost * 1000:.3f} |")
    return "\n".join(lines)


def differences(rows, cases):
    """期待と合わなかった出力の一覧（同じ出力はまとめる）。人が読んで良し悪しを決める。"""
    seen = collections.Counter((r["id"], r["model"], r["prompt"], r["output"])
                               for r in rows if not (r["loose"] and r["checks"]))
    lines = []
    for case in cases:
        found = sorted((k, n) for k, n in seen.items() if k[0] == case["id"])
        if not found:
            continue
        lines += [f"### {case['id']}（{case['category']}）", "",
                  f"- 入力: {case['input']}", f"- 期待: {case['expected'] or '（空）'}"]
        for (_, model, prompt, output), count in found:
            shown = output.replace("\n", "⏎") or "（空）"
            lines.append(f"- {model} / {prompt} ×{count}: {shown}")
        lines.append("")
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--models", nargs="+", default=list(MODELS), choices=list(MODELS))
    parser.add_argument("--prompts", nargs="+", default=PROMPTS, choices=PROMPTS)
    parser.add_argument("--repeat", type=int, default=3)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--out", type=pathlib.Path, default=EVAL / "results")
    args = parser.parse_args()

    cases = load_cases()
    systems = {p: (EVAL / "prompts" / f"{p}.txt").read_text(encoding="utf-8").strip() for p in args.prompts}
    plan = [(m, p, c, i) for i in range(args.repeat) for c in cases for p in args.prompts for m in args.models]

    if args.dry_run:
        # 日本語は 1 文字 1 トークン前後。見込みは出力（thinking 込み）300 トークン、上限は max_tokens いっぱい。
        expected = limit = 0.0
        for model, prompt, case, _ in plan:
            tokens = len(systems[prompt]) + len(case["input"]) + 50
            price_in, price_out = MODELS[model]["price"]
            expected += (tokens * price_in + 300 * price_out) / 1e6
            limit += (tokens * 1.5 * price_in + MAX_TOKENS * price_out) / 1e6
        print(f"{len(cases)} 件 × {len(args.models)} モデル × {len(args.prompts)} プロンプト × {args.repeat} 回 = {len(plan)} リクエスト")
        print(f"費用の見込み ${expected:.2f}（上限 ${limit:.2f}）")
        return

    key = os.environ.get("ANTHROPIC_API_KEY")
    if not key:
        sys.exit("ANTHROPIC_API_KEY がありません")
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M")
    args.out.mkdir(parents=True, exist_ok=True)
    raw = args.out / f"{stamp}.jsonl"
    rows = []
    with raw.open("w", encoding="utf-8") as file:
        for number, (model, prompt, case, repeat) in enumerate(plan, 1):
            data, seconds = call(request_body(model, systems[prompt], case["input"]), key)
            output = "".join(b["text"] for b in data["content"] if b["type"] == "text").strip()
            usage = data["usage"]
            price_in, price_out = MODELS[model]["price"]
            row = {"id": case["id"], "model": model, "prompt": prompt, "repeat": repeat,
                   "output": output, "seconds": round(seconds, 3), "stop_reason": data["stop_reason"],
                   "input_tokens": usage["input_tokens"], "output_tokens": usage["output_tokens"],
                   "cost": (usage["input_tokens"] * price_in + usage["output_tokens"] * price_out) / 1e6,
                   **grade(case, output)}
            rows.append(row)
            file.write(json.dumps(row, ensure_ascii=False) + "\n")
            file.flush()
            print(f"\r{number}/{len(plan)}", end="", file=sys.stderr)
    print(file=sys.stderr)

    total = sum(r["cost"] for r in rows)
    bad = collections.Counter(r["stop_reason"] for r in rows if r["stop_reason"] != "end_turn")
    report = "\n".join([f"# 評価結果 {stamp}", "",
                        f"{len(cases)} 件 × {args.repeat} 回、合計 {len(rows)} リクエスト、費用 ${total:.3f}。"
                        f"end_turn 以外の stop_reason: {dict(bad) or 'なし'}", "",
                        summarize(rows), "", "## 期待と合わなかった出力", "", differences(rows, cases)])
    (args.out / f"{stamp}.md").write_text(report, encoding="utf-8")
    print(summarize(rows))
    print(f"費用 ${total:.3f}\n{raw}\n{args.out / f'{stamp}.md'}")


if __name__ == "__main__":
    main()
