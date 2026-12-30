#!/bin/sh
# L1ne: wake a phone for new voicemail. Asterisk runs this as voicemail.conf's `externnotify`:
#     externnotify=/usr/local/bin/l1ne-push-voicemail.sh
# with the arguments: context mailbox new-messages [old urgent]. It runs on other mailbox changes too, so it only wakes the phone
# when the number of new messages has gone up, and only when the extension has no registered contact (a registered phone is told over SIP).
# Settings (environment, or the defaults): L1NE_KEY_FILE holds the PBX's master push key (one line, readable by the asterisk user only).
# If something else already used externnotify, put its path in L1NE_NEXT_NOTIFY and it is still run.
KEY_FILE="${L1NE_KEY_FILE:-/etc/asterisk/l1ne-push.key}"
RELAY="${L1NE_RELAY:-https://push.l1ne.livenet.host}"
STATE="${L1NE_STATE_DIR:-/var/lib/asterisk/l1ne-push}"
ASTERISK="${L1NE_ASTERISK:-asterisk}"

[ -n "$L1NE_NEXT_NOTIFY" ] && "$L1NE_NEXT_NOTIFY" "$@"
ext="$2"; new="$3"
case "$ext" in ''|*[!0-9A-Za-z_.-]*) exit 0;; esac
case "$new" in ''|*[!0-9]*) exit 0;; esac

case "$1" in ''|*[!0-9A-Za-z_.-]*|*..*) exit 0;; esac          # the context goes into a file name
mkdir -p "$STATE" 2>/dev/null
last="$(cat "$STATE/$1.$ext" 2>/dev/null)"; printf '%s' "$new" > "$STATE/$1.$ext"
[ "$new" -gt "${last:-0}" ] || exit 0
"$ASTERISK" -rx "pjsip show aor $ext" 2>/dev/null | grep -q '^ *Contact: *[^ <]' && exit 0
[ -r "$KEY_FILE" ] || { logger -t l1ne-push "cannot read $KEY_FILE" 2>/dev/null; exit 0; }

sha() { printf '%s' "$1" | sha1sum | cut -d' ' -f1; }
key="$(sha "$(tr -d ' \r\n' < "$KEY_FILE"):ext:$ext")"
# the secret goes to curl on stdin, so it is never visible in the process list
printf 'header = "Authorization: Bearer %s"\n' "$(sha "$key:secret:$ext")" |
    curl -sS -m 10 -K - -H 'Content-Type: application/json' -d '{"event":"voicemail"}' -o /dev/null "$RELAY/v1/wake/$(sha "$key:id:$ext")" >/dev/null 2>&1
exit 0
