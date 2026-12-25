/* Video on calls, shared by both apps. A call carries video only when its account has "Video calls" on: everything else stays voice-only
 * (scripts/patches/pjsua-video-opt-in.patch). The apps turn it off for ZRTP accounts, because ZRTP protects the audio only. */
#ifndef L1NE_VIDEO_H
#define L1NE_VIDEO_H
#include <pjsua-lib/pjsua.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Before the account is added: remembers the switch and sets the account to show the other side's picture and send the camera's. */
void l1ne_video_account_config(pjsua_acc_config *ac, int on);
/* After it is added (l1ne_video_account_config's switch, now under its id). */
void l1ne_video_set_account(int acc, int on);

/* For a call this phone places: `video` is 1 when the user asked for a video call; an ordinary call is voice only. */
void l1ne_video_call_setting(int acc, pjsua_call_setting *cs, int video);

/* Answers `call` with `code`. A call that asks to be answered by itself never has video (decided as it rang in), and early media (183) is not sent for a video call. */
pj_status_t l1ne_video_answer(int call, unsigned code, int by_hand);

/* 1 when the call has video now; fills the window of the other side's picture and of the own camera's preview (-1 when there is none). */
int l1ne_video_windows(int call, int *remote_wid, int *preview_wid);

/* The own camera's picture. PJSIP feeds it only once it is started, so the call screen asks here; returns its window, or -1 when this call sends no video.
 * l1ne_video_call_ended() stops it again, so the camera does not stay on after the call. */
int l1ne_video_preview(int call);
void l1ne_video_call_ended(int call);

/* 1 when this account may have video at all. */
int l1ne_video_allowed(int acc);
/* Asks the other side to add video to a voice call, with your camera on. */
void l1ne_video_add(int call);
/* The pjsua on_call_rx_offer callback: when the other side adds video to a call, their picture is shown and your camera stays off until you turn it on. */
void l1ne_video_on_rx_offer(pjsua_call_id call, const pjmedia_sdp_session *offer, void *reserved, pjsip_status_code *code, pjsua_call_setting *opt);
/* Between the front and the back camera. */
void l1ne_video_flip(int call);

/* Turns your own camera off or back on during a video call; it stays off through hold and resume until turned on again. */
void l1ne_video_camera(int call, int on);
int l1ne_video_camera_on(int call);
/* After a call's media changes (PJSIP makes new streams, which would send again): keeps a camera that was turned off off. */
void l1ne_video_media_updated(int call);

/* The platform view of a video window (iOS: the UIView to put on screen), or NULL. */
void *l1ne_video_view(int wid);

#ifdef __cplusplus
}
#endif
#endif
