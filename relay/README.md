# L1ne push relay

Wakes a sleeping phone for an incoming call. Read [docs/PUSH.md](../docs/PUSH.md) first: it says why the relay exists and what it may keep (a push id, a device token or
UnifiedPush endpoint, a hash of a secret, two dates; nothing about calls, people or servers, and no request logs).

Three ways to reach a phone, each switched on by giving the relay what it needs:

| Platform | Phone | Settings |
|---|---|---|
| `apns` | iPhone (VoIP push) | `L1NE_APNS_KEY_FILE` (the `.p8` key from Apple), `L1NE_APNS_KEY_ID`, `L1NE_APNS_TEAM_ID`, `L1NE_APNS_BUNDLE_ID` (default `com.livenet.l1ne`) |
| `fcm` | Android with Google services | `L1NE_FCM_SERVICE_ACCOUNT` (a Firebase service-account JSON file) |
| `unifiedpush` | any Android, with or without Google | nothing: always on. Set `L1NE_ALLOW_PRIVATE_ENDPOINTS=1` only for a relay on your own network that pushes to your own ntfy |

Other settings: `L1NE_HOST` (default `0.0.0.0`), `L1NE_PORT` (`8080`), `L1NE_DB` (`relay.db`), `L1NE_BEHIND_PROXY=1` (the relay is only reachable through a reverse proxy that appends the client address to `X-Forwarded-For`: the registration limiter then tells clients apart; leave it off otherwise).

A complete setup for a server (Docker, automatic HTTPS, no logs) is in [deploy/](deploy/) and [docs/RELAY-SETUP.md](../docs/RELAY-SETUP.md).

## Run it
```bash
pip install -r requirements.txt
L1NE_FCM_SERVICE_ACCOUNT=sa.json python3 l1ne_relay.py          # or: docker build -t l1ne-relay . && docker run -v relay-data:/data -p 8080:8080 l1ne-relay
```
Put it behind HTTPS (the apps refuse a plain `http://` relay unless it is on your own network). A reverse proxy in front must not log addresses or paths: they would hold what this
program is careful not to.

## The interface
| Request | What it does |
|---|---|
| `POST /v1/devices` `{"platform","token","sandbox"}` | The app registers. `token` is the APNs token (hex), the FCM token, or the UnifiedPush endpoint URL. Answers `{"push_id","secret"}`; the secret is shown once. |
| `POST /v1/devices` with `push_id` and `secret` too | The phone chooses its own id and secret (each 32 to 128 characters of `A-Za-z0-9_-`), derived from a key the PBX owner holds, so one PBX hook can compute any extension's wake-up address. `201` for a new record; `200` and the token updated when the same id and secret register again; `409` when the id exists with another secret. |
| `PUT /v1/devices/{push_id}` + `Authorization: Bearer <secret>` | The token changed. |
| `DELETE /v1/devices/{push_id}` + the secret | "Remove this device". Deletes the record at once. |
| `POST /v1/wake/{push_id}` + the secret (+ optional JSON `{"event": "call"\|"message"\|"voicemail"\|"missed"}`) | Something happened. A call by default. Only the event word is forwarded: on iPhone a call is a VoIP push, anything else a generic alert to the phone's ordinary token (`alert_token`, which the app may add when it registers or updates; fixed words "New message", "New voicemail", "Missed call"). This is what the PBX webhook (or your own proxy) calls. Answers `202 {"call_id"}`; `400` for an unknown event; `410` when the push service says the device is gone (the record is deleted); `429` when a device is woken more than 12 times a minute. |
| `GET /v1/health` | Which platforms this relay can push to. |

The wake-up that reaches the phone is `{"call_id": "<random uuid>", "event": "call"}`: no caller, no number, no text. The app shows the incoming call at once and matches the SIP INVITE that follows.
A wrong id and a wrong secret get the same answer. Devices not used for 60 days are deleted. A UnifiedPush endpoint must be `https` and public (a relay that posts to any address a
stranger registers would be a way into your network), unless you switch that check off for your own network.

Tests: `tests/relay/run.sh`.
