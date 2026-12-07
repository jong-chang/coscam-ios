> **Status.** Historical design notes, last substantively updated 2026-10-23. They predate the multi-flash (A2 group) work and
> are not maintained; prefer `README.md`, `CLAUDE.md` and `HostTests/README.md`. For publication, private operating rules,
> device-session logs and absolute paths were removed. Validation files and `work/…` folders mentioned below
> (for example `RetouchValidation-2026-10-01.md`) are not part of this repository.

# Product and internal tooling

The ordinary Debug and Release configurations are product builds. `DEBUG` alone does not enable experimental controls, auto-capture entrypoints, runtime inspection, or photo-export launch routes. `CameraDeveloperTools` is the sole reader of launch arguments and returns an empty argument list in product builds.

Internal tools additionally require the explicit `COSCAM_INTERNAL_TOOLS` compile condition. Do not install an internal build over a user's product build or start a diagnostic launch while the user is using the camera. Build it with a different bundle identifier (for example, the product identifier with an `.internal` suffix), and run capture/flash diagnostics only when separately authorized.

## Source boundaries

- `CameraApp.swift`: application entry and authentication URL handling.
- `CameraModel.swift`: camera-session ownership, exposure/white balance, capture and flash coordination. Its internal experiment entrypoints are gated at compilation; normal startup does not call them.
- `CameraView.swift`: ordinary camera controls and settings. Diagnostic panels/overlays are omitted unless explicitly building internal tools.
- `CameraPreview.swift`, `CameraLevel.swift`, `CameraTrackingTypes.swift`: preview and tracking/guide support.
- `ShootingSets.swift`, `CameraPhotoViews.swift`: library state and photo browsing/sharing/deletion.
- `ExternalFlash.swift`, `ExternalFlashControls.swift`: flash communication and its user interface.
- `CameraDeveloperTools.swift`, `CameraComparisonTools.swift`: development-feature boundary and optional comparison viewer.
- `CameraControls.swift`, `CameraZoomPolicy.swift`, `CameraControlUpdates.swift`: device capabilities, product zoom range and coalesced live adjustments.

## Behavior contracts

- Physical camera zoom factors remain native in capture/synchronization. UI zoom is main-camera-equivalent; e.g. 4x telephoto × native 2x crop = displayed 8x.
- The current product slider extends to displayed 40x, intersected with the device's available native maximum. AVFoundation's theoretical >100x crop limits are not product slider limits. This is a product range, not a promise of optical quality or matching stock Camera processing.
- Zoom travel is logarithmic; exposure compensation is linear. During a drag, update only that control and coalesce obsolete values. On release, settle the full configuration before capture/flash preparation.
- Main 1/1.2/1.5/2 framing shortcuts remain available when another physical camera is selected. They switch to the main camera and then apply its crop.
- Re-tapping a selected framing restores its flash baseline only when external flash is already on. Flash off stays off; auto/aperture-priority mode and control visibility are preserved.
- External flash currently uses manual exposure. Hiding adjustment controls changes visibility only. Flash power is shown in the camera panel only when flash and adjustment visibility are both on.

## Photo retouch dependencies

Photo editing uses Vision to locate faces, MediaPipe Tasks 0.10.21 to analyze each face and segment skin and hair, and the app's Core Image/Metal renderer for edits. Inference is confined to the photo editing queue. No models or retouch inference are used during camera capture. Face geometry and bounded confidence masks are saved with each edit so export does not repeat inference. Skin masks use face crops; hair masks use the whole oriented image, with connected components assigned conservatively to detected faces. Ambiguous shared hair boundaries are left unchanged. Version 4 analysis adds a per-person neck mask from body-skin segmentation and a soft region below the chin. Hair, clothes and ambiguous neighboring regions are protected. Older edits retain saved geometry; entering the editor upgrades geometry only when that edit is changed. The skin-tone mask now follows connected segmented facial skin above the mesh oval, which is not the hairline. This corrects the forehead cutoff in existing saved tone edits as well.

Restore the pinned official frameworks before a clean build as described in `README.md` (Vendor section); they are checked against `Config/Vendor.sha256`. The two models are tracked in `CosplayCamera/`; no runtime model download is required. The static XCFrameworks and graph libraries are linked only into the app target. Apple device and simulator graph archives are different. `MediaPipe-LICENSE.txt` ships with the app; the archive license files are retained under Vendor. The code and model versions are documented there. Do not substitute model weights based solely on the code repository's license.

The editor groups controls into face, skin, makeup and hair. Chin length, jaw width, eyebrow height and nose width have separate signed controls. Neck wrinkle reduction lifts fine shadow creases within detected neck skin; it is disabled without a reliable region and does not promise removal of deep folds. Beauty and Ulzzang are built-in looks; any modified look, including the new controls, can be saved by name and applied to a selection. Skin brightness/warmth and hair brightness/color/shine are per-person, reusable as preset intensities/colors, and neutral when missing from older saved data. Hair controls are unavailable when a reliable hair region is not found. Presets applied to multiple photos re-detect geometry for each photograph. The beauty controls are local, bounded image operations, not generative reconstruction. The segmentation model can make mistakes around occlusions and unusual makeup. Compare protected regions, multiple people, orientation, saved-edit round trips and export before changing models or mask thresholds.

## Verification history

The 2026-09-30 release cleanup has isolated simulator UI fixtures under `work/release-cleanup` in the working project, with hardware application mocked and production button/gesture/state paths retained. Physical-device automated diagnostics are not part of the handoff. Do not equate simulator checks or build success with a new optical synchronization qualification.

## Retouch quality update (2026-10-01)

The main audience is women in their teens through forties. Presets should preserve skin texture, existing cosplay makeup and identity at ordinary strengths. Men and other ages remain supported; age and gender are not inferred to select or restrict a look. The built-in Natural and Rosy looks do not reshape the face. Beauty, Doll and Ulzzang use restrained shape values. Makeup Keep leaves shape and skin/makeup color parameters at zero. Named user presets and per-photo/per-person batch analysis remain available.

Detailed shape edits now use one inverse moving-least-squares similarity map in the original face coordinates. Complete lip/eye/brow/nose contours act as constraints; a fixed outer ring and smooth image boundary contain the deformation. A cell-corner Jacobian bound attenuates the whole field rather than creating local clipping seams. Safe full-strength maps are linearly interpolated in intensity, avoiding reversal near the upper end of a slider. Bitmap row order must be top-first when the bottom-first normalized mesh is sent to Core Image. The isolated device harness exercises the actual Metal mapping with a coordinate ramp to detect orientation mistakes. Legacy sparse face geometry retains its previous fallback until the editor upgrades that photo's analysis.

Skin smoothing and tone changes use the connected segmented skin and assigned neck region. Wide eyebrow-shaped holes have been removed. Fine dark-feature protection is continuous and restricted to the brow/eyelash neighborhood, so general facial shadows do not become untreated islands. Tone darkening protects those hairs less than brightening; highlight limiting scales RGB together to avoid independent-channel clipping. Segmentation and extreme manual settings can still expose imperfect boundaries; these are local image operations, not generative reconstruction.


Cheek tint adds bounded OKLab chroma at the original lightness rather than replacing hue/saturation with Color blend. Out-of-gamut additions are attenuated, and zero coverage returns the source sample unchanged. Gray-ramp checks exercise the actual Metal shader.


## Face editor follow-up (2026-10-01)

Face and color previews request more original pixels when viewing or crop zoom increases (4096 long-edge cap); same-asset resolution replacement retains the old image and viewport. Face remapping clips cubic interpolation to the central 2×2 sample range to prevent ringing without changing geometry. Standard and custom face presets share one catalog/menu, with six read-only built-ins independent of custom storage. Corrupt custom storage must never be overwritten with an empty list. Forehead wrinkle reduction is a separate neutral-by-default control, uses eyebrow-oriented connected skin minus expanded hair, and attenuates paired shadow/lit-rim detail without displacing pixels or removing isolated highlights. Old saved edits decode the new control as zero. See RetouchValidation-2026-10-01.md for the follow-up verification and unresolved exact user-report conditions.


## Retouch application audit and depth (2026-10-01)

Automatic photo enhancement includes serializable CIFaceBalance. Preserve filter order and supported parameter types, reject nonfinite values, and keep an empty native result as a valid no-op. A mixture of supported/unsupported filters keeps supported entries and logs the unsupported name; a nonempty native result with no serializable entries fails visibly. Renderer failures retain the previous preview and disable Apply; failed edit-store decoding must never overwrite the saved file.

Face preset pickers are explicit lists, shared by single and batch flows. Six built-ins are independent of custom storage. Re-selecting the same values still clears Before comparison; this UI state change must happen before equality-based early returns. Recipe names are resolved using the same per-face supported values as application. Check displayed pixels, persisted geometry/values, cold reopening and export rather than menu presence alone.

PhotoDepth.swift and PhotoDepth.metal implement optional per-photo depth blur. Depth Anything V2 Small F16 is tracked in `CosplayCamera/DepthAnythingV2SmallF16.mlpackage` (revision cfef6f6; source recorded in `CosplayCamera/DepthAnything-LICENSE.txt`). The package and bundled license are Apache-2.0; do not substitute larger variants without checking their licenses. Numeric masks use unmanaged color, and image coordinates are normalized to the oriented original. Keep depth per photo during batch color/face changes. Unsupported segmentation fails visibly; never silently run without person protection. Model work stays off the main thread and is unused during capture. See RetouchValidation-2026-10-01.md for physical vs simulator evidence and old-hardware limits.


## Extended face controls and hair boundaries (2026-10-01)

Face controls now permit 150 (and -150 for signed controls), with built-in recipes and the initial preset strength still at 100%. Retain old numerical meanings; do not multiply saved edits on load. MLS shape fields extend the same normalized displacement above 100, with a fixed safe extension bound calculated against 150 so bisection rounding cannot make an increasing slider reverse. Extended cell-corner Jacobians remain in 0.70–1.38; old <=100 bounds/output remain unchanged. Composite coverage for lips and hair remains <=1.

PhotoHairRefinement uses source-guided local hair/skin color, numeric confidence masks and soft feature protection. Skin reference search can reach 3 radii while the paint gate remains local. Independent skin-color rejection reduces scalp leakage at confident roots. A per-person confidence-weighted skin-color mean also suppresses skin-colored bright gaps inside otherwise confident dark hair, where no local skin-labelled neighbor exists. High-confidence opaque bangs may cover a detected eyebrow; avoid punching a gray eyebrow-shaped hole in them. hairRefinementVersion is independently versioned: reading old data and editing unrelated skin/shape values preserves the old hair mask and renderer, while an explicit change to hair adopts the refinement. Keep this independent of analysisVersion 4.

Validation is recorded in RetouchValidation-2026-10-01.md and work/retouch-strength. Do not include comparison portraits or harness entrypoints in the product bundle.


### 2026-10-01: Hair range, facial-hair options, eye makeup and preview scheduling

Added `PhotoRenderWork.swift`, `PhotoHairMaskControls.swift`, `PhotoLashRenderer.swift`; loader coalesces edits to one running plus one latest pending preview and bridges cancellation into queued rendering. Undo slider transactions are flushed across control/lifecycle changes. New hair coverage/feather, brow/beard switches and mascara/lash settings are backward compatible and custom-preset compatible. See `RetouchValidation-2026-10-01.md` for exact tests, image review and the facial-hair/occlusion limits. Diagnostic fixtures remain only in the separate PreviewUI harness.

## 2026-10-01 — 検出を待たない外部フラッシュ撮影と保存判定（実機未確認）

ユーザーの目的は、短い発光をプレビューで検出してから撮影を許可するのではなく、発光と撮影を先に予定し、写真に光が入った結果で判断すること。詳細設定には「フラッシュが写っていない写真も保存」のオン／オフを追加する。予測時刻との不一致を写真の失敗と同一視しない。

### 実装した経路

- `FlashIndependentCapture.swift` の独立した二つのタイマーで撮影要求と発光要求を一回ずつ実行。撮影予定時刻を固定し、共通補正は発光予定時刻だけに1 ms刻みで加算する。周期で折り返さないため範囲は±30 ms。実際のBluetooth配信や光の時刻を1 ms精度で保証する意味ではない。
- 撮影予定は準備後120 ms、発光要求は撮影予定の50 ms前＋補正値。この50 msは従来値を使った暫定出発点で、レンズ別に較正済みではない。写真メタデータにも暫定であることを残す。
- 予定より遅れたこと、プレビューで検出できなかったことだけでは中止しない。接続、カメラの準備、露出の世代、アプリの動作状態、キャンセルは確認する。
- 切断等で発光側だけキャンセルされた場合も、写真の保存処理が発光完了待ちで残らないよう通知する。発光／撮影の二重実行を防止。
- 設定の「光の検出を待たずに撮影」、タイミング補正、または未照射写真の保存オフで独立経路を選択する。新しい検出待ちなし設定の初期値はオフ、保存設定の初期値はオン。既存の検出方式は残る。

### 写真による保存判定

保存オンでは比較の追加撮影をせず原本を保存する。保存オフでは原本を先にアプリ内へ一時保存し、同じ露出・WB・焦点で発光なしの比較用RAWを取得する。比較用画像をPhotosへ追加する処理はない。

露出／WB／焦点の変化、遅れた発光や構図変化の疑い、比較撮影の失敗、時刻の不整合、飽和、ノイズ等は「判定不能」として本写真を保存する。比較前後のプレビューが発光前の明るさに戻ったことを確認し、RAW処理中にリングバッファから消える一時的な変化も監視結果に保持する。

RAWの向き・寸法・EXIF露出等を照合し、同じ現像設定と白色点で線形RGBへ変換して比較する。全面的な弱い発光を消してしまうので、平均輝度や行ごとの倍率をそろえてから「発光なし」とする処理は採用しない。光の差がある／差を確認できない／判定不能の三種類を記録する。光の差があることは、写真全面の良好な同期を証明しない。

差を確認できない写真のみ、保存オフならPhotosへの保存を見送る。直近一枚の原本はアプリ再起動後も回復ボタンで保存できる。一時原本は一枚分であり、次の対象写真で置き換わる。比較には追加の撮影時間がかかる。

## 2026-10-01 — 基本設定の補正リセット・ボタン拡大

レンズ／倍率を再タップして基本設定に戻す際、発光タイミング補正も0 msへ戻す。補正以外がすでに基本設定なら補正値だけ更新し、露出の再設定・光量の再送・画角変更をしない。補正の有効スイッチと調整表示は維持し、フラッシュOFFからONにも変えない。全て基本値なら従来の無処理を維持。±ボタンは各56×48 pt、記号20 ptとし、全ラベル領域をヒット対象にした。

### 保存判定の改善方針（新方式は未実装）

利用者は、明らかに発光を外した写真だけ保存OFFで除外し、弱い光・帯状の光・判定不能は保存してよいと再確認した。現行はヒストグラム比較ではなく、プレビューの全体／行／列の平均輝度と、同じ現像条件の主写真・無発光比較RAWの位置ごとの差を使用している。直近2回は比較RAWの取得前に保留となったため、画像による除外精度を実証できていない。

- まず内部の計測版で全ての主写真を保存し、比較RAWと連続プレビューの変動量を収集する。12コマの厳格な安定条件を緩めるだけで製品の除外を増やさない。主撮影は光検出・周辺光安定を待たせず、評価を後段へ分離する。
- 比較は同じ露出・WB・焦点・画角・現像条件で最大2枚、時間制限付き。次のシャッターを優先し、中断・背景移行・設定変更・取得失敗時は主写真を保存する。比較終了までの待ち時間、処理時間、メモリを測る。これは次版の設計であり、現在実装済みの動作という意味ではない。
- 主写真と比較RAWの全体・局所・行・列の差を、複数の解像度で調べる。128角への縮小だけでは細い帯を失い得る。正の差がある写真は保持し、全体が均一に光った成功とは別に扱う。ヒストグラムは場所の情報を失うので補助指標に限る。明るさの倍率合わせは弱い全面照射を消すため行わない。
- ノイズと周辺光の変動は無発光同士の差分で測る。DNG NoiseProfileは存在と現像後の適用可否を確認し、特にProRAWや縮小後の相関ノイズへ無検証で流用しない。プレビューの安定や後続比較2枚の一致だけで、主写真時点の周辺光を保証しない。
- Claudeが提案したF_min/3は根拠未確認のため不採用とし、Claudeも訂正を了承。長い露光だけで照射成功の正解ラベルにもできない。任意に弱い光の完全検出を約束せず、原本と対照条件で人が確認できる寄与を対象に、検証したレンズ・保存形式・ISO・露光条件の範囲を限定する。
- 閾値調整用と、別の再接続・セッションで取る独立評価用を分ける。確実な無発光、弱い全面光、局所／細い帯、周辺光変動、構図変化を含める。曖昧な原本を正解ラベルへ無理に割り当てず、評価から隠さず別枠で残し、その中で除外された枚数も数える。
- 最優先指標は光が入った写真の誤除外。無発光写真の除外率、判定不能率、全試行の保存／失敗、追加遅延も別々に報告する。全て判定不能なら除外の実用性は合格にしない。撮影同期80〜90%の目標と分類精度は別。複数解像度の多数比較で偶然の正の差が増える影響も無発光側の実測に含める。
- 最初は代表条件ごと10〜20枚程度の原因確認。その後、閾値を固定した光あり300枚で誤除外0件、無発光100枚以上を候補の評価規模とする。ただし300枚中0件の片側95%上限約0.994%は独立同分布を仮定した集計値であり、各条件や相関した連写まで保証しない。条件別集計と未検証条件での不明保存を維持する。
- 判定方式の版、特徴量、保留理由を記録して再評価可能にする。試験原本・比較RAWは内部診断領域へ限定し、容量上限で試験を止める。利用者の原本を自動削除しない。既存の回復領域は直近一枚のみで、全写真の永久保管と説明しない。

### 撮影四辺バーの微調整（2026-10-01）

速度・ISO・F値・色温度の`CameraEdgeSlider`を、触れた場所への絶対移動から、操作開始値を基準にした相対移動へ変更。指の移動量の0.5倍だけつまみを動かす。3 pt未満の単純タップでは数値や自動モードを変更しない。指を離して触り直せば現在値から続けられ、範囲・対数目盛・確定時にだけカメラへ適用する動作は維持する。VoiceOverの一段も従来の半分。ズーム・露出補正の別バーやフラッシュ光量はこの変更の対象ではない。

## Batch photo and face retouch follow-up — 2026-10-01

`PhotoColorPatch` keeps explicit field ownership when editing a selection; a face-only batch must preserve each photo's independent color/auto/depth recipe. Named face presets appear before recommendations and have batch strength 0–150%. Individual face editing affects only the shown asset and replaces stale batch status. The explicit photo-batch menu matches other selected photos to the currently shown reference, or prepares background-only depth blur independently per photo. Matching uses the shared color stage, extended-linear float samples, Lanczos reduction, correspondence/held-out/face-region/highlight gates, and source-recipe signatures. Changes remain staged until one atomic sidecar save. Old optional fields preserve prior behavior. See [BatchRetouchValidation-2026-10-01.md](BatchRetouchValidation-2026-10-01.md) for evidence.

Saved-photo guidance no longer inserts an explanation card/link into the camera layout. Transient failure notices overlay the preview without changing its geometry; storage/permission/write failures use the short 保存できませんでした title. Guidance records remain available for diagnosis. This UI change is in the same built Release and awaits the same iPhone update.

## 2026-10-09 — Godoxスマートフォン用ワイヤレストリガーの追加対応候補

利用者は、現在の手持ち機器で進める同期方式を続けながら、Godoxのスマートフォン用ワイヤレストリガーを将来の追加対応候補とすることを希望。2026-10-09確認の[Godox A2公式ページ](https://www.godox.com/product-e/A2.html)は、別売のスマートフォン用ワイヤレストリガーを今後の製品として案内している。トリガーの正式名称、発売時期、価格、AD100との具体的互換性、第三者アプリ用SDK／プロトコルと同期内部方式は、このページでは確認できていない。

A2のBluetooth接続・NFCによる設定補助、および最大1/8000秒の高速同期の表示から、Bluetooth通信遅延、内部時計、時刻指定発光の有無を推定しない。詳細が公開されたら、COSCAMから利用可能な公式制御方法と実際の写真への照射を確認して追加対応を判断する。現時点では候補の記録のみで、製品コード、署名、権限、撮影ロジックを変更していない。

### 2026-10-13 一括回転と未接続フラッシュ時の起動復帰

一括補正の丸い矢印は従来の色補正リセットだった。リセット表示を明確化し、選択した写真全体へ90度ずつ同じ回転操作を加えるボタンを追加した。保存済みの写真ごとの向き・補正を保ち、EXIF正規化後の画素回転、切り抜きと深度座標の変換を共通のプレビュー・書き出しに適用する。Photos原本を書き換える方式には変更していない。
実機導入後、従来の通常コードにあるフラッシュON＋固定設定＋未接続の準備待ちがカメラ復帰の30秒期限を超える経路を確認した。CameraModelのみ追加修正し、未接続のアクセサリの準備待ちはカメラ・露出・WBの実読戻し完了を妨げないようにした。撮影側のcanTest・所有権・準備確認は保持しており、フラッシュONのまま通常撮影へフォールバックしない。通常Releaseと既存42回帰検査に合格。
COSCAMの星はUserDefaultsのcamera.favoriteAssetsであり、PhotosのisFavoriteは変更しない。「お気に入りを共有（元写真）」は補正・切り抜きのない画像ではPhotos原本をコピーし、保存済み補正・回転・切り抜きがある画像では適用済みJPEGを出力する。別のMacレタッチアプリは変更していない。

### 2026-10-13 — COSCAMの星をPhotos標準のお気に入りへ統合

ギャラリー・単写真・複数選択・長押しメニュー・お気に入り共有・Drive共有対象は、PHAsset.isFavoriteを同じ正本として使用する。表示時の意図と対象を固定し、書込直前とPhotos変更ブロック内で再確認する。Photos外の変更は表示範囲の変更通知と前景復帰で読み直す。画面を離れると監視範囲を解除し、撮影中に無関係な全件走査を増やさない。

旧camera.favoriteAssetsは読取専用で残す。明示した移行操作で、原値の型・配列順序・重複を保持したバックアップを先に保存し、取得・編集可能な旧スターだけを追加する。既存の標準お気に入りは解除しない。成功した対象IDは、直後の外部解除にかかわらず移行済みと記録する。事前inFlight記録を原子的に保存し、中断・完了後の記録保存失敗は要確認として自動再追加しない。アクセス不能・編集不能の対象は未移行として保持する。通常起動で自動移行やfavorite書込は行わない。
iCloud写真で同じApple Accountの同じ写真が同期されている場合は標準のお気に入りが同期対象となる。AirDrop等で別ファイルとして取り込んだ写真の識別を独自にそろえる機能ではない。localIdentifierを他端末共通の識別子として送らない。実機のfavorite操作・OS確認画面・Mac/iCloud同期の実測は未確認。利用者の写真へのfavorite・保存・削除・撮影・発光をこの検証では行っていない。実機導入の最新状態は新しい完了記録を参照する。

## 2026-10-23 — Passive capture-attempt journal candidate (not installed)

The isolated candidate links planned shot IDs through the shutter sequence, settings preparation, capture request/API, BLE write invocation, photo PTS and Photos transaction commit. Cancellation, finish request versus accepted finish, and recovery are distinct events. Existing packet contents, timing algorithms, capture guards and original-save policy are unchanged. Structured timing tracing is issued after the actual camera/BLE calls. Host timestamps do not measure optical flash or every sensor row.

The utility writer caps all owned JSONL and health receipts to 4 MiB, reports drops/failures without gating capture, preserves per-launch receipts and deletes no originals. Full reliability and device overhead remain unmeasured. Mac tests exercise the actual recorder/timing/timer sources with synthetic capture closures, never hardware or Photos. See ../README.md and final-validation.json in the containing iOSCaptureLedger-v1 deliverable for exact build/test/source evidence. No iPhone installation, photograph or emission was performed.
