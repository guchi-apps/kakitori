#!/usr/bin/env python3
"""「Sign in with ChatGPT」で、ChatGPT のサブスク枠が使えるかを確かめる（#239）。標準ライブラリだけで動く。

  python3 eval/siwc.py login    # 表示した URL を手元のブラウザで開き、移った先の URL を貼る
  python3 eval/siwc.py models   # このアカウントで選べるモデル

オープンソース・ローカル動作のアプリ向けの手順（https://developers.openai.com/siwc）に沿う。
戻り先は 127.0.0.1 と決まっているので、ブラウザが別の PC にあると移った先は開けない。
そのときのアドレス欄の URL を貼れば続けられる。
トークンはリポジトリの外（~/.config/kakitori-eval/chatgpt.json、本人だけが読める）に置き、画面には出さない。
"""
import base64
import hashlib
import json
import os
import pathlib
import secrets
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

ISSUER = "https://auth.openai.com"
AUTHORIZE_URL = f"{ISSUER}/api/accounts/authorize"
TOKEN_URL = f"{ISSUER}/api/accounts/oauth/token"
RESOURCE = "https://api.openai.com/v1"
REDIRECT_URI = "http://127.0.0.1:53682/auth/callback"
PLAN_SCOPE = "chatgpt.tokens.use.direct"
SCOPES = f"openid profile email offline_access resource.invoke {PLAN_SCOPE}"
STORE = pathlib.Path.home() / ".config" / "kakitori-eval" / "chatgpt.json"


def load():
    return json.loads(STORE.read_text()) if STORE.exists() else {}


def save(record):
    """書きかけが残らないように、別のファイルへ書いてから置き換える"""
    STORE.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    temporary = STORE.with_suffix(".tmp")
    descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(descriptor, "w") as file:
        json.dump(record, file)
    os.replace(temporary, STORE)


def fetch(request):
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        sys.exit(f"エラー {error.code}: {error.read().decode(errors='replace')[:500]}")


def token_request(fields):
    body = urllib.parse.urlencode({**fields, "resource": RESOURCE}).encode()
    return fetch(urllib.request.Request(TOKEN_URL, data=body,
                                        headers={"content-type": "application/x-www-form-urlencoded"}))


def with_tokens(record, tokens):
    record.update({k: tokens[k] for k in ("access_token", "refresh_token", "id_token") if k in tokens})
    if "scope" in tokens:
        record["scopes"] = tokens["scope"].split()
    record["expires_at"] = time.time() + tokens["expires_in"]
    return record


def claims(id_token):
    """署名は確かめない。トークンの受け口から TLS で直接受け取ったものだけを読む"""
    part = id_token.split(".")[1]
    return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))


def access_token():
    """期限が近ければ更新して返す。更新のたびにリフレッシュトークンも入れ替わるので、同時に何本も動かさない"""
    record = load()
    if "refresh_token" not in record:
        sys.exit("先に python3 eval/siwc.py login を実行してください")
    if time.time() > record["expires_at"] - 300:
        tokens = token_request({"grant_type": "refresh_token", "client_id": record["client_id"],
                                "refresh_token": record["refresh_token"]})
        save(with_tokens(record, tokens))
    return record["access_token"]


def login():
    record = load()
    record.setdefault("host_id", f"urn:uuid:{uuid.uuid4()}")
    save(record)
    state, nonce = secrets.token_urlsafe(24), secrets.token_urlsafe(24)
    verifier = secrets.token_urlsafe(48)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    query = {"response_type": "code", "redirect_uri": REDIRECT_URI, "scope": SCOPES, "resource": RESOURCE,
             "state": state, "nonce": nonce, "code_challenge": challenge, "code_challenge_method": "S256",
             "ext_agent_host_id": record["host_id"]}
    if "client_id" in record:
        query["client_id"] = record["client_id"]
    else:
        query.update(client_id="dynamic_agent_client", agent_name_hint="kakitori")
    print("次の URL をブラウザで開いて、ChatGPT へのログインと許可をしてください。\n")
    print(f"{AUTHORIZE_URL}?{urllib.parse.urlencode(query)}\n")
    print("許可の後は 127.0.0.1 の開けないページへ移ります。アドレス欄の URL を全部コピーして貼ってください。")
    returned = urllib.parse.parse_qs(urllib.parse.urlsplit(input("URL: ").strip()).query)
    answer = {k: v[0] for k, v in returned.items()}
    if answer.get("state") != state:
        sys.exit("state が一致しません。login をやり直して、新しい URL を開いてください")
    if "error" in answer:
        sys.exit(f"許可されませんでした: {answer['error']} {answer.get('error_description', '')}")
    client_id = answer.get("client_id", record.get("client_id"))
    if not client_id or "code" not in answer:
        sys.exit("URL に code か client_id がありません")
    tokens = token_request({"grant_type": "authorization_code", "client_id": client_id, "code": answer["code"],
                            "code_verifier": verifier, "redirect_uri": REDIRECT_URI})
    identity = claims(tokens["id_token"])
    audience = identity["aud"] if isinstance(identity["aud"], list) else [identity["aud"]]
    if identity.get("nonce") != nonce or identity.get("iss") != ISSUER or client_id not in audience:
        sys.exit("ID トークンの内容が一致しません")
    record["client_id"] = client_id
    save(with_tokens(record, tokens))
    if PLAN_SCOPE not in record.get("scopes", []):
        sys.exit("ログインはできましたが、ChatGPT のプランの利用は許可されていません")
    print(f"ログインできました。プランの利用も許可されています。保存先: {STORE}")


def models():
    request = urllib.request.Request(f"{RESOURCE}/models",
                                     headers={"authorization": f"Bearer {access_token()}"})
    for model in fetch(request)["models"]:
        if model.get("visibility") == "list":
            print(f"{model['slug']}\t{model.get('display_name', '')}")


if __name__ == "__main__":
    commands = {"login": login, "models": models}
    if len(sys.argv) != 2 or sys.argv[1] not in commands:
        sys.exit(__doc__)
    commands[sys.argv[1]]()
