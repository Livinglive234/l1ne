#include "l1ne_video.h"
#include "l1ne_call.h"

#include <string.h>

static int g_on[PJSUA_MAX_ACC];
static int on_for(int acc) { return acc >= 0 && acc < PJSUA_MAX_ACC && g_on[acc]; }

/* The camera facing you, when the phone has one: PJSIP's own default is usually the back one. */
static int front_camera(void) {
    pjmedia_vid_dev_info d[16]; unsigned n = 16;
    if (pjsua_vid_enum_devs(d, &n) != PJ_SUCCESS) return -1;
    for (unsigned i = 0; i < n; i++)
        if ((d[i].dir & PJMEDIA_DIR_CAPTURE) && (strstr(d[i].name, "Front") || strstr(d[i].name, "front"))) return d[i].id;
    return -1;
}

void l1ne_video_account_config(pjsua_acc_config *ac, int on) {
    int cam = on ? front_camera() : -1;
    if (cam >= 0) ac->vid_cap_dev = cam;
    ac->vid_in_auto_show = on ? PJ_TRUE : PJ_FALSE;
    ac->vid_out_auto_transmit = on ? PJ_TRUE : PJ_FALSE;
}

void l1ne_video_set_account(int acc, int on) { if (acc >= 0 && acc < PJSUA_MAX_ACC) g_on[acc] = on ? 1 : 0; }

void l1ne_video_call_setting(int acc, pjsua_call_setting *cs) { cs->vid_cnt = on_for(acc) ? 1 : 0; }

pj_status_t l1ne_video_answer(int call, unsigned code, int by_hand) {
    pjsua_call_info ci;
    if (!l1ne_call_live(call) || pjsua_call_get_info(call, &ci) != PJ_SUCCESS) return PJ_EINVAL;
    /* only the final answer of an offer that has video changes anything; ringing and early media stay as they are */
    if (code != 200 || !by_hand || !on_for(ci.acc_id) || ci.rem_vid_cnt == 0) return pjsua_call_answer(call, code, NULL, NULL);
    pjsua_call_setting cs = ci.setting;
    cs.vid_cnt = 1;
    return pjsua_call_answer2(call, &cs, code, NULL, NULL);
}

/* The camera's own picture: the video window that no call shows as the other side's. (pjsua_vid_preview_get_win() only finds previews started by
 * hand, and starting one here would mean the camera staying on until somebody stops it.) */
static int preview_window(void) {
    pjsua_vid_win_id w[PJSUA_MAX_VID_WINS]; unsigned n = PJSUA_MAX_VID_WINS;
    pjsua_call_id calls[PJSUA_MAX_CALLS]; unsigned nc = PJSUA_MAX_CALLS;
    if (pjsua_vid_enum_wins(w, &n) != PJ_SUCCESS || pjsua_enum_calls(calls, &nc) != PJ_SUCCESS) return -1;
    for (unsigned i = 0; i < n; i++) {
        int shows_a_call = 0;
        for (unsigned c = 0; c < nc && !shows_a_call; c++) {
            pjsua_call_info ci;
            if (pjsua_call_get_info(calls[c], &ci) != PJ_SUCCESS) continue;
            for (unsigned m = 0; m < ci.media_cnt; m++)
                if (ci.media[m].type == PJMEDIA_TYPE_VIDEO && ci.media[m].stream.vid.win_in == w[i]) shows_a_call = 1;
        }
        if (!shows_a_call) return w[i];
    }
    return -1;
}

int l1ne_video_windows(int call, int *remote_wid, int *preview_wid) {
    pjsua_call_info ci;
    *remote_wid = -1; *preview_wid = -1;
    if (!l1ne_call_live(call) || pjsua_call_get_info(call, &ci) != PJ_SUCCESS) return 0;
    for (unsigned i = 0; i < ci.media_cnt; i++) {
        if (ci.media[i].type != PJMEDIA_TYPE_VIDEO || ci.media[i].status != PJSUA_CALL_MEDIA_ACTIVE || ci.media[i].dir == PJMEDIA_DIR_NONE) continue;
        *remote_wid = ci.media[i].stream.vid.win_in;
        if (ci.media[i].dir & PJMEDIA_DIR_ENCODING) *preview_wid = preview_window();
        return 1;
    }
    return 0;
}
