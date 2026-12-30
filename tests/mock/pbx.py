#!/usr/bin/env python3
"""A scriptable fake PBX for testing L1ne's real SIP engine without a real server. Plain SIP over TCP and UDP (no TLS, so no
certificates) plus a STUN server, all on one host. What it does depends on who registers or what is dialled, so one running
instance covers every scenario:

  REGISTER   7100 / 7101 / ... any extension: digest login, password "secret" (a wrong password gets 403)
             7104: 404 (unknown extension)   7105: 503 (server down)   7106: never answers
  INVITE     1001 answers (200 OK, SDP: first offered codec, SRTP echoed if offered)   1002: 486 Busy   1003: 183 early media, then 200
             1004: rings (180) forever   1005: 404   1006: 603 Decline   1007: answers with media on port 40001: a peer with no ZRTP that plays a higher tone in the clear (when --zrtp-peer is given)
             1010: answers with Opus (every other extension answers with a codec that is not Opus, as a PBX without Opus does)
             1011: takes video (H.264) and bounces the phone's own picture back; other extensions refuse video
  1008: Asterisk-style bridge: answers with media on port 40003, a relay that rewrites RTP headers and drops anything that is not RTP (ZRTP), like Asterisk bridging two phones
             1009: Asterisk with direct media: the same, then re-INVITEs the phone to the ZRTP peer (port 40000) a moment after answering, as direct_media=yes does
             anything else: answered like 1001; its media goes to port 40000, where --zrtp-peer (tests/zrtp/zrtp_peer.c) speaks ZRTP when it is started
             re-INVITE (hold/resume) is answered and logged with its direction; BYE, REFER (with progress reports; a transfer to 7404 fails), INFO, CANCEL, MESSAGE, SUBSCRIBE are answered
  SUBSCRIBE  message-summary: 200, then a NOTIFY with 3 new voicemails
             presence: 200, then a NOTIFY with the extension's status (available until GET /presence says otherwise); expires 0 ends it with a final NOTIFY
  STUN       UDP binding requests are answered and logged

A tiny HTTP control port lets a test see and steer it:
  GET /log            everything the server saw, one line each
  GET /clear          forget the log
  GET /presence?user=1001&state=busy      set an extension's status (available, busy, ringing, away, offline) and tell everyone watching it
  /relay/v1/...                  a push relay as relay/l1ne_relay.py answers (register, update, delete, wake; every call is logged as "RELAY ..."); GET /relay-forget makes it lose every record
  GET /dns?ip=10.0.2.2           the address the DNS server answers for pbx.mock-srv.test and mock-a.test
  GET /invite?reorder=1            ring the phone with m=application ahead of the audio
  GET /peer-goclear              make the ZRTP peer (port 40000) ask to switch its call to unencrypted (GoClear)
  GET /invite?user=7100          (add &video=1 to offer video) ring the registered phone (an incoming call); add &autoanswer=1 for an intercom call that asks to be answered by itself
  GET /text?user=7100&text=hi    send the registered phone a text message

  DNS        UDP, on --dns-port (5354): SRV records for mock-srv.test (_sip._tcp / _sip._udp / _sips._tcp -> pbx.mock-srv.test, port 5060) and A records for pbx.mock-srv.test and mock-a.test
             (mock-a.test has no SRV records, to show the fall back to the address). The address answered is set with GET /dns?ip=...  (default 127.0.0.1)

usage: pbx.py [--host 0.0.0.0] [--sip-port 5060] [--stun-port 3478] [--http-port 8099] [--zrtp-peer /path/to/zrtp_peer]
"""
import argparse, asyncio, hashlib, json, re, struct, time, uuid
from urllib.parse import urlparse, parse_qs

ap = argparse.ArgumentParser()
ap.add_argument("--host", default="0.0.0.0"); ap.add_argument("--sip-port", type=int, default=5060)
ap.add_argument("--stun-port", type=int, default=3478); ap.add_argument("--http-port", type=int, default=8099); ap.add_argument("--zrtp-peer", default=""); ap.add_argument("--dns-port", type=int, default=5354)
args = ap.parse_args()

LOG = []
def log(*a):
    LOG.append(" ".join(str(x) for x in a)); print(time.strftime("%H:%M:%S"), *a, flush=True)

PASSWORD = "secret"; REALM = "mockpbx"
COMPACT = {"v": "via", "f": "from", "t": "to", "i": "call-id", "m": "contact", "l": "content-length", "c": "content-type", "k": "supported", "r": "refer-to", "b": "referred-by"}
registered = {}        # user -> (contact uri, send function)
dialogs = {}           # call-id -> dict
TAG = uuid.uuid4().hex[:8]
FIXED_KEY = "WVNfX19zZWNyZXRfa2V5X21vY2tfdGVzdF9rZXk0"        # 30 bytes, for AES_CM_128_HMAC_SHA1_80

def parse(msg):
    head, _, body = msg.partition("\r\n\r\n"); lines = head.split("\r\n"); hs = {}; vias = []
    for l in lines[1:]:
        if ":" not in l: continue
        k, v = l.split(":", 1); k = COMPACT.get(k.strip().lower(), k.strip().lower()); v = v.strip()
        if k == "via": vias.append(v)
        else: hs.setdefault(k, v)
    return lines[0], hs, vias, body

def reply(code, reason, hs, vias, extra=(), body=""):
    to = hs["to"] + (";tag=" + TAG if "tag=" not in hs["to"] and code > 100 else "")
    lines = [f"SIP/2.0 {code} {reason}"] + ["Via: " + v for v in vias] + ["From: " + hs["from"], "To: " + to, "Call-ID: " + hs["call-id"], "CSeq: " + hs["cseq"]]
    lines += list(extra)
    if body: lines.append("Content-Type: application/sdp")
    lines.append(f"Content-Length: {len(body.encode())}")
    return "\r\n".join(lines) + "\r\n\r\n" + body

def uri_of(h):
    m = re.search(r"<([^>]+)>", h); return m.group(1) if m else h.split(";")[0].strip()
def user_of(uri):
    m = re.search(r"sips?:([^@;>]+)", uri); return m.group(1) if m else ""
def contact(host, proto="tcp"): return f"Contact: <sip:pbx@{host}:{args.sip_port};transport={proto}>"

# the media peers that --zrtp-peer starts: extension -> (port, mode); every other extension reaches the ZRTP peer on 40000
PEERS = {"1007": (40001, "plain"), "1008": (40003, "asterisk"), "1009": (40003, "asterisk")}
def mport(callee): return PEERS.get(callee, (40000, ""))[0]

def sdp_answer(offer, host, port=40000, opus=False):
    m = re.search(r"^m=audio (\d+) (\S+) (.*)$", offer, re.M)
    proto = m.group(2) if m else "RTP/AVP"; fmts = m.group(3).split() if m else ["0"]
    isopus = lambda f: re.search(rf"^a=rtpmap:{f} opus/", offer, re.M | re.I) is not None
    pick = [f for f in fmts if isopus(f)] if opus else [f for f in fmts if not isopus(f)]       # a PBX without Opus answers with another codec; 1010 answers with Opus
    fmts = pick or fmts
    fmt = fmts[0]; rtpmap = re.search(rf"^a=rtpmap:{fmt} (\S+)", offer, re.M)
    if fmt == "101" and len(fmts) > 1: fmt = fmts[1]; rtpmap = re.search(rf"^a=rtpmap:{fmt} (\S+)", offer, re.M)
    d = "sendrecv"
    if re.search(r"^a=sendonly", offer, re.M): d = "recvonly"
    elif re.search(r"^a=inactive", offer, re.M): d = "inactive"
    s = f"v=0\r\no=- 1 1 IN IP4 {host}\r\ns=mock\r\nc=IN IP4 {host}\r\nt=0 0\r\nm=audio {port} {proto} {fmt}\r\n"
    if rtpmap: s += f"a=rtpmap:{fmt} {rtpmap.group(1)}\r\n"
    c = re.search(r"^a=crypto:(\d+) (\S+) inline", offer, re.M)
    if "SAVP" in proto and c: s += f"a=crypto:{c.group(1)} {c.group(2)} inline:{FIXED_KEY}\r\n"
    return s + f"a={d}\r\n"

def video_answer(offer, extension):
    """The video part of an answer: nothing when the offer has no video; 1011 takes H.264 and bounces the phone's own stream back to it; anyone else refuses (port 0)."""
    m = re.search(r"^m=video (\d+) (\S+) (.*)$", offer, re.M)
    if not m: return ""
    proto, fmts = m.group(2), m.group(3).split(); part = offer[m.start():]
    h264 = next((f for f in fmts if re.search(rf"^a=rtpmap:{f} H264/", part, re.M | re.I)), None)
    if extension != "1011" or not h264: return f"m=video 0 {proto} {fmts[0]}\r\n"
    s = f"m=video {VIDEO_PORT} {proto} {h264}\r\n"
    for l in part.splitlines():
        if l.startswith((f"a=rtpmap:{h264} ", f"a=fmtp:{h264} ")): s += l + "\r\n"
    c = re.search(r"^a=crypto:(\d+) (\S+) inline", part, re.M)
    if "SAVP" in proto and c: s += f"a=crypto:{c.group(1)} {c.group(2)} inline:{FIXED_KEY}\r\n"
    return s + "a=sendrecv\r\n"

VIDEO_PORT = 40010
class VideoEcho(asyncio.DatagramProtocol):
    """Sends the phone's video back to it under another SSRC (its own would read as a loop). Plain RTP only: SRTP would need the key."""
    def connection_made(self, t): self.t = t; self.seen = 0
    def datagram_received(self, data, addr):
        if len(data) < 12 or data[0] >> 6 != 2 or 200 <= data[1] <= 206: return      # RTCP and anything else is dropped
        self.seen += 1
        if self.seen == 1: log("VIDEO first packet from the phone")
        self.t.sendto(data[:8] + bytes(b ^ 0x5A for b in data[8:12]) + data[12:], addr)

def media_summary(body):
    out = []
    for l in body.splitlines():
        if l.startswith("m=") or l.startswith("a=rtpmap") or l.startswith("a=crypto") or l.startswith("a=zrtp-hash") or l.startswith("a=fingerprint") or l.startswith("a=candidate") or l.startswith("a=ice") or l in ("a=sendonly", "a=recvonly", "a=inactive", "a=sendrecv"):
            out.append(re.sub(r"inline:\S+", "inline:<key>", l))
    return " | ".join(out)

def digest_ok(auth, method, user):
    f = dict(re.findall(r'(\w+)="?([^",]*)"?', auth))
    ha1 = hashlib.md5(f"{user}:{REALM}:{PASSWORD}".encode()).hexdigest(); ha2 = hashlib.md5(f"{method}:{f.get('uri','')}".encode()).hexdigest()
    if f.get("qop"): want = hashlib.md5(f"{ha1}:{f.get('nonce')}:{f.get('nc')}:{f.get('cnonce')}:{f['qop']}:{ha2}".encode()).hexdigest()
    else: want = hashlib.md5(f"{ha1}:{f.get('nonce')}:{ha2}".encode()).hexdigest()
    return f.get("response") == want

async def process(text, send, host, proto):
    """Handles one SIP message; send(text) writes to the same peer."""
    start, hs, vias, body = parse(text)
    if start.startswith("SIP/2.0"):
        log("response from phone:", start, "|", media_summary(body) if body else "")
        if "INVITE" in hs.get("cseq", "") and start.split()[1] == "200":
            d = dialogs.get(hs["call-id"])
            if d and d.get("ours"):
                ack = (f"ACK {uri_of(hs.get('contact', d['target']))} SIP/2.0\r\nVia: SIP/2.0/{proto.upper()} {host}:{args.sip_port};branch=z9hG4bK-{uuid.uuid4().hex[:10]}\r\n"
                       f"Max-Forwards: 70\r\nFrom: {d['from']}\r\nTo: {hs['to']}\r\nCall-ID: {hs['call-id']}\r\nCSeq: {hs['cseq'].split()[0]} ACK\r\nContent-Length: 0\r\n\r\n")
                await send(ack); log("-> ACK to phone")
        return
    if len(start.split()) < 2: return           # a bare CRLF keep-alive from the phone, not a request
    method, ruri = start.split()[0], start.split()[1]
    m_host = re.search(r"sips?:(?:[^@/;>]*@)?([^:;>/]+)", ruri)
    if m_host and re.match(r"[\d.]+$|[A-Za-z]", m_host.group(1)): host = m_host.group(1)       # advertise the address the phone dialled (the socket's own address is 127.0.0.1 behind the emulator's NAT)
    log("<-", method, ruri[:60], f"({proto})")
    if method == "REGISTER":
        user = user_of(hs["to"]); auth = hs.get("authorization")
        if user == "7104": log("REGISTER", user, "-> 404"); await send(reply(404, "Not Found", hs, vias)); return
        if user == "7105": log("REGISTER", user, "-> 503"); await send(reply(503, "Service Unavailable", hs, vias)); return
        if user == "7106": log("REGISTER", user, "-> (no answer)"); return
        if not auth:
            nonce = uuid.uuid4().hex; log("REGISTER", user, "-> 401 challenge")
            await send(reply(401, "Unauthorized", hs, vias, [f'WWW-Authenticate: Digest realm="{REALM}", nonce="{nonce}", algorithm=MD5']))
        elif digest_ok(auth, "REGISTER", user):
            exp = re.search(r"expires=(\d+)", hs.get("contact", "")); e = exp.group(1) if exp else hs.get("expires", "3600")
            registered[user] = (uri_of(hs["contact"]), send, host)
            log("REGISTER", user, "-> 200 OK", f"expires={e}", f"via={proto}"); await send(reply(200, "OK", hs, vias, [f"Contact: {hs['contact']}", "Expires: " + e]))
        else:
            log("REGISTER", user, "-> 403 bad password"); await send(reply(403, "Forbidden", hs, vias))
    elif method == "OPTIONS": await send(reply(200, "OK", hs, vias))
    elif method == "INVITE":
        callee = user_of(ruri); cid = hs["call-id"]; first = cid not in dialogs
        ans = sdp_answer(body, host, mport(callee), callee == "1010") + video_answer(body, callee if first else dialogs[cid]["callee"])   # a re-INVITE is sent to the contact, not the number          # what this extension answers with (the same for every answer in the call)
        if not first:   # re-INVITE: hold or resume
            offer_dir = next((x for x in ("sendonly", "inactive", "recvonly", "sendrecv") if f"a={x}" in body), "sendrecv")
            log("re-INVITE", f"dir={offer_dir}", "(hold)" if offer_dir in ("sendonly", "inactive") else "(resume)")
            await send(reply(200, "OK", hs, vias, [contact(host, proto)], ans)); return
        dialogs[cid] = {"callee": callee, "target": ruri}
        async def add_video(offer=body, c=hs.get("contact", ""), frm=hs["to"] + ";tag=" + TAG, to=hs["from"], call=cid, h=host):          # GET /addvideo: the other side asks for video
            sd = sdp_answer(offer, h, mport(callee)) + f"m=video {VIDEO_PORT} RTP/AVP 97\r\na=rtpmap:97 H264/90000\r\na=fmtp:97 profile-level-id=42e01e;packetization-mode=1\r\na=sendrecv\r\n"
            dialogs[call] = {"callee": callee, "ours": True, "target": uri_of(c), "from": frm}
            await send(f"INVITE {uri_of(c)} SIP/2.0\r\nVia: SIP/2.0/{proto.upper()} {h}:{args.sip_port};branch=z9hG4bK-{uuid.uuid4().hex[:10]}\r\nMax-Forwards: 70\r\nFrom: {frm}\r\nTo: {to}\r\n"
                       f"Call-ID: {call}\r\nCSeq: 7002 INVITE\r\n{contact(h, proto)}\r\nContent-Type: application/sdp\r\nContent-Length: {len(sd.encode())}\r\n\r\n" + sd)
            log("-> re-INVITE adding video")
        ADD_VIDEO[:] = [add_video]
        log("INVITE", callee, "|", media_summary(body))
        for l in body.splitlines():
            if l.startswith("c=IN IP4"): log("   offer connection", l)
        await send(reply(100, "Trying", hs, vias))
        if callee == "1002": log("-> 486 Busy"); await send(reply(486, "Busy Here", hs, vias))
        elif callee == "1005": log("-> 404"); await send(reply(404, "Not Found", hs, vias))
        elif callee == "1006": log("-> 603 Decline"); await send(reply(603, "Decline", hs, vias))
        elif callee == "1004": log("-> 180 (ringing forever)"); await send(reply(180, "Ringing", hs, vias, [contact(host, proto)]))
        elif callee == "1003":
            log("-> 183 early media"); await send(reply(183, "Session Progress", hs, vias, [contact(host, proto)], ans))
            await asyncio.sleep(1.2); log("-> 200 OK (after early media)"); await send(reply(200, "OK", hs, vias, [contact(host, proto)], ans))
        else:
            await send(reply(180, "Ringing", hs, vias, [contact(host, proto)])); await asyncio.sleep(0.4)
            log("-> 200 OK"); await send(reply(200, "OK", hs, vias, [contact(host, proto)], ans))
            if callee == "1009":          # direct media: once answered, tell the phone to send to the other phone itself
                async def direct(offer=body, c=hs.get("contact", ""), frm=hs["to"] + ";tag=" + TAG, to=hs["from"], call=cid, h=host):
                    await asyncio.sleep(1.5); log("-> re-INVITE to phone (direct media: media now goes to the other phone)")
                    dialogs[call] = {"callee": "1009", "ours": True, "target": uri_of(c), "from": frm}
                    sd = sdp_answer(offer, h, 40000)
                    await send(f"INVITE {uri_of(c)} SIP/2.0\r\nVia: SIP/2.0/{proto.upper()} {h}:{args.sip_port};branch=z9hG4bK-{uuid.uuid4().hex[:10]}\r\nMax-Forwards: 70\r\nFrom: {frm}\r\nTo: {to}\r\n"
                               f"Call-ID: {call}\r\nCSeq: 7001 INVITE\r\n{contact(h, proto)}\r\nContent-Type: application/sdp\r\nContent-Length: {len(sd.encode())}\r\n\r\n" + sd)
                asyncio.create_task(direct())
    elif method == "ACK": log("ACK")
    elif method == "BYE": log("BYE"); dialogs.pop(hs["call-id"], None); await send(reply(200, "OK", hs, vias))
    elif method == "CANCEL": log("CANCEL"); await send(reply(200, "OK", hs, vias))
    elif method == "INFO": log("INFO", body.strip().replace("\r\n", " ")); await send(reply(200, "OK", hs, vias))
    elif method == "REFER":
        target = hs.get("refer-to") or ""
        log("REFER Refer-To:", target); await send(reply(202, "Accepted", hs, vias, [contact(host, proto)]))
        # progress reports as the transfer goes: "100 Trying", then the result (a transfer to 7404 fails with 404)
        async def notify(cseq, frag, state):
            await send(f"NOTIFY {uri_of(hs['contact'])} SIP/2.0\r\nVia: SIP/2.0/{proto.upper()} {host}:{args.sip_port};branch=z9hG4bK-{uuid.uuid4().hex[:10]}\r\nMax-Forwards: 70\r\n"
                       f"From: {hs['to']};tag={TAG}\r\nTo: {hs['from']}\r\nCall-ID: {hs['call-id']}\r\nCSeq: {cseq} NOTIFY\r\nEvent: refer\r\nSubscription-State: {state}\r\n"
                       f"Content-Type: message/sipfrag\r\nContent-Length: {len(frag)}\r\n\r\n{frag}")
        await notify(1, "SIP/2.0 100 Trying\r\n", "active;expires=60")
        await asyncio.sleep(0.3)
        await notify(2, "SIP/2.0 404 Not Found\r\n" if "7404" in target else "SIP/2.0 200 OK\r\n", "terminated;reason=noresource")
    elif method == "MESSAGE":
        log("MESSAGE from phone:", user_of(hs["from"]), "->", user_of(ruri), "|", body.strip()); await send(reply(200, "OK", hs, vias))
    elif method == "SUBSCRIBE" and hs.get("event", "").startswith("presence"):
        who = user_of(hs["to"]); exp = hs.get("expires", "3600"); log("SUBSCRIBE presence", who, f"expires={exp}")
        await send(reply(200, "OK", hs, vias, [contact(host, proto), "Expires: " + exp]))
        sub = {"send": send, "contact": uri_of(hs["contact"]), "from": hs["from"], "to": hs["to"] + (";tag=" + TAG if "tag=" not in hs["to"] else ""), "call": hs["call-id"], "cseq": 0, "proto": proto, "host": host, "who": who}
        if exp == "0":
            await presence_notify(sub, terminated=True)
            PRESENCE_SUBS[:] = [x for x in PRESENCE_SUBS if x["call"] != sub["call"]]
        else:
            PRESENCE_SUBS[:] = [x for x in PRESENCE_SUBS if x["call"] != sub["call"]] + [sub]
            await asyncio.sleep(0.2); await presence_notify(sub)
    elif method == "SUBSCRIBE":
        log("SUBSCRIBE", hs.get("event")); await send(reply(200, "OK", hs, vias, [contact(host, proto), "Expires: " + hs.get("expires", "3600")]))
        summary = "Messages-Waiting: yes\r\nVoice-Message: 3/1 (0/0)\r\n"
        await asyncio.sleep(0.3)
        await send(f"NOTIFY {uri_of(hs['contact'])} SIP/2.0\r\nVia: SIP/2.0/{proto.upper()} {host}:{args.sip_port};branch=z9hG4bK-{uuid.uuid4().hex[:10]};rport\r\nMax-Forwards: 70\r\n"
                   f"From: {hs['to']};tag={TAG}\r\nTo: {hs['from']}\r\nCall-ID: {hs['call-id']}\r\nCSeq: 1 NOTIFY\r\n{contact(host, proto)}\r\nEvent: message-summary\r\nSubscription-State: active;expires=3600\r\n"
                   f"Content-Type: application/simple-message-summary\r\nContent-Length: {len(summary)}\r\n\r\n{summary}")
        log("-> NOTIFY message-summary 3 new")
    else: await send(reply(200, "OK", hs, vias))

# ---------- transports ----------
async def tcp_client(reader, writer):
    peer = writer.get_extra_info("peername"); host = writer.get_extra_info("sockname")[0]; buf = b""
    async def send(t): writer.write(t.encode()); await writer.drain()
    try:
        while True:
            data = await reader.read(65536)
            if not data: break
            buf += data
            while True:
                i = buf.find(b"\r\n\r\n")
                if i < 0: break
                m = re.search(rb"(?im)^(?:content-length|l)\s*:\s*(\d+)", buf[:i]); n = int(m.group(1)) if m else 0
                if len(buf) < i + 4 + n: break
                msg, buf = buf[:i + 4 + n].decode(errors="replace"), buf[i + 4 + n:]
                asyncio.create_task(process(msg, send, host, "tcp"))
    except ConnectionError: pass
    finally: writer.close()

class UdpSip(asyncio.DatagramProtocol):
    def connection_made(self, t): self.t = t
    def datagram_received(self, data, addr):
        text = data.decode(errors="replace")
        if not text.strip(): return
        async def send(s): self.t.sendto(s.encode(), addr)
        asyncio.create_task(process(text, send, addr[0] and local_ip_for(addr[0]), "udp"))

def local_ip_for(remote):
    import socket
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try: s.connect((remote, 9)); return s.getsockname()[0]
    finally: s.close()

class Stun(asyncio.DatagramProtocol):
    def connection_made(self, t): self.t = t
    def datagram_received(self, data, addr):
        if len(data) < 20: return
        mtype, mlen, cookie = struct.unpack("!HHI", data[:8]); txid = data[8:20]
        if mtype != 0x0001: return
        log("STUN binding request from", addr[0]); port = addr[1] ^ (cookie >> 16)
        ip = struct.unpack("!I", bytes(int(x) for x in addr[0].split(".")))[0] ^ cookie
        attr = struct.pack("!HHBBHI", 0x0020, 8, 0, 1, port, ip)
        self.t.sendto(struct.pack("!HHI", 0x0101, len(attr), cookie) + txid + attr, addr)

# ---------- control (HTTP) ----------
# a push relay (what relay/l1ne_relay.py does), only far enough for the apps' tests: it keeps what was registered and logs every call it gets
RELAY = {"n": 0, "devices": {}}
def relay_call(method, path, headers, body):
    """-> (status, json text). Paths are /relay/v1/devices, /relay/v1/devices/<id>, /relay/v1/wake/<id>."""
    parts = path.split("/")[2:]            # ['v1', 'devices', id] or ['v1', 'wake', id]
    bearer = headers.get("authorization", "")[7:]
    try: j = json.loads(body) if body else {}
    except ValueError: return 400, '{"error": "bad request"}'
    if j.get("alert_token"): log("RELAY alert-token", f"token={j.get('alert_token')}")
    if parts[:2] == ["v1", "devices"] and len(parts) == 2 and method == "POST" and j.get("push_id"):          # an id and secret the phone worked out itself
        pid, sec = j["push_id"], j.get("secret", "")
        if pid in RELAY["devices"] and RELAY["devices"][pid] != sec: log("RELAY refused", pid); return 409, '{"error": "that push id is taken"}'
        known = pid in RELAY["devices"]; RELAY["devices"][pid] = sec
        log("RELAY register-chosen", pid, f"platform={j.get('platform')}", f"token={j.get('token')}", "(again)" if known else "(new)"); return (200 if known else 201), json.dumps({"push_id": pid})
    if parts[:2] == ["v1", "devices"] and len(parts) == 2 and method == "POST":
        RELAY["n"] += 1; pid, secret = f"mock-push-{RELAY['n']}", f"mock-secret-{RELAY['n']}"; RELAY["devices"][pid] = secret
        log("RELAY register", f"platform={j.get('platform')}", f"token={j.get('token')}"); return 201, json.dumps({"push_id": pid, "secret": secret})
    if len(parts) == 3 and parts[1] in ("devices", "wake"):
        pid = parts[2]
        if RELAY["devices"].get(pid) is None or RELAY["devices"][pid] != bearer: log("RELAY unknown", method, pid); return 404, '{"error": "unknown device"}'
        if parts[1] == "wake" and method == "POST": log("RELAY wake", pid); return 202, json.dumps({"call_id": uuid.uuid4().hex})
        if method == "PUT": log("RELAY update", pid, f"platform={j.get('platform')}", f"token={j.get('token')}"); return 200, '{"ok": true}'
        if method == "DELETE": del RELAY["devices"][pid]; log("RELAY delete", pid); return 200, '{"ok": true}'
    return 404, '{"error": "no such call"}'

async def http(reader, writer):
    line = (await reader.readline()).decode(); headers = {}
    while True:
        h = (await reader.readline()).decode().strip()
        if not h: break
        k, _, v = h.partition(":"); headers[k.strip().lower()] = v.strip()
    body = (await reader.readexactly(int(headers["content-length"]))).decode() if headers.get("content-length", "0").isdigit() and int(headers.get("content-length", "0")) else ""
    u = urlparse(line.split()[1]) if line else urlparse("/"); q = {k: v[0] for k, v in parse_qs(u.query).items()}; out = "ok"
    if u.path.startswith("/relay/"):
        status, out = relay_call(line.split()[0], u.path, headers, body)
        writer.write(f"HTTP/1.0 {status} X\r\nContent-Type: application/json\r\nContent-Length: {len(out.encode())}\r\n\r\n{out}".encode()); await writer.drain(); writer.close(); return
    if u.path == "/relay-forget": RELAY["devices"].clear(); out = "the relay forgot every device\n"
    elif u.path == "/log": out = "\n".join(LOG) + "\n"
    elif u.path == "/clear": LOG.clear()
    elif u.path == "/presence":
        who, st = q.get("user", "1001"), q.get("state", "available"); PRESENCE[who] = st
        for sub in [x for x in PRESENCE_SUBS if x["who"] == who]: await presence_notify(sub)
        out = f"{who} is now {st}, {len([x for x in PRESENCE_SUBS if x['who'] == who])} watching\n"
    elif u.path == "/dns": DNS_IP[0] = q.get("ip", "127.0.0.1"); out = f"the DNS server now answers {DNS_IP[0]}\n"
    elif u.path == "/peer-goclear": open("/tmp/l1ne-peer-goclear", "w").close(); out = "asked the ZRTP peer to switch the call to unencrypted\n"
    elif u.path == "/addvideo":
        if ADD_VIDEO: await ADD_VIDEO[0]()
        out = "asked" if ADD_VIDEO else "no call"
    elif u.path == "/invite": out = await invite(q.get("user", "7100"), q.get("autoanswer") == "1", q.get("video") == "1", q.get("reorder") == "1")
    elif u.path == "/text": out = await text(q.get("user", "7100"), q.get("text", "hello"))
    writer.write(f"HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\nContent-Length: {len(out.encode())}\r\n\r\n{out}".encode()); await writer.drain(); writer.close()

ADD_VIDEO = []          # asks the last call the phone placed for video
async def invite(user, auto=False, video=False, reorder=False):
    if user not in registered: return "not registered"
    target, send, me = registered[user]; cid = uuid.uuid4().hex; frm = f"<sip:7777@mockpbx>;tag={uuid.uuid4().hex[:8]}"
    host = re.search(r"@([^:;>]+)", target).group(1)
    sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=mock\r\nc=IN IP4 127.0.0.1\r\nt=0 0\r\nm=audio 40002 RTP/AVP 0\r\na=rtpmap:0 PCMU/8000\r\n"
    if video: sdp += f"m=video {VIDEO_PORT} RTP/AVP 97\r\na=rtpmap:97 H264/90000\r\na=fmtp:97 profile-level-id=42e01e;packetization-mode=1\r\na=sendrecv\r\n"
    if reorder:          # another m= line before the audio, so the audio is stream 1; its media goes to the ZRTP peer
        sdp = sdp.replace("127.0.0.1", me).replace("m=audio 40002 RTP/AVP 0\r\n", "m=application 9 UDP/BFCP *\r\nm=audio 40000 RTP/AVP 0\r\n")
    dialogs[cid] = {"ours": True, "target": target, "from": frm}
    await send(f"INVITE {target} SIP/2.0\r\nVia: SIP/2.0/TCP {me}:{args.sip_port};branch=z9hG4bK-{uuid.uuid4().hex[:10]}\r\nMax-Forwards: 70\r\nFrom: \"Mock Caller\" {frm}\r\n"
               f"To: <sip:{user}@mockpbx>\r\nCall-ID: {cid}\r\nCSeq: 1 INVITE\r\nContact: <sip:7777@{me}:{args.sip_port};transport=tcp>\r\n" + ("Alert-Info: <http://mock/intercom>;info=alert-autoanswer\r\nCall-Info: <sip:mock>;answer-after=0\r\n" if auto else "") + f"Content-Type: application/sdp\r\nContent-Length: {len(sdp)}\r\n\r\n{sdp}")
    log("-> INVITE to phone (incoming call)", user); return "invited"

async def text(user, body):
    if user not in registered: return "not registered"
    target, send, me = registered[user]
    await send(f"MESSAGE {target} SIP/2.0\r\nVia: SIP/2.0/TCP {me}:{args.sip_port};branch=z9hG4bK-{uuid.uuid4().hex[:10]}\r\nMax-Forwards: 70\r\n"
               f"From: <sip:7201@mockpbx>;tag={uuid.uuid4().hex[:8]}\r\nTo: <sip:{user}@mockpbx>\r\nCall-ID: {uuid.uuid4().hex}\r\nCSeq: 1 MESSAGE\r\nContent-Type: text/plain\r\nContent-Length: {len(body)}\r\n\r\n{body}")
    log("-> MESSAGE to phone:", body); return "sent"

PRESENCE = {}; PRESENCE_SUBS = []          # extension -> status; who is watching (each with what it takes to send a NOTIFY in its dialog)
def pidf(who, state, host):
    note = {"ringing": "Ringing", "busy": "On the phone", "away": "Away"}.get(state, "")
    basic = "closed" if state == "offline" else "open"
    person = {"busy": "<rpid:busy/>", "ringing": "<rpid:busy/>", "away": "<rpid:away/>"}.get(state, "")
    return ('<?xml version="1.0" encoding="UTF-8"?>\r\n<presence xmlns="urn:ietf:params:xml:ns:pidf" xmlns:dm="urn:ietf:params:xml:ns:pidf:data-model" xmlns:rpid="urn:ietf:params:xml:ns:pidf:rpid" '
            f'entity="sip:{who}@{host}">\r\n<tuple id="t1"><status><basic>{basic}</basic></status>' + (f"<note>{note}</note>" if note else "") + "</tuple>\r\n"
            + (f'<dm:person id="p1"><rpid:activities>{person}</rpid:activities></dm:person>\r\n' if person else "") + "</presence>\r\n")
async def presence_notify(sub, terminated=False):
    sub["cseq"] += 1; state = PRESENCE.get(sub["who"], "available"); body = pidf(sub["who"], state, sub["host"])
    await sub["send"](f"NOTIFY {sub['contact']} SIP/2.0\r\nVia: SIP/2.0/{sub['proto'].upper()} {sub['host']}:{args.sip_port};branch=z9hG4bK-{uuid.uuid4().hex[:10]};rport\r\nMax-Forwards: 70\r\n"
                      f"From: {sub['to']}\r\nTo: {sub['from']}\r\nCall-ID: {sub['call']}\r\nCSeq: {sub['cseq']} NOTIFY\r\n{contact(sub['host'], sub['proto'])}\r\nEvent: presence\r\n"
                      f"Subscription-State: {'terminated;reason=timeout' if terminated else 'active;expires=3600'}\r\nContent-Type: application/pidf+xml\r\nContent-Length: {len(body)}\r\n\r\n{body}")
    log("-> NOTIFY presence", sub["who"], state if not terminated else "(ended)")

DNS_IP = ["127.0.0.1"]
def dns_name(data, off):
    labels = []
    while data[off]:
        n = data[off]; labels.append(data[off + 1:off + 1 + n].decode()); off += 1 + n
    return ".".join(labels).lower(), off + 1
def dns_enc(name): return b"".join(bytes([len(l)]) + l.encode() for l in name.split(".")) + b"\x00"
def dns_answer(data):
    if len(data) < 12: return None
    qid = data[:2]; name, off = dns_name(data, 12); qtype = struct.unpack("!H", data[off:off + 2])[0]; question = data[12:off + 4]
    ip = bytes(int(x) for x in DNS_IP[0].split("."))
    known_a = name in ("pbx.mock-srv.test", "mock-a.test"); is_srv_name = name.endswith(".mock-srv.test") and name.split(".")[0] in ("_sip", "_sips")
    answers, extra = [], []
    if qtype == 33 and is_srv_name and name.split(".")[1] in ("_tcp", "_udp", "_tls"):
        target = "pbx.mock-srv.test"; rd = struct.pack("!HHH", 0, 0, 5060) + dns_enc(target)
        answers.append(b"\xc0\x0c" + struct.pack("!HHIH", 33, 1, 60, len(rd)) + rd)
        extra.append(dns_enc(target) + struct.pack("!HHIH", 1, 1, 60, 4) + ip)
    elif qtype == 1 and known_a: answers.append(b"\xc0\x0c" + struct.pack("!HHIH", 1, 1, 60, 4) + ip)
    rcode = 0 if (answers or known_a or is_srv_name) else 3
    log("DNS", {1: "A", 28: "AAAA", 33: "SRV"}.get(qtype, qtype), name, "->", f"{len(answers)} answer(s)" if rcode == 0 else "no such name")
    return qid + struct.pack("!HHHHH", 0x8180 | rcode, 1, len(answers), 0, len(extra)) + question + b"".join(answers) + b"".join(extra)
class Dns(asyncio.DatagramProtocol):
    def connection_made(self, t): self.t = t
    def datagram_received(self, data, addr):
        try: r = dns_answer(data)
        except Exception: r = None
        if r: self.t.sendto(r, addr)

async def main():
    loop = asyncio.get_running_loop()
    await asyncio.start_server(tcp_client, args.host, args.sip_port)
    await loop.create_datagram_endpoint(UdpSip, local_addr=(args.host, args.sip_port))
    await loop.create_datagram_endpoint(VideoEcho, local_addr=(args.host, VIDEO_PORT))
    await loop.create_datagram_endpoint(Stun, local_addr=(args.host, args.stun_port))
    await loop.create_datagram_endpoint(Dns, local_addr=(args.host, args.dns_port))
    await asyncio.start_server(http, args.host, args.http_port)
    if args.zrtp_peer:                                   # a media peer that speaks ZRTP on 40000; what it prints goes into the log
        for port, mode in [(40000, "")] + sorted(set(PEERS.values())):         # 40001 is 1007's media: a peer with no ZRTP that answers in the clear with a higher tone
            proc = await asyncio.create_subprocess_exec(*[a for a in (args.zrtp_peer, str(port), mode) if a], stdout=asyncio.subprocess.PIPE)
            async def pump(pr=proc):
                while (line := await pr.stdout.readline()): log(line.decode().strip())
            asyncio.create_task(pump())
    log(f"mock PBX: SIP tcp+udp {args.sip_port}, STUN udp {args.stun_port}, control http {args.http_port}")
    await asyncio.Event().wait()

asyncio.run(main())
