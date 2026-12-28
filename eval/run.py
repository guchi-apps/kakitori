#!/usr/bin/env python3
"""整形プロンプトとモデルの評価。標準ライブラリだけで動く。

  python3 eval/run.py --dry-run          # API を呼ばず、件数と費用の見積もりを出す
  ANTHROPIC_API_KEY=... python3 eval/run.py --models opus haiku
  OPENAI_API_KEY=...    python3 eval/run.py --models luna terra
  python3 eval/run.py --models luna-codex terra-codex --repeat 1   # ChatGPT のサブスク枠（Codex CLI）
  python3 eval/run.py --models luna-plan --prompts rules   # ChatGPT のサブスク枠（API。先に eval/siwc.py login）
  python3 eval/run.py --models sonnet-cli --prompts memo --cases eval/cases-memo.jsonl   # Claude Code のログイン

アプリ（#7）は Swift に公式 SDK が無く Messages API を直接呼ぶので、ここも同じ形の HTTP で呼ぶ。
キーは環境変数から読むだけで、出力にもファイルにも書かない。
"""
import argparse
import collections
import concurrent.futures
import datetime
import json
import math
import os
import pathlib
import statistics
import subprocess
import sys
import tempfile
import time
import unicodedata
import urllib.error
import urllib.request

import siwc

EVAL = pathlib.Path(__file__).resolve().parent
# 提供元ごとの (キーの環境変数, 接続先の環境変数, 既定の接続先, パス)
PROVIDERS = {
    "anthropic": ("ANTHROPIC_API_KEY", "ANTHROPIC_BASE_URL", "https://api.anthropic.com", "/v1/messages"),
    "openai": ("OPENAI_API_KEY", "OPENAI_BASE_URL", "https://api.openai.com", "/v1/responses"),
}
PROMPTS = ["rules", "rules-examples", "memo", "issue", "edit"]

# 価格は 100 万トークンあたりの USD（入力, 出力）。Haiku 5.5 は 10 万トークンまでの価格。
# Opus 5.5 と Sonnet 5.6 は thinking を切れないので effort だけを下げる。OpenAI の 2 つは推論なし（none）。
MODELS = {
    "opus": {"provider": "anthropic", "price": (4.0, 20.0),
             "params": {"model": "claude-opus-5-5", "output_config": {"effort": "low"}}},
    "sonnet": {"provider": "anthropic", "price": (2.0, 10.0),
               "params": {"model": "claude-sonnet-5-6", "output_config": {"effort": "low"}}},
    "haiku": {"provider": "anthropic", "price": (0.10, 0.50),
              "params": {"model": "claude-haiku-5-5", "output_config": {"effort": "low"},
                         "thinking": {"type": "disabled"}}},
    "luna": {"provider": "openai", "price": (0.10, 0.50),
             "params": {"model": "gpt-6-luna", "reasoning": {"effort": "none"}}},
    "terra": {"provider": "openai", "price": (1.0, 5.0),
              "params": {"model": "gpt-6.1-terra", "reasoning": {"effort": "none"}}},
}
# ChatGPT にログイン済みの Codex CLI で呼ぶ。API キーは要らず、サブスクの利用枠を使う。
# 比べられるのは出力の品質だけ（応答時間は CLI の起動込みで、推論の最低は low）。費用は出ない。
for name in ("luna", "terra"):
    MODELS[f"{name}-codex"] = {"provider": "codex", "price": (0.0, 0.0), "params": {
        "model": MODELS[name]["params"]["model"], "reasoning": {"effort": "low"}}}
# ログイン済みの Claude Code で呼ぶ。API キーは要らない。応答時間は CLI が報告する API の時間で、起動は含まない。
for name in ("sonnet", "haiku"):
    MODELS[f"{name}-cli"] = {"provider": "claude-cli", "price": (0.0, 0.0), "params": MODELS[name]["params"]}
CLI = {"codex": "Codex・サブスク枠", "claude-cli": "Claude Code 経由"}


def add_plan_model(name, slug):
    """「Sign in with ChatGPT」のサブスク枠で Responses API を呼ぶ（#239）。応答時間は API と同じように測れる。"""
    MODELS[name] = {"provider": "chatgpt", "price": (0.0, 0.0),
                    "params": {"model": slug, "reasoning": {"effort": "none"}}}


for name in ("luna", "terra"):
    add_plan_model(f"{name}-plan", MODELS[name]["params"]["model"])
# 費用が出ない経路の、表での呼び方
NO_PRICE = {**CLI, "chatgpt": "ChatGPT のサブスク枠"}
MAX_TOKENS = 4096


def load_cases(path):
    lines = path.read_text(encoding="utf-8").splitlines()
    return [json.loads(line) for line in lines if line.strip()]


def user_message(case):
    """アプリが送るのと同じ形。`selection` のあるケースは、選んだ文への声の指示・質問（#198・#232）"""
    if "selection" in case:
        count = sum(c not in "\r\n" for c in case["selection"])
        return (f"<selection>{case['selection']}</selection>\n"
                f"<count>{count}</count>\n"
                f"<instruction>{case['input']}</instruction>")
    return f"<transcript>{case['input']}</transcript>"


def max_tokens(case):
    """アプリの上限と同じ。選んだ文を直すときは、長さに合わせて増やす（#231）"""
    return max(MAX_TOKENS, 2048 + len(case.get("selection", "")) * 2)


def request_body(model, system, message, max_tokens=MAX_TOKENS):
    params = MODELS[model]["params"]
    messages = [{"role": "user", "content": message}]
    if MODELS[model]["provider"] == "chatgpt":
        # この経路は store=false と stream=true が必須で、max_output_tokens は指定できない
        return {**params, "instructions": system, "input": messages, "store": False, "stream": True}
    if MODELS[model]["provider"] == "openai":
        return {**params, "max_output_tokens": max_tokens, "instructions": system,
                "input": messages, "store": False}
    return {**params, "max_tokens": max_tokens, "system": system, "messages": messages}


def parse(provider, data):
    """応答から (本文, stop_reason) を取り出す。stop_reason は Claude の呼び方に揃える。"""
    if provider == "anthropic":
        return "".join(b["text"] for b in data["content"] if b["type"] == "text").strip(), data["stop_reason"]
    parts = [p for item in data["output"] if item["type"] == "message" for p in item["content"]]
    text = "".join(p["text"] for p in parts if p["type"] == "output_text").strip()
    if any(p["type"] == "refusal" for p in parts):
        return text, "refusal"
    if data["status"] == "completed":
        return text, "end_turn"
    return text, (data.get("incomplete_details") or {}).get("reason") or data["status"]


def call_codex(model, prompt, message):
    """プロンプトは Codex の指示文を置き換えて渡す。空のディレクトリで動かし、設定や道具は読ませない。"""
    params = MODELS[model]["params"]
    command = ["codex", "exec", "--json", "--ephemeral", "--ignore-user-config", "--ignore-rules",
               "--skip-git-repo-check", "--sandbox", "read-only", "-m", params["model"],
               "-c", f'model_reasoning_effort="{params["reasoning"]["effort"]}"',
               "-c", f"model_instructions_file={json.dumps(str(EVAL / 'prompts' / f'{prompt}.txt'))}",
               "-c", "project_doc_max_bytes=0", "-c", "features.apps=false", "--disable", "shell_tool", "-"]
    env = {k: v for k, v in os.environ.items() if k != "OPENAI_API_KEY"}
    with tempfile.TemporaryDirectory() as empty:
        start = time.monotonic()
        done = subprocess.run(command, input=message, cwd=empty, env=env,
                              capture_output=True, text=True, timeout=180)
        seconds = time.monotonic() - start
    events = [json.loads(line) for line in done.stdout.splitlines() if line.startswith("{")]
    turn = next((e for e in events if e["type"] == "turn.completed"), None)
    if done.returncode != 0 or turn is None:
        sys.exit(f"codex exec が失敗しました: {(done.stdout + done.stderr)[-800:]}")
    items = [e["item"] for e in events if e["type"] == "item.completed"]
    messages = [i["text"] for i in items if i["type"] == "agent_message"]
    others = [i["type"] for i in items if i["type"] not in ("agent_message", "reasoning", "error")]
    output = messages[-1].strip() if messages else ""
    return output, "tool_use" if others else "end_turn", turn["usage"], seconds


def call_claude_cli(model, prompt, message):
    """指示文はプロンプトのファイルで置き換え、道具・設定・MCP は読ませない。"""
    params = MODELS[model]["params"]
    command = ["claude", "-p", "--model", params["model"], "--effort", params["output_config"]["effort"],
               "--tools", "", "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence",
               "--output-format", "json", "--system-prompt-file", str(EVAL / "prompts" / f"{prompt}.txt")]
    env = {k: v for k, v in os.environ.items() if k != "ANTHROPIC_API_KEY"}
    with tempfile.TemporaryDirectory() as empty:
        done = subprocess.run(command, input=message, cwd=empty, env=env,
                              capture_output=True, text=True, timeout=180)
    data = json.loads(done.stdout) if done.returncode == 0 else {"is_error": True}
    if data["is_error"]:
        sys.exit(f"claude -p が失敗しました: {(done.stdout + done.stderr)[-800:]}")
    usage = data["usage"]
    cached = usage["cache_creation_input_tokens"] + usage["cache_read_input_tokens"]
    tokens = {"input_tokens": usage["input_tokens"] + cached, "output_tokens": usage["output_tokens"]}
    return data["result"].strip(), data["stop_reason"], tokens, data["duration_api_ms"] / 1000


def endpoint(provider):
    key_name, base_name, base, path = PROVIDERS[provider]
    key = os.environ.get(key_name)
    if not key:
        sys.exit(f"{key_name} がありません")
    auth = ({"authorization": f"Bearer {key}"} if provider == "openai"
            else {"x-api-key": key, "anthropic-version": "2023-06-01"})
    return os.environ.get(base_name, base).rstrip("/") + path, {**auth, "content-type": "application/json"}


def call(body, url, headers):
    request = urllib.request.Request(url, data=json.dumps(body).encode(), headers=headers)
    for attempt in range(4):
        start = time.monotonic()
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                data = json.load(response)
            return data, time.monotonic() - start
        except urllib.error.HTTPError as error:
            if error.code not in (429, 500, 503, 529) or attempt == 3:
                sys.exit(f"API エラー {error.code}: {error.read().decode(errors='replace')[:500]}")
            time.sleep(2 ** attempt * 2)


def read_stream(lines):
    """Responses API の SSE を読み、(response.completed などの応答, 本文) を返す。"""
    text = []
    for line in lines:
        if not line.startswith(b"data:") or line[5:].strip() == b"[DONE]":
            continue
        event = json.loads(line[5:])
        if event["type"] == "response.output_text.delta":
            text.append(event["delta"])
        elif event["type"] in ("response.completed", "response.incomplete"):
            return event["response"], "".join(text).strip()
        elif event["type"] in ("response.failed", "error"):
            sys.exit(f"応答が失敗しました: {json.dumps(event, ensure_ascii=False)[:500]}")
    sys.exit("応答が途中で切れました")


def call_plan(body):
    """利用枠を使い切ると 429 になるので、繰り返さずに止める。応答時間は本文がそろうまで。"""
    base = os.environ.get("OPENAI_BASE_URL", "https://api.openai.com").rstrip("/")
    request = urllib.request.Request(f"{base}/v1/responses", data=json.dumps(body).encode(), headers={
        "authorization": f"Bearer {siwc.access_token()}", "content-type": "application/json"})
    start = time.monotonic()
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            data, output = read_stream(response)
    except urllib.error.HTTPError as error:
        sys.exit(f"API エラー {error.code}: {error.read().decode(errors='replace')[:500]}")
    seconds = time.monotonic() - start
    stop_reason = "end_turn" if data["status"] == "completed" else data["status"]
    return output, stop_reason, data["usage"], seconds


def loose(text):
    """句読点・記号・空白を無視して比べるための形。"""
    return "".join(c for c in unicodedata.normalize("NFKC", text)
                   if unicodedata.category(c)[0] not in "PZC")


def grade(case, output):
    # 段落や見出しに分けるモードは正解が1つに決まらないので、expected を null にして語の点検と目視で見る
    known = case["expected"] is not None
    answers = [case["expected"], *case.get("accept", [])] if known else []
    return {
        "exact": output in answers if known else None,
        "loose": loose(output) in {loose(a) for a in answers} if known else None,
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
        def rate(key):
            graded = [r[key] for r in group if r[key] is not None]
            return f"{sum(graded)}/{len(graded)}" if graded else "-"
        seconds = [r["seconds"] for r in group]
        cost = statistics.mean(r["cost"] for r in group)
        name = MODELS[model]["params"]["model"]
        money = f"| {cost:.6f} | {cost * 1000:.3f} |"
        if MODELS[model]["provider"] in NO_PRICE:
            name, money = f"{name}（{NO_PRICE[MODELS[model]['provider']]}）", "| - | - |"
        lines.append(f"| {name} | {prompt} | {rate('exact')} | {rate('loose')} "
                     f"| {rate('checks')} | {statistics.median(seconds):.2f} 秒 | {percentile(seconds, 0.95):.2f} 秒 "
                     f"{money}")
    return "\n".join(lines)


def differences(rows, cases):
    """期待と合わなかった出力と、正解を決めていないものの全出力の一覧（同じ出力はまとめる）。人が読んで良し悪しを決める。"""
    seen = collections.Counter((r["id"], r["model"], r["prompt"], r["output"])
                               for r in rows if not (r["loose"] and r["checks"]))
    lines = []
    for case in cases:
        found = sorted((k, n) for k, n in seen.items() if k[0] == case["id"])
        if not found:
            continue
        lines += [f"### {case['id']}（{case['category']}）", "",
                  *([f"- 選んだ文: {case['selection']}"] if "selection" in case else []),
                  f"- 入力: {case['input']}"]
        if case["expected"] is not None:
            lines.append(f"- 期待: {case['expected'] or '（空）'}")
        for (_, model, prompt, output), count in found:
            missed = [w for w in case.get("must", []) if w not in output]
            extra = [w for w in case.get("must_not", []) if w in output]
            shown = output.replace("\n", "⏎") or "（空）"
            lines.append(f"- {model} / {prompt} ×{count}: {shown}"
                         + (f"　**NG: 無い {missed} / 残った {extra}**" if missed or extra else ""))
        lines.append("")
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--models", nargs="+", default=["opus", "haiku"], choices=list(MODELS))
    parser.add_argument("--plan-slugs", nargs="+", default=[],
                        help="サブスク枠で呼ぶモデル名（eval/siwc.py models で出るもの）。指定すると --models の代わりに使う")
    parser.add_argument("--plan-effort", default="none", help="サブスク枠で呼ぶときの推論の強さ。断られたら low にする")
    parser.add_argument("--prompts", nargs="+", default=["rules", "rules-examples"], choices=PROMPTS)
    parser.add_argument("--repeat", type=int, default=3)
    parser.add_argument("--jobs", type=int, default=1, help="同時に呼ぶ数。応答時間を比べるときは 1 のままにする")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--cases", type=pathlib.Path, default=EVAL / "cases.jsonl")
    parser.add_argument("--out", type=pathlib.Path, default=EVAL / "results")
    args = parser.parse_args()
    if args.plan_slugs:
        for slug in args.plan_slugs:
            add_plan_model(slug, slug)
        args.models = args.plan_slugs
    for params in (m["params"] for m in MODELS.values() if m["provider"] == "chatgpt"):
        params["reasoning"] = {"effort": args.plan_effort}
    if args.jobs > 1 and any(MODELS[m]["provider"] == "chatgpt" for m in args.models):
        sys.exit("サブスク枠はトークンの更新が重なるので、--jobs は 1 にしてください")

    cases = load_cases(args.cases)
    systems = {p: (EVAL / "prompts" / f"{p}.txt").read_text(encoding="utf-8").strip() for p in args.prompts}
    plan = [(m, p, c, i) for i in range(args.repeat) for c in cases for p in args.prompts for m in args.models]

    if args.dry_run:
        # 日本語は 1 文字 1 トークン前後。見込みは出力（thinking 込み）300 トークン、上限は max_tokens いっぱい。
        expected = limit = 0.0
        for model, prompt, case, _ in plan:
            tokens = len(systems[prompt]) + len(user_message(case)) + 50
            price_in, price_out = MODELS[model]["price"]
            expected += (tokens * price_in + 300 * price_out) / 1e6
            limit += (tokens * 1.5 * price_in + max_tokens(case) * price_out) / 1e6
        print(f"{len(cases)} 件 × {len(args.models)} モデル × {len(args.prompts)} プロンプト × {args.repeat} 回 = {len(plan)} リクエスト")
        print(f"費用の見込み ${expected:.2f}（上限 ${limit:.2f}）")
        return

    endpoints = {m: endpoint(MODELS[m]["provider"]) for m in args.models  # キーの不足はここで止める
                 if MODELS[m]["provider"] not in NO_PRICE}
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M")
    if args.cases.resolve() != EVAL / "cases.jsonl":
        stamp += f"-{args.cases.stem}"  # 同じ分に流した既定のケースの結果を上書きしない
    args.out.mkdir(parents=True, exist_ok=True)
    raw = args.out / f"{stamp}.jsonl"
    rows = []

    def run(item):
        model, prompt, case, repeat = item
        provider = MODELS[model]["provider"]
        if provider == "chatgpt":
            output, stop_reason, usage, seconds = call_plan(request_body(model, systems[prompt], user_message(case)))
        elif provider == "codex":
            output, stop_reason, usage, seconds = call_codex(model, prompt, user_message(case))
        elif provider == "claude-cli":
            output, stop_reason, usage, seconds = call_claude_cli(model, prompt, user_message(case))
        else:
            data, seconds = call(request_body(model, systems[prompt], user_message(case), max_tokens(case)),
                                 *endpoints[model])
            output, stop_reason = parse(provider, data)
            usage = data["usage"]
        price_in, price_out = MODELS[model]["price"]
        return {"id": case["id"], "model": model, "prompt": prompt, "repeat": repeat,
                "output": output, "seconds": round(seconds, 3), "stop_reason": stop_reason,
                "input_tokens": usage["input_tokens"], "output_tokens": usage["output_tokens"],
                "cost": (usage["input_tokens"] * price_in + usage["output_tokens"] * price_out) / 1e6,
                **grade(case, output)}

    with raw.open("w", encoding="utf-8") as file, concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        for number, row in enumerate(pool.map(run, plan), 1):
            rows.append(row)
            file.write(json.dumps(row, ensure_ascii=False) + "\n")
            file.flush()
            print(f"\r{number}/{len(plan)}", end="", file=sys.stderr)
    print(file=sys.stderr)

    total = sum(r["cost"] for r in rows)
    bad = collections.Counter(r["stop_reason"] for r in rows if r["stop_reason"] != "end_turn")
    report = "\n".join([f"# 評価結果 {stamp}", "",
                        f"{len(cases)} 件 × {args.repeat} 回、合計 {len(rows)} リクエスト、費用 ${total:.3f}。"
                        f"end_turn 以外の stop_reason: {dict(bad) or 'なし'}。"
                        f"出力トークン（思考込み）の最大: {max(r['output_tokens'] for r in rows)} / {max(map(max_tokens, cases))}", "",
                        summarize(rows), "", "## 期待と合わなかった出力", "", differences(rows, cases)])
    (args.out / f"{stamp}.md").write_text(report, encoding="utf-8")
    print(summarize(rows))
    print(f"費用 ${total:.3f}\n{raw}\n{args.out / f'{stamp}.md'}")


if __name__ == "__main__":
    main()
