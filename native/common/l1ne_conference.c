#include "l1ne_conference.h"
#include "l1ne_call.h"

static int g_members[L1NE_CONF_MAX], g_n;
/* the members are read by PJSIP's callback thread (Android) and changed by the app's main thread */
static volatile int g_lock;
#define LOCK() while (__sync_lock_test_and_set(&g_lock, 1)) {}
#define UNLOCK() __sync_lock_release(&g_lock)

/* the call's port in the conference bridge, or -1 when its media is not up (a held or early call) */
static int slot(int call) {
    if (!l1ne_call_live(call)) return -1;
    pjsua_call_info ci; if (pjsua_call_get_info(call, &ci) != PJ_SUCCESS) return -1;
    return ci.media_status == PJSUA_CALL_MEDIA_ACTIVE ? (int)ci.conf_slot : -1;
}

/* whether `call` is among the first `n` members (the lock is held by the caller) */
static int member_at(int call, int n) { for (int i = 0; i < n; i++) if (g_members[i] == call) return 1; return 0; }

void l1ne_conf_set(const int *calls, int n) {
    LOCK(); g_n = 0;
    if (n < 2) { UNLOCK(); return; }
    for (int i = 0; i < n && g_n < L1NE_CONF_MAX; i++) if (!member_at(calls[i], g_n)) g_members[g_n++] = calls[i];          /* each call once */
    if (g_n < 2) g_n = 0;
    UNLOCK();
}
int l1ne_conf_members(int out[L1NE_CONF_MAX]) { LOCK(); int n = g_n; for (int i = 0; i < n; i++) out[i] = g_members[i]; UNLOCK(); return n; }

int l1ne_conf_leave(int call) {
    LOCK();
    int at = -1; for (int i = 0; i < g_n; i++) if (g_members[i] == call) at = i;
    if (at < 0) { UNLOCK(); return 0; }
    int s = slot(call);
    if (s >= 0) for (int i = 0; i < g_n; i++) if (i != at) { int o = slot(g_members[i]); if (o >= 0) { pjsua_conf_disconnect(s, o); pjsua_conf_disconnect(o, s); } }          /* cut it from the others */
    for (int i = at; i + 1 < g_n; i++) g_members[i] = g_members[i + 1];
    g_n--;
    int gone = 0; if (g_n < 2) { g_n = 0; gone = 1; }
    UNLOCK(); return gone;
}

void l1ne_conf_apply(void) {
    int m[L1NE_CONF_MAX], s[L1NE_CONF_MAX], n = l1ne_conf_members(m);
    for (int i = 0; i < n; i++) s[i] = slot(m[i]);                       /* one lookup per member, not one per pair */
    for (int a = 0; a < n; a++) if (s[a] >= 0) for (int b = 0; b < n; b++) if (b != a && s[b] >= 0) pjsua_conf_connect(s[a], s[b]);
}

#define MUTE_MAX 16
static volatile unsigned char g_muted[MUTE_MAX];
int l1ne_mute_get(int call) { return call >= 0 && call < MUTE_MAX && g_muted[call]; }

/* the microphone to or from one call's port, when its media is up */
static void mic(int call, int on) {
    int s = slot(call); if (s < 0) return;
    if (on) pjsua_conf_disconnect(0, s); else pjsua_conf_connect(0, s);
}

void l1ne_mute_set(int call, int on) {
    int m[L1NE_CONF_MAX], n = l1ne_conf_members(m), member = 0;
    for (int i = 0; i < n; i++) if (m[i] == call) member = 1;
    if (!member) { m[0] = call; n = 1; }                                  /* a call that is not merged is just itself */
    for (int i = 0; i < n; i++) { if (m[i] >= 0 && m[i] < MUTE_MAX) g_muted[m[i]] = on ? 1 : 0; mic(m[i], on); }
}

void l1ne_media_up(int call) {
    int s = slot(call); if (s < 0) return;
    pjsua_conf_connect(s, 0);                                             /* what they say, to the speaker */
    if (!l1ne_mute_get(call)) pjsua_conf_connect(0, s);                   /* what you say, to them */
    l1ne_conf_apply();
}

int l1ne_call_gone(int call) {
    if (call >= 0 && call < MUTE_MAX) g_muted[call] = 0;
    return l1ne_conf_leave(call);
}

#ifdef L1NE_TEST_SUPPORT
int l1ne_conf_is_connected(int from, int to) {
    int a = slot(from), b = slot(to); if (a < 0 || b < 0) return 0;
    pjsua_conf_port_info pi; if (pjsua_conf_get_port_info(a, &pi) != PJ_SUCCESS) return 0;
    for (unsigned i = 0; i < pi.listener_cnt; i++) if (pi.listeners[i] == b) return 1;
    return 0;
}
#endif
