# Review instructions

このリポジトリでの「失敗」は次のどれか。見つけたら常に Important。

- 同期の閾値・タイムアウト・ガードが緩む、または外れる（多灯撮影の機種と iOS の条件を含む）。
- 失敗した発光コマンド（Time / Take）を再送する。busy を強制解除する。
- 端末内の DNG・写真参照・設定を壊す、上書きする。
- 秘密の値（署名チーム、プロビジョニング、OAuth クライアント ID、トークン）がコミットに入る。

指摘の書き方と、見る場所:

- 動きについての指摘には、根拠になるファイルと行を付ける。
- 同じ形の問題がほかにもあるなら、そう書く。全部まとめて直せるように。
- 撮影・BLE・再試行の経路（`CameraModel`、`ExternalFlash`、`A2Group*`）が変わったら、実機で何を確かめたかが PR に書いてあるかを見る。
  ホストテストはこの経路を検査していない。書いていなければ Important。
- `HostTests/run_all.sh` の検査数が減る、`HostTests/policy/expected-failures.txt` に行が増える、`HostTests/tools/` や
  `Scripts/check.sh` が変わる。どれも合否の基準を動かす変更なので、理由が PR に書いていなければ Important。
- `wiring` と `policy` は文字列の出現数しか見ない。条件を逆にする変更や結果を無視する変更は、テストが通っていてもコードを読んで確かめる。
- `Package.resolved`、モデルのバイナリ、CI がすでに検査していることは飛ばす。
- 書き方や名前の好みは Nit。Nit は多くても 5 件まで。
