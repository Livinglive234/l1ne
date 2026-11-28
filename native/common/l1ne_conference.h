/* Conference calls for both apps: the calls that are merged hear each other and are heard by the phone's own microphone and speaker. PJSIP's conference bridge does the mixing;
 * this keeps the list of members and connects them (every member to every other, both ways). Everything is called from the app's main thread. */
#ifndef L1NE_CONFERENCE_H
#define L1NE_CONFERENCE_H
#include <pjsua-lib/pjsua.h>

#ifdef __cplusplus
extern "C" {
#endif

#define L1NE_CONF_MAX 4

/* The calls in the conference (call ids). Fewer than two clears it. Call l1ne_conf_apply() once their media is active. */
void l1ne_conf_set(const int *calls, int n);
int l1ne_conf_count(void);
int l1ne_conf_has(int call);
/* The members, in the order they joined; returns how many. */
int l1ne_conf_members(int out[L1NE_CONF_MAX]);
/* A member left (hung up, or held out): its connections to the others are cut. With one member left the conference is over. Returns 1 when the conference is gone. */
int l1ne_conf_remove(int call);
/* Connects every member's audio to every other member's (and cuts nothing). Safe to call as often as media changes: members whose media is not active yet are skipped. */
void l1ne_conf_apply(void);
/* 1 when call `from`'s audio is connected to call `to`'s in the bridge (for tests and diagnostics). */
int l1ne_conf_is_connected(int from, int to);
/* The phone's microphone on or off for every member (mute for the whole conference). */
void l1ne_conf_mute(int on);

#ifdef __cplusplus
}
#endif
#endif
