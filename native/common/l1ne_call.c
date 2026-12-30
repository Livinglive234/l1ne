#include "l1ne_call.h"

#include <string.h>

int l1ne_call_live(int call) { return call >= 0 && call < (int)pjsua_call_get_max_count() && pjsua_call_is_active(call); }

int l1ne_call_audio_index(int call) {
    pjsua_call_info ci;
    if (!l1ne_call_live(call) || pjsua_call_get_info(call, &ci) != PJ_SUCCESS) return -1;
    for (unsigned i = 0; i < ci.media_cnt; i++)
        if (ci.media[i].type == PJMEDIA_TYPE_AUDIO && ci.media[i].status != PJSUA_CALL_MEDIA_NONE) return (int)ci.media[i].index;
    return -1;
}

#ifdef L1NE_TEST_SUPPORT
void l1ne_call_codec_name(int call, char *out, size_t cap) {
    if (!out || cap == 0) return;
    out[0] = 0;
    pjsua_stream_info si;
    int audio = l1ne_call_audio_index(call);
    if (audio < 0 || pjsua_call_get_stream_info(call, (unsigned)audio, &si) != PJ_SUCCESS || si.type != PJMEDIA_TYPE_AUDIO) return;
    size_t n = (size_t)si.info.aud.fmt.encoding_name.slen; if (n >= cap) n = cap - 1;
    memcpy(out, si.info.aud.fmt.encoding_name.ptr, n); out[n] = 0;
}
#endif

void l1ne_waiting_beep(void) {
    static pj_pool_t *pool; static pjmedia_port *tone; static pjsua_conf_port_id slot = PJSUA_INVALID_ID;
    if (!tone) {                                                    /* a tone generator on the conference bridge, wired to the sound device, built the first time */
        pool = pjsua_pool_create("l1ne_beep", 1024, 1024);
        if (!pool || pjmedia_tonegen_create(pool, 16000, 1, 320, 16, 0, &tone) != PJ_SUCCESS) { tone = NULL; return; }
        if (pjsua_conf_add_port(pool, tone, &slot) != PJ_SUCCESS) { tone = NULL; return; }
        pjsua_conf_connect(slot, 0);
    }
    pjmedia_tone_desc d; memset(&d, 0, sizeof d);
    d.freq1 = 440; d.on_msec = 300; d.off_msec = 0; d.volume = 0;
    pjmedia_tonegen_play(tone, 1, &d, 0);
}
