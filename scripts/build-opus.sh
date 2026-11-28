#!/bin/bash
# Builds the Opus codec (static, from vendor/opus-dl/opus-1.5.2) for one target into vendor/opus/<name>/ (lib/libopus.a and include/opus/).
# usage: scripts/build-opus.sh ios-arm64 | ios-arm64-simulator | android-arm64-v8a | android-armeabi-v7a      (re-run safely: a finished build is kept)
# Called by build-pjsip.sh (iOS) and build-android-native.sh (Android), which then give it to pjproject with --with-opus.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/scripts/lib.sh"
NAME="${1:?usage: build-opus.sh <ios-arm64|ios-arm64-simulator|android-arm64-v8a|android-armeabi-v7a>}"
SRC="$ROOT/vendor/opus-dl/opus-1.5.2"; OUT="$ROOT/vendor/opus/$NAME"
[ -d "$SRC" ] || { echo "missing $SRC (run scripts/fetch-deps.sh)"; exit 1; }
[ -f "$OUT/lib/libopus.a" ] && { echo "opus $NAME: already built"; exit 0; }
case "$NAME" in
  ios-arm64)           need_mac "Building Opus for iOS"; CCX="xcrun -sdk iphoneos clang";        CF="-arch arm64 -miphoneos-version-min=15.0";         HOST=aarch64-apple-darwin ;;
  ios-arm64-simulator) need_mac "Building Opus for iOS"; CCX="xcrun -sdk iphonesimulator clang"; CF="-arch arm64 -mios-simulator-version-min=15.0";  HOST=aarch64-apple-darwin ;;
  android-*)
    SDK=$(android_sdk "$ROOT"); NDK="${ANDROID_NDK_ROOT:-$SDK/ndk/$NDK_VERSION}"; TC="$NDK/toolchains/llvm/prebuilt/$NDK_HOST"
    [ -d "$TC" ] || { echo "NDK $NDK_VERSION not found at $NDK"; exit 1; }
    case "$NAME" in
      android-arm64-v8a)   CCX="$TC/bin/aarch64-linux-android26-clang";   HOST=aarch64-linux-android;   CF="" ;;
      android-armeabi-v7a) CCX="$TC/bin/armv7a-linux-androideabi26-clang"; HOST=arm-linux-androideabi;    CF="" ;;
      *) echo "unknown target $NAME"; exit 1 ;;
    esac ;;
  *) echo "unknown target $NAME"; exit 1 ;;
esac
W="$ROOT/vendor/build/opus-$NAME"; rm -rf "$W" "$OUT"; mkdir -p "$W" "$OUT"; copy_tree "$SRC" "$W/src"
( cd "$W/src"
  export PATH="${TC:+$TC/bin:}$PATH"
  ./configure --host="$HOST" --prefix="$OUT" --disable-shared --enable-static --disable-doc --disable-extra-programs --disable-intrinsics \
    CC="$CCX" CFLAGS="-O2 -fPIC $CF" ${TC:+AR="$TC/bin/llvm-ar" RANLIB="$TC/bin/llvm-ranlib"} >"$W/configure.log" 2>&1 || { tail -20 "$W/configure.log"; exit 1; }
  make -j"$JOBS" >"$W/make.log" 2>&1 || { tail -30 "$W/make.log"; exit 1; }
  make install >"$W/install.log" 2>&1 || { tail -20 "$W/install.log"; exit 1; } )
echo "built opus $NAME: $(ls "$OUT/lib"/*.a | xargs -n1 basename | tr '\n' ' ')"
