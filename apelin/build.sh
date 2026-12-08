#!/bin/sh
# Builds the tweak package for the bootstrap apelin_project_build targets.
# With TestApp/ENABLE present it builds the throwaway test app package
# instead (a development aid only; the file is not in the repository).
set -eu
: "${APELIN_PACKAGE_DIR:?run this through apelin_project_build}"
: "${APELIN_PROJECT_ROOT:?}" "${APELIN_BOOTSTRAP:?}" "${APELIN_ARCHITECTURE:?}"
: "${APELIN_BUILD_ID:?}"
: "${APELIN_PREFIX?}"

cd "$APELIN_PROJECT_ROOT"
build="$APELIN_PROJECT_ROOT/.build"
stage="$build/stage"
out="$build/out"
rm -rf -- "${stage:?}" "${out:?}"
mkdir -p "${stage:?}" "${out:?}"

case "$APELIN_BOOTSTRAP" in
  roothide) ARCHS="-arch arm64e" ;;
  rootless) ARCHS="-arch arm64 -arch arm64e" ;;
  *) echo "unknown APELIN_BOOTSTRAP: $APELIN_BOOTSTRAP" >&2; exit 1 ;;
esac

if [ "$APELIN_CONFIGURATION" = release ]; then OPT="-Os"; else OPT="-O0 -g"; fi

if [ -f TestApp/ENABLE ]; then
  # --- throwaway test app: asks for notification permission on launch ---
  # shellcheck disable=SC2086
  clang $ARCHS -o "$out/ANTest" $OPT -fobjc-arc -Wall \
    -framework Foundation -framework UIKit -framework UserNotifications \
    -framework AppTrackingTransparency \
    -framework CoreLocation \
    -framework AVFoundation \
    TestApp/main.m
  ldid -STestApp/entitlements.plist "$out/ANTest"
  app="$stage$APELIN_PREFIX/Applications/ANTest3.app"
  mkdir -p "${app:?}"
  cp "$out/ANTest" "$app/ANTest"
  cp TestApp/Info.plist "$app/Info.plist"
  mkdir -p "${stage:?}/DEBIAN"
  cat > "${stage:?}/DEBIAN/control" <<EOF
Package: com.mingzi88066.anntest2
Version: 1.0.0
Architecture: $APELIN_ARCHITECTURE
Section: Tweaks
Priority: optional
Maintainer: mingzi88066
Author: mingzi88066
Name: ANTest
Description: Throwaway notification permission test app.
EOF
  dpkg-deb -b --root-owner-group "$stage" "$APELIN_PACKAGE_DIR/"
  exit 0
fi

# --- the tweak ---
PKG_ID="com.mingzi88066.allownotification"
PKG_NAME="AllowNotification"
VERSION="1.0.1"

case "$APELIN_BOOTSTRAP" in
  roothide) BOOTDEF="-DAPELIN_BOOTSTRAP_ROOTHIDE=1" ;;
  rootless) BOOTDEF="-DAPELIN_BOOTSTRAP_ROOTLESS=1" ;;
esac

# shellcheck disable=SC2086
clang $ARCHS -dynamiclib -o "$out/$PKG_NAME.dylib" \
  $OPT -fobjc-arc -fvisibility=hidden -Wall -Wno-unused-function \
  -DAPELIN_PACKAGE_ID="\"$PKG_ID\"" \
  -DAPELIN_VERSION="\"$VERSION\"" \
  -DAPELIN_BUILD_ID="\"$APELIN_BUILD_ID\"" \
  $BOOTDEF \
  -framework Foundation -framework UIKit \
  Sources/Tweak.m

ldid -S "$out/$PKG_NAME.dylib"

dest="$stage$APELIN_PREFIX/Library/MobileSubstrate/DynamicLibraries"
mkdir -p "${dest:?}"
cp "$out/$PKG_NAME.dylib" "$dest/"
cp "Package/$PKG_NAME.plist" "$dest/"

mkdir -p "${stage:?}/DEBIAN"
cat > "${stage:?}/DEBIAN/control" <<EOF
Package: $PKG_ID
Version: $VERSION
Architecture: $APELIN_ARCHITECTURE
Section: Tweaks
Priority: optional
Maintainer: mingzi88066
Author: mingzi88066
Name: 自动允许通知
Description: 自动点击系统首次通知权限弹窗里的“允许”，让 App 第一次请求通知时就被允许。
Depends: mobilesubstrate, firmware (>= 15.0)
EOF

dpkg-deb -b --root-owner-group "$stage" "$APELIN_PACKAGE_DIR/"
