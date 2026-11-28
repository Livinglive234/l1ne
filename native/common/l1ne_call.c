#include "l1ne_call.h"

#include <string.h>

int l1ne_call_live(int call) { return call >= 0 && call < (int)pjsua_call_get_max_count() && pjsua_call_is_active(call); }

void l1ne_call_codec_name(int call, char *out, size_t cap) {
    if (!out || cap == 0) return;
    out[0] = 0;
    pjsua_stream_info si;
    if (!l1ne_call_live(call) || pjsua_call_get_stream_info(call, 0, &si) != PJ_SUCCESS || si.type != PJMEDIA_TYPE_AUDIO) return;
    size_t n = (size_t)si.info.aud.fmt.encoding_name.slen; if (n >= cap) n = cap - 1;
    memcpy(out, si.info.aud.fmt.encoding_name.ptr, n); out[n] = 0;
}
