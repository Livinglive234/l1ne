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

/* The media index of a call's audio stream (the other side chooses the order of the m= lines, so it is not always 0); -1 when there is none. */
int l1ne_call_audio_index(int call);

#ifdef L1NE_TEST_SUPPORT   /* debug builds only (the tests use it) */
/* The codec a live call is using ("opus", "PCMU"…) copied into `out`; an empty string when there is none. */
void l1ne_call_codec_name(int call, char *out, size_t cap);
#endif

/* The call-waiting beep (440 Hz, 300 ms) through the phone's speaker or earpiece, for someone calling while you are on a call. The apps repeat it every ten seconds while the call waits. */
void l1ne_waiting_beep(void);

#ifdef __cplusplus
}
#endif
#endif
