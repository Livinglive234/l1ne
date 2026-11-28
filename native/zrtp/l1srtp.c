#include "l1srtp.h"

#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/core_names.h>
#include <openssl/params.h>
#include <string.h>

#define RTCP_TAG 10

/* The cipher and MAC objects are built once, with the key, the first time a packet needs them, and kept in the l1srtp_t. Per packet only the IV (or a copy of the keyed MAC) is set. */
static EVP_CIPHER_CTX *keyed_ctr(void **slot, const uint8_t *key, int klen) {
    if (!*slot) {
        EVP_CIPHER_CTX *c = EVP_CIPHER_CTX_new();
        if (c && EVP_EncryptInit_ex(c, klen == 32 ? EVP_aes_256_ctr() : EVP_aes_128_ctr(), NULL, key, NULL) == 1) *slot = c; else EVP_CIPHER_CTX_free(c);
    }
    return *slot;
}
static void ctr_packet(void **slot, const uint8_t *key, int klen, const uint8_t iv[16], const uint8_t *in, uint8_t *out, size_t n) {
    EVP_CIPHER_CTX *c = keyed_ctr(slot, key, klen); int l = 0, l2 = 0;
    if (c && EVP_EncryptInit_ex(c, NULL, NULL, NULL, iv) == 1) { EVP_EncryptUpdate(c, out, &l, in, (int)n); EVP_EncryptFinal_ex(c, out + l, &l2); }
}

/* HMAC-SHA1 of a || b: a copy of the keyed context, fed the two parts as they are. */
static void hmac_sha1(void **slot, const uint8_t *key, size_t kl, const uint8_t *a, size_t an, const uint8_t *b, size_t bn, uint8_t out[20]) {
    if (!*slot) {
        static EVP_MAC *mac; if (!mac) mac = EVP_MAC_fetch(NULL, "HMAC", NULL);
        OSSL_PARAM params[2] = { OSSL_PARAM_construct_utf8_string("digest", (char *)"SHA1", 0), OSSL_PARAM_construct_end() };
        EVP_MAC_CTX *base = mac ? EVP_MAC_CTX_new(mac) : NULL;
        if (base && EVP_MAC_init(base, key, kl, params) == 1) *slot = base; else EVP_MAC_CTX_free(base);
    }
    memset(out, 0, 20);
    EVP_MAC_CTX *c = *slot ? EVP_MAC_CTX_dup(*slot) : NULL; size_t ol = 0;
    if (c) { EVP_MAC_update(c, a, an); if (bn) EVP_MAC_update(c, b, bn); EVP_MAC_final(c, out, &ol, 20); }
    EVP_MAC_CTX_free(c);
}

/* the one-shot cipher for key derivation (a few times per call) */
static void ctr(const uint8_t *key, int klen, const uint8_t iv[16], const uint8_t *in, uint8_t *out, size_t n) {
    EVP_CIPHER_CTX *c = EVP_CIPHER_CTX_new(); int l = 0, l2 = 0;
    if (c && EVP_EncryptInit_ex(c, klen == 32 ? EVP_aes_256_ctr() : EVP_aes_128_ctr(), NULL, key, iv) == 1) { EVP_EncryptUpdate(c, out, &l, in, (int)n); EVP_EncryptFinal_ex(c, out + l, &l2); }
    EVP_CIPHER_CTX_free(c);
}

/* RFC 3711 4.3.1: the key stream for label `label` is AES-CM under the master key with IV = (key_id XOR master_salt) * 2^16, key_id = label || 0 (48 bits). */
void l1srtp_derive_ex(const uint8_t *mk, int klen, const uint8_t *ms, int slen, uint8_t label, uint8_t *out, size_t n) {
    uint8_t iv[16] = {0}, zero[32] = {0};
    memcpy(iv, ms, (size_t)slen); iv[7] ^= label;                    /* a 12-byte salt (AEAD) is padded with zeros to 14 */
    ctr(mk, klen, iv, zero, out, n);
}
void l1srtp_derive(const uint8_t mk[16], const uint8_t ms[14], uint8_t label, uint8_t *out, size_t n) { l1srtp_derive_ex(mk, 16, ms, 14, label, out, n); }

int l1srtp_init_ex(l1srtp_t *c, const uint8_t *mk, int klen, const uint8_t *ms, int slen, int tag_len, int aead) {
    if ((klen != 16 && klen != 32) || (aead ? slen != 12 : slen != 14) || (!aead && tag_len != 4 && tag_len != 10)) return -1;
    memset(c, 0, sizeof *c); c->key_len = klen; c->aead = aead; c->tag_len = aead ? 16 : tag_len;
    l1srtp_derive_ex(mk, klen, ms, slen, 0x00, c->enc_key, (size_t)klen); l1srtp_derive_ex(mk, klen, ms, slen, 0x02, c->salt, (size_t)slen);
    l1srtp_derive_ex(mk, klen, ms, slen, 0x03, c->rtcp_enc_key, (size_t)klen); l1srtp_derive_ex(mk, klen, ms, slen, 0x05, c->rtcp_salt, (size_t)slen);
    if (!aead) { l1srtp_derive_ex(mk, klen, ms, slen, 0x01, c->auth_key, 20); l1srtp_derive_ex(mk, klen, ms, slen, 0x04, c->rtcp_auth_key, 20); }
    return 0;
}
void l1srtp_free(l1srtp_t *c) {
    EVP_CIPHER_CTX_free(c->ctr_ctx); EVP_CIPHER_CTX_free(c->rtcp_ctr_ctx); EVP_CIPHER_CTX_free(c->gcm_ctx); EVP_CIPHER_CTX_free(c->rtcp_gcm_ctx);
    EVP_MAC_CTX_free(c->mac_ctx); EVP_MAC_CTX_free(c->rtcp_mac_ctx);
    OPENSSL_cleanse(c, sizeof *c);
}
int l1srtp_init(l1srtp_t *c, const uint8_t mk[16], const uint8_t ms[14], int tag_len) { return l1srtp_init_ex(c, mk, 16, ms, 14, tag_len, 0); }

/* AES-GCM (RFC 7714): out = ciphertext, tag = 16 bytes; decrypting checks the tag. */
static int gcm(void **slot, int *dir, int enc, const uint8_t *key, int klen, const uint8_t iv[12], const uint8_t *aad, size_t aadn, const uint8_t *in, size_t n, uint8_t *out, uint8_t tag[16]) {
    EVP_CIPHER_CTX *c = (EVP_CIPHER_CTX *)*slot; int l = 0, ok = 0;
    if (!c) { c = EVP_CIPHER_CTX_new(); *slot = c; *dir = 0; }
    if (!c) return -1;
    if (*dir != enc + 1) {                                        /* first use (or the other direction): the cipher and the key, once */
        if (EVP_CipherInit_ex(c, klen == 32 ? EVP_aes_256_gcm() : EVP_aes_128_gcm(), NULL, NULL, NULL, enc) != 1 || EVP_CIPHER_CTX_ctrl(c, EVP_CTRL_AEAD_SET_IVLEN, 12, NULL) != 1
            || EVP_CipherInit_ex(c, NULL, NULL, key, NULL, enc) != 1) return -1;
        *dir = enc + 1;
    }
    if (EVP_CipherInit_ex(c, NULL, NULL, NULL, iv, enc) == 1 && (aadn == 0 || EVP_CipherUpdate(c, NULL, &l, aad, (int)aadn) == 1) && (n == 0 || EVP_CipherUpdate(c, out, &l, in, (int)n) == 1)) {
        if (enc) ok = EVP_CipherFinal_ex(c, out + l, &l) == 1 && EVP_CIPHER_CTX_ctrl(c, EVP_CTRL_AEAD_GET_TAG, 16, tag) == 1;
        else ok = EVP_CIPHER_CTX_ctrl(c, EVP_CTRL_AEAD_SET_TAG, 16, tag) == 1 && EVP_CipherFinal_ex(c, out + l, &l) == 1;
    }
    return ok ? 0 : -1;
}
/* RFC 7714 8.1: IV = salt XOR (0000 || SSRC || ROC || SEQ);  9.1: SRTCP IV = salt XOR (0000 || SSRC || 0000 || SRTCP index) */
static void gcm_iv_rtp(const uint8_t salt[12], uint32_t ssrc, uint32_t roc, uint16_t seq, uint8_t iv[12]) {
    memset(iv, 0, 12); for (int i = 0; i < 4; i++) { iv[2 + i] = (uint8_t)(ssrc >> (24 - 8 * i)); iv[6 + i] = (uint8_t)(roc >> (24 - 8 * i)); } iv[10] = seq >> 8; iv[11] = (uint8_t)seq;
    for (int i = 0; i < 12; i++) iv[i] ^= salt[i];
}
static void gcm_iv_rtcp(const uint8_t salt[12], uint32_t ssrc, uint32_t index, uint8_t iv[12]) {
    memset(iv, 0, 12); for (int i = 0; i < 4; i++) { iv[2 + i] = (uint8_t)(ssrc >> (24 - 8 * i)); iv[8 + i] = (uint8_t)(index >> (24 - 8 * i)); }
    for (int i = 0; i < 12; i++) iv[i] ^= salt[i];
}

/* Where the payload starts in an RTP packet; -1 when the header is not valid. */
static int rtp_header_len(const uint8_t *p, size_t n) {
    if (n < 12 || (p[0] >> 6) != 2) return -1;
    size_t h = 12 + 4 * (size_t)(p[0] & 15);
    if (p[0] & 0x10) { if (n < h + 4) return -1; h += 4 + 4 * (size_t)(((p[h + 2] << 8) | p[h + 3])); }
    return h <= n ? (int)h : -1;
}

static void packet_iv(const uint8_t salt[14], uint32_t ssrc, uint64_t index, uint8_t iv[16]) {
    memset(iv, 0, 16); memcpy(iv, salt, 14);
    iv[4] ^= ssrc >> 24; iv[5] ^= ssrc >> 16; iv[6] ^= ssrc >> 8; iv[7] ^= ssrc;
    for (int i = 0; i < 6; i++) iv[8 + i] ^= (uint8_t)(index >> (8 * (5 - i)));
}

int l1srtp_protect(l1srtp_t *c, uint8_t *p, size_t *len, size_t cap) {
    int h = rtp_header_len(p, *len); if (h < 0 || *len + (size_t)c->tag_len > cap) return -1;
    uint16_t seq = (uint16_t)(p[2] << 8 | p[3]); uint32_t ssrc = (uint32_t)p[8] << 24 | p[9] << 16 | p[10] << 8 | p[11];
    if (c->tx_started && ssrc != c->tx_ssrc) { c->tx_roc = 0; c->tx_started = 0; }                /* a different stream */
    c->tx_ssrc = ssrc;
    if (c->tx_started && seq < c->tx_last_seq && c->tx_last_seq - seq > 0x8000) c->tx_roc++;      /* the sequence number wrapped */
    c->tx_last_seq = seq; c->tx_started = 1;
    uint64_t index = ((uint64_t)c->tx_roc << 16) | seq; uint8_t iv[16];
    if (c->aead) {
        uint8_t giv[12], tag[16]; gcm_iv_rtp(c->salt, ssrc, c->tx_roc, seq, giv);
        if (gcm(&c->gcm_ctx, &c->gcm_dir, 1, c->enc_key, c->key_len, giv, p, (size_t)h, p + h, *len - (size_t)h, p + h, tag) != 0) return -1;
        memcpy(p + *len, tag, 16); *len += 16; return 0;
    }
    packet_iv(c->salt, ssrc, index, iv);
    ctr_packet(&c->ctr_ctx, c->enc_key, c->key_len, iv, p + h, p + h, *len - (size_t)h);
    uint8_t roc[4] = { c->tx_roc >> 24, c->tx_roc >> 16, c->tx_roc >> 8, c->tx_roc }, tag[20];
    hmac_sha1(&c->mac_ctx, c->auth_key, 20, p, *len, roc, 4, tag);
    memcpy(p + *len, tag, (size_t)c->tag_len); *len += (size_t)c->tag_len;
    return 0;
}

/* RFC 3711 appendix A: the packet index from the 16-bit sequence number and the rollover counter we hold. */
typedef struct { int used; uint32_t ssrc, roc; uint16_t s_l; int started; uint64_t window; } rx_stream;

static uint32_t guess_roc(const rx_stream *s, uint16_t seq) {
    if (!s->started) return s->roc;
    if (s->s_l < 32768) return (seq - s->s_l > 32768) ? s->roc - 1 : s->roc;
    return (s->s_l - 32768 > seq) ? s->roc + 1 : s->roc;
}

int l1srtp_unprotect(l1srtp_t *c, uint8_t *p, size_t *len) {
    size_t t = (size_t)c->tag_len; if (*len < 12 + t) return -1;
    size_t n = *len - t; int h = rtp_header_len(p, n); if (h < 0) return -1;
    uint16_t seq = (uint16_t)(p[2] << 8 | p[3]); uint32_t ssrc = (uint32_t)p[8] << 24 | p[9] << 16 | p[10] << 8 | p[11];
    /* the state of this SSRC (a new one is only kept once a packet from it has authenticated) */
    rx_stream fresh = { .used = 1, .ssrc = ssrc }, *s = NULL; unsigned slot = 0;
    for (unsigned i = 0; i < 4; i++) if (c->rx[i].used && c->rx[i].ssrc == ssrc) { s = (rx_stream *)&c->rx[i]; slot = i; break; }
    int is_new = s == NULL; if (is_new) { s = &fresh; slot = c->rx_next; }
    uint32_t roc = guess_roc(s, seq); uint64_t index = ((uint64_t)roc << 16) | seq;
    uint64_t top = ((uint64_t)s->roc << 16) | s->s_l;
    if (s->started && index <= top && top - index >= 64) return -2;                              /* too old */
    if (s->started && index <= top && (s->window >> (top - index)) & 1) return -3;               /* replayed */
    if (c->aead) {
        uint8_t giv[12], tg[16]; gcm_iv_rtp(c->salt, ssrc, roc, seq, giv); memcpy(tg, p + n, 16);
        if (gcm(&c->gcm_ctx, &c->gcm_dir, 0, c->enc_key, c->key_len, giv, p, (size_t)h, p + h, n - (size_t)h, p + h, tg) != 0) return -4;
    } else {
    uint8_t rocb[4] = { roc >> 24, roc >> 16, roc >> 8, roc }, tag[20];
    hmac_sha1(&c->mac_ctx, c->auth_key, 20, p, n, rocb, 4, tag);
    if (CRYPTO_memcmp(tag, p + n, t) != 0) return -4;
    uint8_t iv[16]; packet_iv(c->salt, ssrc, index, iv);
    ctr_packet(&c->ctr_ctx, c->enc_key, c->key_len, iv, p + h, p + h, n - (size_t)h);
    }
    if (is_new) { c->rx_next = (c->rx_next + 1) % 4; }
    rx_stream *d = (rx_stream *)&c->rx[slot]; if (is_new) *d = fresh; s = d;
    if (!s->started || index > top) {                                                             /* moves the window */
        uint64_t shift = s->started ? index - top : 0;
        s->window = shift >= 64 ? 0 : s->window << shift; s->window |= 1; s->roc = roc; s->s_l = seq; s->started = 1;
    } else s->window |= 1ull << (top - index);
    *len = n; return 0;
}

/* SRTCP: the packet is encrypted after its first 8 bytes, then comes E||index (4 bytes) and the 80-bit tag over everything before it. */
int l1srtp_protect_rtcp(l1srtp_t *c, uint8_t *p, size_t *len, size_t cap) {
    if (*len < 8 || *len + 4 + (c->aead ? 16 : RTCP_TAG) > cap) return -1;
    uint32_t ssrc = (uint32_t)p[4] << 24 | p[5] << 16 | p[6] << 8 | p[7]; uint32_t index = ++c->srtcp_index & 0x7fffffffu;           /* libsrtp starts at 1 too */ uint8_t iv[16];
    if (c->aead) {                                            /* RFC 7714 9: header(8) | ciphertext | tag(16) | E||index; the header and E||index are the additional data */
        uint8_t giv[12], aad[12], tag[16]; uint32_t e = 0x80000000u | index; gcm_iv_rtcp(c->rtcp_salt, ssrc, index, giv);
        memcpy(aad, p, 8); aad[8] = e >> 24; aad[9] = e >> 16; aad[10] = e >> 8; aad[11] = (uint8_t)e;
        if (gcm(&c->rtcp_gcm_ctx, &c->rtcp_gcm_dir, 1, c->rtcp_enc_key, c->key_len, giv, aad, 12, p + 8, *len - 8, p + 8, tag) != 0) return -1;
        memcpy(p + *len, tag, 16); *len += 16; memcpy(p + *len, aad + 8, 4); *len += 4; return 0;
    }
    packet_iv(c->rtcp_salt, ssrc, index, iv);
    ctr_packet(&c->rtcp_ctr_ctx, c->rtcp_enc_key, c->key_len, iv, p + 8, p + 8, *len - 8);
    uint32_t e = 0x80000000u | index; p[*len] = e >> 24; p[*len + 1] = e >> 16; p[*len + 2] = e >> 8; p[*len + 3] = e; *len += 4;
    uint8_t tag[20]; hmac_sha1(&c->rtcp_mac_ctx, c->rtcp_auth_key, 20, p, *len, NULL, 0, tag);
    memcpy(p + *len, tag, RTCP_TAG); *len += RTCP_TAG; return 0;
}

int l1srtp_unprotect_rtcp(l1srtp_t *c, uint8_t *p, size_t *len) {
    if (c->aead) {
        if (*len < 8 + 16 + 4) return -1;
        size_t n = *len - 4; uint32_t e = (uint32_t)p[n] << 24 | p[n + 1] << 16 | p[n + 2] << 8 | p[n + 3], index = e & 0x7fffffffu;
        if (c->rx_rtcp_started) {
            if (index <= c->rx_rtcp_max && c->rx_rtcp_max - index >= 64) return -2;
            if (index <= c->rx_rtcp_max && (c->rx_rtcp_window >> (c->rx_rtcp_max - index)) & 1) return -3;
        }
        uint32_t ssrc = (uint32_t)p[4] << 24 | p[5] << 16 | p[6] << 8 | p[7]; uint8_t giv[12], aad[12], tg[16]; gcm_iv_rtcp(c->rtcp_salt, ssrc, index, giv);
        memcpy(aad, p, 8); memcpy(aad + 8, p + n, 4); memcpy(tg, p + n - 16, 16);
        size_t body = n - 16 - 8;
        if (!(e & 0x80000000u) || gcm(&c->rtcp_gcm_ctx, &c->rtcp_gcm_dir, 0, c->rtcp_enc_key, c->key_len, giv, aad, 12, p + 8, body, p + 8, tg) != 0) return -4;          /* AEAD SRTCP is always encrypted (RFC 7714 section 9) */
        if (!c->rx_rtcp_started || index > c->rx_rtcp_max) {
            uint32_t shift = c->rx_rtcp_started ? index - c->rx_rtcp_max : 0;
            c->rx_rtcp_window = shift >= 64 ? 0 : c->rx_rtcp_window << shift; c->rx_rtcp_window |= 1; c->rx_rtcp_max = index; c->rx_rtcp_started = 1;
        } else c->rx_rtcp_window |= 1ull << (c->rx_rtcp_max - index);
        *len = n - 16; return 0;
    }
    if (*len < 8 + 4 + RTCP_TAG) return -1;
    size_t n = *len - RTCP_TAG; uint8_t tag[20];
    hmac_sha1(&c->rtcp_mac_ctx, c->rtcp_auth_key, 20, p, n, NULL, 0, tag);
    if (CRYPTO_memcmp(tag, p + n, RTCP_TAG) != 0) return -4;
    uint32_t e = (uint32_t)p[n - 4] << 24 | p[n - 3] << 16 | p[n - 2] << 8 | p[n - 1], index = e & 0x7fffffffu;
    if (c->rx_rtcp_started) {                                                                      /* replay window */
        if (index <= c->rx_rtcp_max && c->rx_rtcp_max - index >= 64) return -2;
        if (index <= c->rx_rtcp_max && (c->rx_rtcp_window >> (c->rx_rtcp_max - index)) & 1) return -3;
    }
    uint32_t ssrc = (uint32_t)p[4] << 24 | p[5] << 16 | p[6] << 8 | p[7]; uint8_t iv[16];
    if (e & 0x80000000u) { packet_iv(c->rtcp_salt, ssrc, index, iv); ctr_packet(&c->rtcp_ctr_ctx, c->rtcp_enc_key, c->key_len, iv, p + 8, p + 8, n - 4 - 8); }
    if (!c->rx_rtcp_started || index > c->rx_rtcp_max) {
        uint32_t shift = c->rx_rtcp_started ? index - c->rx_rtcp_max : 0;
        c->rx_rtcp_window = shift >= 64 ? 0 : c->rx_rtcp_window << shift; c->rx_rtcp_window |= 1; c->rx_rtcp_max = index; c->rx_rtcp_started = 1;
    } else c->rx_rtcp_window |= 1ull << (c->rx_rtcp_max - index);
    *len = n - 4; return 0;
}
