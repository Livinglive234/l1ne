# Presence: seeing whether a contact is free or on a call

L1ne can show what a contact is doing, as your PBX reports it: **Available**, **On a call**, **Ringing**, **Away** or **Offline**. It appears as a coloured dot in
Contacts and as a line on the person's page. Two switches in Settings decide who is watched: **Show status of contacts** (on by default) and **Show status in Recents** (off by default; it covers the people in your newest 100 calls). There is no per-person switch.

## How it works
For each watched contact the phone sends one SIP `SUBSCRIBE` for the `presence` event to the PBX, over the account's own connection. The PBX answers, then sends a
`NOTIFY` with the contact's status (a PIDF document) now and every time it changes. Turning the switch off ends the subscription (`Expires: 0`). The phone subscribes again
after it registers and after a network change. Contacts with no `@` in their address (a plain number) cannot be watched.

L1ne only *watches*. It does not publish your own status: Asterisk and FreePBX do not accept it.

## What the PBX has to do (not tested against a real server yet)
The PBX must be willing to report the other extension's state to you:
- **Asterisk / FreePBX:** the extension needs a *hint* (FreePBX creates one for every extension) and the watching endpoint has to be allowed to subscribe
  (`allow_subscribe`, and a `subscribe_context` that includes the hints). How much detail Asterisk sends (busy, ringing, or only open/closed) depends on its version.
- **Other servers:** anything that answers `SUBSCRIBE` with `Event: presence` and PIDF notifications will do.

If the PBX does not support it, the switch does nothing: no dot appears.

## Testing
The mock PBX (`tests/mock/pbx.py`) answers presence subscriptions. `GET /presence?user=1001&state=busy` (available, busy, ringing, away, offline) changes an extension's status
and sends the notification to everyone watching it. The wire tests on both platforms watch a contact, step through every status and unwatch.
