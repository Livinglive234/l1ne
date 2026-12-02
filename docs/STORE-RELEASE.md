# Security review and store release

The security review of commit `620216c` (Dec 2026) found one high, three medium and five low items. All are fixed in the code; this page records
how, and lists the store steps that need a person (accounts, money, legal decisions).

## Review findings

| # | Finding | Fix | Test |
|---|---|---|---|
| 1 | ZRTP: a secret mismatch with a verified contact kept the "verified" mark and saved the new secret | A mismatch clears the mark (in memory and on disk), the new secret is held until the user confirms the code, and the screen is told "not verified" so it asks | `tests/zrtp/test_zrtp.c` (the review's proof of concept) |
| 2 | Android LDAP over TLS did not check the certificate's name | `HostNameSSLSocketVerifier` for LDAPS and StartTLS | |
| 3 | Relay: UnifiedPush filter bypass (DNS rebinding, missing ranges), blocking DNS | Resolved once without blocking (5 s limit), every address must be global, the POST goes to that exact address with the name kept for TLS | `tests/relay` (more refused ranges) |
| 4 | Auto-answer trusted a fakeable caller ID | Auto-answer only for an INVITE from the address that answered the account's last registration (its registrar or outbound proxy) | wire tests |
| 5 | An attack that ends ZRTP showed "the other side has no ZRTP" | Its own warning: "the key exchange was tampered with"; a broken-off exchange says so too | |
| 6 | Android release builds wrote SIP traffic to logcat | Release builds log only errors to logcat; the in-app log is unchanged (redacted) | |
| 7 | CardDAV sent the login to other hosts | Cards are fetched only from the address book's own scheme, host and port; iOS answers password challenges only from that host | |
| 8 | ZRTP: no cache expiry, `a=zrtp-hash` unchecked, 256-bit DH3k exponent | Saved secrets expire as the peer asked (time stored per entry); a Hello that does not match the SDP's hash is ignored, or fails as an attack if it came first; 512-bit exponent | `tests/zrtp` and bzrtp interop |
| 9 | CI and supply chain | Signing passwords only in the two signing steps, key file deleted after; pjproject checked against commit `5a45745`; Gradle wrapper checksum; exact relay dependency versions; actions pinned by commit | |

## Done in the repo for the stores

- `ITSAppUsesNonExemptEncryption` is now `true` (L1ne ships its own OpenSSL, SRTP and ZRTP). Answer the export questionnaire in App Store Connect.
- Release builds also make a Play App Bundle of the Google edition (`L1ne-<tag>-android-google-play.aab`, in the run's artifacts).
- Listing text for F-Droid and IzzyOnDroid in `fastlane/metadata/android/en-US/` (screenshots still to add).

- Privacy policy: https://l1ne.livenet.host/privacy/ (the URL for the store listings). When a fact about the app's or the relay's data changes, update that page too.

## Needs the maintainer

- **Google Play:** developer account (personal accounts need 12 testers for 14 days first), Play App Signing, foreground service and full-screen intent declarations, Data safety form, a SIP test account for reviewers.
- **Apple:** the App Store and TestFlight are blocked by PJSIP's GPL until it is licensed commercially (Teluu) or replaced. Then the paid developer account, `scripts/enable-apple-push.sh`, an APNs key on the relay.
- **F-Droid / IzzyOnDroid:** screenshots, a reproducible build, then the IzzyOnDroid request and the `fdroiddata` merge request for the main (no-Google) APK.
- **Google developer verification:** decide whether to register the signing key.
