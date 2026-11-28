#!/bin/bash
# Builds OpenSSL and pjproject (static) for Android into vendor/android/<abi>/. Runs on macOS and Linux; on Windows run it inside WSL (Ubuntu).
# The SDK comes from $ANDROID_HOME or android/local.properties; the NDK version is pinned in scripts/lib.sh.
# usage: scripts/build-android-native.sh [arm64-v8a|armeabi-v7a]   (default arm64-v8a; run it once per ABI the app ships)
# Same feature set as the iOS build: audio only (with the Opus codec), OpenSSL for TLS and DTLS-SRTP, bundled libsrtp for SDES.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/scripts/lib.sh"
if [ "$L1NE_OS" = windows ]; then
  echo "The native Android libraries cannot be built from Git Bash or MSYS2 (OpenSSL cannot use the NDK compilers there)."
  echo "On Windows, run this script inside WSL (Ubuntu): wsl --install -d Ubuntu-24.04, then follow the Linux steps in the README."
  exit 1
fi
SDK=$(android_sdk "$ROOT")
export ANDROID_NDK_ROOT="${ANDROID_NDK_ROOT:-$SDK/ndk/$NDK_VERSION}"
[ -d "$ANDROID_NDK_ROOT" ] || { echo "NDK $NDK_VERSION not found at $ANDROID_NDK_ROOT (install it with: sdkmanager \"ndk;$NDK_VERSION\")"; exit 1; }
ABI="${1:-arm64-v8a}"
case "$ABI" in arm64-v8a) SSLTARGET=android-arm64;; armeabi-v7a) SSLTARGET=android-arm;; *) echo "unknown ABI $ABI"; exit 1;; esac
OUT="$ROOT/vendor/android/$ABI"
API=26
TC="$ANDROID_NDK_ROOT/toolchains/llvm/prebuilt/$NDK_HOST"

mkdir -p "$OUT"

# OpenSSL
if [ ! -f "$OUT/openssl/lib/libssl.a" ]; then
  W="$ROOT/vendor/build/openssl-android-$ABI"; rm -rf "$W"; copy_tree "$ROOT/vendor/openssl-dl/openssl-3.5.9" "$W"
  ( cd "$W"; export PATH="$TC/bin:$PATH"
    ./Configure $SSLTARGET -D__ANDROID_API__=$API no-shared no-tests no-apps no-docs no-dso no-engine no-comp no-ssl3 no-weak-ssl-ciphers \
      --prefix="$OUT/openssl" --openssldir="$OUT/openssl/ssl" >configure.log 2>&1 || { tail -20 configure.log; exit 1; }
    make -j"$JOBS" build_libs >make.log 2>&1 || { tail -30 make.log; exit 1; }
    make install_dev >install.log 2>&1 )
fi
echo "openssl: $(ls "$OUT/openssl/lib"/*.a | xargs -n1 basename | tr '\n' ' ')"

# Opus (the codec): built once per ABI, then handed to pjproject
"$ROOT/scripts/build-opus.sh" "android-$ABI"
mkdir -p "$OUT/opus/lib" "$OUT/opus/include"; cp "$ROOT/vendor/opus/android-$ABI/lib/libopus.a" "$OUT/opus/lib/"; cp -R "$ROOT/vendor/opus/android-$ABI/include/." "$OUT/opus/include/"

# pjproject
SRC="$ROOT/vendor/pjproject"
for p in "$ROOT"/scripts/patches/*.patch; do
  [ -f "$p" ] || continue
  if git -C "$SRC" apply --check "$p" 2>/dev/null; then git -C "$SRC" apply "$p"; echo "applied $(basename "$p")"; fi
done
W="$ROOT/vendor/build/pjsip-android-$ABI"; rm -rf "$W"; mkdir -p "$W"; copy_tree "$SRC" "$W/src"
# pjproject's OpenSL file calls opensl_to_pj_error before declaring it; current clang refuses that
sedi 's|^#define THIS_FILE       "opensl_dev.c"|&\npj_status_t opensl_to_pj_error(SLresult code);|' "$W/src/pjmedia/src/pjmedia-audiodev/opensl_dev.c"
cat > "$W/src/pjlib/include/pj/config_site.h" <<'EOT'
#define PJ_CONFIG_ANDROID 1
#include <pj/config_site_sample.h>
/* OpenSL ES for audio (no Java classes needed) instead of the sample's JNI backend */
#undef PJMEDIA_AUDIO_DEV_HAS_OPENSL
#undef PJMEDIA_AUDIO_DEV_HAS_ANDROID_JNI
#define PJMEDIA_AUDIO_DEV_HAS_OPENSL 1
#define PJMEDIA_AUDIO_DEV_HAS_ANDROID_JNI 0
/* an assertion inside PJSIP (a stale call id, say) must log, not abort the whole app: PJ_DEBUG 0 is the release behaviour */
#define PJ_DEBUG 0
#define PJMEDIA_HAS_VIDEO 0
#define PJMEDIA_SRTP_HAS_DTLS 1
#define PJ_HAS_IPV6 1
#define PJSUA_MAX_CALLS 4
#define PJSUA_MAX_ACC 8
EOT
( cd "$W/src"
  APP_PLATFORM=android-$API TARGET_ABI=$ABI ./configure-android --disable-video --disable-opencore-amr --disable-silk --disable-bcg729 \
    --disable-libyuv --disable-libwebrtc --with-opus="$OUT/opus" --with-ssl="$OUT/openssl" >"$W/configure.log" 2>&1 || { tail -30 "$W/configure.log"; exit 1; }
  make dep >"$W/dep.log" 2>&1
  make -j"$JOBS" lib >"$W/make.log" 2>&1 || { tail -40 "$W/make.log"; exit 1; } )
mkdir -p "$OUT/pjsip/lib" "$OUT/pjsip/include"
cp "$W"/src/*/lib/*.a "$W"/src/third_party/lib/*.a "$OUT/pjsip/lib/" 2>/dev/null || true
for d in pjlib pjlib-util pjnath pjmedia pjsip; do cp -R "$W/src/$d/include/." "$OUT/pjsip/include/"; done
echo "pjsip libs: $(ls "$OUT/pjsip/lib" | tr '\n' ' ')"
