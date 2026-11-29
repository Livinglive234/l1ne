/* Presence for both apps: the status of other people (a contact, an extension) as the PBX reports it, through SIP SUBSCRIBE / NOTIFY (event "presence", PIDF).
 * An address is watched with l1ne_presence_watch; every change arrives at the listener as one of the states below. */
#ifndef L1NE_PRESENCE_H
#define L1NE_PRESENCE_H
#include <pjsua-lib/pjsua.h>

#ifdef __cplusplus
extern "C" {
#endif

enum { L1NE_PRES_UNKNOWN = 0, L1NE_PRES_AVAILABLE, L1NE_PRES_BUSY, L1NE_PRES_RINGING, L1NE_PRES_AWAY, L1NE_PRES_OFFLINE };

/* Called (on a PJSIP thread) whenever a watched address changes: its address as given to l1ne_presence_watch, and a state above. */
typedef void (*l1ne_presence_listener)(const char *uri, int state);
void l1ne_presence_set_listener(l1ne_presence_listener cb);

/* Put this in pjsua_config.cb.on_buddy_state. */
void l1ne_presence_on_buddy_state(pjsua_buddy_id id);

/* Starts watching an address ("sip:1001@pbx.example.com"); watching it again does nothing. Returns 0, or a negative number when it could not be added. */
int l1ne_presence_watch(const char *uri);
/* Stops watching it (the subscription ends). */
void l1ne_presence_unwatch(const char *uri);
/* Subscribes again for everything watched: after an account registered, or the network changed. */
void l1ne_presence_resubscribe(void);

#ifdef __cplusplus
}
#endif
#endif
