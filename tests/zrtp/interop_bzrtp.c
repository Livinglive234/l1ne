/* Interoperability test: this repo's ZRTP engine against Linphone's bzrtp (GPLv3; fetched and built only by run-interop.sh, never shipped). */
#include "zrtp.h"
#include "bzrtp/bzrtp.h"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <time.h>

static uint64_t T;                                   /* fake time, ms */
static uint64_t now_cb(void *u) { (void)u; return T; }

typedef struct { uint8_t d[600]; uint16_t n; } pk;
static pk to_b[64], to_a[64]; static int b_h, b_t, a_h, a_t;     /* queues */
static int drop_mod, sent;

/* --- my engine (A) --- */
static zrtp_keys a_rx, a_tx; static char a_sas[ZRTP_SAS_MAX]; static int a_secure, a_failed;
static void a_send(void *u, const uint8_t *p, size_t n) { (void)u; sent++; if (drop_mod && sent % drop_mod == 0) return; memcpy(to_b[b_t % 64].d, p, n); to_b[b_t % 64].n = (uint16_t)n; b_t++; }
static void a_rx_cb(void *u, const zrtp_keys *k) { (void)u; a_rx = *k; }
static void a_sec(void *u, const zrtp_keys *k) { (void)u; a_tx = *k; a_secure = 1; }
static void a_sas_cb(void *u, const char *s, int a, int b, int c) { (void)u; (void)a; (void)b; (void)c; strcpy(a_sas, s); }
static int a_cleared;
static void a_clear(void *u, int by) { (void)u; a_cleared = by ? 2 : 1; }
static void a_fail(void *u, zrtp_failure w, int c) { (void)u; a_failed = 1; printf("   A failed: %d code %x\n", w, c); }

/* --- bzrtp (B) --- */
static int b_secure; static char b_sas[40]; static int b_hash, b_kex, b_sasalgo; static uint8_t b_self_key[32], b_self_salt[14], b_peer_key[32], b_peer_salt[14]; static int b_tag, b_cipher, b_klen, b_slen, b_role = -1;
static int b_send(void *u, const uint8_t *p, uint16_t n) { (void)u; sent++; if (drop_mod && sent % drop_mod == 0) return 0; memcpy(to_a[a_t % 64].d, p, n); to_a[a_t % 64].n = n; a_t++; return 0; }
static int b_peer_req, b_peer_ack;
static int b_status(void *u, const uint8_t l, const uint8_t id, const char *m) { (void)u; if (id == 4) b_peer_req = 1; if (id == 5) b_peer_ack = 1; if (l <= 1) printf("   B status %d/%d: %s\n", l, id, m ? m : ""); return 0; }
static int b_secrets(void *u, const bzrtpSrtpSecrets_t *s, uint8_t part) {
    (void)u; if (part & ZRTP_SRTP_SECRETS_FOR_SENDER) { memcpy(b_self_key, s->selfSrtpKey, s->selfSrtpKeyLength); memcpy(b_self_salt, s->selfSrtpSalt, s->selfSrtpSaltLength); b_klen = s->selfSrtpKeyLength; b_slen = s->selfSrtpSaltLength; }
    if (part & ZRTP_SRTP_SECRETS_FOR_RECEIVER) { memcpy(b_peer_key, s->peerSrtpKey, s->peerSrtpKeyLength); memcpy(b_peer_salt, s->peerSrtpSalt, s->peerSrtpSaltLength); }
    b_tag = s->authTagAlgo; b_cipher = s->cipherAlgo; b_hash = s->hashAlgo; b_kex = s->keyAgreementAlgo; b_sasalgo = s->sasAlgo; return 0;
}
static int b_start(void *u, const bzrtpSrtpSecrets_t *s, int32_t v) { (void)u; (void)v; snprintf(b_sas, sizeof b_sas, "%s", s->sas); b_secure = 1; return 0; }
static int b_ready(void *u, int zuid, uint8_t role) { (void)u; (void)zuid; b_role = role; return 0; }

int main(int argc, char **argv) {
    int rounds = argc > 1 ? atoi(argv[1]) : 10, ok = 0, bad = 0;
    for (int r = 0; r < rounds; r++) {
        drop_mod = r % 3 == 2 ? 4 : 0; sent = 0; T = 1000; b_h = b_t = a_h = a_t = 0; a_secure = a_failed = b_secure = 0; a_sas[0] = 0; b_sas[0] = 0;
        uint8_t zid[12]; memset(zid, 0x77 + r, 12);
        /* the algorithms are narrowed round by round so that every cipher and authentication we implement is chosen and checked against Linphone's library:
         * 0 defaults on both sides, 1 no GCM at bzrtp, 2 AES-256 first on both sides, 3 the same with GCM only at bzrtp (its mandatory HMAC tags stay) */
        int cfgr = r % 4, want_aead = cfgr != 1, want_klen = cfgr >= 2 ? 32 : 16;
        /* the extras (hash, key agreement, code), narrowed round by round as well: q picks what bzrtp offers and what we ask for.
         * Which of the two starts the key agreement is decided by the exchange (the lower hvi gives way), so both roles come up over the rounds. */
        static const struct { const char *name; int mine; uint8_t hashes[3]; int nh; uint8_t kex[3]; int nk; uint8_t sas[2]; int ns; const char *kex_ok; const char *hash_ok; const char *sas_ok; } Q[] = {
            { "defaults",                 0,                                          {0}, 0,                                                   {0}, 0,                                                       {0}, 0,                                 "X255", "S256", "B32" },
            { "bzrtp SHA-384",            0,                                          { ZRTP_HASH_S384, ZRTP_HASH_S256 }, 2,                    {0}, 0,                                                       {0}, 0,                                 "X255", "S256 S384", "B32" },
            { "strongest vs X448+SHA-512",ZRTP_PREFER_STRONGEST,                      { ZRTP_HASH_S512, ZRTP_HASH_S256 }, 2,                    { ZRTP_KEYAGREEMENT_X448, ZRTP_KEYAGREEMENT_DH3k }, 2,        {0}, 0,                                 "X448", "S512", "B32" },
            { "bzrtp X25519+DH3k",        0,                                          {0}, 0,                                                   { ZRTP_KEYAGREEMENT_X255, ZRTP_KEYAGREEMENT_DH3k }, 2,        {0}, 0,                                 "X255", "S256", "B32" },
            { "words on both",            ZRTP_PREFER_WORDS,                          {0}, 0,                                                   {0}, 0,                                                       { ZRTP_SAS_B256, ZRTP_SAS_B32 }, 2,     "X255", "S256", "B256" },
            { "bzrtp DH3k only",          0,                                          {0}, 0,                                                   { ZRTP_KEYAGREEMENT_DH3k }, 1,                                {0}, 0,                                 "DH3k", "S256", "B32" },
            { "bzrtp strongest first",    0,                                          { ZRTP_HASH_S512, ZRTP_HASH_S384, ZRTP_HASH_S256 }, 3,    { ZRTP_KEYAGREEMENT_X448, ZRTP_KEYAGREEMENT_X255, ZRTP_KEYAGREEMENT_DH3k }, 3, {0}, 0,                      "X255 X448", "S256 S384 S512", "B32" },
        };
        const int q = (r / 4) % (int)(sizeof Q / sizeof *Q);
        zrtp_callbacks cb = { .send = a_send, .keys_rx = a_rx_cb, .secure = a_sec, .sas = a_sas_cb, .failed = a_fail, .cleared = a_clear, .now_ms = now_cb };
        zrtp_t *a = zrtp_new_ex(&cb, zid, 0x1111, ZRTP_ALLOW_CLEAR | (cfgr >= 2 ? ZRTP_PREFER_AES256 : 0) | Q[q].mine);
        bzrtpContext_t *b = bzrtp_createBzrtpContext(); bzrtpCallbacks_t bc; memset(&bc, 0, sizeof bc);
        { uint8_t t2[2] = { ZRTP_AUTHTAG_HS32, ZRTP_AUTHTAG_HS80 }, t3[1] = { ZRTP_AUTHTAG_GCM }; if (cfgr == 1) bzrtp_setSupportedCryptoTypes(b, ZRTP_AUTHTAG_TYPE, t2, 2); if (cfgr == 3) bzrtp_setSupportedCryptoTypes(b, ZRTP_AUTHTAG_TYPE, t3, 1); if (cfgr >= 2) { uint8_t c3[1] = { 0x23 /* AES3 */ }; bzrtp_setSupportedCryptoTypes(b, ZRTP_CIPHERBLOCK_TYPE, c3, 1); } }       if (Q[q].nh) bzrtp_setSupportedCryptoTypes(b, ZRTP_HASH_TYPE, (uint8_t *)Q[q].hashes, Q[q].nh); if (Q[q].nk) bzrtp_setSupportedCryptoTypes(b, ZRTP_KEYAGREEMENT_TYPE, (uint8_t *)Q[q].kex, Q[q].nk); if (Q[q].ns) bzrtp_setSupportedCryptoTypes(b, ZRTP_SAS_TYPE, (uint8_t *)Q[q].sas, Q[q].ns);       /* must come before the context is initialised */
        bc.bzrtp_statusMessage = b_status; bc.bzrtp_messageLevel = BZRTP_MESSAGE_ERROR; bc.bzrtp_sendData = b_send; bc.bzrtp_srtpSecretsAvailable = b_secrets; bc.bzrtp_startSrtpSession = b_start; bc.bzrtp_contextReadyForExportedKeys = b_ready;
        int rc1 = bzrtp_setCallbacks(b, &bc); int rc2 = bzrtp_initBzrtpContext(b, 0x2222); int rc3 = bzrtp_setClientData(b, 0x2222, NULL); { int fr = bzrtp_setFlags(b, BZRTP_SELF_ACCEPT_GOCLEAR, 1); if (r == 0 && fr != 0) printf("   GoClear is not built into this bzrtp (setFlags returned %x)\n", fr); }
        if (r == 0) printf("   setCallbacks %x init %x clientData %x\n", rc1, rc2, rc3);
        /* bzrtp has no cache here, and wants a self ZID: cacheless runtime */
        zrtp_start(a); int rc4 = bzrtp_startChannelEngine(b, 0x2222); if (r == 0) printf("   start %x\n", rc4);
        for (int step = 0; step < 3000 && !(a_secure && b_secure) && !a_failed; step++, T += 10) {
            while (b_h < b_t) { pk *p = &to_b[b_h++ % 64]; if (r == 0 && b_h < 5) printf("   A->B %.8s len %d\n", p->d + 16, p->n); bzrtp_processMessage(b, 0x2222, p->d, p->n); }
            while (a_h < a_t) { pk *p = &to_a[a_h++ % 64]; if (r == 0 && a_h < 3) { printf("   crc mine %08x stored %02x%02x%02x%02x len %d\n", zrtp_crc32c(p->d, p->n - 4), p->d[p->n-4], p->d[p->n-3], p->d[p->n-2], p->d[p->n-1], p->n); }
 if (r == 0 && a_h < 8) { printf("   B->A %.8s len %d crc %s\n", p->d + 20, p->n, zrtp_crc32c(p->d, p->n - 4) == (uint32_t)(p->d[p->n-4] << 24 | p->d[p->n-3] << 16 | p->d[p->n-2] << 8 | p->d[p->n-1]) ? "ok" : "BAD"); } zrtp_recv(a, p->d, p->n); }
            zrtp_poll(a); bzrtp_iterate(b, 0x2222, T);
        }
        a_cleared = 0; b_peer_req = b_peer_ack = 0; int phase_ok = 1; int dir = r % 2; int saw_req = 0;
        if (a_secure && b_secure) {
            int bz = dir == 1 ? bzrtp_sendGoClear(b, 0x2222) : 0; int sentok = dir == 0 ? zrtp_go_clear(a) : (bz == 0); if (r < 2) printf("   can_go_clear(A)=%d bzrtp_sendGoClear rc=%x\n", zrtp_can_go_clear(a), bz);
            for (int step = 0; step < 2500; step++, T += 10) {
                while (b_h < b_t) { pk *p = &to_b[b_h++ % 64]; bzrtp_processMessage(b, 0x2222, p->d, p->n); }
                while (a_h < a_t) { pk *p = &to_a[a_h++ % 64]; zrtp_recv(a, p->d, p->n); }
                zrtp_poll(a); bzrtp_iterate(b, 0x2222, T);
                if (b_peer_req) { saw_req = 1; if (dir == 0) bzrtp_confirmGoClear(b, 0x2222); b_peer_req = 0; }
            }
            phase_ok = sentok && (dir == 0 ? a_cleared == 2 : a_cleared == 1);
            printf("   goclear %s: sent=%d a_cleared=%d bzrtp saw request=%d ack=%d -> %s\n", dir == 0 ? "A->bzrtp" : "bzrtp->A", sentok, a_cleared, saw_req, b_peer_ack, phase_ok ? "ok" : "BAD");
        }
        int keys_ok = a_secure && b_secure && a_tx.key_len == b_klen && a_tx.salt_len == b_slen && !memcmp(a_tx.tx.key, b_peer_key, (size_t)b_klen) && !memcmp(a_tx.tx.salt, b_peer_salt, (size_t)b_slen) && !memcmp(a_tx.rx.key, b_self_key, (size_t)b_klen) && !memcmp(a_tx.rx.salt, b_self_salt, (size_t)b_slen);
        if (Q[q].mine & ZRTP_PREFER_STRONGEST) want_klen = 32;
        int suite_ok = a_secure && a_tx.aead == want_aead && a_tx.key_len == want_klen && (!want_aead ? 1 : a_tx.tag_len == 16) && (b_tag == ZRTP_AUTHTAG_GCM) == want_aead; if (a_secure && !suite_ok) printf("   suite: ours aead=%d key=%d, bzrtp tag=%x cipher=%x, wanted aead=%d key=%d\n", a_tx.aead, a_tx.key_len, b_tag, b_cipher, want_aead, want_klen);
        int sas_ok = !strcmp(a_sas, b_sas);
        /* what was chosen must be the same on both sides and among what the round allowed */
        static const char *HN[3] = { "S256", "S384", "S512" }; const char *hn = b_hash >= ZRTP_HASH_S256 && b_hash <= ZRTP_HASH_S512 ? HN[b_hash - ZRTP_HASH_S256] : "?";
        const char *kn = b_kex == ZRTP_KEYAGREEMENT_X255 ? "X255" : b_kex == ZRTP_KEYAGREEMENT_X448 ? "X448" : b_kex == ZRTP_KEYAGREEMENT_DH3k ? "DH3k" : "?", *sn = b_sasalgo == ZRTP_SAS_B256 ? "B256" : "B32";
        int algo_ok = a_secure && !strcmp(zrtp_key_agreement(a), kn) && !strcmp(zrtp_hash(a), hn) && !strncmp(zrtp_sas_type(a), sn, strlen(sn)) && strstr(Q[q].kex_ok, kn) && strstr(Q[q].hash_ok, hn) && !strcmp(Q[q].sas_ok, sn);
        if (a_secure && !algo_ok) printf("   algorithms: ours %s %s %s, bzrtp %s %s %s; this round allows %s / %s / %s\n", zrtp_key_agreement(a), zrtp_hash(a), zrtp_sas_type(a), kn, hn, sn, Q[q].kex_ok, Q[q].hash_ok, Q[q].sas_ok);
        printf("[%s %s] round %2d%s (%s): secure A=%d B=%d keys %s SAS %s/%s (%s) role of bzrtp=%d tag=%d (mine %d)\n", zrtp_key_agreement(a), zrtp_hash(a), r, drop_mod ? " (lossy)" : "", Q[q].name, a_secure, b_secure, keys_ok ? "match" : "DIFFER", a_sas, b_sas, sas_ok ? "match" : "DIFFER", keys_ok && sas_ok && algo_ok ? "ok" : "BAD", b_role, b_tag, a_tx.tag_len);
        if (keys_ok && sas_ok && phase_ok && suite_ok && algo_ok) ok++; else bad++;
        zrtp_free(a); bzrtp_destroyBzrtpContext(b, 0x2222);
    }
    printf("%d ok, %d bad\n", ok, bad); return bad != 0;
}
