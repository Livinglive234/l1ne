#!/bin/bash
# Turns iOS push on once the paid Apple Developer team exists: adds the Push Notifications entitlement (aps-environment) to the project and regenerates it.
# usage: L1NE_TEAM_ID=XXXXXXXXXX scripts/enable-apple-push.sh        (see "When the Apple account exists" in docs/PUSH.md for the rest of the checklist)
set -euo pipefail
cd "$(dirname "$0")/.."
[ -n "${L1NE_TEAM_ID:-}" ] || { echo "Set L1NE_TEAM_ID to the paid team's id first."; exit 1; }
if grep -q '^    entitlements:' project.yml; then echo "Push is already on in project.yml."; else
  sed -i.bak -e '/^    #   entitlements:/,/^    #       aps-environment/ s/^    #   /    /' project.yml && rm -f project.yml.bak
  grep -q '^    entitlements:' project.yml || { echo "Could not find the commented entitlements block in project.yml."; exit 1; }
  echo "project.yml now asks for the aps-environment entitlement."
fi
scripts/gen.sh
echo "Done. In the developer portal the App ID needs the Push Notifications capability; then see docs/PUSH.md."
