# Push: setting it up, for each of the three setups

Read [PUSH.md](PUSH.md) for what push is and what the relay keeps. This page is only the how-to. Which setup you need depends on who runs what:

| Setup | You run | Status of these instructions |
|---|---|---|
| **1. No push** | nothing | Complete. |
| **2. PBX hook** (the usual one) | one hook on your PBX | Asterisk and FreePBX: the call hook has **worked on a real FreePBX** (one real call woke an Android phone through Google's push); the message and missed-call hooks are sketches and the voicemail script has only run against a fake relay. Other PBX software: not written yet (roadmap). |
| **3. Your own proxy** | a SIP proxy that calls the relay | An outline only; **nothing here has been tried**. |

In every setup the phone's side is the same two switches: **Settings, Push** (for the whole app, on by default) and the account's own **Wake this phone for calls** (off until you switch it on, or until a PBX setup code that carries a key switches it on for you).

## 1. No push

Nothing to set up on the PBX or the relay. What it means for the phone:
- **Android:** open Settings, Incoming calls, and turn on **Keep L1ne connected (calls without push)**. Allow it when Android asks about battery optimization. L1ne then keeps its registration alive with a small notification, so calls ring when the phone has been idle.
  This costs battery; push is the alternative. If an account has push on, you do not need this for that account.
- **iPhone:** there is no equivalent. iOS suspends L1ne in the background, so calls arrive only while it is open. Push (setup 2 or 3) is the only way for an iPhone to ring while locked, and it needs the project's relay and the Apple account (see PUSH.md).

## 2. A hook on your PBX (the usual setup)

What you need: a PBX that can send an HTTPS request when a call, a chat message, a voicemail or a missed call is for an extension, and L1ne phones with push on. The relay is already running at `https://push.l1ne.livenet.host` for the official apps.

1. **Make a master key** on the PBX and keep it there, never in a file you hand out: `openssl rand -hex 16`. This is the key from which every extension's key is derived.
2. **Install the hook.** The Asterisk and FreePBX dialplan is in [PUSH.md](PUSH.md#one-hook-for-the-whole-pbx-the-easy-way), with where to call it from for each event (call, message, voicemail, missed call). Replace `YOUR-MASTER-KEY` with the key from step 1.
   It computes each extension's id and secret from the master key and the extension number, so it covers every extension with nothing to copy. It is a sketch: test it with one extension first. For other PBX software, the same idea applies (see the HTTP request in PUSH.md); ready examples are on the roadmap.
3. **Give each phone its extension key** (never the master): it is `SHA1(master + ":ext:" + extension)`. The easy way is the PBX's setup code (`l1ne-config:` link or QR) with `l1ne_push_key` in that extension's section ([PUSH.md](PUSH.md#the-key-in-the-setup-file-l1ne-config)): scanning it adds the account with push on and the key saved.
   Without a setup code, the person pastes the key once in the account's settings (Push, PBX push key) and switches the account's push on.
4. **Check it:** the account's Push section should say **Registered**. Then lock the phone (or close L1ne) and call the extension. The first real test also exercises the PBX hook; if it does not ring, the hook is the first thing to look at (does the relay answer `202`? `curl https://push.l1ne.livenet.host/v1/health` shows the relay is up).

Without a key you can still use a hook, one extension at a time: the account shows its own **wake-up address** and **secret** (Push, Copy the wake-up address / Copy the secret); the hook sends `POST <address>` with `Authorization: Bearer <secret>`. That is more work per extension, which is why the key exists.

## 3. Your own proxy

For people who already run a SIP proxy in front of or beside the PBX and want that to do the waking. The proxy does what the PBX hook does: when a call arrives for an extension that has no registered contact, it calls the relay (with the extension's wake-up address and secret, or values it derives
from a key as in setup 2), then **holds the call for a few seconds** until the phone has registered again, and delivers it. The relay and the phone do not care which of the two made the request.

An outline for Kamailio (illustrative and **not tried**; the module and function names are the ones Kamailio documents, the flow is what has to be built and tested):
1. Load `tm`, `usrloc`/`registrar`, `htable` and `http_client`.
2. On an INVITE for a local user, `lookup("location")`. If it finds no contact, call `route(WAKE)`.
3. `route(WAKE)`: read the user's wake-up address and secret from a table you fill (copy them from the account's Push section, or generate them from a key), send `POST` with the header `Authorization: Bearer <secret>` and the body `{"event":"call"}` (`http_client_query` with `$http_req(hdr)`), and ignore the answer unless it is an error.
4. Suspend the transaction (`t_suspend`) for up to about 15 seconds; when the user's REGISTER arrives, resume it (`t_continue`) and `lookup` again; if the time runs out, answer 480.
Flexisip has its own push system and does not use this relay; it is not a drop-in. Which proxy to recommend, and a working configuration, are on the roadmap.

## What is not covered yet

- Tested message, voicemail and missed-call hooks (the call hook has run on a real FreePBX) and ready examples for the other PBX software.
- A working proxy configuration for setup 3.
- A setup script for running your own relay: [RELAY-SETUP.md](RELAY-SETUP.md) is the manual version, and the official apps use the project's relay anyway.
