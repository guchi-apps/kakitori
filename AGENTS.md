# kakitori — Agent 向けガイド

エージェント向けのルールは [`CLAUDE.md`](./CLAUDE.md) にまとめている。作業の前に読むこと。

- ブランチ: `issue-<番号>` を `develop` から切り、`develop` 向けに PR
- 検証: `python3 ios/scripts/check-project.py`（どこでも）、`ios/scripts/remote-build-check.sh`（Mac mini でのビルド）
- Linux ではビルド・実機確認ができない。できていないことを、できたように書かない
