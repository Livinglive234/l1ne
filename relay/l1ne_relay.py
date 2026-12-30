#!/usr/bin/env python3
"""L1ne push relay: wakes a sleeping phone for an incoming call. See docs/PUSH.md for the design and the data rules, which this file keeps:

  stored   push id, the device's push token (or UnifiedPush endpoint), the platform, a hash of the wake-up secret, the day it was made and the day it was last used
  never    SIP accounts or passwords, PBX addresses, extensions, numbers, names, contacts, call history, IP addresses, request logs

A wake-up carries a random call id and nothing else (no caller, no number). Three ways to reach a phone: APNs VoIP push (iPhone), FCM (Android with Google services)
and UnifiedPush (any Android: the phone gives the app an endpoint URL and this relay POSTs to it).

Run:  python3 l1ne_relay.py            (settings come from environment variables, see relay/README.md)
"""
import asyncio, base64, hashlib, hmac, ipaddress, json, os, secrets, socket, sqlite3, sys, time, uuid
from urllib.parse import urlparse

import aiohttp
from aiohttp import web
import httpx
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, padding, utils

PLATFORMS = ("apns", "fcm", "unifiedpush")
PURGE_DAYS = 60

def env(name, default=""): return os.environ.get(name, default)
def b64u(b): return base64.urlsafe_b64encode(b).rstrip(b"=").decode()
def today(): return time.strftime("%Y-%m-%d", time.gmtime())
def event(kind): print("event:", kind, file=sys.stderr, flush=True)       # an event type only: never an id, a token, an address or a time of day

# ---------- storage ----------
class Store:
    def __init__(self, path):
        self.db = sqlite3.connect(path, isolation_level=None, check_same_thread=False)
        self.db.execute("""create table if not exists devices (
            push_id text primary key, secret_hash text not null, platform text not null, token text not null, sandbox integer not null default 0,
            created text not null, last_seen text not null)""")
        if "alert_token" not in [r[1] for r in self.db.execute("pragma table_info(devices)")]: self.db.execute("alter table devices add column alert_token text")           # the iPhone's ordinary push token, for message, voicemail and missed-call alerts
    def add(self, platform, token, sandbox, pid=None, secret=None):
        pid, secret = pid or b64u(secrets.token_bytes(16)), secret or b64u(secrets.token_bytes(32))
        self.db.execute("insert into devices (push_id, secret_hash, platform, token, sandbox, created, last_seen) values (?,?,?,?,?,?,?)", (pid, hashlib.sha256(secret.encode()).hexdigest(), platform, token, int(sandbox), today(), today()))
        return pid, secret
    def get(self, pid): return self.db.execute("select push_id, secret_hash, platform, token, sandbox, alert_token from devices where push_id=?", (pid,)).fetchone()
    def set_alert(self, pid, alert_token): self.db.execute("update devices set alert_token=? where push_id=?", (alert_token or None, pid))
    def touch(self, pid): self.db.execute("update devices set last_seen=? where push_id=?", (today(), pid))
    def update(self, pid, platform, token, sandbox): self.db.execute("update devices set platform=?, token=?, sandbox=?, last_seen=? where push_id=?", (platform, token, int(sandbox), today(), pid))
    def remove(self, pid): self.db.execute("delete from devices where push_id=?", (pid,))
    def purge(self, days=PURGE_DAYS):
        cutoff = time.strftime("%Y-%m-%d", time.gmtime(time.time() - days * 86400))
        return self.db.execute("delete from devices where last_seen < ?", (cutoff,)).rowcount
    def count(self): return self.db.execute("select count(*) from devices").fetchone()[0]

def secret_ok(row, presented):
    return bool(presented) and hmac.compare_digest(row[1], hashlib.sha256(presented.encode()).hexdigest())

# A phone may choose its own push id and secret instead of taking generated ones: it derives them from a key the PBX owner holds (docs/PUSH.md, "One hook for the whole PBX"), so a PBX
# can compute the wake-up address of any extension without a list. They must be long enough to be unguessable.
import re
CHOSEN = re.compile(r"^[A-Za-z0-9_-]{32,128}$")
def chosen_ok(pid, secret): return bool(CHOSEN.match(pid or "") and CHOSEN.match(secret or "") and pid != secret)

# ---------- the three ways to reach a phone ----------
class Gone(Exception): """The provider says this token or endpoint is no longer valid: the record is deleted."""
class Failed(Exception): """The provider could not be reached or refused for another reason."""

def endpoint_shape_ok(url, allow_private):
    """A UnifiedPush endpoint is an address the phone chose: https only (plain http only when private endpoints are allowed, for tests)."""
    try: u = urlparse(url); u.port                              # .port raises ValueError for a port out of range (e.g. :99999)
    except ValueError: return False
    if u.scheme not in ("https", "http") or not u.hostname: return False
    return allow_private or u.scheme == "https"

async def resolve_endpoint(url, allow_private):
    """The address to connect to, or None. The name is resolved once, without blocking the server (a slow DNS name cannot stall other
    wake-ups) and every answer must be a public address; the POST then goes to that exact address, so a name that answers differently
    the second time (DNS rebinding) cannot point this server at an internal one."""
    if not endpoint_shape_ok(url, allow_private): return None
    u = urlparse(url)
    try:
        infos = await asyncio.wait_for(asyncio.get_running_loop().getaddrinfo(u.hostname, u.port or (443 if u.scheme == "https" else 80), type=socket.SOCK_STREAM), 5)
    except (OSError, asyncio.TimeoutError): return None
    ips = [ipaddress.ip_address(sa[0].split("%")[0]) for *_, sa in infos]
    if not ips or (not allow_private and not all(ip.is_global and not ip.is_multicast for ip in ips)): return None
    return ips[0]

def pinned_url(url, ip):
    u = urlparse(url); host = f"[{ip}]" if ip.version == 6 else str(ip)
    return u._replace(netloc=host + (f":{u.port}" if u.port else "")).geturl()

EVENTS = ("call", "message", "voicemail", "missed")             # what a wake-up can be for. It carries the kind and nothing else: no sender, no text, no number
ALERT_TEXT = {"message": "New message", "voicemail": "New voicemail", "missed": "Missed call"}          # the only words an iPhone alert ever shows

class Apns:
    """Apple VoIP push over HTTP/2 with a provider token (ES256, kept 40 minutes: Apple wants it renewed between 20 and 60)."""
    def __init__(self, key_file, key_id, team_id, bundle_id, host="api.push.apple.com", sandbox_host="api.sandbox.push.apple.com", http2=True, scheme="https"):
        self.key = serialization.load_pem_private_key(open(key_file, "rb").read(), None) if key_file else None
        self.key_id, self.team_id, self.bundle_id, self.host, self.sandbox_host, self.scheme = key_id, team_id, bundle_id, host, sandbox_host, scheme
        self.client = httpx.AsyncClient(http2=http2, timeout=10); self._jwt = None; self._jwt_at = 0
    def enabled(self): return self.key is not None
    def token(self):
        if self._jwt and time.time() - self._jwt_at < 2400: return self._jwt
        head = b64u(json.dumps({"alg": "ES256", "kid": self.key_id}).encode()); body = b64u(json.dumps({"iss": self.team_id, "iat": int(time.time())}).encode())
        r, s = utils.decode_dss_signature(self.key.sign(f"{head}.{body}".encode(), ec.ECDSA(hashes.SHA256())))
        self._jwt = f"{head}.{body}.{b64u(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))}"; self._jwt_at = time.time(); return self._jwt
    async def send(self, token, sandbox, call_id, event="call", alert_token=None):
        host = self.sandbox_host if sandbox else self.host
        if event != "call":              # not a call: Apple allows a VoIP push only for a call, so these are ordinary alerts, with fixed generic words, to the phone's ordinary token
            if not alert_token: return
            token, topic, ptype, body = alert_token, self.bundle_id, "alert", {"aps": {"alert": {"title": "L1ne", "body": ALERT_TEXT[event]}, "sound": "default", "thread-id": event}}
        else: topic, ptype, body = f"{self.bundle_id}.voip", "voip", {"call_id": call_id}
        try:
            r = await self.client.post(f"{self.scheme}://{host}/3/device/{token}", content=json.dumps(body),
                headers={"authorization": f"bearer {self.token()}", "apns-topic": topic, "apns-push-type": ptype, "apns-priority": "10", "apns-expiration": "0"})
        except httpx.HTTPError: raise Failed("apns unreachable")
        if r.status_code == 200: return
        reason = ""
        try: reason = r.json().get("reason", "")
        except Exception: pass
        if r.status_code == 410 or reason in ("BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"): raise Gone()
        raise Failed(f"apns {r.status_code}")

class Fcm:
    """Firebase Cloud Messaging HTTP v1: a data-only, high-priority message, authorised with a service-account key (RS256 assertion exchanged for a short-lived token)."""
    def __init__(self, service_account_file, api="https://fcm.googleapis.com", token_url=None):
        self.sa = json.load(open(service_account_file)) if service_account_file else None
        self.api = api; self.token_url = token_url or (self.sa or {}).get("token_uri", "https://oauth2.googleapis.com/token")
        self.client = httpx.AsyncClient(timeout=10); self._tok = None; self._tok_until = 0
    def enabled(self): return self.sa is not None
    async def access_token(self):
        if self._tok and time.time() < self._tok_until - 60: return self._tok
        now = int(time.time()); head = b64u(json.dumps({"alg": "RS256", "typ": "JWT"}).encode())
        body = b64u(json.dumps({"iss": self.sa["client_email"], "scope": "https://www.googleapis.com/auth/firebase.messaging", "aud": self.token_url, "iat": now, "exp": now + 3600}).encode())
        key = serialization.load_pem_private_key(self.sa["private_key"].encode(), None)
        sig = key.sign(f"{head}.{body}".encode(), padding.PKCS1v15(), hashes.SHA256())
        try:
            r = await self.client.post(self.token_url, data={"grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer", "assertion": f"{head}.{body}.{b64u(sig)}"})
            r.raise_for_status(); j = r.json()
            self._tok, self._tok_until = j["access_token"], time.time() + int(j.get("expires_in", 3600)); return self._tok
        except (httpx.HTTPError, ValueError, KeyError, TypeError): raise Failed("fcm auth")
    async def send(self, token, sandbox, call_id, event="call", alert_token=None):
        tok = await self.access_token()
        try:
            r = await self.client.post(f"{self.api}/v1/projects/{self.sa['project_id']}/messages:send", headers={"authorization": f"Bearer {tok}"},
                json={"message": {"token": token, "data": {"call_id": call_id, "event": event}, "android": {"priority": "HIGH", "ttl": "30s"}}})
        except httpx.HTTPError: raise Failed("fcm unreachable")
        if r.status_code == 200: return
        if r.status_code == 404 or (r.status_code == 400 and "INVALID_ARGUMENT" in r.text and "token" in r.text.lower()): raise Gone()
        raise Failed(f"fcm {r.status_code}")

class UnifiedPush:
    """POSTs the wake-up to the endpoint the phone's distributor (ntfy, NextPush, ...) gave the app. Web Push headers ask for immediate delivery."""
    def __init__(self, allow_private=False): self.allow_private = allow_private; self.client = httpx.AsyncClient(timeout=10, follow_redirects=False)
    def enabled(self): return True
    async def send(self, token, sandbox, call_id, event="call", alert_token=None):
        ip = await resolve_endpoint(token, self.allow_private)
        if ip is None: raise Failed("unifiedpush endpoint not allowed or not resolvable")
        u = urlparse(token)
        try: r = await self.client.post(pinned_url(token, ip), content=json.dumps({"call_id": call_id, "event": event}),
                                        headers={"host": u.netloc.rsplit("@", 1)[-1], "content-type": "application/json", "urgency": "high", "ttl": "30"},
                                        extensions={"sni_hostname": u.hostname})      # the certificate is still checked against the name
        except httpx.HTTPError: raise Failed("unifiedpush unreachable")
        if r.status_code < 300: return
        if r.status_code in (404, 410): raise Gone()
        raise Failed(f"unifiedpush {r.status_code}")

# ---------- a small in-memory limiter (nothing is written down) ----------
class Limiter:
    def __init__(self, per_minute): self.n = per_minute; self.hits = {}
    def ok(self, key):
        now = time.monotonic(); q = [t for t in self.hits.get(key, []) if now - t < 60]
        if len(q) >= self.n: self.hits[key] = q; return False
        q.append(now); self.hits[key] = q
        if len(self.hits) > 5000: self.hits = {k: v for k, v in self.hits.items() if v and now - v[-1] < 60}
        return True

# ---------- the web service ----------
def bearer(request):
    h = request.headers.get("authorization", "")
    return h[7:] if h.lower().startswith("bearer ") else ""

def client_key(request, behind_proxy):
    """Who is asking, for the registration limiter only (kept in memory for a minute, never written down). Behind a reverse proxy every request comes from the proxy, so the address it
    appends to X-Forwarded-For (the last one: the one the proxy itself saw) is used instead; only switch that on when the relay is reachable through the proxy alone."""
    if behind_proxy:
        fwd = request.headers.get("x-forwarded-for", "").split(",")[-1].strip()
        if fwd: return fwd
    return request.remote or "-"

def make_app(store, senders, allow_private=False, wake_per_min=12, register_per_min=20, behind_proxy=False,
             host_wake_per_min=30, total_wake_per_min=600, max_devices=100000, register_token=""):
    wake_limit, reg_limit = Limiter(wake_per_min), Limiter(register_per_min)
    # anyone may register and then wake what they registered, so the relay also caps what it sends to one UnifiedPush server, and in all
    host_limit, total_limit = Limiter(host_wake_per_min), Limiter(total_wake_per_min)
    routes = web.RouteTableDef()

    def alert_of(j):                         # an iPhone's ordinary push token (hex), optional
        a = j.get("alert_token")
        return a if isinstance(a, str) and a and len(a) <= 200 and all(c in "0123456789abcdefABCDEF" for c in a) else None

    def parse(j):
        platform, token = j.get("platform"), j.get("token")
        if platform not in PLATFORMS or not isinstance(token, str) or not token or len(token) > 2048: return None
        if platform == "apns" and not all(c in "0123456789abcdefABCDEF" for c in token): return None
        if platform == "unifiedpush" and not endpoint_shape_ok(token, allow_private): return None
        if not senders[platform].enabled(): return None
        return platform, token, bool(j.get("sandbox"))

    @routes.get("/v1/health")
    async def health(request): return web.json_response({"ok": True, "platforms": [p for p in PLATFORMS if senders[p].enabled()]})

    @routes.post("/v1/devices")
    async def register(request):
        if not reg_limit.ok(client_key(request, behind_proxy)): return web.json_response({"error": "slow down"}, status=429)
        if register_token and not hmac.compare_digest(bearer(request).encode("utf-8", "replace"), register_token.encode()): return web.json_response({"error": "registration on this relay needs its token"}, status=401)
        try: j = await request.json()
        except Exception: return web.json_response({"error": "bad request"}, status=400)
        p = parse(j) if isinstance(j, dict) else None
        if not p: return web.json_response({"error": "bad platform, token or endpoint, or that platform is not set up on this relay"}, status=400)
        if p[0] == "unifiedpush" and await resolve_endpoint(p[1], allow_private) is None: return web.json_response({"error": "that endpoint is not a public https address"}, status=400)
        want_id, want_secret = j.get("push_id"), j.get("secret")
        if want_id is not None or want_secret is not None:                     # chosen by the phone (derived from the PBX's push key)
            if not chosen_ok(want_id, want_secret): return web.json_response({"error": "a chosen push id and secret must each be 32 to 128 letters, digits, - or _, and different"}, status=400)
            row = store.get(want_id)
            if row:                                                            # the same phone again (a new token): it must prove it holds the secret
                if not secret_ok(row, want_secret): return web.json_response({"error": "that push id is taken"}, status=409)
                store.update(want_id, *p); store.set_alert(want_id, alert_of(j)); return web.json_response({"push_id": want_id}, status=200)
        if store.count() >= max_devices: event("full"); return web.json_response({"error": "this relay is full"}, status=503)
        if want_id is not None:
            store.add(*p, pid=want_id, secret=want_secret); store.set_alert(want_id, alert_of(j)); return web.json_response({"push_id": want_id}, status=201)
        pid, secret = store.add(*p); store.set_alert(pid, alert_of(j))
        return web.json_response({"push_id": pid, "secret": secret}, status=201)

    @routes.put("/v1/devices/{pid}")
    async def update(request):
        row = store.get(request.match_info["pid"])
        if not row or not secret_ok(row, bearer(request)): return web.json_response({"error": "unknown device"}, status=404)
        try: j = await request.json()
        except Exception: return web.json_response({"error": "bad request"}, status=400)
        p = parse(j) if isinstance(j, dict) else None
        if not p: return web.json_response({"error": "bad platform, token or endpoint"}, status=400)
        if p[0] == "unifiedpush" and await resolve_endpoint(p[1], allow_private) is None: return web.json_response({"error": "that endpoint is not a public https address"}, status=400)
        store.update(row[0], *p); store.set_alert(row[0], alert_of(j)); return web.json_response({"ok": True})

    @routes.delete("/v1/devices/{pid}")
    async def delete(request):
        row = store.get(request.match_info["pid"])
        if not row or not secret_ok(row, bearer(request)): return web.json_response({"error": "unknown device"}, status=404)
        store.remove(row[0]); return web.json_response({"ok": True})

    @routes.post("/v1/wake/{pid}")
    async def wake(request):
        pid = request.match_info["pid"]; row = store.get(pid)
        if not row or not secret_ok(row, bearer(request)): return web.json_response({"error": "unknown device"}, status=404)       # one answer for a wrong id and a wrong secret
        if not wake_limit.ok(pid): return web.json_response({"error": "too many wake-ups"}, status=429)
        kind = "call"
        if request.can_read_body:
            try: j = await request.json()
            except Exception: j = {}
            kind = j.get("event", "call") if isinstance(j, dict) else "call"
            if kind not in EVENTS: return web.json_response({"error": "event must be one of " + ", ".join(EVENTS)}, status=400)
        call_id = str(uuid.uuid4()); _, _, platform, token, sandbox, alert_token = row
        if platform == "unifiedpush" and not host_limit.ok((urlparse(token).hostname or "").rstrip(".")): return web.json_response({"error": "too many wake-ups"}, status=429)
        if not total_limit.ok("all"): event("busy"); return web.json_response({"error": "too many wake-ups"}, status=429)
        try: await senders[platform].send(token, bool(sandbox), call_id, kind, alert_token)
        except Gone: store.remove(pid); event("token-gone"); return web.json_response({"error": "device is gone"}, status=410)
        except Failed: event("push-failed"); return web.json_response({"error": "the push service did not take it"}, status=502)
        store.touch(pid); return web.json_response({"call_id": call_id, "event": kind}, status=202)

    app = web.Application(); app.add_routes(routes); return app

async def purge_loop(store):
    while True:
        n = store.purge()
        if n: event("purged")
        await asyncio.sleep(86400)

def senders_from_env():
    return {
        "apns": Apns(env("L1NE_APNS_KEY_FILE"), env("L1NE_APNS_KEY_ID"), env("L1NE_APNS_TEAM_ID"), env("L1NE_APNS_BUNDLE_ID", "com.livenet.l1ne")),
        "fcm": Fcm(env("L1NE_FCM_SERVICE_ACCOUNT")),
        "unifiedpush": UnifiedPush(env("L1NE_ALLOW_PRIVATE_ENDPOINTS") == "1"),
    }

async def serve(host, port, db):
    store = Store(db)
    app = make_app(store, senders_from_env(), allow_private=env("L1NE_ALLOW_PRIVATE_ENDPOINTS") == "1", behind_proxy=env("L1NE_BEHIND_PROXY") == "1",
                   host_wake_per_min=int(env("L1NE_HOST_WAKES_PER_MIN") or 30), total_wake_per_min=int(env("L1NE_TOTAL_WAKES_PER_MIN") or 600),
                   max_devices=int(env("L1NE_MAX_DEVICES") or 100000), register_token=env("L1NE_REGISTER_TOKEN"))
    runner = web.AppRunner(app, access_log=None); await runner.setup()           # no access log: no addresses, no paths
    await web.TCPSite(runner, host, port).start()
    print(f"l1ne relay on {host}:{port}; platforms: {', '.join(p for p, s in senders_from_env().items() if s.enabled())}", flush=True)
    await purge_loop(store)

if __name__ == "__main__":
    asyncio.run(serve(env("L1NE_HOST", "0.0.0.0"), int(env("L1NE_PORT", "8080")), env("L1NE_DB", "relay.db")))
