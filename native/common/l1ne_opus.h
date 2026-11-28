/* Opus settings for both apps. */
#ifndef L1NE_OPUS_H
#define L1NE_OPUS_H
#include <pjsua-lib/pjsua.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Sets Opus up the way a phone call wants it: wideband (16 kHz, the rate of the audio path, so nothing is resampled), mono, 24 kbit/s with in-band error protection.
 * Call once after pjsua_init. Does nothing when this build has no Opus. */
void l1ne_opus_setup(void);

#ifdef __cplusplus
}
#endif
#endif
