/* ZRTP (RFC 6189) key agreement engine. See zrtp.h. */
#include "zrtp.h"

#include <openssl/bn.h>
#include <openssl/core_names.h>
#include <openssl/param_build.h>
#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/ec.h>
#include <openssl/rand.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "zrtp_dh3k.inc"

#define MAXMSG 480
#define DH3K_BYTES 384

/* ---------- small helpers ---------- */

static uint32_t be32(const uint8_t *p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }
static void put32(uint8_t *p, uint32_t v) { p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v; }
static int eq(const uint8_t *a, const uint8_t *b, size_t n) { return CRYPTO_memcmp(a, b, n) == 0; }
static int rnd(uint8_t *p, size_t n) { return RAND_bytes(p, (int)n) == 1; }

/* The hashes of RFC 6189 section 5.1.2. S256 is mandatory; the hash chain (H0..H3) and the MACs of Hello, Commit and DHPart always use it. The negotiated
 * one is used for everything after the key agreement: hvi, total_hash, s0, the KDF, the Confirm and GoClear MACs, the retained secret ids. */
typedef struct { const char *tag, *md; int len; } hash_def;
static const hash_def HASHES[3] = { { "S256", "SHA256", 32 }, { "S384", "SHA384", 48 }, { "S512", "SHA512", 64 } };
#define MAXH 64

static void hashN(int h, const uint8_t *d, size_t n, uint8_t *out) { size_t ol = 0; EVP_Q_digest(NULL, HASHES[h].md, NULL, d, n, out, &ol); }
static void hmacN(int h, const uint8_t *key, size_t kl, const uint8_t *d, size_t n, uint8_t *out) {      /* the whole MAC: HASHES[h].len bytes */
    size_t ol = 0; EVP_Q_mac(NULL, "HMAC", NULL, HASHES[h].md, NULL, key, kl, d, n, out, (size_t)HASHES[h].len, &ol);
}
static void sha256(const uint8_t *d, size_t n, uint8_t out[32]) { hashN(0, d, n, out); }
static void hmac256(const uint8_t *key, size_t kl, const uint8_t *d, size_t n, uint8_t out[32]) { hmacN(0, key, kl, d, n, out); }

/* A growing buffer, to hash or MAC several pieces at once. */
typedef struct { uint8_t *p; size_t n, cap; } buf_t;
static void bput(buf_t *b, const void *d, size_t n) {
    if (b->n + n > b->cap) { b->cap = (b->n + n) * 2; b->p = realloc(b->p, b->cap); }
    memcpy(b->p + b->n, d, n); b->n += n;
}
static void bput32(buf_t *b, uint32_t v) { uint8_t t[4]; put32(t, v); bput(b, t, 4); }
static void bfree(buf_t *b) { if (b->p) { OPENSSL_cleanse(b->p, b->cap); free(b->p); } b->p = NULL; b->n = b->cap = 0; }

/* KDF(KI, Label, Context, L) of section 4.5.1, with HMAC over the hash h (the output is cut to L bits, which never exceed the hash size here). */
static void kdf(int h, const uint8_t *ki, size_t ki_len, const char *label, const uint8_t *ctx, size_t ctx_len, uint32_t bits, uint8_t *out) {
    buf_t b = {0}; uint8_t mac[MAXH], zero = 0;
    bput32(&b, 1); bput(&b, label, strlen(label)); bput(&b, &zero, 1); bput(&b, ctx, ctx_len); bput32(&b, bits);
    hmacN(h, ki, ki_len, b.p, b.n, mac); bfree(&b);
    memcpy(out, mac, (bits + 7) / 8); OPENSSL_cleanse(mac, sizeof mac);
}
void zrtp_kdf(const uint8_t *ki, size_t ki_len, const char *label, const uint8_t *ctx, size_t ctx_len, uint32_t bits, uint8_t *out) { kdf(0, ki, ki_len, label, ctx, ctx_len, bits, out); }

uint32_t zrtp_crc32c(const uint8_t *data, size_t len) {
    static uint32_t table[256]; static int ready;
    if (!ready) { for (uint32_t i = 0; i < 256; i++) { uint32_t c = i; for (int k = 0; k < 8; k++) c = c & 1 ? (c >> 1) ^ 0x82F63B78u : c >> 1; table[i] = c; } ready = 1; }
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < len; i++) crc = table[(crc ^ data[i]) & 0xFF] ^ (crc >> 8);
    return ~crc;
}

/* ---------- state ---------- */

typedef enum { Z_HELLO, Z_COMMIT, Z_DH2, Z_CONF2, Z_DH1, Z_CONF1, Z_SECURE, Z_CLEARING, Z_CLEAR, Z_FAILED } zstate;

typedef struct { uint8_t m[MAXMSG]; size_t n; } msg_t;

/* Retransmission of one message (identical every time), as the RFC's section 6 schedules it. */
typedef struct { const msg_t *msg; int active, count, max; uint32_t interval, cap; uint64_t due; } retry_t;

struct zrtp {
    zrtp_callbacks cb;
    zstate st;
    uint8_t zid[ZRTP_ZID_LEN], peer_zid[ZRTP_ZID_LEN];
    uint32_t ssrc; uint16_t seq; int started;
    uint8_t h0[32], h1[32], h2[32], h3[32];                  /* our hash chain */

    msg_t hello, peer_hello, commit, dh1, dh2, confirm;      /* confirm: the Confirm we sent last */
    int have_peer_hello, hello_acked, initiator;
    uint8_t expect_hello[32]; int have_expect;      /* the peer's a=zrtp-hash from the SDP, when it sent one */
    uint8_t peer_h3[32], peer_h2[32], peer_h1[32];           /* the other side's hash chain as it is revealed */
    int auth;                                                /* chosen SRTP authentication: 0 = HS32, 1 = HS80, 2 = GCM (AES-GCM, RFC 7714) */
    int aes256;                                              /* chosen cipher: 1 = AES3 (AES-256), 0 = AES1 (AES-128) */
    int no_gcm, no_aes256, prefer256;                        /* what we do not offer, and the stronger cipher chosen when there is a choice (options) */

    int hash, hlen;                                          /* chosen hash: index into HASHES, and its length in bytes */
    int sas_words;                                           /* chosen SAS rendering: 0 = B32 (four characters), 1 = B256 (two words of the PGP word list) */
    int classic, strong, want_words;                         /* options: offer only the classic algorithms; prefer the strongest hash and key agreement; show the code as words */
    int kex_pref[4], nkex;                                   /* the key agreements we offer, best first */

    BIGNUM *x, *pub;                                         /* our DH secret and public value */
    EVP_PKEY *ec; uint8_t ecpub[64]; int kex, kex_made;      /* kex: a K_* value; kex_made: which one x/pub or ec hold (1 + kex), 0 = none */
    int allow_clear, peer_allows_clear; msg_t clear_msg;     /* GoClear: we accept it from the other side / they accept it from us */
    int no_ec;                                               /* do not offer EC25 (tests, and peers that cannot do it) */
    uint8_t hvi[32];

    zrtp_cache_entry ce; int had_entry;                      /* what we remember about this peer */
    uint8_t rs1id_i[8], rs2id_i[8], rs1id_r[8], rs2id_r[8];  /* the ids we sent (random where we have no secret) */

    uint8_t total_hash[MAXH], ctx[24 + MAXH];
    uint8_t s0[MAXH];
    zrtp_keys keys; int have_keys;
    uint8_t mackey_i[MAXH], mackey_r[MAXH], zrtpkey_i[32], zrtpkey_r[32];       /* the MAC keys are as long as the hash; the ZRTP keys as long as the cipher's key: they encrypt the Confirm messages */
    uint8_t new_rs1[32]; int cache_mismatch, cache_pending; uint32_t peer_expires; int peer_verified;
    char sas[ZRTP_SAS_MAX];

    retry_t rt;
};

static uint64_t now(zrtp_t *z) {
    if (z->cb.now_ms) return z->cb.now_ms(z->cb.user);
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts); return (uint64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

/* ---------- packets ---------- */

static void send_msg(zrtp_t *z, const msg_t *m) {
    uint8_t pkt[ZRTP_MAX_PACKET]; if (m->n + 16 > sizeof pkt) return;
    pkt[0] = 0x10; pkt[1] = 0x00; pkt[2] = z->seq >> 8; pkt[3] = (uint8_t)z->seq; z->seq++;
    put32(pkt + 4, 0x5a525450); put32(pkt + 8, z->ssrc);
    memcpy(pkt + 12, m->m, m->n);
    { uint32_t c = zrtp_crc32c(pkt, 12 + m->n); uint8_t *w = pkt + 12 + m->n; w[0] = c; w[1] = c >> 8; w[2] = c >> 16; w[3] = c >> 24; }      /* the CRC goes out least significant byte first, as in SCTP */
    z->cb.send(z->cb.user, pkt, 16 + m->n);
}

static void retry_stop(zrtp_t *z) { z->rt.active = 0; }
static void retry_start(zrtp_t *z, const msg_t *m, uint32_t first, uint32_t cap, int max) {
    z->rt = (retry_t){ .msg = m, .active = 1, .count = 0, .max = max, .interval = first, .cap = cap, .due = now(z) + first };
    send_msg(z, m);
}

static void msg_begin(msg_t *m, const char type[8]) { memset(m, 0, sizeof *m); m->m[0] = 0x50; m->m[1] = 0x5a; memcpy(m->m + 4, type, 8); m->n = 12; }
static void msg_put(msg_t *m, const void *d, size_t n) { memcpy(m->m + m->n, d, n); m->n += n; }
static void msg_end_plain(msg_t *m) { m->m[2] = (m->n / 4) >> 8; m->m[3] = (m->n / 4) & 0xff; }
/* Ends a message with the 64-bit MAC (HMAC-SHA-256, first 8 bytes) over everything before it, keyed with a hash chain value. */
static void msg_end_mac(msg_t *m, const uint8_t key[32]) {
    uint8_t mac[32]; m->m[2] = ((m->n + 8) / 4) >> 8; m->m[3] = ((m->n + 8) / 4) & 0xff;
    hmac256(key, 32, m->m, m->n, mac); msg_put(m, mac, 8);
}
static int mac_ok(const msg_t *m, const uint8_t key[32]) {
    uint8_t mac[32]; if (m->n < 12 + 8) return 0;
    hmac256(key, 32, m->m, m->n - 8, mac); return eq(mac, m->m + m->n - 8, 8);
}
static int is_type(const uint8_t *m, const char *t) { return memcmp(m + 4, t, 8) == 0; }

/* ---------- Diffie-Hellman ---------- */

static BIGNUM *dh_p(void) { return BN_bin2bn(DH3K_P, sizeof DH3K_P, NULL); }

static int dh_generate(zrtp_t *z) {
    if (z->x) return 1;
    uint8_t sec[64];   /* 512-bit exponent: RFC 6189 section 5.1.5 asks for twice the cipher strength, so AES-256 needs 512 (it costs one larger exponentiation per call) */ BN_CTX *c = BN_CTX_new(); BIGNUM *p = dh_p(), *g = BN_new(), *pub = BN_new();
    int ok = c && p && g && pub && rnd(sec, sizeof sec);
    if (ok) { sec[0] |= 0x80; z->x = BN_bin2bn(sec, sizeof sec, NULL); BN_set_word(g, 2); ok = z->x && BN_mod_exp(pub, g, z->x, p, c); }
    OPENSSL_cleanse(sec, sizeof sec);
    if (ok) z->pub = pub; else BN_free(pub);
    BN_free(g); BN_free(p); BN_CTX_free(c);
    return ok;
}

/* The peer's public value must be neither 0, 1 nor p-1 (and below p). */
static int dh_valid(const uint8_t *pv) {
    BIGNUM *v = BN_bin2bn(pv, DH3K_BYTES, NULL), *p = dh_p(), *pm1 = BN_new(); int ok = 0;
    if (v && p && pm1) { BN_copy(pm1, p); BN_sub_word(pm1, 1); ok = BN_cmp(v, BN_value_one()) > 0 && BN_cmp(v, pm1) < 0; }
    BN_free(v); BN_free(p); BN_free(pm1); return ok;
}

static int dh_result(zrtp_t *z, const uint8_t *peer_pv, uint8_t out[DH3K_BYTES]) {
    BN_CTX *c = BN_CTX_new(); BIGNUM *v = BN_bin2bn(peer_pv, DH3K_BYTES, NULL), *p = dh_p(), *r = BN_new();
    int ok = c && v && p && r && BN_mod_exp(r, v, z->x, p, c) && BN_bn2binpad(r, out, DH3K_BYTES) == DH3K_BYTES;
    BN_clear_free(r); BN_free(v); BN_free(p); BN_CTX_free(c); return ok;
}

static void pub_bytes(zrtp_t *z, uint8_t out[DH3K_BYTES]) { BN_bn2binpad(z->pub, out, DH3K_BYTES); }

/* ---------- key agreement: DH3k (RFC 3526 group), EC25 (ECDH on NIST P-256, public value X||Y), X255 (X25519) and X448 (X448), RFC 7748 ---------- */

enum { K_DH3K, K_EC25, K_X255, K_X448 };
static const struct { const char *tag; size_t pv; } KEX[] = { { "DH3k", DH3K_BYTES }, { "EC25", 64 }, { "X255", 32 }, { "X448", 56 } };      /* tag, public value length (also the shared secret's, except EC25: 32) */
static size_t pv_len(int kex) { return KEX[kex].pv; }
static int kex_from_tag(const uint8_t *t) { for (int k = 0; k < 4; k++) if (!memcmp(t, KEX[k].tag, 4)) return k; return -1; }

static int kex_generate(zrtp_t *z) {
    if (z->kex_made == z->kex + 1) return 1;                 /* already made for this algorithm */
    BN_clear_free(z->x); BN_free(z->pub); EVP_PKEY_free(z->ec); z->x = NULL; z->pub = NULL; z->ec = NULL; z->kex_made = 0;
    if (z->kex == K_DH3K) { if (!dh_generate(z)) return 0; z->kex_made = 1; return 1; }
    uint8_t buf[80]; size_t len = 0;
    if (z->kex == K_EC25) {
        z->ec = EVP_EC_gen("P-256");
        if (!z->ec || EVP_PKEY_get_octet_string_param(z->ec, OSSL_PKEY_PARAM_PUB_KEY, buf, sizeof buf, &len) != 1 || len != 65 || buf[0] != 4) return 0;
        memcpy(z->ecpub, buf + 1, 64);
    } else {
        z->ec = EVP_PKEY_Q_keygen(NULL, NULL, z->kex == K_X255 ? "X25519" : "X448"); len = pv_len(z->kex);
        if (!z->ec || EVP_PKEY_get_raw_public_key(z->ec, z->ecpub, &len) != 1 || len != pv_len(z->kex)) return 0;
    }
    z->kex_made = z->kex + 1; return 1;
}

static void kex_pub(zrtp_t *z, uint8_t *out) { if (z->kex != K_DH3K) memcpy(out, z->ecpub, pv_len(z->kex)); else pub_bytes(z, out); }

/* The peer's public value must be a valid one: for DH neither 0, 1 nor p-1; for P-256 a point on the curve. (X25519 and X448 accept any value; a weak one makes the shared secret
 * all zeros, which OpenSSL refuses to derive.) */
static int kex_valid(int kex, const uint8_t *pv) {
    if (kex == K_DH3K) return dh_valid(pv);
    if (kex != K_EC25) return 1;
    uint8_t buf[65]; buf[0] = 4; memcpy(buf + 1, pv, 64);
    OSSL_PARAM_BLD *bld = OSSL_PARAM_BLD_new(); OSSL_PARAM *par = NULL; EVP_PKEY_CTX *ctx = NULL, *chk = NULL; EVP_PKEY *k = NULL; int ok = 0;
    if (bld && OSSL_PARAM_BLD_push_utf8_string(bld, OSSL_PKEY_PARAM_GROUP_NAME, "P-256", 0) && OSSL_PARAM_BLD_push_octet_string(bld, OSSL_PKEY_PARAM_PUB_KEY, buf, sizeof buf) && (par = OSSL_PARAM_BLD_to_param(bld))
        && (ctx = EVP_PKEY_CTX_new_from_name(NULL, "EC", NULL)) && EVP_PKEY_fromdata_init(ctx) == 1 && EVP_PKEY_fromdata(ctx, &k, EVP_PKEY_PUBLIC_KEY, par) == 1 && k
        && (chk = EVP_PKEY_CTX_new_from_pkey(NULL, k, NULL))) ok = EVP_PKEY_public_check(chk) == 1;
    EVP_PKEY_CTX_free(chk); EVP_PKEY_free(k); EVP_PKEY_CTX_free(ctx); OSSL_PARAM_free(par); OSSL_PARAM_BLD_free(bld); return ok;
}

/* The shared secret: DH gives 384 bytes, P-256 the 32-byte X coordinate, X25519 32 bytes and X448 56. Returns its length, 0 on failure. */
static size_t kex_result(zrtp_t *z, const uint8_t *peer_pv, uint8_t out[DH3K_BYTES]) {
    if (z->kex == K_DH3K) return dh_result(z, peer_pv, out) ? DH3K_BYTES : 0;
    size_t len = 0, ret = 0, want = z->kex == K_EC25 ? 32 : pv_len(z->kex);
    if (z->kex == K_X255 || z->kex == K_X448) {
        EVP_PKEY *peer = EVP_PKEY_new_raw_public_key(z->kex == K_X255 ? EVP_PKEY_X25519 : EVP_PKEY_X448, NULL, peer_pv, pv_len(z->kex)); EVP_PKEY_CTX *dctx = NULL;
        if (peer && (dctx = EVP_PKEY_CTX_new(z->ec, NULL)) && EVP_PKEY_derive_init(dctx) == 1 && EVP_PKEY_derive_set_peer(dctx, peer) == 1
            && EVP_PKEY_derive(dctx, NULL, &len) == 1 && len == want && EVP_PKEY_derive(dctx, out, &len) == 1 && len == want) ret = want;
        EVP_PKEY_CTX_free(dctx); EVP_PKEY_free(peer); return ret;
    }
    uint8_t buf[65]; buf[0] = 4; memcpy(buf + 1, peer_pv, 64);
    OSSL_PARAM_BLD *bld = OSSL_PARAM_BLD_new(); OSSL_PARAM *par = NULL; EVP_PKEY_CTX *ctx = NULL, *dctx = NULL; EVP_PKEY *peer = NULL;
    if (bld && OSSL_PARAM_BLD_push_utf8_string(bld, OSSL_PKEY_PARAM_GROUP_NAME, "P-256", 0) && OSSL_PARAM_BLD_push_octet_string(bld, OSSL_PKEY_PARAM_PUB_KEY, buf, sizeof buf) && (par = OSSL_PARAM_BLD_to_param(bld))
        && (ctx = EVP_PKEY_CTX_new_from_name(NULL, "EC", NULL)) && EVP_PKEY_fromdata_init(ctx) == 1 && EVP_PKEY_fromdata(ctx, &peer, EVP_PKEY_PUBLIC_KEY, par) == 1 && peer
        && (dctx = EVP_PKEY_CTX_new(z->ec, NULL)) && EVP_PKEY_derive_init(dctx) == 1 && EVP_PKEY_derive_set_peer(dctx, peer) == 1
        && EVP_PKEY_derive(dctx, NULL, &len) == 1 && len == 32 && EVP_PKEY_derive(dctx, out, &len) == 1 && len == 32) ret = 32;
    EVP_PKEY_CTX_free(dctx); EVP_PKEY_free(peer); EVP_PKEY_CTX_free(ctx); OSSL_PARAM_free(par); OSSL_PARAM_BLD_free(bld); return ret;
}

/* ---------- failure ---------- */

static void fail(zrtp_t *z, zrtp_failure why, int code, int send_error) {
    if (z->st == Z_FAILED) return;
    z->st = Z_FAILED; retry_stop(z);
    if (send_error) {
        msg_t e; msg_begin(&e, "Error   "); uint8_t c[4]; put32(c, (uint32_t)code); msg_put(&e, c, 4); msg_end_plain(&e);
        send_msg(z, &e);
    }
    if (z->cb.failed) z->cb.failed(z->cb.user, why, code);
}

/* ---------- lifecycle ---------- */

zrtp_t *zrtp_new(const zrtp_callbacks *cb, const uint8_t zid[ZRTP_ZID_LEN], uint32_t ssrc) { return zrtp_new_ex(cb, zid, ssrc, 0); }

zrtp_t *zrtp_new_ex(const zrtp_callbacks *cb, const uint8_t zid[ZRTP_ZID_LEN], uint32_t ssrc, int opts) {
    zrtp_t *z = calloc(1, sizeof *z); if (!z) return NULL;
    z->no_gcm = (opts & ZRTP_NO_GCM) != 0; z->no_aes256 = (opts & ZRTP_NO_AES256) != 0; z->prefer256 = (opts & ZRTP_PREFER_AES256) != 0; if (z->prefer256) z->no_aes256 = 0; z->no_ec = (opts & ZRTP_ENABLE_EC) == 0; z->allow_clear = (opts & ZRTP_ALLOW_CLEAR) != 0;
    z->classic = (opts & ZRTP_CLASSIC_ONLY) != 0; z->strong = (opts & ZRTP_PREFER_STRONGEST) != 0; z->want_words = (opts & ZRTP_PREFER_WORDS) != 0;
    if (z->strong && !z->classic && !(opts & ZRTP_NO_AES256)) z->prefer256 = 1, z->no_aes256 = 0;
    /* key agreements, best first: X25519 (X448 first when the strongest are preferred), then P-256 when enabled, then the mandatory DH3k */
    if (!z->classic) { if (z->strong) { z->kex_pref[z->nkex++] = K_X448; z->kex_pref[z->nkex++] = K_X255; } else { z->kex_pref[z->nkex++] = K_X255; z->kex_pref[z->nkex++] = K_X448; } }
    if (!z->no_ec) z->kex_pref[z->nkex++] = K_EC25;
    z->kex_pref[z->nkex++] = K_DH3K;
    z->hlen = 32; z->cb = *cb; memcpy(z->zid, zid, ZRTP_ZID_LEN); z->ssrc = ssrc; z->st = Z_HELLO;
    uint8_t s[2]; rnd(s, 2); z->seq = (uint16_t)(s[0] << 8 | s[1]);
    rnd(z->h0, 32); sha256(z->h0, 32, z->h1); sha256(z->h1, 32, z->h2); sha256(z->h2, 32, z->h3);
    /* Hello: version 1.10, hashes S256 (S384 and S512 unless classic), ciphers AES1 and AES3, tags GCM, HS80 and HS32, key agreements X255, X448, (EC25) and DH3k, SAS types B32 and B256. */
    msg_t *h = &z->hello; msg_begin(h, "Hello   ");
    msg_put(h, "1.10", 4); msg_put(h, "L1ne ZRTP 0.1   ", 16); msg_put(h, z->h3, 32); msg_put(h, zid, ZRTP_ZID_LEN);
    /* the 32-bit word: 0 S M P | 8 unused | hc cc ac kc sc (4 bits each) */
    uint8_t flags[4];
    unsigned nh = z->classic ? 1 : 3, ns = z->classic ? 1 : 2;
    uint32_t w = ((uint32_t)nh << 16) | ((z->no_aes256 ? 1u : 2u) << 12) | ((z->no_gcm ? 2u : 3u) << 8) | ((uint32_t)z->nkex << 4) | ns; put32(flags, w);
    msg_put(h, flags, 4);
    for (unsigned i = 0; i < nh; i++) msg_put(h, HASHES[i].tag, 4);
    msg_put(h, "AES1", 4); if (!z->no_aes256) msg_put(h, "AES3", 4); if (!z->no_gcm) msg_put(h, "GCM ", 4); msg_put(h, "HS80", 4); msg_put(h, "HS32", 4);
    for (int i = 0; i < z->nkex; i++) msg_put(h, KEX[z->kex_pref[i]].tag, 4);
    msg_put(h, "B32 ", 4); if (!z->classic) msg_put(h, "B256", 4);
    msg_end_mac(h, z->h2);
    return z;
}

void zrtp_free(zrtp_t *z) {
    if (!z) return;
    BN_clear_free(z->x); BN_free(z->pub); EVP_PKEY_free(z->ec); OPENSSL_cleanse(z, sizeof *z); free(z);
}

void zrtp_start(zrtp_t *z) {
    if (z->started) return; z->started = 1;
    retry_start(z, &z->hello, 50, 200, 62);                  /* 50, 100, then 200 ms: about 12 seconds in all */
}

void zrtp_set_ssrc(zrtp_t *z, uint32_t ssrc) { z->ssrc = ssrc; }
void zrtp_hello_hash(const zrtp_t *z, uint8_t out[32]) { sha256(z->hello.m, z->hello.n, out); }
void zrtp_expect_peer_hello(zrtp_t *z, const uint8_t hash[32]) {
    memcpy(z->expect_hello, hash, 32); z->have_expect = 1;
    if (z->have_peer_hello && z->st != Z_FAILED) {             /* the Hello came first (early media): check it now */
        uint8_t h[32]; sha256(z->peer_hello.m, z->peer_hello.n, h);
        if (!eq(h, hash, 32)) fail(z, ZRTP_FAIL_ATTACK, 0x40, 1);
    }
}

int zrtp_is_zrtp(const uint8_t *p, size_t n) { return n >= 16 && p[0] == 0x10 && p[1] == 0x00 && be32(p + 4) == 0x5a525450; }
const char *zrtp_key_agreement(const zrtp_t *z) { return KEX[z->kex].tag; }
int zrtp_is_initiator(const zrtp_t *z) { return z->initiator; }
const char *zrtp_hash(const zrtp_t *z) { return HASHES[z->hash].tag; }
const char *zrtp_sas_type(const zrtp_t *z) { return z->sas_words ? "B256" : "B32 "; }
int zrtp_is_secure(const zrtp_t *z) { return z->st == Z_SECURE; }
int zrtp_is_failed(const zrtp_t *z) { return z->st == Z_FAILED; }
const char *zrtp_sas(const zrtp_t *z) { return z->sas; }

static void do_clear(zrtp_t *z, int by_us);

int zrtp_poll(zrtp_t *z) {
    if (!z->rt.active) return -1;
    uint64_t t = now(z);
    while (z->rt.active && t >= z->rt.due) {
        if (++z->rt.count >= z->rt.max) {                    /* nobody answered */
            int hello = z->st == Z_HELLO; retry_stop(z);
            if (z->st == Z_CLEARING) { do_clear(z, 1); return -1; }          /* nobody acknowledged the GoClear: the keys go anyway (section 4.7.2) */
            if (hello && z->have_peer_hello) { return -1; }  /* they spoke ZRTP but never acknowledged; their Commit may still arrive */
            fail(z, ZRTP_FAIL_TIMEOUT, 0xB0, !hello); return -1;
        }
        send_msg(z, z->rt.msg);
        z->rt.interval = z->rt.interval * 2 > z->rt.cap ? z->rt.cap : z->rt.interval * 2;
        z->rt.due = t + z->rt.interval;
    }
    if (!z->rt.active) return -1;
    return (int)(z->rt.due > t ? z->rt.due - t : 0);
}

/* ---------- key derivation shared by both roles ---------- */

static void sha_cat(int h, const msg_t *a, const msg_t *b, const msg_t *c, const msg_t *d, uint8_t *out) {
    buf_t x = {0}; bput(&x, a->m, a->n); bput(&x, b->m, b->n); bput(&x, c->m, c->n); bput(&x, d->m, d->n); hashN(h, x.p, x.n, out); bfree(&x);
}

/* The id of a retained secret as sent in DHPart1/DHPart2: MAC(secret, "Initiator"/"Responder") cut to 64 bits; random when we have none. */
static void secret_id(int h, const uint8_t *secret, int have, const char *who, uint8_t out[8]) {
    uint8_t m[MAXH]; if (!have) { rnd(out, 8); return; }
    hmacN(h, secret, 32, (const uint8_t *)who, strlen(who), m); memcpy(out, m, 8);
}

static void prepare_ids(zrtp_t *z) {
    secret_id(z->hash, z->ce.rs1, z->ce.has_rs1, "Initiator", z->rs1id_i); secret_id(z->hash, z->ce.rs2, z->ce.has_rs2, "Initiator", z->rs2id_i);
    secret_id(z->hash, z->ce.rs1, z->ce.has_rs1, "Responder", z->rs1id_r); secret_id(z->hash, z->ce.rs2, z->ce.has_rs2, "Responder", z->rs2id_r);
}

/* Which of our retained secrets the other side shares (section 4.3). `theirs1`/`theirs2` are the ids they sent; `who` is OUR role's tag used by
 * the other side for the ids ("Responder" when they are the responder). Returns the secret to use as s1, or NULL. */
static const uint8_t *shared_s1(zrtp_t *z, const uint8_t theirs1[8], const uint8_t theirs2[8], const char *their_role) {
    uint8_t id[8];
    const uint8_t *mine[2] = { z->ce.has_rs1 ? z->ce.rs1 : NULL, z->ce.has_rs2 ? z->ce.rs2 : NULL };
    if (!mine[0] && !mine[1]) return NULL;
    /* first the initiator's rs1, then its rs2; "initiator's" = ours when we are the initiator, theirs otherwise */
    if (z->initiator) {
        for (int k = 0; k < 2; k++) { if (!mine[k]) continue; secret_id(z->hash, mine[k], 1, their_role, id); if (eq(id, theirs1, 8) || eq(id, theirs2, 8)) return mine[k]; }
        return NULL;
    }
    for (int t = 0; t < 2; t++) {
        const uint8_t *their = t == 0 ? theirs1 : theirs2;
        for (int k = 0; k < 2; k++) { if (!mine[k]) continue; secret_id(z->hash, mine[k], 1, their_role, id); if (eq(id, their, 8)) return mine[k]; }
    }
    return NULL;
}

/* The PGP word list (two lists of 256 words, used alternately so that a missed or doubled word is noticed): the SAS type B256 reads the leftmost 16 bits
 * of the SAS value as one word from the even list and one from the odd list (section 5.1.6). */
#include "zrtp_pgpwords.inc"

/* From the DH result and the exchanged messages to every key we need. Fills ctx, keys, SAS, confirm keys and the new retained secret. */
static int derive(zrtp_t *z, const uint8_t *dhresult, size_t dhlen, const uint8_t *s1) {
    const uint8_t *zid_i = z->initiator ? z->zid : z->peer_zid, *zid_r = z->initiator ? z->peer_zid : z->zid;
    const msg_t *hello_r = z->initiator ? &z->peer_hello : &z->hello;
    const int H = z->hash, hl = z->hlen;
    sha_cat(H, hello_r, &z->commit, &z->dh1, &z->dh2, z->total_hash);
    buf_t b = {0};
    bput32(&b, 1); bput(&b, dhresult, dhlen); bput(&b, "ZRTP-HMAC-KDF", 13); bput(&b, zid_i, 12); bput(&b, zid_r, 12); bput(&b, z->total_hash, (size_t)hl);
    bput32(&b, s1 ? 32 : 0); if (s1) bput(&b, s1, 32);
    bput32(&b, 0);                                           /* s2: no auxiliary secret */
    bput32(&b, 0);                                           /* s3: no PBX secret */
    hashN(H, b.p, b.n, z->s0); bfree(&b);
    const size_t cl = 24 + (size_t)hl;                       /* KDF_Context = ZIDi || ZIDr || total_hash */
    memcpy(z->ctx, zid_i, 12); memcpy(z->ctx + 12, zid_r, 12); memcpy(z->ctx + 24, z->total_hash, (size_t)hl);
    uint8_t ki[32], si[14], kr[32], sr[14], sashash[32];
    int klen = z->aes256 ? 32 : 16, slen = z->auth == 2 ? 12 : 14;                   /* the cipher's key size; the master salt is 96 bits with AES-GCM and 112 otherwise */
    kdf(H, z->s0, (size_t)hl, "Initiator SRTP master key", z->ctx, cl, klen * 8, ki);  kdf(H, z->s0, (size_t)hl, "Initiator SRTP master salt", z->ctx, cl, slen * 8, si);
    kdf(H, z->s0, (size_t)hl, "Responder SRTP master key", z->ctx, cl, klen * 8, kr);  kdf(H, z->s0, (size_t)hl, "Responder SRTP master salt", z->ctx, cl, slen * 8, sr);
    kdf(H, z->s0, (size_t)hl, "Initiator HMAC key", z->ctx, cl, hl * 8, z->mackey_i); kdf(H, z->s0, (size_t)hl, "Responder HMAC key", z->ctx, cl, hl * 8, z->mackey_r);
    kdf(H, z->s0, (size_t)hl, "Initiator ZRTP key", z->ctx, cl, klen * 8, z->zrtpkey_i); kdf(H, z->s0, (size_t)hl, "Responder ZRTP key", z->ctx, cl, klen * 8, z->zrtpkey_r);
    kdf(H, z->s0, (size_t)hl, "SAS", z->ctx, cl, 256, sashash);
    kdf(H, z->s0, (size_t)hl, "retained secret", z->ctx, cl, 256, z->new_rs1);
    uint32_t sasvalue = be32(sashash);
    if (z->sas_words) snprintf(z->sas, sizeof z->sas, "%s:%s", PGP_EVEN[(sasvalue >> 24) & 0xff], PGP_ODD[(sasvalue >> 16) & 0xff]);
    else {
        static const char alphabet[] = "ybndrfg8ejkmcpqxot1uwisza345h769";
        for (int i = 0, shift = 27; i < 4; i++, shift -= 5) z->sas[i] = alphabet[(sasvalue >> shift) & 31];
        z->sas[4] = 0;
    }
    z->keys.tag_len = z->auth == 2 ? 16 : z->auth == 1 ? 10 : 4; z->keys.key_len = klen; z->keys.salt_len = slen; z->keys.aead = z->auth == 2;
    memset(&z->keys.tx, 0, sizeof z->keys.tx); memset(&z->keys.rx, 0, sizeof z->keys.rx);
    if (z->initiator) { memcpy(z->keys.tx.key, ki, klen); memcpy(z->keys.tx.salt, si, slen); memcpy(z->keys.rx.key, kr, klen); memcpy(z->keys.rx.salt, sr, slen); }
    else              { memcpy(z->keys.tx.key, kr, klen); memcpy(z->keys.tx.salt, sr, slen); memcpy(z->keys.rx.key, ki, klen); memcpy(z->keys.rx.salt, si, slen); }
    z->have_keys = 1;
    OPENSSL_cleanse(ki, 32); OPENSSL_cleanse(kr, 32); OPENSSL_cleanse(sashash, 32);
    z->cache_mismatch = z->had_entry && z->ce.has_rs1 && !s1;
    if (z->cache_mismatch && z->ce.verified) {               /* a mismatch voids an earlier verification: the peer may be someone else now */
        z->ce.verified = 0;
        if (z->cb.cache_store) z->cb.cache_store(z->cb.user, z->peer_zid, &z->ce);   /* keep the old secrets, drop the mark */
    }
    OPENSSL_cleanse(z->s0, sizeof z->s0);
    return 1;
}

/* ---------- Confirm ---------- */

static int cfb(const uint8_t *key, int klen, const uint8_t iv[16], const uint8_t *in, size_t n, uint8_t *out, int enc) {
    EVP_CIPHER_CTX *c = EVP_CIPHER_CTX_new(); int l = 0, l2 = 0, ok = 0;
    if (c && EVP_CipherInit_ex(c, klen == 32 ? EVP_aes_256_cfb128() : EVP_aes_128_cfb128(), NULL, key, iv, enc) == 1 && EVP_CipherUpdate(c, out, &l, in, (int)n) == 1 && EVP_CipherFinal_ex(c, out + l, &l2) == 1) ok = 1;
    EVP_CIPHER_CTX_free(c); return ok;
}

static void build_confirm(zrtp_t *z, int responder) {
    msg_t *m = &z->confirm; msg_begin(m, responder ? "Confirm1" : "Confirm2");
    uint8_t plain[40], iv[16], ct[40], mac[MAXH];
    memcpy(plain, z->h0, 32);
    uint32_t flags = (z->ce.verified ? 0x4 : 0) | (z->allow_clear ? 0x2 : 0);     /* V: SAS verified earlier; A: we accept GoClear */               /* V: we verified the SAS with this peer in an earlier call */
    put32(plain + 32, flags); put32(plain + 36, 0xffffffffu);
    rnd(iv, 16);
    cfb(responder ? z->zrtpkey_r : z->zrtpkey_i, z->aes256 ? 32 : 16, iv, plain, 40, ct, 1);
    hmacN(z->hash, responder ? z->mackey_r : z->mackey_i, (size_t)z->hlen, ct, 40, mac);
    msg_put(m, mac, 8); msg_put(m, iv, 16); msg_put(m, ct, 40);
    msg_end_plain(m); OPENSSL_cleanse(plain, sizeof plain);
}

/* Checks and opens a received Confirm. Gives H0, the flags and the cache expiry. */
static int open_confirm(zrtp_t *z, const msg_t *m, int from_responder, uint8_t h0[32], uint32_t *flags, uint32_t *expires) {
    if (m->n < 76) return 0;
    uint8_t mac[MAXH], plain[40];
    if (m->n != 76) return 0;
    hmacN(z->hash, from_responder ? z->mackey_r : z->mackey_i, (size_t)z->hlen, m->m + 36, 40, mac);
    if (!eq(mac, m->m + 12, 8)) return 0;
    cfb(from_responder ? z->zrtpkey_r : z->zrtpkey_i, z->aes256 ? 32 : 16, m->m + 20, m->m + 36, 40, plain, 0);
    memcpy(h0, plain, 32); *flags = be32(plain + 32); *expires = be32(plain + 36);
    OPENSSL_cleanse(plain, sizeof plain); return 1;
}

/* ---------- cache ---------- */

static void store_cache(zrtp_t *z) {
    uint32_t exp = z->peer_expires < 0xffffffffu ? z->peer_expires : 0xffffffffu;
    if (exp == 0) return;
    zrtp_cache_entry e = z->ce;
    if (e.has_rs1) { memcpy(e.rs2, e.rs1, 32); e.has_rs2 = 1; }
    memcpy(e.rs1, z->new_rs1, 32); e.has_rs1 = 1; e.expires = exp;
    if (z->cb.cache_store) z->cb.cache_store(z->cb.user, z->peer_zid, &e);
    z->ce = e; z->cache_pending = 0;
}

static void update_cache(zrtp_t *z) {
    if (z->cache_mismatch) { z->cache_pending = 1; return; }      /* section 4.6.1.1: never before the user has compared the code */
    store_cache(z);
}

void zrtp_set_verified(zrtp_t *z, int verified) {
    if (!z->have_keys) return;
    if (verified) {
        z->ce.verified = 1;
        if (z->cache_pending) store_cache(z);
        else if (z->cb.cache_store && z->ce.has_rs1) z->cb.cache_store(z->cb.user, z->peer_zid, &z->ce);
    } else {                                                 /* the code did not match: do not trust what this peer left in the cache */
        memset(&z->ce, 0, sizeof z->ce); z->cache_pending = 0;
        if (z->cb.cache_store) z->cb.cache_store(z->cb.user, z->peer_zid, &z->ce);
    }
}

/* ---------- handlers ---------- */

static void go_secure(zrtp_t *z) {
    retry_stop(z); z->st = Z_SECURE;
    update_cache(z);
    if (z->cb.secure) z->cb.secure(z->cb.user, &z->keys);
}

static void announce_keys(zrtp_t *z) {
    if (z->cb.keys_rx) z->cb.keys_rx(z->cb.user, &z->keys);
    if (z->cb.sas) z->cb.sas(z->cb.user, z->sas, z->had_entry && z->ce.has_rs1, z->cache_mismatch, z->ce.verified);
}

static int hello_ok(zrtp_t *z, const msg_t *h) {
    if (h->n < 12 + 4 + 16 + 32 + 12 + 4 + 8 || memcmp(h->m + 12, "1.1", 3) != 0) return 0;
    if (memcmp(h->m + 64, z->zid, ZRTP_ZID_LEN) == 0) return 0;                      /* equal ZIDs */
    uint32_t w = be32(h->m + 76); unsigned hc = (w >> 16) & 15, cc = (w >> 12) & 15, ac = (w >> 8) & 15, kc = (w >> 4) & 15, sc = w & 15;
    if (hc > 7 || cc > 7 || ac > 7 || kc > 7 || sc > 7) return 0;
    return h->n == 12 + 4 + 16 + 32 + 12 + 4 + 4 * (hc + cc + ac + kc + sc) + 8;
}

/* Does the other side list this key agreement (EC25 only; DH3k is mandatory and always available)? */
/* Whether a Hello lists `tag` among its algorithms of one kind: 0 hash, 1 cipher, 2 authentication tag, 3 key agreement, 4 SAS. */
static int peer_has(const msg_t *h, int kind, const char *tag) {
    uint32_t w = be32(h->m + 76); unsigned cnt[5] = { (w >> 16) & 15, (w >> 12) & 15, (w >> 8) & 15, (w >> 4) & 15, w & 15 };
    size_t off = 80; for (int k = 0; k < kind; k++) off += 4 * cnt[k];
    for (unsigned i = 0; i < cnt[kind]; i++) if (off + 4 * (i + 1) <= h->n && !memcmp(h->m + off + 4 * i, tag, 4)) return 1;
    return 0;
}
static int peer_offers(const msg_t *h, const char *kex) { return peer_has(h, 3, kex); }

static void send_helloack(zrtp_t *z) { msg_t a; msg_begin(&a, "HelloACK"); msg_end_plain(&a); send_msg(z, &a); }

/* Both Hellos are in and ours was acknowledged: start the key agreement. */
static void try_commit(zrtp_t *z) {
    if (z->st != Z_HELLO || !z->have_peer_hello || !z->hello_acked) return;
    z->initiator = 1;
    /* what we pick from what both can do. Key agreement: our best that the other side lists (DH3k always remains). */
    z->kex = K_DH3K; for (int i = 0; i < z->nkex; i++) if (peer_offers(&z->peer_hello, KEX[z->kex_pref[i]].tag)) { z->kex = z->kex_pref[i]; break; }
    /* Hash: SHA-256 (mandatory), unless the strongest are preferred or the key agreement is X448 (224-bit strength): then SHA-512, else SHA-384, when the other side has them. */
    z->hash = 0;
    if (!z->classic && (z->strong || z->kex == K_X448)) z->hash = peer_has(&z->peer_hello, 0, "S512") ? 2 : peer_has(&z->peer_hello, 0, "S384") ? 1 : 0;
    z->hlen = HASHES[z->hash].len;
    z->sas_words = !z->classic && z->want_words && peer_has(&z->peer_hello, 4, "B256");
    if (!kex_generate(z)) { fail(z, ZRTP_FAIL_PROTOCOL, 0x20, 1); return; }
    prepare_ids(z);
    /* DHPart2 is complete before the Commit goes out: hvi commits to it (section 4.4.1.1) */
    msg_t *d = &z->dh2; msg_begin(d, "DHPart2 ");
    msg_put(d, z->h1, 32); msg_put(d, z->rs1id_i, 8); msg_put(d, z->rs2id_i, 8);
    uint8_t aux[16]; rnd(aux, 16); msg_put(d, aux, 16);      /* auxsecretID and pbxsecretID: nothing to match, so random */
    uint8_t pv[DH3K_BYTES]; kex_pub(z, pv); msg_put(d, pv, pv_len(z->kex));
    msg_end_mac(d, z->h0);
    { buf_t b = {0}; uint8_t full[MAXH]; bput(&b, d->m, d->n); bput(&b, z->peer_hello.m, z->peer_hello.n); hashN(z->hash, b.p, b.n, full); bfree(&b); memcpy(z->hvi, full, 32); }      /* the leftmost 256 bits of the hash */
    msg_t *c = &z->commit; msg_begin(c, "Commit  ");
    /* AES-128 (the common default; AES-256 when we prefer it and they have it); AES-GCM when both have it, else the 80-bit HMAC tag, else the 32-bit one */
    z->aes256 = !z->no_aes256 && peer_has(&z->peer_hello, 1, "AES3") && (z->prefer256 || !peer_has(&z->peer_hello, 1, "AES1"));
    z->auth = (!z->no_gcm && peer_has(&z->peer_hello, 2, "GCM ")) ? 2 : peer_has(&z->peer_hello, 2, "HS80") ? 1 : 0;
    msg_put(c, z->h2, 32); msg_put(c, z->zid, 12); msg_put(c, HASHES[z->hash].tag, 4); msg_put(c, z->aes256 ? "AES3" : "AES1", 4); msg_put(c, z->auth == 2 ? "GCM " : z->auth == 1 ? "HS80" : "HS32", 4);
    msg_put(c, KEX[z->kex].tag, 4); msg_put(c, z->sas_words ? "B256" : "B32 ", 4); msg_put(c, z->hvi, 32);
    msg_end_mac(c, z->h1);
    z->st = Z_COMMIT;
    retry_start(z, c, 150, 1200, 10);
}

static void on_hello(zrtp_t *z, const msg_t *m) {
    if (!hello_ok(z, m)) { return; }
    if (!z->have_peer_hello && z->have_expect) {               /* section 8.1: a Hello that is not the one the SDP announced is discarded */
        uint8_t h[32]; sha256(m->m, m->n, h); if (!eq(h, z->expect_hello, 32)) return;
    }
    if (!z->have_peer_hello) {
        z->peer_hello = *m; z->have_peer_hello = 1; memcpy(z->peer_zid, m->m + 64, 12); memcpy(z->peer_h3, m->m + 32, 32);
        z->had_entry = z->cb.cache_load ? z->cb.cache_load(z->cb.user, z->peer_zid, &z->ce) : 0;
        if (!z->had_entry) memset(&z->ce, 0, sizeof z->ce);
    } else if (m->n != z->peer_hello.n || memcmp(m->m, z->peer_hello.m, m->n) != 0) return;
    send_helloack(z);
    try_commit(z);
}

static void on_helloack(zrtp_t *z) {
    if (z->st != Z_HELLO || z->hello_acked) return;
    z->hello_acked = 1; retry_stop(z); try_commit(z);
}

/* Responder side: a Commit arrives (also repeated, and in contention with ours). */
static void on_commit(zrtp_t *z, const msg_t *m) {
    if (m->n != 116 || !z->have_peer_hello) return;
    if (z->st == Z_DH1 || z->st == Z_CONF1) { if (m->n == z->commit.n && !memcmp(m->m, z->commit.m, m->n)) { if (z->st == Z_DH1) send_msg(z, &z->dh1); else send_msg(z, &z->confirm); } return; }
    if (z->st != Z_HELLO && z->st != Z_COMMIT) return;
    const uint8_t *h2 = m->m + 12, *hash = m->m + 56;
    uint8_t chk[32]; sha256(h2, 32, chk);
    if (!eq(chk, z->peer_h3, 32)) return;                                            /* not from whoever sent the Hello */
    if (memcmp(m->m + 44, z->peer_zid, 12) != 0) return;
    int a3 = !memcmp(hash + 4, "AES3", 4);
    int hsh = -1; for (int i = 0; i < 3; i++) if (!memcmp(hash, HASHES[i].tag, 4)) hsh = i;
    int words = !memcmp(hash + 16, "B256", 4);
    if (hsh < 0 || (hsh > 0 && z->classic) || (memcmp(hash + 4, "AES1", 4) && !(a3 && !z->no_aes256)) || (!words && memcmp(hash + 16, "B32 ", 4)) || (words && z->classic)) { fail(z, ZRTP_FAIL_PROTOCOL, 0x51, 1); return; }
    int kex = kex_from_tag(hash + 12), offered = 0; for (int i = 0; kex >= 0 && i < z->nkex; i++) if (z->kex_pref[i] == kex) offered = 1;
    if (!offered) { fail(z, ZRTP_FAIL_PROTOCOL, 0x53, 1); return; }                  /* a key agreement we did not offer */
    int auth = !memcmp(hash + 8, "GCM ", 4) ? 2 : !memcmp(hash + 8, "HS80", 4) ? 1 : !memcmp(hash + 8, "HS32", 4) ? 0 : -1;
    if (auth < 0 || (auth == 2 && z->no_gcm)) { fail(z, ZRTP_FAIL_PROTOCOL, 0x54, 1); return; }
    if (z->st == Z_COMMIT) {                                                         /* both sent a Commit: the lower hvi gives way (section 4.2) */
        int c = memcmp(z->hvi, m->m + 76, 32);
        if (c > 0) return;                                                           /* ours is higher: they give way, we carry on as initiator */
    }
    z->initiator = 0; z->hello_acked = 1; retry_stop(z);
    z->commit = *m; z->auth = auth; z->aes256 = a3; z->kex = kex; z->hash = hsh; z->hlen = HASHES[hsh].len; z->sas_words = words; memcpy(z->peer_h2, h2, 32);
    if (!kex_generate(z)) { fail(z, ZRTP_FAIL_PROTOCOL, 0x20, 1); return; }
    prepare_ids(z);
    msg_t *d = &z->dh1; msg_begin(d, "DHPart1 ");
    msg_put(d, z->h1, 32); msg_put(d, z->rs1id_r, 8); msg_put(d, z->rs2id_r, 8);
    uint8_t aux[16]; rnd(aux, 16); msg_put(d, aux, 16);
    uint8_t pv[DH3K_BYTES]; kex_pub(z, pv); msg_put(d, pv, pv_len(z->kex));
    msg_end_mac(d, z->h0);
    z->st = Z_DH1;
    send_msg(z, d);                                                                   /* the initiator repeats the Commit if this is lost */
}

/* Initiator side: the responder's DHPart1. */
static void on_dhpart1(zrtp_t *z, const msg_t *m) {
    if (z->st == Z_DH2 || z->st == Z_CONF2) { send_msg(z, &z->dh2); return; }
    if (z->st != Z_COMMIT || m->n != 84 + pv_len(z->kex)) return;
    const uint8_t *h1 = m->m + 12; uint8_t h2[32];
    sha256(h1, 32, h2); { uint8_t h3[32]; sha256(h2, 32, h3); if (!eq(h3, z->peer_h3, 32)) return; }     /* false packet */
    if (!mac_ok(&z->peer_hello, h2)) { fail(z, ZRTP_FAIL_ATTACK, 0x40, 1); return; }                     /* the Hello was changed on the way */
    const uint8_t *pvr = m->m + 76;
    if (!kex_valid(z->kex, pvr)) { fail(z, ZRTP_FAIL_ATTACK, 0x61, 1); return; }
    memcpy(z->peer_h1, h1, 32); memcpy(z->peer_h2, h2, 32);
    z->dh1 = *m;
    uint8_t dh[DH3K_BYTES]; size_t dhlen = kex_result(z, pvr, dh);
    if (!dhlen) { fail(z, ZRTP_FAIL_PROTOCOL, 0x20, 1); return; }
    const uint8_t *s1 = shared_s1(z, m->m + 44, m->m + 52, "Responder");
    derive(z, dh, dhlen, s1); OPENSSL_cleanse(dh, sizeof dh);
    z->st = Z_DH2;
    retry_start(z, &z->dh2, 150, 1200, 10);
}

/* Responder: DHPart2 arrives. */
static void on_dhpart2(zrtp_t *z, const msg_t *m) {
    if (z->st == Z_CONF1) { send_msg(z, &z->confirm); return; }
    if (z->st != Z_DH1 || m->n != 84 + pv_len(z->kex)) return;
    const uint8_t *h1 = m->m + 12; uint8_t chk[32];
    sha256(h1, 32, chk); if (!eq(chk, z->peer_h2, 32)) return;                       /* false packet */
    if (!mac_ok(&z->commit, h1)) { fail(z, ZRTP_FAIL_ATTACK, 0x62, 1); return; }
    if (!mac_ok(&z->peer_hello, z->peer_h2)) { fail(z, ZRTP_FAIL_ATTACK, 0x40, 1); return; }
    const uint8_t *pvi = m->m + 76;
    if (!kex_valid(z->kex, pvi)) { fail(z, ZRTP_FAIL_ATTACK, 0x61, 1); return; }
    { buf_t b = {0}; uint8_t full[MAXH]; bput(&b, m->m, m->n); bput(&b, z->hello.m, z->hello.n); hashN(z->hash, b.p, b.n, full); bfree(&b); memcpy(chk, full, 32); }
    if (!eq(chk, z->commit.m + 76, 32)) { fail(z, ZRTP_FAIL_ATTACK, 0x62, 1); return; }               /* hvi does not match: a man in the middle */
    memcpy(z->peer_h1, h1, 32); z->dh2 = *m;
    uint8_t dh[DH3K_BYTES]; size_t dhlen = kex_result(z, pvi, dh);
    if (!dhlen) { fail(z, ZRTP_FAIL_PROTOCOL, 0x20, 1); return; }
    const uint8_t *s1 = shared_s1(z, m->m + 44, m->m + 52, "Initiator");
    derive(z, dh, dhlen, s1); OPENSSL_cleanse(dh, sizeof dh);
    build_confirm(z, 1);
    z->st = Z_CONF1;
    send_msg(z, &z->confirm);
}

/* Initiator: Confirm1. */
static void on_confirm1(zrtp_t *z, const msg_t *m) {
    if (z->st == Z_CONF2) { send_msg(z, &z->confirm); return; }
    if (z->st != Z_DH2) return;
    uint8_t h0[32], chk[32]; uint32_t flags, exp;
    if (!open_confirm(z, m, 1, h0, &flags, &exp)) { fail(z, ZRTP_FAIL_ATTACK, 0x70, 1); return; }
    sha256(h0, 32, chk); if (!eq(chk, z->peer_h1, 32)) { fail(z, ZRTP_FAIL_ATTACK, 0x70, 1); return; }
    if (!mac_ok(&z->dh1, h0)) { fail(z, ZRTP_FAIL_ATTACK, 0x70, 1); return; }
    z->peer_expires = exp < 0xffffffffu ? exp : 0xffffffffu; z->peer_verified = (flags & 4) != 0; z->peer_allows_clear = (flags & 2) != 0;
    build_confirm(z, 0);
    z->st = Z_CONF2;
    announce_keys(z);
    retry_start(z, &z->confirm, 150, 1200, 10);
}

/* Responder: Confirm2. */
static void on_confirm2(zrtp_t *z, const msg_t *m) {
    if (z->st == Z_SECURE && !z->initiator) { msg_t a; msg_begin(&a, "Conf2ACK"); msg_end_plain(&a); send_msg(z, &a); return; }
    if (z->st != Z_CONF1) return;
    uint8_t h0[32], chk[32]; uint32_t flags, exp;
    if (!open_confirm(z, m, 0, h0, &flags, &exp)) { fail(z, ZRTP_FAIL_ATTACK, 0x70, 1); return; }
    sha256(h0, 32, chk); if (!eq(chk, z->peer_h1, 32)) { fail(z, ZRTP_FAIL_ATTACK, 0x70, 1); return; }
    if (!mac_ok(&z->dh2, h0)) { fail(z, ZRTP_FAIL_ATTACK, 0x70, 1); return; }
    z->peer_expires = exp < 0xffffffffu ? exp : 0xffffffffu; z->peer_verified = (flags & 4) != 0; z->peer_allows_clear = (flags & 2) != 0;
    msg_t a; msg_begin(&a, "Conf2ACK"); msg_end_plain(&a); send_msg(z, &a);
    announce_keys(z);
    go_secure(z);
}

static void on_conf2ack(zrtp_t *z) { if (z->st == Z_CONF2) go_secure(z); }

/* ---------- GoClear ---------- */

static void do_clear(zrtp_t *z, int by_us) {
    if (z->st == Z_CLEAR) return;
    retry_stop(z); z->st = Z_CLEAR;
    OPENSSL_cleanse(&z->keys, sizeof z->keys); OPENSSL_cleanse(z->mackey_i, sizeof z->mackey_i); OPENSSL_cleanse(z->mackey_r, sizeof z->mackey_r); OPENSSL_cleanse(z->zrtpkey_i, 32); OPENSSL_cleanse(z->zrtpkey_r, 32);
    z->have_keys = 0;
    if (z->cb.cleared) z->cb.cleared(z->cb.user, by_us);
}

/* clear_mac = MAC(mackey of the sender, "GoClear ") cut to 64 bits */
static void clear_mac(zrtp_t *z, int sender_is_initiator, uint8_t out[8]) {
    uint8_t m[MAXH]; hmacN(z->hash, sender_is_initiator ? z->mackey_i : z->mackey_r, (size_t)z->hlen, (const uint8_t *)"GoClear ", 8, m); memcpy(out, m, 8);
}

int zrtp_can_go_clear(const zrtp_t *z) { return z->st == Z_SECURE && z->peer_allows_clear; }
int zrtp_is_clear(const zrtp_t *z) { return z->st == Z_CLEAR; }

int zrtp_go_clear(zrtp_t *z) {
    if (!zrtp_can_go_clear(z)) return 0;
    uint8_t mac[8]; clear_mac(z, z->initiator, mac);
    msg_begin(&z->clear_msg, "GoClear "); msg_put(&z->clear_msg, mac, 8); msg_end_plain(&z->clear_msg);
    z->st = Z_CLEARING; retry_start(z, &z->clear_msg, 150, 1200, 10);
    return 1;
}

static void on_goclear(zrtp_t *z, const msg_t *m) {
    if (m->n != 20 || (z->st != Z_SECURE && z->st != Z_CLEARING)) return;
    if (!z->allow_clear) { msg_t e; msg_begin(&e, "Error   "); uint8_t c[4]; put32(c, 0x100); msg_put(&e, c, 4); msg_end_plain(&e); send_msg(z, &e); return; }     /* not allowed here */
    uint8_t mac[8]; clear_mac(z, !z->initiator, mac);
    if (!eq(mac, m->m + 12, 8)) return;                      /* not from the other side: no ClearACK, no action */
    msg_t a; msg_begin(&a, "ClearACK"); msg_end_plain(&a); send_msg(z, &a);
    do_clear(z, 0);
}
void zrtp_srtp_seen(zrtp_t *z) { if (z->st == Z_CONF2) go_secure(z); }

int zrtp_recv(zrtp_t *z, const uint8_t *pkt, size_t len) {
    if (!zrtp_is_zrtp(pkt, len)) return 0;
    if (len < 16 + 12 || len > ZRTP_MAX_PACKET) return 1;
    { const uint8_t *w = pkt + len - 4; uint32_t got = (uint32_t)w[0] | (uint32_t)w[1] << 8 | (uint32_t)w[2] << 16 | (uint32_t)w[3] << 24; if (got != zrtp_crc32c(pkt, len - 4)) return 1; }                  /* damaged: dropped */
    const uint8_t *m = pkt + 12; size_t n = len - 16;
    if (m[0] != 0x50 || m[1] != 0x5a || n < 12 || (size_t)((m[2] << 8) | m[3]) * 4 != n || n > MAXMSG) return 1;
    if (z->st == Z_FAILED || z->st == Z_CLEAR) return 1;
    msg_t msg; memcpy(msg.m, m, n); msg.n = n;
    if (is_type(m, "Hello   ")) on_hello(z, &msg);
    else if (is_type(m, "HelloACK")) on_helloack(z);
    else if (is_type(m, "Commit  ")) on_commit(z, &msg);
    else if (is_type(m, "DHPart1 ")) on_dhpart1(z, &msg);
    else if (is_type(m, "DHPart2 ")) on_dhpart2(z, &msg);
    else if (is_type(m, "Confirm1")) on_confirm1(z, &msg);
    else if (is_type(m, "Confirm2")) on_confirm2(z, &msg);
    else if (is_type(m, "Conf2ACK")) on_conf2ack(z);
    else if (is_type(m, "GoClear ")) on_goclear(&*z, &msg);
    else if (is_type(m, "ClearACK")) { if (z->st == Z_CLEARING) do_clear(z, 1); }
    else if (is_type(m, "Error   ") && (z->st == Z_SECURE || z->st == Z_CLEARING)) { msg_t a; msg_begin(&a, "ErrorACK"); msg_end_plain(&a); send_msg(z, &a); }      /* an Error after the keys are agreed (such as "GoClear not allowed") does not end the call */
    else if (is_type(m, "Error   ")) { msg_t a; msg_begin(&a, "ErrorACK"); msg_end_plain(&a); send_msg(z, &a); fail(z, ZRTP_FAIL_PROTOCOL, n >= 16 ? (int)be32(m + 12) : 0, 0); }
    else if (is_type(m, "Ping    ")) { /* optional: answered with nothing */ }
    return 1;
}
