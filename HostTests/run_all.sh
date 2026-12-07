#!/bin/zsh
# COSCAM ホストテスト一式（Mac だけで動く。実機・フラッシュ不要）。
# 使い方: HostTests/run_all.sh
#   1 つでも不合格なら終了コード 1。結果とログは .build/hosttests/<日時>/ に残る。
#   別のソースを検査するとき: COSCAM_SRC=/path/to/CosplayCamera HostTests/run_all.sh
# 検査しているのは製品ソースから切り出した計算部分と、文字列で確かめる配線だけ。
# 撮影・BLE・再試行の流れそのものは実機でしか確かめられない（HostTests/README.md）。
set -u
setopt pipefail
H=${0:A:h}; ROOT=${H:h}
P=${COSCAM_SRC:-$ROOT/CosplayCamera}
RUN=$ROOT/.build/hosttests/$(date +%Y%m%d-%H%M%S)
mkdir -p $RUN
SW=(xcrun swiftc -O)
J=(python3 -I $H/tools/judge.py)
typeset -a SUMMARY
fail=0

# 実行に失敗（コンパイルエラーなど）したら不合格。成功したら結果ファイルを judge.py で判定する。
run() { # run NAME 関数 判定の引数...
  local name=$1 fn=$2; shift 2
  local verdict
  if $fn > $RUN/$name.log 2>&1; then
    verdict=$($J "$@") || fail=1
  else
    verdict="NG 実行エラー（$RUN/$name.log）"; fail=1
  fi
  SUMMARY+=("$(printf '%-12s %s' $name "$verdict")")
  printf '%-12s %s\n' $name "$verdict"
}

# R30: フラッシュごとの遅れ補正と発光遅延の計算
unit_timing() {
  local D=$RUN/unit_timing; mkdir -p $D/src
  python3 -I $H/tools/slice_between.py $P/A2GroupR23AdaptiveReady.swift 'enum A2GroupR25FireDelay {' '// MARK: - (2) FEC8 diagnostic log' $D/src/FireTiming.swift &&
  cp $H/unit_timing/UnitTimingDriver.swift $D/src/main.swift &&
  $SW -o $D/driver $D/src/main.swift $D/src/FireTiming.swift &&
  $D/driver $D/result.json
}
# R30・R31: 遅れ補正と iOS の確認が製品の経路に入っているか（ソース文字列の出現数）
wiring() { true }
# R31: 機種は完全一致、iOS は 27.0.1 以上という判定
hardware_os() {
  local D=$RUN/hardware_os; mkdir -p $D
  cp $H/hardware_os/HardwareOSDriver.swift $D/main.swift &&
  $SW -o $D/driver $D/main.swift $P/A2OrdinaryHardwareEnvelope.swift &&
  $D/driver $D/result.json
}
# R25〜R29: 撮影記録（ジャーナル）の保存・世代交代・自動再試行の定数
journal() {
  local D=$RUN/journal; mkdir -p $D/src
  cp $P/CaptureAttemptJournal.swift $D/src/ &&
  python3 -I $H/tools/slice_between.py $P/A2GroupR23AdaptiveReady.swift 'enum A2GroupR25FireDelay {' '// MARK: - (2) FEC8 diagnostic log' $D/src/FireDelay.swift &&
  cp $H/journal/JournalDriver.swift $D/src/main.swift &&
  $SW -o $D/driver $D/src/main.swift $D/src/CaptureAttemptJournal.swift $D/src/FireDelay.swift &&
  $D/driver $D/work $D/result.json
}
# R24: 時計合わせの判定。R23 のソースとの差分、実機で記録した窓の再生、独立した参照実装との一致
clock() {
  local D=$RUN/clock x; mkdir -p $D/base $D/cand
  python3 -I $H/clock/slice.py $H/clock/base/A2ClockProjection.swift $D/base/A2ClockProjection.slice.swift &&
  python3 -I $H/clock/slice.py $P/A2ClockProjection.swift $D/cand/A2ClockProjection.slice.swift || return 1
  for x in base cand; do
    cp $H/clock/ClockDriver.swift $D/$x/main.swift &&
    $SW -o $D/$x/driver $D/$x/main.swift $D/$x/A2ClockProjection.slice.swift &&
    $D/$x/driver $H/clock/windows-r1.json $D/$x/result.json || return 1
  done
  python3 -I $H/clock/evaluate_r24.py $H/clock/windows-r1.json $D/base/result.json $D/cand/result.json $D/evaluation.json
}
# R23: 光量コード、設定送信の内容、充電待ちの計算
r23() {
  local D=$RUN/r23; mkdir -p $D
  python3 -I $H/r23/slice_r23.py $P $H/r23/ref-r22v7 $D/src &&
  cp $H/r23/R23Tests.swift $D/src/main.swift &&
  $SW -o $D/t $D/src/main.swift $D/src/A2GroupR23AdaptiveReady.swift $D/src/Generated-R23Prep.swift $D/src/Generated-V7Ref.swift &&
  $D/t $H/r23/power-code-evidence.json $D/result.json $H/r23/latency-calibration-r1.json
}
# R22: 露出・レンズ・WB の許可範囲（R22v3 との差分）
usability() {
  local D=$RUN/usability; mkdir -p $D
  python3 -I $H/usability/slice_usability.py $H/usability/ref-r22v3/A2OpticalPolicy.swift $P/A2OpticalPolicy.swift $D/Generated-UsabilitySlices.swift &&
  cp $H/usability/UsabilityTests.swift $D/main.swift &&
  $SW -o $D/t $D/main.swift $D/Generated-UsabilitySlices.swift &&
  $D/t > $D/usability-evaluation.json
}
exposure() { # usability の切り出しを使う
  local D=$RUN/exposure; mkdir -p $D
  cp $H/usability/V7ExposureTests.swift $D/main.swift &&
  $SW -o $D/t $D/main.swift $RUN/usability/Generated-UsabilitySlices.swift &&
  $D/t $D/result.json
}
# R22: 調整スライダーの直接選択メニューと表示値
menu() {
  local D=$RUN/menu; mkdir -p $D
  python3 -I $H/menu_bayer/slice_v5_menu.py $P/CameraEdgeSlider.swift $D/Slice.swift &&
  cp $H/menu_bayer/V5MenuTests.swift $D/main.swift &&
  $SW -o $D/t $D/main.swift $D/Slice.swift &&
  $D/t $D/result.json
}
# R22: レンズごとの RAW 形式の選び方
bayer() {
  local D=$RUN/bayer; mkdir -p $D
  python3 -I $H/menu_bayer/slice_v6_bayer.py $P/CameraModel.swift $D/Slice.swift &&
  cp $H/menu_bayer/V6BayerTests.swift $D/main.swift &&
  $SW -o $D/t $D/main.swift $D/Slice.swift &&
  $D/t $D/result.json
}
# R22: 同期の閾値やガードがソースに残っているか（文字列）。合否は judge.py が expected-failures.txt と比べる
policy() {
  local D=$RUN/policy; mkdir -p $D/HostTest $D/Project
  ln -s $P $D/Project/CosplayCamera &&
  cp $H/policy/evaluate_r22_policy.py $D/HostTest/ &&
  cp $RUN/usability/usability-evaluation.json $D/HostTest/ || return 1
  python3 -I $D/HostTest/evaluate_r22_policy.py
  test -f $D/HostTest/policy-evaluation.json
}

echo "ソース: $P"
run unit_timing unit_timing passfail $RUN/unit_timing/result.json 364
run wiring      wiring      wiring   $H/unit_timing/wiring.json $P
run hardware_os hardware_os passfail $RUN/hardware_os/result.json 79
run journal     journal     journal  $RUN/journal/result.json 65
run clock       clock       checks   $RUN/clock/evaluation.json 31
run r23         r23         checks   $RUN/r23/result.json 52
run usability   usability   checks   $RUN/usability/usability-evaluation.json 23
run exposure    exposure    checks   $RUN/exposure/result.json 12
run menu        menu        menu     $RUN/menu/result.json 21
run bayer       bayer       checks   $RUN/bayer/result.json 14
run policy      policy      policy   $RUN/policy/HostTest/policy-evaluation.json 57 $H/policy/expected-failures.txt

{ echo "ソース: $P"; print -l $SUMMARY; [[ $fail == 0 ]] && echo "全体: 合格" || echo "全体: 不合格" } > $RUN/summary.txt
[[ $fail == 0 ]] && echo "全体: 合格（$RUN）" || echo "全体: 不合格（$RUN）"
exit $fail
