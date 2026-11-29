#include "l1ne_presence.h"

#include <ctype.h>
#include <string.h>

static l1ne_presence_listener g_listener;
void l1ne_presence_set_listener(l1ne_presence_listener cb) { g_listener = cb; }

static int has_word(const pj_str_t *s, const char *w) {                  /* a case-insensitive "contains" on a pj_str */
    size_t n = strlen(w); if (!s || s->slen < (pj_ssize_t)n) return 0;
    for (pj_ssize_t i = 0; i + (pj_ssize_t)n <= s->slen; i++) { size_t k = 0; while (k < n && tolower((unsigned char)s->ptr[i + (pj_ssize_t)k]) == w[k]) k++; if (k == n) return 1; }
    return 0;
}

/* What the PBX said, as one of our states: closed = offline; open and busy = busy (ringing when its note says so); away; otherwise available. */
static int state_of(const pjsua_buddy_info *bi) {
    if (bi->status == PJSUA_BUDDY_STATUS_OFFLINE) return L1NE_PRES_OFFLINE;
    if (bi->status != PJSUA_BUDDY_STATUS_ONLINE) return L1NE_PRES_UNKNOWN;
    if (bi->rpid.activity == PJRPID_ACTIVITY_BUSY) return (has_word(&bi->rpid.note, "ring") || has_word(&bi->status_text, "ring")) ? L1NE_PRES_RINGING : L1NE_PRES_BUSY;
    if (bi->rpid.activity == PJRPID_ACTIVITY_AWAY) return L1NE_PRES_AWAY;
    return L1NE_PRES_AVAILABLE;
}

void l1ne_presence_on_buddy_state(pjsua_buddy_id id) {
    pjsua_buddy_info bi; if (pjsua_buddy_get_info(id, &bi) != PJ_SUCCESS || !g_listener) return;
    char uri[256]; size_t n = (size_t)bi.uri.slen < sizeof uri - 1 ? (size_t)bi.uri.slen : sizeof uri - 1; memcpy(uri, bi.uri.ptr, n); uri[n] = 0;
    g_listener(uri, state_of(&bi));
}

static pjsua_buddy_id find(const char *uri) { pj_str_t u = pj_str((char *)uri); return pjsua_buddy_find(&u); }

int l1ne_presence_watch(const char *uri) {
    if (!uri || !*uri) return -1;
    if (find(uri) != PJSUA_INVALID_ID) return 0;
    pjsua_buddy_config cfg; pjsua_buddy_config_default(&cfg); cfg.uri = pj_str((char *)uri); cfg.subscribe = PJ_TRUE;
    pjsua_buddy_id id; return pjsua_buddy_add(&cfg, &id) == PJ_SUCCESS ? 0 : -2;
}

void l1ne_presence_unwatch(const char *uri) { pjsua_buddy_id id = find(uri); if (id != PJSUA_INVALID_ID) pjsua_buddy_del(id); }

void l1ne_presence_resubscribe(void) {
    pjsua_buddy_id ids[PJSUA_MAX_BUDDIES]; unsigned n = PJ_ARRAY_SIZE(ids);
    if (pjsua_enum_buddies(ids, &n) != PJ_SUCCESS) return;
    for (unsigned i = 0; i < n; i++) pjsua_buddy_subscribe_pres(ids[i], PJ_TRUE);
}
