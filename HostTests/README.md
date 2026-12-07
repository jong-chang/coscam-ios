# ホストテスト

Mac だけで動くテスト（実機・フラッシュ不要）。

```bash
HostTests/run_all.sh
```

1 つでも不合格なら終了コード 1。結果とログは `.build/hosttests/<日時>/` に残る。
別のソースを検査するときは `COSCAM_SRC=/path/to/CosplayCamera HostTests/run_all.sh`。

## 何を検査しているか

どのテストも、製品ソースの一部をそのまま切り出してコンパイルし、ドライバから呼ぶ。テスト用に書き直したコードは検査していない。

- `unit_timing`（364 件、R30）: フラッシュごとの遅れ補正と発光遅延の計算。
- `wiring`（11 件、R30・R31）: 遅れ補正と iOS の確認が製品の経路に入っているか。ソース中の文字列の出現数を期待値と比べる。
  出現数しか見ないので、条件を逆にしたり結果を無視したりする変更は検出できない。
- `hardware_os`（79 件、R31）: 機種は完全一致、iOS は 27.0.1 以上という判定と、その記録内容。
- `journal`（65 件、R25〜R29）: 撮影記録の保存、世代交代、自動再試行の定数。
- `clock`（31 件、R24）: 時計合わせの判定。R23 のソースとの差分、実機で記録した窓の再生、独立した参照実装との一致。
- `r23`（52 件）: 光量コード、設定送信の内容、充電待ちの計算。
- `usability`（23 件）と `exposure`（12 件、R22）: 露出・レンズ・WB の許可範囲。
- `menu`（21 件、R22）: 調整スライダーの直接選択メニューと表示値。
- `bayer`（14 件、R22）: レンズごとの RAW 形式の選び方。
- `policy`（57 件、R22）: 同期の閾値やガードがソースに残っているか（文字列）。

検査数は `run_all.sh` に固定してある。検査が黙って減ると不合格になるので、増減させたら数字も直す。

## 検査していないもの

- 撮影の流れそのもの（`CameraModel.startNormalNGroup`、`ExternalFlash`、`A2GroupCaptureTransport` の送信と発光）。実機でしか確かめられない。
- BLE の通信、継続接続、自動再試行の実際の動き。
- 画面（SwiftUI）。

## 入れなかった旧テスト

- R23 の `evaluate_r23_source.py`: 「R23 が R22v7 から変えた箇所」を確かめる、その版かぎりの差分監査。後の版では成り立たない。
- R22v7 の時計結果との一致: R24 で時計判定を意図して変えたため役目を終えた。`clock` が代わり。
  この影響で `policy` の 1 件が常に失敗する。`policy/expected-failures.txt` に理由つきで載せてあり、それ以外の失敗は不合格になる。
- 版フォルダの `Tests/`（11/03 以前の部品テスト、疑似 BLE の送信テストを含む）: 当時のソースに固定されていて今のソースではコンパイルできない。
  送信テストを今のソースに合わせて作り直すのが、次にやる価値の高い作業。

## 由来

ドライバと切り出しスクリプトは、版フォルダ `MultiA2Development-v1/Analysis/` の各版から中身を変えずに持ってきた
（R30 `UnitTimingDriver.swift`、R29v2 `JournalDriver.swift`、R24v2 の時計テスト、R23v2 `R23Tests.swift`、R22v7 の各テスト）。
`clock/base/`、`r23/ref-r22v7/`、`usability/ref-r22v3/` は比較用の過去ソースで、git のタグ `R23-AdaptiveReady-v2`、
`R22-UsabilityGuards-v7`、`R22-UsabilityGuards-v3` と同じ内容。
新しく書いたのは `run_all.sh` と `tools/`（実行と合否判定）だけ。

`r23/power-code-evidence.json` の `trace` 欄は、元の BLE 記録（PKLG）の置き場を指す。公開用に手元の絶対パスの先頭を
`<local-archive>/` に置き換えた（それ以降のファイル名はそのまま）。PKLG 自体はこのリポジトリに含まれず、テストもこの欄を読まない。
