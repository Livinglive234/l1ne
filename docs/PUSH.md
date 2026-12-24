# Push

How to set it up: [PUSH-SETUP.md](PUSH-SETUP.md). The relay and the Firebase project: [RELAY-SETUP.md](RELAY-SETUP.md).

**Status.** Built and tested against mock servers: the relay (`relay/`), Android (UnifiedPush for any phone, FCM in an optional Google edition) and the iPhone side (PushKit and CallKit wake-ups, written so it only needs the Apple account to go live).
**Proven end to end on Android with Google's push:** on a real phone, a real call through a real FreePBX, with the PBX hook installed by the PBX's manager, woke the Google edition through FCM and your relay, rang, and was answered and connected (2026-11-30).
Also tested with the real ntfy app and ntfy.sh on an emulator without Google services. Not yet run: a real Apple push (needs the Apple account), a UnifiedPush distributor on a physical phone, and the message, voicemail and missed-call hooks on a real PBX: see "What is left to check" at the end.

The data rules below were fixed before any code was written, and the relay keeps them (its tests check them).

## The problem

iOS suspends a backgrounded app. A suspended app cannot renew its SIP registration, so the PBX drops it at its expiry
(1 hour with the default 3600 s; observed with Linphone too). The only supported way to wake an iPhone for a call is an
Apple VoIP push (PushKit), and only the holder of the app's APNs key can send one. Android can use FCM the same way,
or keep using the foreground service.

## Push: on for the app, off for each account until it is switched on

Push is an **app-wide switch** (Settings, Push), **on by default**. Each **account** has its own switch, "Wake this phone for calls", which is **off for a new account**. An account registers with the relay only when both are on.
Turning the app-wide switch off removes every account from the relay at once and keeps them off (the accounts' own switches are remembered). The account's own switch is turned on in the account editor, or by a setup code that carries it (below).
What the PBX side looks like depends on whether the account has a key:

| Setup | PBX side | What the relay stores | Who holds the SIP login |
|---|---|---|---|
| **A key for the extension** (the easy way; it comes with the setup code, so nobody types it) | **one hook for the whole PBX** | push token + hashed secret (derived values only) | the phone only |
| No key | the account shows its own wake-up address and secret to copy into a hook on the PBX or into your own proxy (one per extension) | push token + hashed secret | the phone only |
| Your own proxy that keeps registrations alive | it calls the wake-up address, with or without a key | nothing but the token | the user's own proxy |
| ~~Hosted registration proxy~~ | none | the SIP login and call signalling | **Decided against, see below** |

Off says plainly in the app that calls will not arrive while L1ne is closed or suspended.

### The key in the setup file (`l1ne-config:`)

The per-extension key reaches the phone in the same setup data the app already reads (a Linphone-style XML file behind an `l1ne-config:` or `linphone-config:` link or QR code), so a person who scans it types nothing:
```xml
<section name="proxy_0">
  ...
  <entry name="l1ne_push_key">EXT-KEY</entry>            <!-- this extension's own key: SHA1(master + ":ext:" + extension), never the master. A key turns push on for this account -->
  <entry name="l1ne_push">1</entry>                      <!-- optional: push on for this account without a key (it then shows its own address and secret); 0 keeps it off even with a key -->
</section>
<section name="l1ne">
  <entry name="push">1</entry>                           <!-- optional: push on for every account in the file (0: off for all, even with keys) -->
</section>
```
Linphone ignores these entries. The key is kept in the Keychain or Keystore, never in the account list. A setup file with the key is a secret (it also holds the SIP password): serve it only over https, to the people who should have it.

## Wake sequence

1. A call arrives for the user's extension.
2. The PBX's hook or the user's own proxy calls the relay with the push ID.
3. The relay sends an APNs VoIP push. It carries a call ID only; names and numbers are looked up by the app
   when the INVITE arrives, so neither the relay nor Apple sees them.
4. The app must report an incoming call to CallKit straight away (Apple requirement), then re-registers.
5. The INVITE is delivered and matched to the CallKit call by call ID. If the caller hangs up first, the app ends it.

On Asterisk and FreePBX the dialplan snippet fires the webhook, then holds the call for up to about
15 s until the contact re-registers, because Asterisk fails a dial instantly when the contact has expired.

## Data rules for the relay

- Stored: push ID, device push token (an iPhone's second, ordinary token for alerts too), hash of the webhook secret, creation date, last-seen date. Nothing else.
- Never stored: SIP accounts, passwords, PBX addresses, extensions, phone numbers, names, contacts, call history.
- Caller information is never forwarded; the push carries a call ID only.
- No request logs, no IP logging, no analytics. Errors log an event type only, never an ID, token or IP.
  Web servers and reverse proxies in front must be configured the same way (they log IPs by default).
- Tokens that Apple reports invalid are deleted at once; devices unseen for about 60 days are purged.
- "Remove this device" in the app deletes the record immediately. There is no account, email or login.
- Open source and self-hostable.

## Mode 4: decided against

A hosted proxy that keeps registrations alive for sleeping phones must hold each user's SIP credentials and sees call
signalling (the Zoiper/Groundwire model). LiveNet will not run one: it would make the project a custodian of other
people's logins, with the breach, deletion and privacy-law obligations that come with that, and the project cannot take
those on. Anyone who wants zero PBX setup can run the proxy themselves, where they hold their own credentials
and LiveNet holds none. Revisit only if that changes. The App Store privacy label stays "Data Not Collected".

## Apple requirements that shape the build

- `aps-environment` entitlement and the `voip` background mode (already set); skeleton in `project.yml`, commented out
  until the paid team is in place.
- Every VoIP push must be reported to CallKit or iOS will stop delivering them.
- TestFlight external testing needs a privacy policy URL and a review account on a test extension.

## Build order

1. Push-mode choice in account setup (default: No push) and honest status wording.
2. Re-register on foreground and on network change (needs no proxy).
3. Relay, PushKit and CallKit wake-up, webhook mode, FreePBX/Asterisk snippet.
4. Self-hosted proxy.
5. Android FCM.

## The relay address

The apps come with one built-in relay, `https://push.l1ne.livenet.host` (Android: Gradle property `l1ne.relay`; iOS: `L1neDefaultRelay` in `project.yml`). It has to be the project's own: only the holder of the app's APNs or
Firebase key can push to the iPhone app or the Google edition, so on those the apps always use it and there is no relay field. On the UnifiedPush build of Android, which needs no key of ours, an account may name its
own relay (empty means the built-in one). Debug builds of the iPhone app honour an address typed into the account, which is how the tests use a relay on the development computer. The relay needs a TLS certificate for
its exact name: a wildcard for `*.livenet.host` does not cover `push.l1ne.livenet.host` (a wildcard covers one level only).

## What is built (and how to try it)

- **The relay** (`relay/`, Python, self-hostable, Dockerfile): registers a phone, and on a wake-up sends the push by APNs VoIP, FCM or UnifiedPush. See [relay/README.md](../relay/README.md) for settings and
  the interface. Tests (`tests/relay/run.sh`) run it against fake APNs, FCM and UnifiedPush servers, and check the data rules: the stored record, no secret in the database, an event type as the
  only log, tokens that providers report dead deleted at once, the 60-day purge, rate limits, and that a relay on the open internet refuses a UnifiedPush endpoint that points at a private address.
- **Per account** (Account editor, Push): one switch (off for a new account), an optional PBX push key and (UnifiedPush only) the relay's address. **App-wide** (Settings, Push): one switch, on by default. L1ne registers the account with the relay; without a key it shows the **wake-up address** and the **secret**
  to put in a hook or your proxy (a Bearer token). Turning push off, or removing the account, removes the record from the relay at once.
- **A wake-up** shows the call right away and registers again; the SIP INVITE that follows is the call. On the iPhone the call is reported to CallKit first (a rule of iOS) as "Incoming call" and the
  INVITE takes it over; if the person answered or declined in the gap, that is applied to the INVITE; if no INVITE comes within 20 seconds the placeholder ends as unanswered.
- **Plain http** to a relay is only accepted in debug builds and only for your own network; a release build needs https (the secret must not cross a network unprotected). For a relay at home put
  it behind HTTPS (a reverse proxy, or `tailscale serve`).

## Android: three ways, two builds

| Way | Phones | Notes |
|---|---|---|
| **UnifiedPush** | any phone, with or without Google | Needs a distributor app (ntfy is the usual one, and can be self-hosted). Settings, Push chooses it. The main APK uses this and contains no Google code. |
| **FCM** | phones with Google services | Only in the **Google edition** (`-Pl1ne.fcm=true`, release asset `L1ne-<tag>-android-google-<abi>.apk`): it adds Firebase Cloud Messaging. Needs a Firebase project (free) owned by this project: its four values are the repository secrets `L1NE_FCM_PROJECT_ID`, `_APP_ID`, `_API_KEY`, `_SENDER_ID`, and the relay needs the project's service-account key (`L1NE_FCM_SERVICE_ACCOUNT`). Without the secrets CI builds no Google edition. |
| **Foreground service** | everything | Already there ("Keep running"): a small notification keeps L1ne registered. No push needed. |

The UnifiedPush message is not read: any message is a wake-up. Its content is the relay's call id, over TLS to your distributor's server.

## One hook for the whole PBX (the easy way)

Wiring a hook per extension does not scale, so the apps can work the wake-up address out themselves. The PBX owner holds one **master key** (a long random string, for example `openssl rand -hex 16`) that **never leaves the PBX**.
Each extension `E` gets its own **push key**: `ext_key = SHA1(master + ":ext:" + E)`. That per-extension key is what goes to that extension's phone (in its setup file, see below, or pasted once). From it, the phone works out
its **push id** `SHA1(ext_key + ":id:" + E)` and its **secret** `SHA1(ext_key + ":secret:" + E)` (40 lowercase hex digits each) and registers them with the relay (which accepts an id and secret chosen by the phone: `relay/README.md`).
The PBX computes the same three values for whichever extension is being called, so **one generic hook serves every extension**, with nothing to copy per extension. `E` is the account's username, as the PBX sees it in the dialplan (`${EXTEN}`).

**Why the phone gets a per-extension key and never the master:** with the master key a user could work out every other extension's id and secret and wake that phone, delete its record, or replace its push token with their own
(so the victim is no longer woken and the attacker sees when it is called). A per-extension key lets a phone derive only its own id and secret, and it cannot be turned into the master or into another extension's key.
Put differently: the master key must never be in a setup file, a chat or a screenshot; only `ext_key` values go to phones. A leaked `ext_key` affects that one extension.

The relay still sees only the derived id and secret: never a key and never an extension number.

The hook, as an Asterisk dialplan sketch (**not yet run against a real PBX**). It is called with the extension and **what happened** (`call`, `message`, `voicemail` or `missed`; see "What a wake-up is for" below). It wakes the phone only when
the extension has no registered contact (so phones that keep their own registration alive cost nothing), and for a call or a message it gives the phone up to 15 seconds to register before going on. In FreePBX put the context in a custom file
and the calls in the places listed below:

```
[l1ne-push-wake]
exten => s,1,Set(EXT=${ARG1})
 same => n,Set(WHAT=${IF($["${ARG2}" = ""]?call:${ARG2})})
 same => n,GotoIf($["${PJSIP_DIAL_CONTACTS(${EXT})}" != ""]?done)               ; already registered: nothing to do
 same => n,Set(MASTER=YOUR-MASTER-KEY)
 same => n,Set(EXTKEY=${SHA1(${MASTER}:ext:${EXT})})                             ; the key this extension's phone holds
 same => n,Set(WID=${SHA1(${EXTKEY}:id:${EXT})})
 same => n,Set(WSEC=${SHA1(${EXTKEY}:secret:${EXT})})
 same => n,Set(CURLOPT(httpheader)=Authorization: Bearer ${WSEC})
 same => n,Set(CURLOPT(httpheader)=Content-Type: application/json)
 same => n,Set(WOKE=${CURL(https://push.l1ne.livenet.host/v1/wake/${WID},{"event":"${WHAT}"})})   ; a POST with the kind of wake-up
 same => n,GotoIf($["${WHAT}" = "voicemail" | "${WHAT}" = "missed"]?done)       ; nothing to wait for
 same => n,Set(TRIES=0)
 same => n,While($[${TRIES} < 15 & "${PJSIP_DIAL_CONTACTS(${EXT})}" = ""])
 same => n,Wait(1)
 same => n,Set(TRIES=$[${TRIES} + 1])
 same => n,EndWhile()
 same => n(done),Return()
```
Where it is called from (a sketch of each; the exact hook points depend on your FreePBX):
- **A call:** `Gosub(l1ne-push-wake,s,1(${EXTEN},call))` before the `Dial()` to the extension.
- **A chat message:** `Gosub(l1ne-push-wake,s,1(${EXTEN},message))` in the dialplan context that handles `MESSAGE` for the extension, before `MessageSend()`, so the message is delivered once the phone has registered.
- **New voicemail:** [relay/pbx/l1ne-push-voicemail.sh](../relay/pbx/l1ne-push-voicemail.sh), run by Asterisk as voicemail.conf's `externnotify=`. Put the master key in `/etc/asterisk/l1ne-push.key` (one line, readable by the
  `asterisk` user only). It wakes the phone only when the number of new messages goes up and the extension has no registered contact; when the phone registers, the PBX sends it the message-waiting notice it
  already subscribes to, and L1ne shows "New voicemail". Tested against a fake relay; **not yet run on a real PBX**. If `externnotify` is already in use, set `L1NE_NEXT_NOTIFY` to the old script.
- **A missed call:** after the `Dial()` returns `NOANSWER`, `BUSY` or `CANCEL` for a phone that was not registered during the call (it never saw the call), `Gosub(l1ne-push-wake,s,1(${EXTEN},missed))`. A phone that rang and was not answered
  records the missed call itself.
(An extension that has not set up push is answered `404` by the relay, which does nothing harmful: the call just goes on after the wait.)

### What a wake-up is for

The request can say what happened: `{"event": "call"}` (the default), `message`, `voicemail` or `missed`. The relay passes **only that word** on: no sender, no text, no number (if the hook sends any, the relay drops them).
- **Android** (UnifiedPush or Google): L1ne wakes, registers again, and receives the real thing over SIP: the PBX delivers the message, or sends the message-waiting notice. L1ne then shows an ordinary notification with the sender and the text
  ("Messages", "Voicemail" and "Missed calls" channels, each with its own switch in Settings, Notifications). A missed call that only the push reported shows as "Missed call" with no number, because a push never carries one.
- **iPhone:** Apple allows a VoIP push only for a call, so a message, voicemail or missed-call event is an ordinary **alert** to the iPhone's second, ordinary push token, with fixed words only ("New message", "New voicemail", "Missed call"); the real content
  appears when L1ne is opened and registers. The iPhone sends that second token to the relay too (the relay stores it with the record), after you allow notifications. An iPhone that has not allowed notifications is simply not alerted.

## A hook for one extension (an account without a key)

The PBX calls `POST <relay>/v1/wake/<push id>` with the header `Authorization: Bearer <secret>` when a call arrives for the extension. Any HTTP client does. For Asterisk and FreePBX this is a dialplan snippet
that fires the request **before** the `Dial()`, then waits until the contact has registered again (Asterisk fails a dial at once when the contact has expired). This is a sketch, **not yet tried against a real PBX**;
FreePBX users put the equivalent in a custom context or a pre-dial hook:

```
; wake the phone, then give it up to 15 seconds to register again
exten => _X.,1,Set(CURLOPT(httpheader)=Authorization: Bearer YOUR-SECRET)
 same => n,Set(WOKE=${CURL(https://push.example.org/v1/wake/YOUR-PUSH-ID,)})        ; a POST (the second argument is the body)
 same => n,Set(TRIES=0)
 same => n,While($[${TRIES} < 15 & "${PJSIP_DIAL_CONTACTS(${EXTEN})}" = ""])
 same => n,Wait(1)
 same => n,Set(TRIES=$[${TRIES} + 1])
 same => n,EndWhile()
 same => n,Dial(PJSIP/${EXTEN})
```

## Your own proxy

(How to set up each of the three setups: [PUSH-SETUP.md](PUSH-SETUP.md).)

A proxy that keeps the phone's registration alive (Kamailio, Flexisip) calls the same wake-up address when an INVITE arrives for a phone that is asleep. Which proxy to recommend, and how it keeps registrations
alive towards servers that restrict source addresses, is still open (see ROADMAP).

## When the Apple account exists

The iPhone side is finished except for what needs the paid team. In order:
1. Create an **APNs key** (a `.p8`) in the developer portal, and note its Key ID and the Team ID.
2. Give the App ID `com.livenet.l1ne` the **Push Notifications** capability.
3. `L1NE_TEAM_ID=XXXXXXXXXX scripts/enable-apple-push.sh` adds the `aps-environment` entitlement and regenerates the project (the `voip` background mode is already set).
4. Run the relay with `L1NE_APNS_KEY_FILE`, `L1NE_APNS_KEY_ID`, `L1NE_APNS_TEAM_ID` (and `L1NE_APNS_BUNDLE_ID` if it differs).
5. Build to a device, switch an account's push on, check the relay's status line says Registered, lock the phone and call it. Development builds use Apple's sandbox host automatically (the app sends `sandbox`
   when the build carries a development profile); TestFlight and the App Store use production.
6. TestFlight external testing needs a privacy policy URL and a review account on a test extension.

## What was checked with a real distributor

On an Android emulator without Google services: the real ntfy app (from F-Droid) as the distributor and the public ntfy.sh server, the real relay running on this computer, and the mock PBX. L1ne chose ntfy in
Settings, Push; an account with push on registered with the relay under the endpoint ntfy gave (`https://ntfy.sh/up...`); a wake-up through the relay reached L1ne through ntfy, and with L1ne not running
(Keep running off, process killed) it started and registered with the PBX again within seconds. Not checked: a physical phone, battery optimization on a vendor's Android, and a real call after the wake.

## What is left to check

- A real APNs push (needs the account), and a UnifiedPush distributor on a physical phone without Google (a real FCM push has now worked): Android lets an app start a call from the background only in
  some situations, and distributors usually need to be exempt from battery optimization. The connector library raises its service to the foreground for the wake-up; whether that is enough on every phone is the question.
- The message, voicemail and missed-call hooks on a real PBX (the call hook has worked on a real FreePBX).
- Which proxy to recommend for the own-proxy setup.
