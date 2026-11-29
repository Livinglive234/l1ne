/* The audio side of calls for both apps, on PJSIP's conference bridge: which calls are merged into a conference (they hear each other, and the phone's microphone and speaker are shared),
 * and which calls are muted. Mute is kept here so that it holds across hold, resume and re-INVITEs, and applies to every member of a conference. Called from the app's main thread and
 * from PJSIP's callbacks. */
#ifndef L1NE_CONFERENCE_H
#define L1NE_CONFERENCE_H
#include <pjsua-lib/pjsua.h>

#ifdef __cplusplus
extern "C" {
#endif

#define L1NE_CONF_MAX 4

/* The calls in the conference (call ids). Fewer than two clears it. Call l1ne_conf_apply() once their media is active. */
void l1ne_conf_set(const int *calls, int n);
/* The members, in the order they joined; returns how many. */
int l1ne_conf_members(int out[L1NE_CONF_MAX]);
/* Connects every member's audio to every other member's (and cuts nothing). Safe to call as often as media changes: members whose media is not active yet are skipped. */
void l1ne_conf_apply(void);
#ifdef L1NE_TEST_SUPPORT   /* debug builds only (the tests use it) */
/* 1 when call `from`'s audio is connected to call `to`'s in the bridge. */
int l1ne_conf_is_connected(int from, int to);
#endif
/* A call leaves the conference but stays up ("private": talking to one member alone). Its connections to the others are cut; with one member left the conference is over.
 * Returns 1 when that ended the conference. */
int l1ne_conf_leave(int call);

/* Mute: the microphone off (on = 1) or on for a call, and for every member when the call is in a conference. It is remembered, so it can be set before the call's media is up
 * (an auto-answered call with the microphone off), and it holds across hold, resume and media changes. */
void l1ne_mute_set(int call, int on);
int l1ne_mute_get(int call);
/* A call's media came up, or came back after a hold or re-INVITE: its audio goes to the speaker, the microphone is connected unless the call is muted, and a conference is joined. */
void l1ne_media_up(int call);
/* The call is over (or its id is about to be used for a new call): forget its mute and drop it from the conference. Returns 1 when that ended the conference. */
int l1ne_call_gone(int call);

#ifdef __cplusplus
}
#endif
#endif
