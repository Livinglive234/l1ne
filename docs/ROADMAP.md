# Roadmap

What exists, what is next, and what is deliberately later. Updated 2026-11-28.

## Built, under test
Both apps (iPhone and Android) have accounts and settings, calls with in-call controls, contacts (own address book, imports and syncs), text messages,
call history, voicemail and message-waiting, codec list, recording, early media, local ringback tones, quiet redial after a network change, Wi-Fi-only, IPv6,
DTLS-SRTP, ZRTP (including AES-GCM and AES-256, checked against Linphone's library), conference calls and call waiting, the Opus codec, presence (see who is free or on a call, for your contacts, and for Recents if you switch that on; [PBX-PRESENCE.md](PBX-PRESENCE.md)), a call-waiting beep and "Private" (talk to one person of a conference alone), a slide-in page transition on Android (a page pulled in from the right, pushed back out on back), DNS SRV lookups, Linphone-style provisioning, QR setup, `sip:` links and a first-run welcome screen. Android adds the system call screen, a foreground service and
Bluetooth routing. Verified against a local mock SIP/TLS server, real OpenLDAP and Radicale servers, and a real FreePBX server.

## What is left (2026-11-28)

Everything that is not built yet, in rough order. Items marked *(decision)* need a choice before work starts.

**Features**
1. **Video calls.** The next big piece: PJSIP rebuilt with video (H.264 through VideoToolbox / MediaCodec, VP8), the camera and its permissions, a video call screen (picture in picture, camera flip, mute video), bandwidth handling, SDP/AVPF settings. Details under "ZRTP, video calls and end-to-end encrypted texts" below.
2. **Publishing your own status** (PUBLISH). L1ne can watch others (below); sending your own is not planned, because Asterisk and FreePBX do not accept it. **BLF** (busy lamps with pickup and park buttons) was looked at and not chosen.
3. **ZRTP: what was left out on purpose.** The extras that can be checked against Linphone's library are built (SHA-384 and SHA-512, X25519 and X448, the verification code as two words; see [ZRTP-AND-PBXS.md](ZRTP-AND-PBXS.md)). Left out: the P-384 key exchange (EC38) and Skein tags, which Linphone's library does not offer, so there is nothing to test them against and a mistake would only show up with some other phone; DH2k, which is weaker than the mandatory DH3k and has no reason to exist; post-quantum key exchanges (draft-level).
4. **CarPlay and Android Auto.** Calls, Recents, Contacts and voicemail from the car's screen. CarPlay: a calling app needs Apple's CarPlay communication entitlement (Apple approves it per app) and a CarPlay scene with call and contact lists. Android Auto: the Car App Library for the lists, plus the call handling L1ne already routes through Telecom so the car shows and controls the call. Neither can be fully tested without a car or the head-unit simulators; the call controls (answer, hang up, mute) and the lists are the work.
5. **Example push hooks for the major PBX software.** The one hook that exists is an Asterisk and FreePBX dialplan sketch (docs/PUSH.md), and it has never run on a real PBX. To add, each tested on the real thing and written the same way (compute the extension's key, wake on `call`, `message`,
   `voicemail` and `missed`): FreePBX as an installable module or a ready custom-context file, plain Asterisk, FreeSWITCH, Kamailio and OpenSIPS (where they hold the registrations), 3CX, Yeastar, Grandstream UCM, Cisco and Mitel/Ringcentral-style cloud PBXs where an HTTP call on an event exists. A PBX with no hook for events cannot do push, and the guide should say so for each.
6. **A one-command setup script for a self-hosted relay.** Today a self-hoster follows the guide (docs/RELAY-SETUP.md) by hand: install Docker, write the `.env`, start Compose, deal with a busy port 80, get a certificate, back up the database. The script would do it: check the DNS name points at the server, install Docker if missing,
   pick between Caddy and an existing nginx or Apache, create the certificate (including certificates issued elsewhere and copied in), start the relay, check `/v1/health`, schedule the database backup and print the update command. It should also generate the PBX master key on the PBX side and print the matching hook for the PBX software (item 5). Only for people running their own relay: the official iPhone and Google apps use the project's relay (relay/README.md).
   *Also on the roadmap, same area:* a tested working configuration for the "own proxy" setup (Kamailio first; docs/PUSH-SETUP.md has only an outline).
7. **Accessibility: text sizes.** *First pass done (Dec 2026)*, checked at the largest sizes on an iPhone 12 mini simulator (Dynamic Type AX5) and a 360 dp Android phone at font scale 2.0:
   list rows wrap names, numbers and times instead of cutting them off (on iPhone the avatar steps aside at the accessibility sizes, presence moves next to the name);
   the call screen's labels stay on one line and the end-call button always fits (its text grows to a cap, since the screen cannot scroll); keypad icons keep their size.
   The account editor, the in-call keypad, the call menu and transfer have been checked too; the whole call screen stops growing at 1.3x (iPhone: xxxLarge). VoiceOver and TalkBack names and order checked from the accessibility trees on the main screens and the call screen (not yet listened to on a phone). Still to check: iOS 15 and 16.
8. **End-to-end encrypted texts** *(decision)* and **group chats** *(decision)*: see the sections below.

**Things that need a real phone or server (the tests cover the logic, not these)**
- Presence against a real Asterisk or FreePBX (the tests use the mock PBX).
- Conference audio (nobody has heard a mixed call yet), Opus on a real PBX that has it, DNS SRV against a real server, a call from L1ne to the Linphone app on one Wi-Fi network.
- Installing the latest beta on both phones (the phones were not connected when the betas were cut).
- ZRTP between two phones on carrier networks: it needs a PBX that does not bridge the audio itself, or ICE/TURN carried through. That is a server question; see [ZRTP-AND-PBXS.md](ZRTP-AND-PBXS.md).
- Keep testing against real PBXes, and on real older phones (iOS 15 and 16, 32-bit Android).
- Apply and test the server-side text-messaging configuration ([PBX-MESSAGING.md](PBX-MESSAGING.md)).

**Left by design**
- On iPhone, while the app is open and a call waits, the system's own incoming-call banner appears next to the app's banner. Hiding it would mean not telling CallKit about that call, which risks the audio session, so it is left as iOS shows it.

**Waiting on accounts and decisions (unchanged)**
- An Apple Developer Program **organization** account, then a first TestFlight build.
- Push for iPhone and Android, voicemail notifications and Linphone-server features: see the "LATER" sections below and [PUSH.md](PUSH.md).

## Next
- Keep testing against real PBXes, on real older phones (iOS 15 and 16, 32-bit Android).
- Apply and test the server-side text-messaging configuration ([PBX-MESSAGING.md](PBX-MESSAGING.md)).
- An Apple Developer Program **organization** account (needed for push, TestFlight and team signing), then a first TestFlight build.
- Push for iPhone ([PUSH.md](PUSH.md)): the code is in place; with the account, run `scripts/enable-apple-push.sh`, start the relay with the APNs key and try a real wake-up (checklist in PUSH.md).
- Push on Android against a real distributor on a phone without Google, a real FCM push (needs the Firebase project) and the PBX snippet against a real Asterisk or FreePBX.

## LATER: push to the app (see [PUSH.md](PUSH.md))

> **Status: built and tested against mock servers** (relay, Android with UnifiedPush and an optional FCM edition, the iPhone side). Needs an Apple Developer Program organization account for the APNs key before iPhone wake-ups can run for real, and a Firebase project for the Google edition. See [PUSH.md](PUSH.md) ("What is left to check").

**The decision.** L1ne offers per account: **No push** (default), **Webhook push** (one snippet on the PBX, the relay stores only a device token) and a
**self-hosted proxy** (the user runs it and holds their own login). A **hosted registration proxy was ruled out on purpose**: it would mean holding other
people's SIP logins, which this project will not do. [PUSH.md](PUSH.md) has the wake-up sequence, the data rules for the relay and the build order.

**Still open**
- Which proxy to base the self-hosted option on (Kamailio or Flexisip) and how it keeps registrations alive towards servers that restrict source addresses.
- Android push through the same relay (FCM); cost and uptime of the hosted relay.
- Apple's rule: every VoIP push must show an incoming call immediately, so the relay may push only for real calls.

## CallKit

Calls go through CallKit (`CallKitManager`): the lock-screen call card, the green call indicator, system answer/decline, hold and mute from
headsets and the car. Calls also appear in the Phone app's Recents unless you switch that off in Settings → Calls. A call arriving while L1ne is closed still needs push (see [PUSH.md](PUSH.md))
to wake the app; CallKit by itself cannot do that.

## LATER: voicemail notifications

> **Status: LATER. Skeleton only.** Settings → Voicemail has a "Notify me of new voicemail" switch (disabled) and `VoicemailNotifier`
> is called whenever the message-waiting count goes up, but it does nothing yet.

While the app is running, a local notification is easy. With the app closed it needs push (see [PUSH.md](PUSH.md)): the relay would be told about new voicemail and push the phone. Until then the Voicemail tab badge and the keypad
button count show new messages only while L1ne is running.

## LATER: ZRTP, video calls and end-to-end encrypted texts

None of these is started. They are listed so they are not forgotten, with what each one needs.

**ZRTP: built.** Per account, Media can be ZRTP (optional, or "mandatory" to refuse clear media and end the call if the other side has no ZRTP). The two phones agree keys during the call and show a four-character code to read out; "Code matches" remembers the person (key continuity), and a changed secret is flagged. The engine is our own, written from RFC 6189 (`native/zrtp`), tested against libsrtp and Linphone's bzrtp. Open: ECDH key exchange, GoClear, multistream, and an optional swap to the Apache-2.0 GNU ZRTP C++ library (its OpenSSL backend is written for OpenSSL 1.0 and needs patching for 3.x; its standalone mode includes GPL bignum code).

**Video calls.** Needs PJSIP rebuilt with video: H.264 (VideoToolbox on iPhone, MediaCodec on Android) and VP8, the camera and its permissions, a video call screen
(picture-in-picture, camera flip, mute video), bandwidth handling and the SDP/AVPF settings. Many PBXes need video enabled per extension. It is a large piece of work on both platforms.

**End-to-end encrypted texts.** Plain SIP `MESSAGE` goes through the PBX in the clear. The usual fix is Linphone's LIME, which needs a **key server** run by Linphone, so it
only works between Linphone-family apps. Options: (1) skip it; (2) use an open standard that needs no vendor server, for example an OMEMO-style or Signal-style double ratchet
carried inside SIP `MESSAGE`, with public keys published through the PBX (a vCard/URL on the contact, or a small `OPTIONS`/`PUBLISH` exchange). That would be new and only
L1ne-to-L1ne. Decide later; it must not need a hosted server run by this project (see the push decision above).

## LATER (maybe): group chats through a self-hosted Flexisip server

Not started, and not planned for the first releases. Plain SIP `MESSAGE` is one person to one person, and FreePBX/Asterisk have no group text. Linphone's group chats need a **chat room server**, and the one
they use is **Flexisip** (Belledonne Communications), published as open source (**AGPLv3**, with a paid proprietary licence as the alternative). A user would run it themselves; no server run by this project would be involved.

What the Linphone documentation says about running it next to an existing phone system ([third-party SIP servers page](https://wiki.linphone.org/xwiki/wiki/public/view/Flexisip/Conference%20server/Flexisip%20group%20chat%20server%20integration%20with%20third%20party%20SIP%20servers/), read 2026-11-26):
- The existing system must be **proxy-style software** (the page names Kamailio, OpenSIPS and SER) that authenticates the clients and routes their SIP. **It does not mention Asterisk or FreePBX**, so whether this can work with a plain FreePBX is unknown and probably needs an extra proxy in front.
- That proxy must **copy accepted REGISTERs to the Flexisip machine**, **route `sip:conference-factory@<domain>` and `sip:chatroom-*@<domain>` to it**, and **let requests from the Flexisip machine through without a login challenge**.
- Flexisip keeps chat room state in **MySQL/MariaDB**, and today also needs **Redis** (the page says a later version will drop the Redis and registrar-copy requirements).
- Clients need Linphone 5.x (linphone-sdk 5.2 or newer) to be "conference aware".

Not confirmed: how a client is told the server's address (the page does not say; the address pattern above suggests a `conference-factory` account setting), and the exact option names. Check Flexisip's [conference server configuration](https://wiki.linphone.org/xwiki/wiki/public/view/Flexisip/Configuration/Conference%20server%20configuration/) and liblinphone before building anything.
Supporting it in L1ne would mean implementing Linphone's group chat protocol on both platforms, and it would only work against a Flexisip server. A "group" that just sends the same text to each person separately was rejected: replies would come back as separate one-to-one chats, which is misleading.

## Built: wide screens, and LATER: foldable and dual-screen phones

**Built (2026-11-25): two-pane layouts on wide windows**, on both platforms, whenever the window is wide (iPad, the iPhone Duo's inner screen, an Android tablet or unfolded foldable; Android: 700 dp or more).
Recents, Contacts and Chats show the list beside the person or conversation; the Keypad shows the matching contacts (or recent calls while the number is empty) beside the keys.
Voicemail and Settings stay single-column (nothing to show beside them) at a readable width. On a narrow window nothing changes. The keypad also shrinks its keys on a short screen. Tested on the iPad Pro 13" and iPhone Duo simulators and an Android tablet emulator; the Duo's hinge postures were checked (closed, half open, flat) and the keypad entry survived switching screens.
Android's main activity handles size changes itself, so folding does not recreate it.

**Foldables and tablets: decision (2026-11-26): half open looks exactly like open, with one exception, the flip phones.** The layouts depend only on the window's width: two panes from 700 dp on Android (a foldable's inner screen in portrait counts),
and on iPhone/iPad whenever the window is "regular" width; a tablet's call screen keeps a phone-width column. A book-style foldable (Galaxy Z Fold, Pixel Fold, Surface Duo, iPhone Duo) half open shows exactly what it shows open.
**The exception, on Android: a flip phone (Galaxy Z Flip and the like, a fold running left to right) standing half open, "tabletop":** the call screen puts who is calling above the fold (name, time, encryption, hold and recording marks) and the call buttons (mute, keypad, speaker, add call, hold, more, end) below it.
The window changing size (folding, unfolding, rotating, split screen) does not recreate the activity: checked mid-call, same call and timer; the open person or conversation moves between the right pane and a page.
- **iPhone Duo:** the simulator lights the inner screen whenever the hinge is half open or flat, and the app shows the same layout either way (checked at 110° and flat; the keypad entry survived closed, half open and flat). iOS has no flip phone, so no tabletop layout.
- **Android Pixel Fold emulator (Android 14, inner 2208x1840, cover 1080x2092):** open and half open give the same layout (during a call only the timer text differs); closing the hinge moves the call to the cover screen in the normal phone layout and the call keeps going; opening it brings it back, same process. The fold is read through Jetpack WindowManager (`ui/Layout.kt`); the rules are unit-tested (`LayoutTest`).
- **Tabletop was seen on the emulator only by forcing the fold to horizontal:** the emulator's fold is always vertical, so a real flip's horizontal fold has never been reported to the app. The rule that turns a half-open horizontal fold into tabletop is unit-tested; the screen was checked with the fold forced across the middle.
- **Not planned:** list and detail either side of a hinge, or anything else that changes with the hinge angle.

## LATER: desktop apps (Windows, macOS, Linux)

Not started. A softphone on the computer, with the same privacy rules (no account, no cloud, no analytics) and the same look.

- **What can be shared.** The SIP engine is PJSIP, which already builds for all three. The Kotlin core (`android/core`: accounts, provisioning, dial rules, parsers) has no Android dependency
  and could run on the JVM; the iPhone app has its own Swift twin of the same logic.
- **Choices to make.** (1) **Compose Multiplatform** (Kotlin) reusing the Android screens and core, a JNI/JNA bridge to PJSIP, one codebase for Windows, macOS and Linux;
  (2) a native Mac app in SwiftUI (reusing much of the iPhone app; Mac Catalyst or a native macOS target) plus something else for Windows and Linux;
  (3) Electron or Tauri, which is quick but heavy and awkward for audio. Leaning to (1), with a Mac build from the same code.
- **Desktop-specific work.** Audio device choice (headset, speakers, mic) and echo cancellation, call notifications and a ringing window, a system tray / menu bar icon, global
  `sip:` and `tel:` link handling, keyboard shortcuts, running at login, window sizes, secure password storage (Keychain, Windows Credential Manager, Secret Service), and installers
  (signed `.msi`/`.exe`, notarised `.dmg`, `.deb`/AppImage/Flatpak). Mac distribution has the same GPL/App Store question as the iPhone ([LICENSING.md](../LICENSING.md)).
- **No push needed** on a desktop: the app can stay running and registered.

## LATER: other deferred items
Linphone-server features (file sharing, meetings), which a plain SIP server cannot provide.
