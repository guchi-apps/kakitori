#!/usr/bin/env python3
"""かなの変換に使う AI の比較（#219）。標準ライブラリだけで動く。

端末内の手段（辞書・zenz・Apple のモデル）は Mac で `eval/kana` の CLI が測る。ここでは外部の AI を呼び、まとめて採点する。

  python3 eval/kana.py claude --models sonnet-cli haiku-cli --out DIR     # Claude Code のログインで呼ぶ
  TYPESAFE_API_KEY=... python3 eval/kana.py jev DIR/dict.jsonl --out DIR   # 候補から jev に選ばせる
  python3 eval/kana.py report DIR/*.jsonl                                  # 手段ごとの正解率と時間
  python3 eval/kana.py threshold DIR/typo.jsonl                            # AI を使わず辞書の点数だけで直す場合
  python3 eval/kana.py corrections DIR/fix.jsonl                           # アプリと同じ直し方の結果

キーは環境変数から読むだけで、出力にもファイルにも書かない。
"""
import argparse
import concurrent.futures
import json
import os
import pathlib
import statistics
import sys
import time
import urllib.error
import urllib.request

import run

CASES = run.EVAL / "cases-kana.jsonl"
JEV_INSTRUCTIONS = (
    "日本語入力の変換候補から、context の文に続けて打とうとした文として最も自然なものを選ぶ。"
    "reading は打った読みで、打ち間違いが1か所あることがある。打ち間違いが無ければ、読みどおりの候補を選ぶ。")


def user_message(case):
    return f"<context>{case['context']}</context>\n<reading>{case['input']}</reading>"


def write(path, rows):
    path.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows), encoding="utf-8")
    print(path)


def ask_claude(model, case):
    output, stop_reason, usage, seconds = run.call_claude_cli(model, "kana", user_message(case))
    return {"id": case["id"], "output": output, "seconds": seconds, "stop_reason": stop_reason,
            "input_tokens": usage["input_tokens"], "output_tokens": usage["output_tokens"]}


def ask_jev(case, candidates):
    labels = {f"c{i}": text for i, text in enumerate(candidates, 1)}
    body = {"model": "jev-latest", "state": {"context": case["context"], "reading": case["input"]},
            "questions": {"pick": {"type": "choice", "instructions": JEV_INSTRUCTIONS, "criteria": labels}}}
    base = os.environ.get("TYPESAFE_BASE_URL", "https://api.typesafe.ai").rstrip("/")
    request = urllib.request.Request(f"{base}/v1/systemone", data=json.dumps(body).encode(), headers={
        "authorization": f"Bearer {os.environ['TYPESAFE_API_KEY']}", "content-type": "application/json"})
    start = time.monotonic()
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            data = json.load(response)
    except urllib.error.HTTPError as error:
        sys.exit(f"API エラー {error.code}: {error.read().decode(errors='replace')[:500]}")
    seconds = time.monotonic() - start
    answer = data["answers"]["pick"]
    return {"id": case["id"], "output": labels.get(answer["choice"], answer["choice"]), "candidates": candidates,
            "seconds": seconds, "confidence": answer.get("confidence"), "model": data.get("model"),
            "input_tokens": data["usage"]["input_tokens"]}


def recorded(path, rows, cases):
    """記録にある例文だけを返す。例文を足す前の記録も、そのまま採点できるようにする"""
    present = [c for c in cases if c["id"] in rows]
    if len(present) < len(cases):
        print(f"{path.name}: 記録に無い {len(cases) - len(present)} 件は採点しない", file=sys.stderr)
    return present


def report(paths, cases):
    """正解は expected か accept と、句読点と空白を除いて一致したもの。『候補にあり』は、選ばせる手段の上限になる"""
    categories = list(dict.fromkeys(c["category"] for c in cases))
    print("| 手段 | " + " | ".join(categories) + " | 候補にあり | 時間 中央値 | 時間 95% | 最も遅い打鍵 | メモリの増加 |")
    print("|---" * (len(categories) + 6) + "|")
    wrong = []
    for path in paths:
        rows = {}
        for row in run.load_cases(path):
            rows.setdefault(row["id"], []).append(row)
        present = recorded(path, rows, cases)
        cells, found = [], []
        for category in categories:
            marks = []
            for case in (c for c in present if c["category"] == category):
                answers = {run.loose(a) for a in (case["expected"], *case["accept"])}
                for row in rows[case["id"]]:
                    marks.append(run.loose(row["output"]) in answers)
                    if row.get("candidates"):
                        found.append(any(run.loose(t) in answers for t in row["candidates"]))
                    if not marks[-1]:
                        wrong.append((path.stem, case, row["output"] or row.get("error", "")))
            cells.append(f"{sum(marks)}/{len(marks)}")
        flat = [r for group in rows.values() for r in group]
        seconds = [r["seconds"] for r in flat]
        slowest = max((r.get("slowest") or 0 for r in flat), default=0)
        memory = max((r.get("memory") or 0 for r in flat), default=0)
        print(f"| {path.stem} | " + " | ".join(cells)
              + f" | {f'{sum(found)}/{len(found)}' if found else '-'}"
              + f" | {statistics.median(seconds) * 1000:.0f} ms | {run.percentile(seconds, 0.95) * 1000:.0f} ms"
              + f" | {f'{slowest * 1000:.0f} ms' if slowest else '-'} | {f'{memory:.0f} MB' if memory else '-'} |")
    print("\n## 期待と合わなかった出力\n")
    for name, case, output in wrong:
        print(f"- {name} / {case['id']}: {case['context']}【{case['input']}】→ {output}（期待: {case['expected']}）")


def threshold(path, cases):
    """読みを変えた候補の点数が、読みどおりの候補より一定以上高いときだけ直すとどうなるか"""
    rows = {r["id"]: r for r in run.load_cases(path)}
    cases = recorded(path, rows, cases)
    typos = [c for c in cases if c["input"] != c["reading"]]
    print("| 点数の差 | 直せた | 別の文に変えた | 正しく打った文を変えた |")
    print("|---|---|---|---|")
    for limit in range(0, 21, 2):
        fixed = wrong = broken = 0
        for case in cases:
            row = rows[case["id"]]
            entries = list(zip(row["values"], row["candidates"], row["edited"]))
            own = next(e for e in entries if not e[2])
            best = max((e for e in entries if e[2]), default=own)
            changed = best[0] - own[0] > limit
            output = run.loose((best if changed else own)[1])
            if case not in typos:
                broken += changed
            elif output in {run.loose(a) for a in (case["expected"], *case["accept"])}:
                fixed += 1
            else:
                wrong += changed
        print(f"| {limit} | {fixed}/{len(typos)} | {wrong}/{len(typos)} | {broken}/{len(cases) - len(typos)} |")


def corrections(path, cases):
    """アプリと同じ直し方（`kana-bench fix`）が、直した文をいつ出したか"""
    rows = {r["id"]: r for r in run.load_cases(path)}
    cases = recorded(path, rows, cases)
    typos = [c for c in cases if c["input"] != c["reading"]]
    fixed = wrong = broken = 0
    for case in cases:
        row = rows[case["id"]]
        if not row["edited"][0]:
            continue
        right = run.loose(row["output"]) in {run.loose(a) for a in (case["expected"], *case["accept"])}
        if case not in typos:
            broken += 1
        elif right:
            fixed += 1
        else:
            wrong += 1
        print(f"- {case['id']}: {case['input']} → {row['output']}" + ("" if right and case in typos else "（誤り）"))
    print(f"直せた {fixed}/{len(typos)}・別の文を出した {wrong}/{len(typos)}・"
          f"正しく打った文に出した {broken}/{len(cases) - len(typos)}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=["claude", "jev", "report", "threshold", "corrections"])
    parser.add_argument("paths", nargs="*", type=pathlib.Path)
    parser.add_argument("--models", nargs="+", default=["sonnet-cli", "haiku-cli"])
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--jobs", type=int, default=1)
    parser.add_argument("--out", type=pathlib.Path, default=run.EVAL / "results")
    args = parser.parse_args()
    cases = run.load_cases(CASES)
    if args.command == "report":
        return report(args.paths, cases)
    if args.command == "corrections":
        return corrections(args.paths[0], cases)
    if args.command == "threshold":
        return threshold(args.paths[0], cases)
    args.out.mkdir(parents=True, exist_ok=True)
    plan = cases * args.repeat
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        if args.command == "claude":
            for model in args.models:
                write(args.out / f"{model}.jsonl", pool.map(lambda c: ask_claude(model, c), plan))
        else:
            for path in args.paths:
                lists = {r["id"]: r["candidates"] or [r["output"]] for r in run.load_cases(path)}
                write(args.out / f"jev-{path.stem}.jsonl", pool.map(lambda c: ask_jev(c, lists[c["id"]]), plan))


if __name__ == "__main__":
    main()
