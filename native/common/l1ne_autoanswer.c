#include "l1ne_autoanswer.h"

#include <ctype.h>
#include <string.h>

static int contains(const pj_str_t *v, const char *needle) {
    size_t n = strlen(needle); if (!v || v->slen < (pj_ssize_t)n) return 0;
    for (pj_ssize_t i = 0; i + (pj_ssize_t)n <= v->slen; i++) {
        size_t k = 0; while (k < n && tolower((unsigned char)v->ptr[i + (pj_ssize_t)k]) == needle[k]) k++;
        if (k == n) return 1;
    }
    return 0;
}

/* whether any header called `name` in the message contains one of the `n` phrases */
static int header_has(pjsip_msg *msg, const char *name, const char *const *phrases, unsigned n) {
    pj_str_t hn = pj_str((char *)name);
    for (const pjsip_hdr *h = pjsip_msg_find_hdr_by_name(msg, &hn, NULL); h; h = pjsip_msg_find_hdr_by_name(msg, &hn, h->next)) {
        const pjsip_generic_string_hdr *g = (const pjsip_generic_string_hdr *)h;
        for (unsigned i = 0; i < n; i++) if (contains(&g->hvalue, phrases[i])) return 1;
        if (h->next == (const pjsip_hdr *)&msg->hdr) break;
    }
    return 0;
}

int l1ne_invite_auto_answer(const pjsip_rx_data *rdata) {
    if (!rdata || !rdata->msg_info.msg) return 0;
    static const char *const alert[] = { "info=alert-autoanswer", "info=auto-answer", "info=autoanswer", "auto answer", "auto-answer", "intercom" };
    static const char *const call[] = { "answer-after=0", "auto-answer", "autoanswer" };
    pjsip_msg *msg = rdata->msg_info.msg;
    return header_has(msg, "Alert-Info", alert, sizeof alert / sizeof *alert) || header_has(msg, "Call-Info", call, sizeof call / sizeof *call);
}
