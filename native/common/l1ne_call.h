/* Small helpers on PJSIP calls shared by both apps. */
#ifndef L1NE_CALL_H
#define L1NE_CALL_H
#include <pjsua-lib/pjsua.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* 1 when `call` is the id of a call that is going on. A call id from the app can be stale (the call just ended) or never was one, and PJSIP checks ids with an assertion,
 * so everything that takes a call id from the app asks this first and does nothing for an id that is not live. */
int l1ne_call_live(int call);

/* The codec a live call is using ("opus", "PCMU"…) copied into `out`; an empty string when there is none (tests and diagnostics). */
void l1ne_call_codec_name(int call, char *out, size_t cap);

#ifdef __cplusplus
}
#endif
#endif
