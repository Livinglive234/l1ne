/* DNS for both apps: PJSIP only looks up SRV records (the way a server announces its real host and port, and a hosted PBX's spare servers) when it has a DNS resolver
 * of its own, and it does not make one unless it is given DNS servers. These give it the phone's servers and keep them current. */
#ifndef L1NE_DNS_H
#define L1NE_DNS_H
#include <pjsua-lib/pjsua.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Uses these DNS servers for SIP name lookups (A, AAAA and SRV). `servers` is a comma-separated list of "ip", "ip:port" or "[ipv6]:port" (at most four are used).
 * Creates PJSIP's resolver the first time. Returns how many servers are in use, or a negative number on failure; an empty list changes nothing. Call after pjsua_init. */
int l1ne_dns_set(const char *servers);

/* The DNS servers the phone itself is using, as a comma-separated list for l1ne_dns_set (iPhone; returns 0 and an empty string where the system does not say). */
int l1ne_dns_system(char *out, size_t cap);

#ifdef __cplusplus
}
#endif
#endif
