#!/bin/bash
# PR を出す前に通すチェック。手元の Mac、Claude Code の Stop hook、クラウドのセッション（Ubuntu）、CI で同じものを使う。
# 使い方: Scripts/check.sh
#   全部の検査を走らせ、最後に不合格と飛ばしたものを一覧にする。1 つでも不合格なら終了コード 1。
#   ホストテスト（HostTests/run_all.sh、約 20 秒）は Swift のコンパイルが要るので Mac でだけ動く。
#   Mac 以外では Swift の要らない検査だけ走らせ、飛ばしたものを表示する。
#   CHECK_REQUIRE_HOSTTESTS=1 を付けると、ホストテストを飛ばした場合も不合格にする（CI 用）。
#   別のソースを検査するとき: COSCAM_SRC=/path/to/CosplayCamera Scripts/check.sh
# 入れていないもの: Scripts/build_unsigned.sh（Vendor/ 約 630MB と Metal Toolchain が要り、数分かかる）。
set -u
cd "$(dirname "$0")/.." || exit 1
SRC=${COSCAM_SRC:-$PWD/CosplayCamera}
failed=""
skipped=""

step() { # step 名前 コマンド...
  local name=$1
  shift
  printf '== %s\n' "$name"
  if "$@"; then
    printf 'OK  %s\n' "$name"
  else
    printf 'NG  %s\n' "$name"
    failed="$failed  - $name"$'\n'
  fi
}

# スクリプト・JSON・Python が構文として壊れていないか
check_syntax() {
  local rc=0 f
  for f in Scripts/check.sh .claude/hooks/on-stop.sh; do
    bash -n "$f" || rc=1
  done
  if command -v zsh > /dev/null 2>&1; then
    for f in HostTests/run_all.sh Scripts/build_unsigned.sh; do
      zsh -n "$f" || rc=1
    done
  fi
  python3 -I - << 'PY' || rc=1
import ast
import json
import pathlib
import sys

bad = 0
for p in [pathlib.Path(".claude/settings.json"), *sorted(pathlib.Path("HostTests").rglob("*.json"))]:
    try:
        json.loads(p.read_text())
    except Exception as e:
        print(f"JSON として読めない: {p}: {e}")
        bad = 1
for p in sorted(pathlib.Path("HostTests").rglob("*.py")):
    try:
        ast.parse(p.read_text(), str(p))
    except SyntaxError as e:
        print(f"Python の構文エラー: {p}: {e}")
        bad = 1
sys.exit(bad)
PY
  return $rc
}

# 署名チーム・プロビジョニング・OAuth クライアント ID がコミットに入っていないか（CLAUDE.md「守ること」）。
# 見るのはコミット済み（HEAD）とステージ済みの内容。作業ツリーに置いただけの自分の署名設定は対象外。
check_secrets() {
  local rc=0 where label pbx plist hit
  for where in HEAD: :; do
    label="コミット済み"
    [ "$where" = : ] && label="ステージ済み"
    pbx=$(git show "${where}CosplayCamera.xcodeproj/project.pbxproj" 2> /dev/null) || continue
    plist=$(git show "${where}Config/Info.plist" 2> /dev/null) || continue
    hit=$(printf '%s\n' "$pbx" | grep -E 'DEVELOPMENT_TEAM = ' | grep -v -E 'DEVELOPMENT_TEAM = "";')
    if [ -n "$hit" ]; then
      echo "DEVELOPMENT_TEAM が空でない（$label）"
      rc=1
    fi
    hit=$(printf '%s\n' "$pbx" | grep -E 'PROVISIONING_PROFILE(_SPECIFIER)? = ' | grep -v -E ' = "";')
    if [ -n "$hit" ]; then
      echo "プロビジョニングプロファイルが指定されている（$label）"
      rc=1
    fi
    hit=$(printf '%s\n' "$plist" | grep 'googleusercontent' | grep -v 'YOUR-GOOGLE-OAUTH-CLIENT-ID')
    if [ -n "$hit" ]; then
      echo "Config/Info.plist の OAuth クライアント ID が置き換えられている（$label）"
      rc=1
    fi
  done
  return $rc
}

step "構文（シェル・JSON・Python）" check_syntax
if git rev-parse --git-dir > /dev/null 2>&1; then
  step "秘密の値がコミットに入っていない" check_secrets
else
  skipped="$skipped  - 秘密の値の検査（git の作業フォルダではない）"$'\n'
fi

if command -v zsh > /dev/null 2>&1 && command -v xcrun > /dev/null 2>&1 && xcrun -f swiftc > /dev/null 2>&1; then
  step "ホストテスト（HostTests/run_all.sh）" zsh HostTests/run_all.sh
else
  step "wiring（文字列の検査。Swift 不要）" python3 -I HostTests/tools/judge.py wiring HostTests/unit_timing/wiring.json "$SRC"
  if [ "${CHECK_REQUIRE_HOSTTESTS:-}" = 1 ]; then
    echo "NG  ホストテストを走らせられない（zsh と xcrun swiftc が要る）"
    failed="$failed  - ホストテスト（走らせられなかった）"$'\n'
  else
    skipped="$skipped  - ホストテストの残り 10 種（Swift のコンパイルが要るので Mac だけ。CI の macOS ジョブが走らせる）"$'\n'
  fi
fi

echo "== まとめ"
if [ -n "$skipped" ]; then
  printf '飛ばした検査:\n%s' "$skipped"
fi
if [ -n "$failed" ]; then
  printf '不合格:\n%s' "$failed"
  exit 1
fi
if [ -n "$skipped" ]; then
  echo "走らせた検査は全部合格"
else
  echo "全部合格"
fi
