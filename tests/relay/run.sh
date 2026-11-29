#!/bin/bash
# Tests of the push relay against fake APNs, FCM and UnifiedPush servers (this machine only, plain HTTP). Needs python3; makes a temporary virtual environment for aiohttp, httpx and cryptography.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; V="$(mktemp -d)"
python3 -m venv "$V" && "$V/bin/pip" install -q -r "$ROOT/relay/requirements.txt"
"$V/bin/python" "$ROOT/tests/relay/test_relay.py"
