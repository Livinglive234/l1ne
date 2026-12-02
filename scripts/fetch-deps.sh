#!/bin/bash
# Downloads the third-party sources L1ne is built on into vendor/ (not stored in this repo):
#   - pjproject 2.17 (SIP stack)      https://github.com/pjsip/pjproject
#   - OpenSSL 3.5.9 (TLS, DTLS-SRTP)  https://github.com/openssl/openssl  (SHA-256 checked)
#   - Opus 1.5.2 (the Opus audio codec, BSD licence)  https://downloads.xiph.org/releases/opus  (SHA-256 from xiph's own SHA256SUMS list, checked)
# Then build them with scripts/build-openssl.sh and scripts/build-pjsip.sh (iOS, macOS only) or scripts/build-android-native.sh (macOS, Linux, Windows).
# Needs git, curl and tar; runs on macOS, Linux and Windows (Git Bash).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p vendor/openssl-dl
if [ ! -d vendor/pjproject ]; then
  git clone --depth 1 --branch 2.17 https://github.com/pjsip/pjproject.git vendor/pjproject
fi
# The tag could be moved: check that it is the exact commit this project was built and reviewed against.
PJ_COMMIT=5a457451fa2712ba18e12b01738e8ff3af2b26fd
[ "$(git -C vendor/pjproject rev-parse HEAD)" = "$PJ_COMMIT" ] || { echo "vendor/pjproject is not pjproject 2.17 at $PJ_COMMIT" >&2; exit 1; }
OSSL=openssl-3.5.9
SHA=603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a
if [ ! -d "vendor/openssl-dl/$OSSL" ]; then
  curl -sSL -o "vendor/openssl-dl/$OSSL.tar.gz" "https://github.com/openssl/openssl/releases/download/$OSSL/$OSSL.tar.gz"
  . "$(dirname "$0")/lib.sh"; check_sha256 "$SHA" "vendor/openssl-dl/$OSSL.tar.gz"
  tar xzf "vendor/openssl-dl/$OSSL.tar.gz" -C vendor/openssl-dl
fi
OPUS=opus-1.5.2
OPUS_SHA=65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1
mkdir -p vendor/opus-dl
if [ ! -d "vendor/opus-dl/$OPUS" ]; then
  curl -sSL -o "vendor/opus-dl/$OPUS.tar.gz" "https://downloads.xiph.org/releases/opus/$OPUS.tar.gz"
  . "$(dirname "$0")/lib.sh"; check_sha256 "$OPUS_SHA" "vendor/opus-dl/$OPUS.tar.gz"
  tar xzf "vendor/opus-dl/$OPUS.tar.gz" -C vendor/opus-dl
fi
echo "done. Next: scripts/build-openssl.sh && scripts/build-pjsip.sh"
