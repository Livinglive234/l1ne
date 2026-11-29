# Third-party notices

L1ne's own code is MIT licensed (see [LICENSE](LICENSE) and [LICENSING.md](LICENSING.md)). A built L1ne contains the components below, each under
its own license. License texts live with each component's source (`vendor/` after `scripts/fetch-deps.sh`, or the project's repository).

## PJSIP / pjproject 2.17 (SIP, media, SRTP, DTLS-SRTP)
- Copyright Teluu Inc. and Benny Prijono. Licensed **GPL-2.0-or-later**; a commercial license is available from Teluu.
- https://github.com/pjsip/pjproject, license overview: https://docs.pjsip.org/en/latest/overview/license.html
- L1ne applies a patch (`scripts/patches/pjsip-tls-wildcard.patch`) that lets PJSIP accept TLS wildcard certificates. The patch is a modification of
  PJSIP and is distributed under PJSIP's license.
- pjproject bundles other libraries in `third_party/` (for example libsrtp, Speex, GSM, iLBC, G.722.1, libresample, WebRTC audio code). Each keeps its
  own license file inside `third_party/<name>/`. L1ne builds the audio-only subset and no video codecs.

## OpenSSL 3.5.x (TLS, DTLS-SRTP)
- Copyright The OpenSSL Project Authors. Licensed **Apache-2.0**. https://github.com/openssl/openssl
- Built from the official release tarball, checksum verified by `scripts/fetch-deps.sh`.

## Mozilla CA certificate bundle (`ios/Resources/cacert.pem`)
- Extracted from Mozilla's root store and published by the curl project (https://curl.se/docs/caextract.html). Derived from Mozilla's root store, which Mozilla and curl publish under the **Mozilla Public
  License 2.0** (check their pages for the current terms); it is data, not code, and is used so TLS server certificates can be verified.

## Android build
- Kotlin, AndroidX (including CameraX), Jetpack Compose and Material: **Apache-2.0**. PJSIP and OpenSSL apply on Android exactly as above.
- OkHttp (CardDAV requests): copyright Square, Inc., **Apache-2.0**. https://github.com/square/okhttp
- ZXing core (QR code decoding): copyright ZXing authors, **Apache-2.0**. https://github.com/zxing/zxing
- UnboundID LDAP SDK for Java (directory lookups): available under GPL-2.0, LGPL-2.1 or the UnboundID LDAP SDK Free Use License. https://github.com/pingidentity/ldapsdk

## ZRTP verification words (`native/zrtp/zrtp_pgpwords.inc`)
- The PGP word list (Juola and Zimmermann): 256 even and 256 odd words, as RFC 6189 section 5.1.6 specifies for the code type "B256". It is a published list of words, used here as data; the copy was taken from Linphone's bzrtp (GPL-3.0) and is checked against it by the interop test.

## Test tooling (not shipped)
- Linphone's bzrtp and bctoolbox (GPL-3.0) and libdecaf (MIT), fetched by `tests/zrtp/run-interop.sh` into a temporary folder and linked into the interop test only.
- OpenLDAP (OpenLDAP Public License), Radicale (GPL-3.0), Python and OpenSSL command-line tools are used only by the tests and are not part of L1ne.
