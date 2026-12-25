#include "l1ne_video.h"
#include "l1ne_call.h"
#include "l1ne_autoanswer.h"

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

/* A call that asks to be answered by itself (an intercom) never carries video, whether or not this phone then answers it that way. */
extern int (*pjsua_l1ne_incoming_video)(pjsua_acc_id acc, pjsip_rx_data *rdata);       /* scripts/patches/pjsua-video-opt-in.patch */
static int incoming_video(pjsua_acc_id acc, pjsip_rx_data *rdata) { return on_for(acc) && !l1ne_invite_auto_answer(rdata); }

void l1ne_video_set_account(int acc, int on) {
    pjsua_l1ne_incoming_video = incoming_video;
    if (acc >= 0 && acc < PJSUA_MAX_ACC) g_on[acc] = on ? 1 : 0;
}

void l1ne_video_call_setting(int acc, pjsua_call_setting *cs, int video) { cs->vid_cnt = video && on_for(acc) ? 1 : 0; }

pj_status_t l1ne_video_answer(int call, unsigned code, int by_hand) {
    pjsua_call_info ci;
    if (!l1ne_call_live(call) || pjsua_call_get_info(call, &ci) != PJ_SUCCESS) return PJ_EINVAL;
    /* early media carries the answer's media: with video in it the camera would be sending before anyone picked up */
    if (code == 183 && ci.setting.vid_cnt) code = 180;
    (void)by_hand;                  /* what a call may carry was decided as it rang in */
    return pjsua_call_answer(call, code, NULL, NULL);
}

static int g_preview = -1;      /* the camera whose preview is running */

int l1ne_video_windows(int call, int *remote_wid, int *preview_wid) {
    pjsua_call_info ci;
    *remote_wid = -1; *preview_wid = -1;
    if (!l1ne_call_live(call) || pjsua_call_get_info(call, &ci) != PJ_SUCCESS) return 0;
    for (unsigned i = 0; i < ci.media_cnt; i++) {
        if (ci.media[i].type != PJMEDIA_TYPE_VIDEO || ci.media[i].status != PJSUA_CALL_MEDIA_ACTIVE || ci.media[i].dir == PJMEDIA_DIR_NONE) continue;
        *remote_wid = ci.media[i].stream.vid.win_in;
        if ((ci.media[i].dir & PJMEDIA_DIR_ENCODING) && g_preview >= 0) *preview_wid = pjsua_vid_preview_get_win(g_preview);
        return 1;
    }
    return 0;
}

static char g_cam_off[PJSUA_MAX_CALLS];
static int cam_off(int call) { return call >= 0 && call < PJSUA_MAX_CALLS && g_cam_off[call]; }

int l1ne_video_camera_on(int call) { return !cam_off(call); }

void l1ne_video_camera(int call, int on) {
    if (!l1ne_call_live(call) || call >= PJSUA_MAX_CALLS) return;
    g_cam_off[call] = !on;
    pjsua_call_set_vid_strm(call, on ? PJSUA_CALL_VID_STRM_START_TRANSMIT : PJSUA_CALL_VID_STRM_STOP_TRANSMIT, NULL);
    if (!on && g_preview >= 0) { pjsua_vid_preview_stop(g_preview); g_preview = -1; }      /* the camera itself goes off, not only the sending */
}

void l1ne_video_media_updated(int call) {
    int rw, pw;
    if (cam_off(call) && l1ne_video_windows(call, &rw, &pw)) pjsua_call_set_vid_strm(call, PJSUA_CALL_VID_STRM_STOP_TRANSMIT, NULL);
}

int l1ne_video_preview(int call) {
    pjsua_call_info ci;
    if (cam_off(call) || !l1ne_call_live(call) || pjsua_call_get_info(call, &ci) != PJ_SUCCESS) return -1;
    for (unsigned i = 0; i < ci.media_cnt; i++) {
        if (ci.media[i].type != PJMEDIA_TYPE_VIDEO || ci.media[i].status != PJSUA_CALL_MEDIA_ACTIVE || !(ci.media[i].dir & PJMEDIA_DIR_ENCODING)) continue;
        if (g_preview < 0) {
            int dev = ci.media[i].stream.vid.cap_dev;
            pjsua_vid_preview_param p;
            pjsua_vid_preview_param_default(&p);
            p.show = PJ_FALSE;
            if (pjsua_vid_preview_start(dev, &p) != PJ_SUCCESS) return -1;
            g_preview = dev;
        }
        return pjsua_vid_preview_get_win(g_preview);
    }
    return -1;
}

void l1ne_video_call_ended(int call) {
    pjsua_call_id ids[PJSUA_MAX_CALLS]; unsigned n = PJSUA_MAX_CALLS;
    if (call >= 0 && call < PJSUA_MAX_CALLS) g_cam_off[call] = 0;
    if (g_preview < 0 || pjsua_enum_calls(ids, &n) != PJ_SUCCESS) return;
    for (unsigned i = 0; i < n; i++) {
        int rw, pw;
        if (ids[i] != call && l1ne_video_windows(ids[i], &rw, &pw)) return;
    }
    pjsua_vid_preview_stop(g_preview);
    g_preview = -1;
}

void *l1ne_video_view(int wid) {
    pjsua_vid_win_info wi;
    if (wid < 0 || pjsua_vid_win_get_info(wid, &wi) != PJ_SUCCESS) return NULL;
    return wi.hwnd.info.window;
}
