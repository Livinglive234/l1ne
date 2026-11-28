#include "l1ne_conference.h"

static int g_members[L1NE_CONF_MAX], g_n;
/* the members are read by PJSIP's callback thread (Android) and changed by the app's main thread */
static volatile int g_lock;
#define LOCK() while (__sync_lock_test_and_set(&g_lock, 1)) {}
#define UNLOCK() __sync_lock_release(&g_lock)

static int live(int call) { return call >= 0 && call < (int)pjsua_call_get_max_count() && pjsua_call_is_active(call); }
/* the call's port in the conference bridge, or -1 when its media is not up (a held or early call) */
static int slot(int call) {
    if (!live(call)) return -1;
    pjsua_call_info ci; if (pjsua_call_get_info(call, &ci) != PJ_SUCCESS) return -1;
    return ci.media_status == PJSUA_CALL_MEDIA_ACTIVE ? (int)ci.conf_slot : -1;
}

void l1ne_conf_set(const int *calls, int n) {
    LOCK(); g_n = 0;
    if (n < 2) { UNLOCK(); return; }
    for (int i = 0; i < n && g_n < L1NE_CONF_MAX; i++) { int dup = 0; for (int k = 0; k < g_n; k++) if (g_members[k] == calls[i]) dup = 1; if (!dup) g_members[g_n++] = calls[i]; }
    if (g_n < 2) g_n = 0;
    UNLOCK();
}
int l1ne_conf_count(void) { return g_n; }
int l1ne_conf_has(int call) { int r = 0; LOCK(); for (int i = 0; i < g_n; i++) if (g_members[i] == call) r = 1; UNLOCK(); return r; }
int l1ne_conf_members(int out[L1NE_CONF_MAX]) { LOCK(); int n = g_n; for (int i = 0; i < n; i++) out[i] = g_members[i]; UNLOCK(); return n; }

int l1ne_conf_remove(int call) {
    LOCK();
    int at = -1; for (int i = 0; i < g_n; i++) if (g_members[i] == call) at = i;
    if (at < 0) { UNLOCK(); return 0; }
    int s = slot(call);
    if (s >= 0) for (int i = 0; i < g_n; i++) if (i != at) { int o = slot(g_members[i]); if (o >= 0) { pjsua_conf_disconnect(s, o); pjsua_conf_disconnect(o, s); } }
    for (int i = at; i + 1 < g_n; i++) g_members[i] = g_members[i + 1];
    g_n--;
    int gone = 0; if (g_n < 2) { g_n = 0; gone = 1; }
    UNLOCK(); return gone;
}

void l1ne_conf_apply(void) {
    int m[L1NE_CONF_MAX], n; LOCK(); n = g_n; for (int i = 0; i < n; i++) m[i] = g_members[i]; UNLOCK();
    for (int a = 0; a < n; a++) {
        int sa = slot(m[a]); if (sa < 0) continue;
        for (int b = 0; b < n; b++) { if (a == b) continue; int sb = slot(m[b]); if (sb >= 0) pjsua_conf_connect(sa, sb); }
    }
}

void l1ne_conf_mute(int on) {
    int m[L1NE_CONF_MAX], n; LOCK(); n = g_n; for (int i = 0; i < n; i++) m[i] = g_members[i]; UNLOCK();
    for (int i = 0; i < n; i++) { int s = slot(m[i]); if (s < 0) continue; if (on) pjsua_conf_disconnect(0, s); else pjsua_conf_connect(0, s); }
}

int l1ne_conf_is_connected(int from, int to) {
    int a = slot(from), b = slot(to); if (a < 0 || b < 0) return 0;
    pjsua_conf_port_info pi; if (pjsua_conf_get_port_info(a, &pi) != PJ_SUCCESS) return 0;
    for (unsigned i = 0; i < pi.listener_cnt; i++) if (pi.listeners[i] == b) return 1;
    return 0;
}
