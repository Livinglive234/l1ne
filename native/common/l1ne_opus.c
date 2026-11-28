#include "l1ne_opus.h"

#if defined(PJMEDIA_HAS_OPUS_CODEC) && PJMEDIA_HAS_OPUS_CODEC != 0
#include <pjmedia-codec/opus.h>

void l1ne_opus_setup(void) {
    pjmedia_codec_mgr *mgr = pjmedia_endpt_get_codec_mgr(pjsua_get_pjmedia_endpt()); if (!mgr) return;
    pj_str_t id = pj_str((char *)"opus/48000/2"); const pjmedia_codec_info *info = NULL; unsigned n = 1;
    if (pjmedia_codec_mgr_find_codecs_by_id(mgr, &id, &n, &info, NULL) != PJ_SUCCESS || n < 1) return;
    pjmedia_codec_param param; if (pjmedia_codec_mgr_get_default_param(mgr, info, &param) != PJ_SUCCESS) return;
    pjmedia_codec_opus_config cfg; if (pjmedia_codec_opus_get_config(&cfg) != PJ_SUCCESS) return;
    cfg.sample_rate = 16000; cfg.channel_cnt = 1; cfg.bit_rate = 24000; cfg.packet_loss = 5; cfg.complexity = 5;
    param.setting.vad = 0; param.setting.plc = 1;
    if (pjmedia_codec_opus_set_default_param(&cfg, &param) == PJ_SUCCESS) pjmedia_codec_mgr_set_default_param(mgr, info, &param);
}
#else
void l1ne_opus_setup(void) {}
#endif
