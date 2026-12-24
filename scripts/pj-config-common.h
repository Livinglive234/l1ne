/* The PJSIP settings both apps share (the iOS and Android builds add this to their own config_site.h, after the platform's own lines). */
/* an assertion inside PJSIP (a stale call id, say) must log, not abort the whole app: PJ_DEBUG 0 is the release behaviour */
#define PJ_DEBUG 0
/* video (H.264 through the phone's own codec); calls stay voice-only unless asked, see patches/pjsua-video-opt-in.patch */
#define PJMEDIA_HAS_VIDEO 1
/* TLS and DTLS-SRTP through OpenSSL (built by build-openssl.sh / build-android-native.sh) */
#define PJMEDIA_SRTP_HAS_DTLS 1
/* IPv6 (needed for IPv6-only / NAT64 networks, and for the Allow IPv6 setting) */
#define PJ_HAS_IPV6 1
#define PJSUA_MAX_CALLS 4
#define PJSUA_MAX_ACC 8
