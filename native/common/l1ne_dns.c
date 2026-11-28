#include "l1ne_dns.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef __APPLE__
#include <arpa/inet.h>
#include <netinet/in.h>
#include <resolv.h>
#endif

#define MAXNS 4

int l1ne_dns_set(const char *servers) {
    if (!servers || !*servers) return 0;
    pjsip_endpoint *ep = pjsua_get_pjsip_endpt(); if (!ep) return -1;
    char buf[MAXNS][80]; pj_str_t ns[MAXNS]; pj_uint16_t ports[MAXNS]; int n = 0;
    const char *p = servers;
    while (*p && n < MAXNS) {
        while (*p == ' ' || *p == ',') p++;
        const char *e = p; while (*e && *e != ',') e++;
        size_t len = (size_t)(e - p); while (len && p[len - 1] == ' ') len--;
        if (len > 0 && len < sizeof buf[0]) {
            char tmp[80]; memcpy(tmp, p, len); tmp[len] = 0; unsigned port = 53; char host[80];
            if (tmp[0] == '[') { char *r = strchr(tmp, ']'); if (r) { *r = 0; snprintf(host, sizeof host, "%s", tmp + 1); if (r[1] == ':') port = (unsigned)atoi(r + 2); } else host[0] = 0; }
            else if (strchr(tmp, ':') && strchr(tmp, ':') == strrchr(tmp, ':')) { char *c = strchr(tmp, ':'); *c = 0; snprintf(host, sizeof host, "%s", tmp); port = (unsigned)atoi(c + 1); }     /* "ip:port" (a bare IPv6 address has several colons) */
            else snprintf(host, sizeof host, "%s", tmp);
            if (host[0] && port > 0 && port < 65536) { snprintf(buf[n], sizeof buf[n], "%s", host); ns[n] = pj_str(buf[n]); ports[n] = (pj_uint16_t)port; n++; }
        }
        p = e;
    }
    if (n == 0) return 0;
    pj_dns_resolver *r = pjsip_endpt_get_resolver(ep); int created = 0;
    if (!r) { if (pjsip_endpt_create_resolver(ep, &r) != PJ_SUCCESS) return -2; created = 1; }
    if (pj_dns_resolver_set_ns(r, (unsigned)n, ns, ports) != PJ_SUCCESS) return -3;
    if (created && pjsip_endpt_set_resolver(ep, r) != PJ_SUCCESS) return -4;
    return n;
}

int l1ne_dns_system(char *out, size_t cap) {
    if (!out || cap == 0) return 0;
    out[0] = 0;
#ifdef __APPLE__
    struct __res_state st; memset(&st, 0, sizeof st);
    if (res_ninit(&st) != 0) return 0;
    union res_sockaddr_union u[MAXNS]; memset(u, 0, sizeof u);
    int n = res_getservers(&st, u, MAXNS), used = 0; size_t at = 0;
    for (int i = 0; i < n && i < MAXNS; i++) {
        char ip[64] = "";
        if (u[i].sin.sin_family == AF_INET) inet_ntop(AF_INET, &u[i].sin.sin_addr, ip, sizeof ip);
        else if (u[i].sin6.sin6_family == AF_INET6) { inet_ntop(AF_INET6, &u[i].sin6.sin6_addr, ip, sizeof ip); if (strncmp(ip, "fe80", 4) == 0) continue; }      /* a link-local server needs its interface: leave it out */
        if (!ip[0]) continue;
        int w = snprintf(out + at, cap - at, "%s%s", used ? "," : "", ip); if (w < 0 || (size_t)w >= cap - at) break; at += (size_t)w; used++;
    }
    res_ndestroy(&st);
    return used;
#else
    return 0;
#endif
}
