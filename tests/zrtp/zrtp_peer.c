/* A media peer that speaks ZRTP, for the mock PBX: listens on a UDP port (the one the mock PBX puts in its SDP), runs this repo's ZRTP engine, and
 * prints what happened so a test can check it. When the keys are agreed it sends SRTP of its own and counts the SRTP it receives and can read.
 * usage: zrtp_peer [port]   (default 40000) */
#include "../../native/zrtp/l1srtp.h"
#include "../../native/zrtp/zrtp.h"

#include <arpa/inet.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include <math.h>
/* G.711 mu-law of one 16-bit sample */
static uint8_t ulaw(int16_t pcm) {
    int s = pcm < 0 ? 0x80 : 0, v = pcm < 0 ? -pcm : pcm; if (v > 32635) v = 32635; v += 0x84;
    int e = 7; for (int m = 0x4000; (v & m) == 0 && e > 0; m >>= 1) e--;
    return (uint8_t)~(s | (e << 4) | ((v >> (e + 3)) & 0x0f));
}
static int sock; static struct sockaddr_in remote; static int have_remote;
static l1srtp_t rx, tx; static int have_rx, have_tx;

static void out(void *u, const uint8_t *p, size_t n) { (void)u; if (have_remote) sendto(sock, p, n, 0, (struct sockaddr *)&remote, sizeof remote); }
/* a small in-memory cache, so a second call from the same phone is recognized (key continuity), as a real phone would */
static struct { uint8_t zid[12]; zrtp_cache_entry e; int used; } cache[8];
static int cache_load(void *u, const uint8_t zid[12], zrtp_cache_entry *e) { (void)u; for (int i = 0; i < 8; i++) if (cache[i].used && !memcmp(cache[i].zid, zid, 12)) { *e = cache[i].e; return 1; } return 0; }
static void cache_store(void *u, const uint8_t zid[12], const zrtp_cache_entry *e) {
    (void)u; int k = -1; for (int i = 0; i < 8; i++) if (cache[i].used && !memcmp(cache[i].zid, zid, 12)) k = i;
    for (int i = 0; i < 8 && k < 0; i++) if (!cache[i].used) k = i; if (k < 0) k = 0;
    memcpy(cache[k].zid, zid, 12); cache[k].e = *e; cache[k].used = 1;
}
static void keys_rx(void *u, const zrtp_keys *k) { (void)u; l1srtp_init_ex(&rx, k->rx.key, k->key_len, k->rx.salt, k->salt_len, k->tag_len, k->aead); have_rx = 1; }
static void secure(void *u, const zrtp_keys *k) { (void)u; l1srtp_init_ex(&tx, k->tx.key, k->key_len, k->tx.salt, k->salt_len, k->tag_len, k->aead); have_tx = 1; printf("zrtp-peer: secure\n"); fflush(stdout); }
static zrtp_t *zg;        /* the engine of the current call, to report what it agreed */
static void sas(void *u, const char *s, int known, int mismatch, int verified) { (void)u; printf("zrtp-peer: sas %s known=%d mismatch=%d verified=%d\n", s, known, mismatch, verified); if (zg) printf("zrtp-peer: algorithms %s %s %.4s\n", zrtp_key_agreement(zg), zrtp_hash(zg), zrtp_sas_type(zg)); fflush(stdout); }
static int cleared_now;
static void cleared_cb(void *u, int by_us) { (void)u; have_tx = have_rx = 0; cleared_now = 1; printf("zrtp-peer: cleared by_us=%d\n", by_us); fflush(stdout); }
static void failed(void *u, zrtp_failure w, int code) { (void)u; printf("zrtp-peer: failed %d code %x\n", w, code); fflush(stdout); }

/* "plain" mode (a peer with no ZRTP): answers whoever sends it RTP with an 880 Hz tone in the clear, so you can hear that such a call goes on */
static int plain_peer(int port) {
    int sk = socket(AF_INET, SOCK_DGRAM, 0); int one = 1; setsockopt(sk, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons((uint16_t)port), .sin_addr.s_addr = htonl(INADDR_ANY) };
    if (bind(sk, (struct sockaddr *)&a, sizeof a) != 0) { perror("bind"); return 1; }
    struct sockaddr_in to; int have = 0, seq = 0, phase = 0, got = 0; uint32_t ts = 0; struct timespec last = {0, 0};
    for (;;) {
        struct pollfd p = { sk, POLLIN, 0 };
        if (poll(&p, 1, 20) > 0) {
            uint8_t buf[1600]; struct sockaddr_in from; socklen_t fl = sizeof from; ssize_t n = recvfrom(sk, buf, sizeof buf, 0, (struct sockaddr *)&from, &fl);
            if (n > 0) {
                if (!have || from.sin_port != to.sin_port) { to = from; have = 1; seq = 0; got = 0; printf("zrtp-peer: plain peer: a caller is sending media\n"); fflush(stdout); }
                if (zrtp_is_zrtp(buf, (size_t)n)) { if (got++ == 0) { printf("zrtp-peer: plain peer: got a ZRTP Hello and ignored it (no ZRTP here)\n"); fflush(stdout); } }
            }
        }
        struct timespec nowt; clock_gettime(CLOCK_MONOTONIC, &nowt);
        if (have && (nowt.tv_sec - last.tv_sec) * 1000 + (nowt.tv_nsec - last.tv_nsec) / 1000000 >= 20) {
            uint8_t pkt[172]; pkt[0] = 0x80; pkt[1] = 0; pkt[2] = seq >> 8; pkt[3] = (uint8_t)seq; seq++;
            pkt[4] = ts >> 24; pkt[5] = ts >> 16; pkt[6] = ts >> 8; pkt[7] = (uint8_t)ts; ts += 160; pkt[8] = 0x71; pkt[9] = 0x71; pkt[10] = 0x71; pkt[11] = 0x71;
            for (int i = 0; i < 160; i++) pkt[12 + i] = ulaw((int16_t)(6000 * sin(2 * 3.14159265 * 880 * phase++ / 8000.0)));
            if (phase > 80000) phase = 0;
            sendto(sk, pkt, sizeof pkt, 0, (struct sockaddr *)&to, sizeof to); last = nowt;
        }
    }
}

/* "asterisk" mode: behaves like Asterisk's bridge between two phones. Every RTP packet from the caller is passed on to the real peer (argv[3], default port 40000) with a new SSRC and
 * sequence number, and the same back, which is what a back-to-back media relay does; anything that is not RTP version 2 (ZRTP's Hello and the rest) is dropped, as Asterisk's RTP engine
 * does. So ZRTP cannot agree keys through it, and SRTP could not be checked end to end either (the header is rewritten). */
static int asterisk_relay(int port, int peer_port) {
    int a = socket(AF_INET, SOCK_DGRAM, 0), b = socket(AF_INET, SOCK_DGRAM, 0); int one = 1; setsockopt(a, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in la = { .sin_family = AF_INET, .sin_port = htons((uint16_t)port), .sin_addr.s_addr = htonl(INADDR_ANY) };
    if (bind(a, (struct sockaddr *)&la, sizeof la) != 0) { perror("bind"); return 1; }
    struct sockaddr_in peer = { .sin_family = AF_INET, .sin_port = htons((uint16_t)peer_port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) }, caller; int have = 0, dropped = 0, fwd = 0; uint16_t seq_a = 0, seq_b = 0;
    for (;;) {
        struct pollfd p[2] = { { a, POLLIN, 0 }, { b, POLLIN, 0 } }; if (poll(p, 2, 100) <= 0) continue;
        for (int k = 0; k < 2; k++) if (p[k].revents & POLLIN) {
            uint8_t buf[1600]; struct sockaddr_in from; socklen_t fl = sizeof from; ssize_t n = recvfrom(k ? b : a, buf, sizeof buf, 0, (struct sockaddr *)&from, &fl); if (n <= 0) continue;
            if (k == 0) { if (!have || from.sin_port != caller.sin_port) { dropped = 0; fwd = 0; } caller = from; have = 1; }       /* a new caller starts the counts again */
            if (n < 12 || (buf[0] & 0xC0) != 0x80) { if (dropped++ < 3) { printf("asterisk-bridge: dropped a packet that is not RTP (first byte %02x, %zd bytes)\n", buf[0], n); fflush(stdout); } continue; }
            uint16_t s = k == 0 ? seq_a++ : seq_b++; buf[2] = s >> 8; buf[3] = (uint8_t)s; buf[8] = 0x41; buf[9] = 0x53; buf[10] = 0x54; buf[11] = k == 0 ? 0x41 : 0x42;       /* new SSRC and sequence: what a bridge does */
            if (k == 0) sendto(b, buf, (size_t)n, 0, (struct sockaddr *)&peer, sizeof peer); else if (have) sendto(a, buf, (size_t)n, 0, (struct sockaddr *)&caller, sizeof caller);
            if (fwd++ == 0) { printf("asterisk-bridge: relaying RTP (rewriting SSRC and sequence)\n"); fflush(stdout); }
        }
    }
}

int main(int argc, char **argv) {
    int port = argc > 1 ? atoi(argv[1]) : 40000;
    if (argc > 2 && !strcmp(argv[2], "plain")) return plain_peer(port);
    if (argc > 2 && !strcmp(argv[2], "asterisk")) return asterisk_relay(port, argc > 3 ? atoi(argv[3]) : 40000);
    sock = socket(AF_INET, SOCK_DGRAM, 0); int one = 1; setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons((uint16_t)port), .sin_addr.s_addr = htonl(INADDR_ANY) };
    if (bind(sock, (struct sockaddr *)&a, sizeof a) != 0) { perror("bind"); return 1; }
    uint8_t zid[12]; srand((unsigned)getpid()); for (int i = 0; i < 12; i++) zid[i] = (uint8_t)rand();
    zrtp_callbacks cb = { .send = out, .keys_rx = keys_rx, .secure = secure, .sas = sas, .failed = failed, .cleared = cleared_cb, .cache_load = cache_load, .cache_store = cache_store };
    zrtp_t *z = zrtp_new_ex(&cb, zid, 0x70707070u, ZRTP_ALLOW_CLEAR); zg = z;
    int started = 0, seq = 0, got = 0; uint32_t ts = 0;          /* a new caller (another source port) starts a new session */
    for (;;) {
        struct pollfd p = { sock, POLLIN, 0 }; int ms = zrtp_poll(z); if (ms < 0 || ms > 20) ms = 20;
        if (poll(&p, 1, ms) > 0) {
            uint8_t buf[1600]; struct sockaddr_in from; socklen_t fl = sizeof from;
            ssize_t n = recvfrom(sock, buf, sizeof buf, 0, (struct sockaddr *)&from, &fl);
            if (n > 0) {
                if (!have_remote || from.sin_port != remote.sin_port) {
                    if (have_remote) { zrtp_free(z); z = zrtp_new_ex(&cb, zid, 0x70707070u, ZRTP_ALLOW_CLEAR); zg = z; started = 0; seq = 0; got = 0; have_rx = have_tx = 0; cleared_now = 0; }
                    remote = from; have_remote = 1; printf("zrtp-peer: a caller is sending media (first byte %02x, %zd bytes)\n", buf[0], n); fflush(stdout);
                }
                if (!started) { started = 1; zrtp_start(z); }
                if (zrtp_is_zrtp(buf, (size_t)n)) zrtp_recv(z, buf, (size_t)n);
                else if (cleared_now) { static int cn; if (cn++ == 0) { printf("zrtp-peer: clear media after GoClear\n"); fflush(stdout); } }
                else if (!have_rx) { static int clear_n; if (clear_n++ < 2) { printf("zrtp-peer: media in the clear before keys: %zd bytes\n", n); fflush(stdout); } }
                else if (have_rx && !(buf[0] == 0x80 && n > 0 && (buf[1] & 0x7f) >= 72 && (buf[1] & 0x7f) <= 76)) {      /* RTP; RTCP is not looked at */
                    size_t len = (size_t)n;
                    int rc = l1srtp_unprotect(&rx, buf, &len);
                    static int shown; if (rc != 0 && shown++ < 3) { printf("zrtp-peer: could not read an SRTP packet (%d), %zd bytes\n", rc, n); fflush(stdout); }
                    if (rc == 0) { zrtp_srtp_seen(z); if (++got % 25 == 1) { printf("zrtp-peer: srtp-rx %d\n", got); fflush(stdout); } }
                }
            }
        }
        if (access("/tmp/l1ne-peer-goclear", F_OK) == 0) { unlink("/tmp/l1ne-peer-goclear"); printf("zrtp-peer: asking to go clear: %d\n", zrtp_go_clear(z)); fflush(stdout); }
        zrtp_poll(z);
        static struct timespec last; struct timespec nowt; clock_gettime(CLOCK_MONOTONIC, &nowt);
        if ((have_tx || cleared_now) && have_remote && (nowt.tv_sec - last.tv_sec) * 1000 + (nowt.tv_nsec - last.tv_nsec) / 1000000 >= 20) {        /* 20 ms of tone */
            uint8_t pkt[200]; memset(pkt, 0xff, sizeof pkt); static int phase;
            for (int i = 0; i < 160; i++) pkt[12 + i] = ulaw((int16_t)(6000 * sin(2 * 3.14159265 * 440 * phase++ / 8000.0)));       /* a 440 Hz tone: what you hear when SRTP works */
            if (phase > 80000) phase = 0; pkt[0] = 0x80; pkt[1] = 0; pkt[2] = seq >> 8; pkt[3] = (uint8_t)seq; seq++;
            pkt[4] = ts >> 24; pkt[5] = ts >> 16; pkt[6] = ts >> 8; pkt[7] = (uint8_t)ts; ts += 160; pkt[8] = 0x70; pkt[9] = 0x70; pkt[10] = 0x70; pkt[11] = 0x70;
            size_t len = 12 + 160; if (cleared_now) sendto(sock, pkt, len, 0, (struct sockaddr *)&remote, sizeof remote); else if (l1srtp_protect(&tx, pkt, &len, sizeof pkt) == 0) sendto(sock, pkt, len, 0, (struct sockaddr *)&remote, sizeof remote);
            last = nowt;
        }
    }
}
