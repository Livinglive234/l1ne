# ZRTP and the PBX in the middle

ZRTP is end to end: the two phones agree keys directly, and nothing in between can read the call. That only works when the phones' media packets reach each other
unchanged. What sits between them decides whether that is possible.

## Asterisk (and FreePBX)

By default Asterisk **bridges** a call: each phone talks to Asterisk, and Asterisk passes the audio on. While doing that it rewrites every RTP header (SSRC, sequence number)
and **drops anything that is not RTP**, which includes all of ZRTP's own packets (Hello, Commit and the rest). So through a bridging Asterisk:

- the ZRTP key exchange never reaches the other phone, and
- even if it did, SRTP could not be checked end to end, because the header it protects is rewritten on the way.

What L1ne does then: an account with ZRTP "when available" carries on **unencrypted** after about 12 seconds (the call screen says "Not encrypted"); an account with encryption
**mandatory** ends the call and says why. Linphone and every other ZRTP phone behave the same through Asterisk.

ZRTP works through Asterisk when it stops bridging and lets the phones talk directly (**direct media**):

- PJSIP endpoints: `direct_media=yes` on both. After answering, Asterisk sends each phone a re-INVITE with the other phone's media address. L1ne follows it and the key exchange
  completes (tested: `tests/mock` extension 1009 behaves like this).
- Both phones must be able to reach each other's media address. Same LAN, or both on one VPN such as Tailscale (below), or both with working ICE (a TURN relay forwards the packets
  untouched, so it works through a relay too).
- Both legs must use the same codec (no transcoding), or Asterisk keeps bridging.

You can see which case you are in on the call screen: "Encrypted by ZRTP (end to end)" with a code to read out, or "Not encrypted".

## Other PBXs and servers

Anything that relays media **without rewriting it** works: Kamailio/rtpengine and coturn in relay mode, a TURN server, Linphone's own server. A server that terminates the media
(a back-to-back user agent, Asterisk bridging, FreeSWITCH bridging by default) does not.

## Tailscale (or any VPN that puts both phones and the PBX on one network)

It should work, provided the PBX lets the phones talk directly. A tailnet makes every device reachable by its 100.x address, so the "can the phones reach each other" problem
disappears; what is left is Asterisk's `direct_media`. Two things to get right:

1. Register the account against the PBX's tailnet address or name, so that the phone's SDP carries its tailnet address (the address PJSIP picks follows the route to the PBX).
   A phone that registers over the public address advertises its cell or Wi-Fi address instead, and the other phone cannot use that.
2. `direct_media=yes` on both extensions, with the same codec on both.

Tailscale encrypts the hop itself (WireGuard); ZRTP on top keeps the PBX from hearing the call, which WireGuard does not. This has not been tried on a real tailnet here; the
direct-media behaviour it depends on is tested against the mock above.

## Testing it

The mock PBX (`tests/mock/pbx.py` with `--zrtp-peer`) has the two cases: dial **1008** for an Asterisk-style bridge (ZRTP is dropped, the call falls back or ends) and **1009**
for Asterisk with direct media (ZRTP completes after the re-INVITE). With a TURN server in front (`tests/mock/run-turn-test.sh`) the key exchange also completes through the relay.

## Algorithms, and how they are checked
L1ne's own ZRTP engine offers, best first: key agreement **X25519**, **X448** and **DH3k** (P-256 only when switched on in the engine); hash **SHA-256** (mandatory), **SHA-384**, **SHA-512**; ciphers
AES-128 and AES-256; tags AES-GCM, HMAC-SHA1 80 and 32 bit; the verification code as four characters (**B32**) or two words (**B256**, the PGP word list). Two per-account switches in the ZRTP settings change what is chosen:
**Prefer the strongest algorithms** (X448, SHA-512 and AES-256 when the other side has them; X25519, SHA-256 and AES-128 otherwise) and **Show the code as two words**. Whoever starts the key agreement picks from what both sides list.
All of it is checked in two ways: in memory against itself with packets lost and altered (`tests/zrtp/run.sh`), and against Linphone's own library, bzrtp (`tests/zrtp/run-interop.sh`), which is built with its elliptic-curve support
(libdecaf) and run in both roles with narrowed algorithm lists; keys and codes match byte for byte. The retained secrets keep working when two calls use different hashes (their ids are recomputed with the hash in use).
Not built: P-384 (EC38) and Skein, because Linphone's library does not offer them and there is nothing to check them against, and DH2k, which is weaker than DH3k.
