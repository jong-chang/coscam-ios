#!/bin/zsh
# 署名なしの Release ビルド。設定の上書きはしない（フラグ・Info.plist・版番号はプロジェクト内にある）。
# 使い方: Scripts/build_unsigned.sh        → .build/DerivedData に生成、ログは .build/build.log
set -euo pipefail
ROOT=${0:A:h:h}
OUT=$ROOT/.build
mkdir -p $OUT
PKG=()
# 依存パッケージの控えがあればネットに出ずに使う（無ければ Xcode が Package.resolved の版を取得する）
if [[ -d $ROOT/.cache/PackageCache ]]; then
  PKG=(-clonedSourcePackagesDirPath $ROOT/.cache/PackageCache -disableAutomaticPackageResolution -skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile)
fi
xcodebuild -project $ROOT/CosplayCamera.xcodeproj -scheme CosplayCamera -configuration Release \
  -destination generic/platform=iOS -derivedDataPath $OUT/DerivedData $PKG \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build > $OUT/build.log 2>&1 || { tail -40 $OUT/build.log; echo "BUILD FAILED (log: $OUT/build.log)"; exit 1; }
APP=$OUT/DerivedData/Build/Products/Release-iphoneos/CosplayCamera.app
test -f $APP/CosplayCamera
echo "BUILD SUCCEEDED"
echo "app:     $APP"
echo "version: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' $APP/Info.plist) ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' $APP/Info.plist))"
echo "flags:   $(grep -o -- '-DCOSCAM_[A-Z0-9_]*' $OUT/build.log | sort -u | tr '\n' ' ')"
echo "warnings: $(grep -c ' warning: ' $OUT/build.log || true) lines"
