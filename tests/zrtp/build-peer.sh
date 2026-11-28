#!/bin/bash
# Compiles the ZRTP media peer the mock PBX starts (tests/zrtp/zrtp_peer.c) into /tmp/l1ne-zrtp-peer (or the path given). Needs OpenSSL 3 (Homebrew's, else the system's).
# usage: tests/zrtp/build-peer.sh [output]      exits 1 when it cannot be built
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; O="${OPENSSL:-$(brew --prefix openssl 2>/dev/null || echo /usr)}"
cc -std=gnu11 -I"$O/include" "$ROOT/native/zrtp/zrtp.c" "$ROOT/native/zrtp/l1srtp.c" "$ROOT/tests/zrtp/zrtp_peer.c" -L"$O/lib" -lcrypto -lm -o "${1:-/tmp/l1ne-zrtp-peer}"
