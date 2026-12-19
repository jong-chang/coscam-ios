#!/bin/bash
# Claude Code の Stop hook。前に合格したときから作業フォルダが変わっていたら Scripts/check.sh を走らせ、
# 不合格なら Claude を止めずに差し戻す（終了コード 2）。3 回差し戻しても直らなければ、そう知らせて止まらせる。
# その場合は不合格のまま止まっているので、マージの前に Scripts/check.sh か CI の結果を必ず見る。
# 状態は .build/check-hook/ に置く（.build/ は git の対象外）。
cd "${CLAUDE_PROJECT_DIR:-.}" || exit 1
[ -f Scripts/check.sh ] || exit 0

state=.build/check-hook
runs=.build/hosttests
mkdir -p "$state" || exit 1

# いまの作業フォルダの指紋（コミット・追跡ファイルの差分・ステージの中身・未追跡ファイルの中身）
fingerprint() {
  {
    git rev-parse HEAD
    git diff HEAD --binary
    git diff --cached --binary
    git ls-files --others --exclude-standard
    git ls-files --others --exclude-standard | git hash-object --stdin-paths
  } 2> /dev/null | git hash-object --stdin 2> /dev/null
}

# この hook が作ったホストテストの出力は最新 3 回分だけ残す（手で走らせた分は消さない）
prune_runs() {
  local before=$1 name total
  comm -13 <(printf '%s\n' "$before" | sort) <(ls -1 "$runs" 2> /dev/null | sort) >> "$state/runs"
  total=$(wc -l < "$state/runs")
  [ "$total" -gt 3 ] || return 0
  head -n $((total - 3)) "$state/runs" | while read -r name; do
    case $name in
      [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]) rm -rf "${runs:?}/$name" ;;
    esac
  done
  tail -n 3 "$state/runs" > "$state/runs.tmp" && mv "$state/runs.tmp" "$state/runs"
}

fp=""
git rev-parse --git-dir > /dev/null 2>&1 && fp=$(fingerprint)
# 前に合格したときから何も変わっていなければ、走らせ直さない
if [ -n "$fp" ] && [ "$fp" = "$(cat "$state/last-pass" 2> /dev/null)" ]; then
  rm -f "$state/tries"
  exit 0
fi

before=$(ls -1 "$runs" 2> /dev/null)
bash Scripts/check.sh > "$state/check.log" 2>&1 < /dev/null
rc=$?
prune_runs "$before"

# 合格。Claude は止まってよい
if [ "$rc" = 0 ]; then
  [ -n "$fp" ] && printf '%s\n' "$fp" > "$state/last-pass"
  rm -f "$state/tries"
  exit 0
fi

# 3 回差し戻しても不合格のまま。止まらせて、そう知らせる
echo try >> "$state/tries"
if [ "$(wc -l < "$state/tries")" -gt 3 ]; then
  rm -f "$state/tries"
  echo '{"systemMessage": "Scripts/check.sh が 3 回差し戻しても不合格のままです。マージの前に結果を確認してください。"}'
  exit 0
fi

# 何が不合格だったかを Claude に見せて差し戻す
{
  echo "Scripts/check.sh が不合格:"
  tail -n 80 "$state/check.log" | tail -c 8000
  echo "検査のほうが間違っている、または必要なものに手が届かないときは、迂回せずに何が妨げになっているかを報告する。"
} >&2
echo "Checks failed"
exit 2
