# COSCAM

iPhone 用カメラアプリ。Godox A2 フラッシュを BLE で同期発光させて RAW（DNG）で撮る。
概要・動作要件・ビルド手順・依存の入手方法・フォルダの構成は `README.md` にある。

ここに書くのは、コードを読んだだけでは分からない事情と、開発上の決まりだけ。

## 現状

- 多灯撮影（A2 を 3 台、BLE）の経路は 3 台固定。1 灯・2 灯を含め、台数と各灯の設定を選べるようにするのが今後の課題。
- 多灯撮影の経路は、機種 `iPhone19,7` の完全一致と iOS 27.0.1 以上を求める（`CosplayCamera/A2OrdinaryHardwareEnvelope.swift`）。
  それ以外の機種・版では多灯撮影を拒否する。実際の機種と版は撮影ごとの `configuration.json` の `hardwareOS` に残る。
  発光タイミングの定数は iOS 27.0.1 で測ったもの。iOS を上げたら確認撮影をする。
- カメラの調整スライドバー UI（`CameraAdjustmentRails.swift`、`CameraEdgeSlider.swift`、`CameraSliderScale.swift`）は残す。
- Google ドライブ共有（`DriveSharing.swift`）とレタッチ（`Photo*.swift`）は現在手を入れていない。削除や大きな変更はメンテナーに確認する。

## 読んだだけでは分からないこと

- `Vendor/`（MediaPipe の xcframework など、約 630MB）は git に入れていない。無いとビルドできない。入手と照合の手順は `README.md`。
- `DEVELOPMENT.md` は 2026-10-23 時点の古い設計メモ（多灯の記述がない）。書き直すまで当てにしない。

## ビルドとテスト

- ビルド: `Scripts/build_unsigned.sh`（署名なし Release、`.build/` に出力）。
  研究用フラグ・`Config/Info.plist`・版番号はプロジェクト内にあり、コマンドでの上書きは不要。
  Xcode に Metal Toolchain が入っていないと `.metal` のコンパイルで失敗する（`xcodebuild -downloadComponent MetalToolchain`）。
- 版番号: `CosplayCamera.xcodeproj/project.pbxproj` の `MARKETING_VERSION` と `CURRENT_PROJECT_VERSION`。
- 署名: `DEVELOPMENT_TEAM` は空。実機に入れるときは各自のチームを Xcode で設定する（コミットしない）。
- テスト: `HostTests/run_all.sh`（約 20 秒、不合格なら終了コード 1）。
  検査できるのは製品ソースから切り出した計算部分と、文字列で確かめる配線だけ。
  撮影・BLE・再試行の流れは実機でしか確かめられない。
- PR の前のチェック: `Scripts/check.sh`（構文、秘密の値、ホストテスト。CI も同じものを走らせる）。
  Claude Code では作業を終えるたびに hook（`.claude/hooks/on-stop.sh`）がこれを走らせ、不合格なら差し戻す。
  変更の確かめ方は `.claude/skills/verify/SKILL.md`。
- 実機に入れる版は、事前に独立したレビューで `NO_BLOCKING_BUG` を取る。順番は レビュー → きれいな状態からビルド → 署名 → 導入前確認 → 導入 → 起動確認。
  レビュー記録（依頼文と報告の全文、見たコミット）は `Reviews/<版>/review.md` に残す。
- 署名・導入のスクリプトはこのリポジトリに含まれない。

## 守ること

- 同期の閾値・タイムアウト・ガードを勝手に緩めない。テストを通すためにガードを変えない。緩める必要があるときはメンテナーに確認する。
  発光タイミングの値は実機で測ったもので、撮影の流れはホストテストでは確かめられないため。
- 合否の基準を決めるファイル（`Scripts/check.sh`、`.claude/` の hook と設定、`HostTests/tools/`、`HostTests/policy/expected-failures.txt`）は
  Claude からは編集できない（`.claude/settings.json` の deny）。検査のほうが間違っていると思ったら、迂回せずにそう報告する。
- 未コミットの変更を捨てるコマンド（`git reset --hard`、`git clean`、`git restore` など）と PR のマージも同じ deny で止めてある。
  捨てた変更や、`git clean -x` で消える `Vendor/` は戻せないため。マージはメンテナーがする。
- 失敗した発光コマンド（Time / Take）を再送しない。busy を強制解除しない。
- 端末内の DNG・写真参照・設定を壊さない・上書きしない。
- 実機の操作（導入・撮影・発光）は、端末の持ち主の了承を得てから。
- 秘密の値（トークン、各種 ID、署名チーム、OAuth クライアント ID）をコミットしない。
