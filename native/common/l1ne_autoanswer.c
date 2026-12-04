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

/* Where each account's last successful registration was answered from: the address and the kind of transport (UDP, TCP, TLS; IPv4 or IPv6 alike). */
static char g_reg_from[PJSUA_MAX_ACC][PJ_INET6_ADDRSTRLEN + 1];
static int g_reg_type[PJSUA_MAX_ACC];

static int base_type(const pjsip_rx_data *rd) { return rd && rd->tp_info.transport ? (int)(rd->tp_info.transport->key.type & ~PJSIP_TRANSPORT_IPV6) : -1; }
static int reliable(const pjsip_rx_data *rd) { return rd && rd->tp_info.transport && (rd->tp_info.transport->flag & PJSIP_TRANSPORT_RELIABLE); }

void l1ne_autoanswer_on_reg_state2(pjsua_acc_id acc, pjsua_reg_info *info) {
    if (acc < 0 || acc >= PJSUA_MAX_ACC || !info || !info->cbparam) return;
    const pjsip_rx_data *rd = info->cbparam->rdata;
    if (info->cbparam->code / 100 == 2 && info->cbparam->expiration > 0 && rd) {
        strncpy(g_reg_from[acc], rd->pkt_info.src_name, sizeof g_reg_from[acc] - 1); g_reg_from[acc][sizeof g_reg_from[acc] - 1] = 0;
        g_reg_type[acc] = base_type(rd);
    } else if (info->cbparam->code / 100 == 2 || info->cbparam->code >= 300) g_reg_from[acc][0] = 0;     /* unregistered or failed: trust nobody */
}

static int from_account_server(int acc, const pjsip_rx_data *rd) {
    return acc >= 0 && acc < PJSUA_MAX_ACC && rd && g_reg_from[acc][0] && base_type(rd) == g_reg_type[acc] && strcmp(rd->pkt_info.src_name, g_reg_from[acc]) == 0;
}

/* Auto-answer needs more than a matching address: UDP has no handshake, so anyone can send one packet with the PBX's address as its source. Only a
 * connection (TCP or TLS) of the same kind the account registered over counts; an account on UDP never auto-answers. */
int l1ne_invite_from_registrar(pjsua_acc_id acc, const pjsip_rx_data *rdata) {
    return reliable(rdata) && from_account_server(acc, rdata);
}

/* ---------- inbound filter ---------- */
/* A request outside an existing call (no To tag: a new INVITE, MESSAGE, NOTIFY, OPTIONS, ...) is taken only from the server of a registered account,
 * over the same kind of transport. Anything else that reaches the phone directly (a faked caller, a text that pretends to come from a contact) gets 403.
 * ACK and CANCEL pass: they only match transactions that already exist. */
static pj_bool_t filter_rx_request(pjsip_rx_data *rd) {
    pjsip_msg *m = rd->msg_info.msg;
    if (!m || m->type != PJSIP_REQUEST_MSG) return PJ_FALSE;
    pjsip_method_e id = m->line.req.method.id;
    if (id == PJSIP_ACK_METHOD || id == PJSIP_CANCEL_METHOD) return PJ_FALSE;
    if (rd->msg_info.to && rd->msg_info.to->tag.slen > 0) return PJ_FALSE;          /* inside a dialog: pjsua checks that it exists */
    for (int a = 0; a < PJSUA_MAX_ACC; a++) if (from_account_server(a, rd)) return PJ_FALSE;
    pjsip_endpt_respond_stateless(pjsua_get_pjsip_endpt(), rd, 403, NULL, NULL, NULL);
    return PJ_TRUE;
}

static pjsip_module g_filter = {
    NULL, NULL, { "mod-l1ne-inbound-filter", 23 }, -1,
    PJSIP_MOD_PRIORITY_TRANSPORT_LAYER + 1,                    /* before the transaction layer and pjsua */
    NULL, NULL, NULL, NULL, &filter_rx_request, NULL, NULL, NULL, NULL,
};

int l1ne_inbound_filter_register(void) {
    if (g_filter.id != -1) return 0;
    return pjsip_endpt_register_module(pjsua_get_pjsip_endpt(), &g_filter) == PJ_SUCCESS ? 0 : -1;
}
