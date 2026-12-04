/* Does an incoming INVITE ask the phone to answer by itself (an intercom or page)? Shared by both apps. */
#ifndef L1NE_AUTOANSWER_H
#define L1NE_AUTOANSWER_H
#include <pjsua-lib/pjsua.h>

#ifdef __cplusplus
extern "C" {
#endif

/* 1 when the INVITE carries one of the usual auto-answer signals: Call-Info with "answer-after=0" (or "auto-answer"), or Alert-Info with
 * "info=alert-autoanswer", "info=auto-answer", "Auto Answer" or "intercom" (Asterisk paging and intercom, Cisco, Polycom, Yealink, Grandstream). */
int l1ne_invite_auto_answer(const pjsip_rx_data *rdata);

/* Caller ID can be faked by anyone who can reach the phone, so an auto-answer request is only honoured when the INVITE came from the
 * address that answered this account's last successful registration (its registrar or outbound proxy). Set as pjsua's on_reg_state2. */
void l1ne_autoanswer_on_reg_state2(pjsua_acc_id acc, pjsua_reg_info *info);
/* 1 when the INVITE came from that address over a connection (TCP or TLS) of the same kind as the registration. Never over UDP (spoofable). */
int l1ne_invite_from_registrar(pjsua_acc_id acc, const pjsip_rx_data *rdata);
/* Installs the filter that answers 403 to requests outside a call that do not come from a registered account's server. After pjsua_init. */
int l1ne_inbound_filter_register(void);

#ifdef __cplusplus
}
#endif
#endif
