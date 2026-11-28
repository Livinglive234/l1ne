/* SRTP / SRTCP (RFC 3711) with AES-CM-128 or AES-CM-256 and HMAC-SHA1 tags of 80 or 32 bits, or AEAD AES-GCM (RFC 7714) with 128 or 256-bit keys, on OpenSSL's crypto. Used by the ZRTP transport, so that
 * ZRTP has no dependency on PJSIP's SRTP module. One context protects one direction of one RTP stream. */
#ifndef L1NE_SRTP_H
#define L1NE_SRTP_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint8_t enc_key[32], salt[14], auth_key[20];             /* SRTP session keys */
    uint8_t rtcp_enc_key[32], rtcp_salt[14], rtcp_auth_key[20];
    int tag_len;                                             /* SRTP tag: 4 or 10; SRTCP always uses 10 (AEAD: the 16-byte GCM tag) */
    int key_len, aead;                                       /* 16 or 32; AES-GCM instead of AES-CM + HMAC */
    /* OpenSSL objects built once per call and reused for every packet (building them per packet was most of the cost); freed by l1srtp_free */
    void *ctr_ctx, *rtcp_ctr_ctx, *gcm_ctx, *rtcp_gcm_ctx, *mac_ctx, *rtcp_mac_ctx; int gcm_dir, rtcp_gcm_dir;
    /* sending: one stream (a new SSRC starts again with rollover counter 0) */
    uint32_t tx_ssrc, tx_roc; uint16_t tx_last_seq; int tx_started; uint32_t srtcp_index;
    /* receiving: replay state per SSRC, for up to 4 streams */
    struct { int used; uint32_t ssrc, roc; uint16_t s_l; int started; uint64_t window; } rx[4]; unsigned rx_next;
    uint32_t rx_rtcp_max; int rx_rtcp_started; uint64_t rx_rtcp_window;
} l1srtp_t;

#define L1SRTP_MAX_OVERHEAD 20                               /* bytes added to a packet: the tag (10, or 16 for GCM) and the SRTCP index (4) */

/* Derives the session keys from a master key and salt (RFC 3711 section 4.3, key derivation rate 0). */
int l1srtp_init(l1srtp_t *c, const uint8_t master_key[16], const uint8_t master_salt[14], int tag_len);
/* The general form: a 16 or 32-byte master key, a 14-byte master salt (12 for AEAD), and either an HMAC tag length (4 or 10) or aead = 1 (AES-GCM, 16-byte tag). Returns 0, or -1 for sizes it does not do. */
int l1srtp_init_ex(l1srtp_t *c, const uint8_t *master_key, int key_len, const uint8_t *master_salt, int salt_len, int tag_len, int aead);

/* Releases what l1srtp_init built and wipes the keys. Call it when the context is no longer used (and before l1srtp_init is called on a context that was used). */
void l1srtp_free(l1srtp_t *c);

/* In place; `cap` is the room in the buffer (the packet grows). Return 0 on success. */
int l1srtp_protect(l1srtp_t *c, uint8_t *pkt, size_t *len, size_t cap);
int l1srtp_unprotect(l1srtp_t *c, uint8_t *pkt, size_t *len);
int l1srtp_protect_rtcp(l1srtp_t *c, uint8_t *pkt, size_t *len, size_t cap);
int l1srtp_unprotect_rtcp(l1srtp_t *c, uint8_t *pkt, size_t *len);

/* exposed for tests */
void l1srtp_derive(const uint8_t master_key[16], const uint8_t master_salt[14], uint8_t label, uint8_t *out, size_t n);
void l1srtp_derive_ex(const uint8_t *master_key, int key_len, const uint8_t *master_salt, int salt_len, uint8_t label, uint8_t *out, size_t n);

#ifdef __cplusplus
}
#endif
#endif
