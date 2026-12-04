#!/bin/zsh
# Moveable (macOS) 빌드 스크립트
#   ./build.sh            빌드 후 /Applications/Moveable.app 에 설치하고 실행
#   ./build.sh --release  dist/Moveable.pkg (설치 프로그램) + dist/Moveable.zip 만 만든다
#                         (설치된 앱은 건드리지 않음)
#
# 서명
#   키체인에 있는 인증서를 자동으로 고른다. MOVEABLE_SIGN_ID 로 직접 지정할 수도 있다.
#   - 로컬 설치: Developer ID Application → Apple Development → ad-hoc 순서
#     (인증서로 서명하면 다시 빌드해도 손쉬운 사용 권한이 유지된다)
#   - 릴리스:   Developer ID Application 이 있을 때만 서명, 없으면 ad-hoc
#     pkg 는 Developer ID Installer 인증서가 있으면 서명한다.
#
# 공증 (릴리스 + Developer ID 일 때만)
#   NOTARY_PROFILE  (xcrun notarytool store-credentials 로 저장한 이름)  또는
#   APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD (앱 암호) 가 있으면 공증하고 staple 한다.
set -euo pipefail
cd "$(dirname "$0")"

RELEASE=0
[[ "${1:-}" == "--release" ]] && RELEASE=1
VERSION="$(tr -d '[:space:]' < VERSION)"
BUNDLE_ID="local.moveable.app"

# Xcode 라이선스 동의 없이도 빌드되도록 Command Line Tools 를 우선 사용
if [[ -z "${DEVELOPER_DIR:-}" && -x /Library/Developer/CommandLineTools/usr/bin/swiftc ]]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi

# 키체인에서 "<종류>: ..." 인증서의 SHA-1 을 찾는다
find_identity() {  # $1 = 종류, $2 = 정책(codesigning | basic)
  security find-identity -v -p "$2" 2>/dev/null | grep "\"$1: " | head -1 | awk '{print $2}' || true
}

if [[ -n "${MOVEABLE_SIGN_ID:-}" ]]; then
  SIGN_ID="$MOVEABLE_SIGN_ID"
else
  SIGN_ID="$(find_identity "Developer ID Application" codesigning)"
  if [[ -z "$SIGN_ID" && $RELEASE -eq 0 ]]; then
    SIGN_ID="$(find_identity "Apple Development" codesigning)"
  fi
  [[ -n "$SIGN_ID" ]] || SIGN_ID="-"
fi
INSTALLER_ID="$(find_identity "Developer ID Installer" basic)"

APP="Moveable.app"
WORK=".build-tmp"
TMP="$WORK/$APP"
rm -rf "$WORK"
mkdir -p "$TMP/Contents/MacOS" "$TMP/Contents/Resources"
cp Info.plist "$TMP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$TMP/Contents/Info.plist"
cp packaging/macos/AppIcon.icns "$TMP/Contents/Resources/AppIcon.icns"

# Apple Silicon + Intel 유니버설 바이너리
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macosx13.0" \
    -framework AppKit -framework ApplicationServices -framework ServiceManagement \
    Sources/main.swift -o "$WORK/Moveable-$arch"
done
lipo -create "$WORK/Moveable-arm64" "$WORK/Moveable-x86_64" -output "$TMP/Contents/MacOS/Moveable"

xattr -cr "$TMP"
if [[ "$SIGN_ID" == "-" ]]; then
  codesign --force --sign - --identifier "$BUNDLE_ID" "$TMP"
  SIGNED_AS="ad-hoc (인증서 없음)"
else
  # Hardened Runtime + 타임스탬프: 공증에 필요하다 (개발용 인증서는 타임스탬프 생략)
  ts="--timestamp"
  security find-identity -v -p codesigning | grep "$SIGN_ID" | grep -q "Developer ID Application" || ts="--timestamp=none"
  codesign --force --options runtime $ts --sign "$SIGN_ID" --identifier "$BUNDLE_ID" "$TMP"
  SIGNED_AS="$(codesign -dvv "$TMP" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
fi
codesign --verify --strict "$TMP"

notary_args() {
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    print -r -- --keychain-profile "$NOTARY_PROFILE"
  elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" ]]; then
    print -r -- --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD"
  fi
}
notarize() {  # $1 = 제출할 파일 (zip 또는 pkg)
  xcrun notarytool submit "$1" ${=NOTARY} --wait
}

if (( RELEASE )); then
  mkdir -p dist
  rm -f dist/Moveable.zip dist/Moveable.pkg

  NOTARY=""
  if [[ "$SIGN_ID" != "-" ]]; then NOTARY="$(notary_args)"; fi

  # 앱 공증: zip 으로 제출한 뒤 앱 번들에 티켓을 붙인다
  if [[ -n "$NOTARY" ]]; then
    ditto -c -k --keepParent "$TMP" "$WORK/notarize.zip"
    notarize "$WORK/notarize.zip"
    xcrun stapler staple "$TMP"
  fi

  # 1) zip — 압축 풀어서 바로 쓰는 버전
  ditto -c -k --norsrc --noextattr --noqtn --keepParent "$TMP" dist/Moveable.zip

  # 2) pkg — /Applications 에 설치하고 바로 실행하는 설치 프로그램
  PKGROOT="$WORK/pkgroot"
  mkdir -p "$PKGROOT"
  ditto --norsrc --noextattr "$TMP" "$PKGROOT/$APP"
  pkgbuild --analyze --root "$PKGROOT" "$WORK/component.plist" >/dev/null
  # 다른 위치에 같은 앱이 있어도 그쪽을 덮어쓰지 않고 항상 /Applications 에 설치
  plutil -replace 0.BundleIsRelocatable -bool NO "$WORK/component.plist"
  pkgbuild --root "$PKGROOT" \
    --component-plist "$WORK/component.plist" \
    --identifier local.moveable.pkg \
    --version "$VERSION" \
    --install-location /Applications \
    --scripts packaging/macos/scripts \
    "$WORK/Moveable-component.pkg" >/dev/null
  sed "s/__VERSION__/$VERSION/" packaging/macos/distribution.xml > "$WORK/distribution.xml"
  pkg_sign=()
  [[ -n "$INSTALLER_ID" ]] && pkg_sign=(--sign "$INSTALLER_ID" --timestamp)
  productbuild --distribution "$WORK/distribution.xml" \
    --package-path "$WORK" \
    --resources packaging/macos/resources \
    "${pkg_sign[@]}" \
    dist/Moveable.pkg >/dev/null

  if [[ -n "$NOTARY" && -n "$INSTALLER_ID" ]]; then
    notarize dist/Moveable.pkg
    xcrun stapler staple dist/Moveable.pkg
  fi

  rm -rf "$WORK"
  echo "릴리스 파일 (v$VERSION)"
  echo "  앱 서명:  $SIGNED_AS"
  echo "  pkg 서명: ${INSTALLER_ID:+Developer ID Installer}${INSTALLER_ID:-없음}"
  echo "  공증:     ${NOTARY:+완료}${NOTARY:-안 함}"
  echo "  $(pwd)/dist/Moveable.pkg"
  echo "  $(pwd)/dist/Moveable.zip"
  exit 0
fi

# 빌드가 성공했을 때만 설치된 앱을 교체
DEST="/Applications/$APP"
OLD_ADHOC=1
if [[ -d "$DEST" ]] && ! codesign -dv "$DEST" 2>&1 | grep -q "Signature=adhoc"; then OLD_ADHOC=0; fi
pkill -x Moveable 2>/dev/null || true
sleep 0.3
rm -rf "$DEST"
ditto "$TMP" "$DEST"
rm -rf "$WORK"
# 예전에 프로젝트 폴더에 만들던 앱은 정리
[[ -d "$APP" ]] && rm -rf "$APP"

# 처음 설치했거나, 예전 앱이 ad-hoc 이었거나, 지금도 ad-hoc 이면 예전 권한 기록은 쓸모가 없다
if [[ "$SIGN_ID" == "-" || $OLD_ADHOC -eq 1 ]]; then
  tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
  NEED_GRANT=1
else
  NEED_GRANT=0
fi

open "$DEST"
echo "설치 완료 및 실행 (v$VERSION): $DEST"
echo "서명: $SIGNED_AS"
if (( NEED_GRANT )); then
  echo "※ 시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용 에서 Moveable 을 켜 주세요."
fi
