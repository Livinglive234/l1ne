"""Tests of relay/l1ne_relay.py against fake APNs, FCM and UnifiedPush servers (all on this machine, plain HTTP)."""
import asyncio, base64, json, os, sqlite3, sys, tempfile, time
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "relay"))
import aiohttp
from aiohttp import web
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa, utils
import l1ne_relay as R

fails = 0
def CHECK(c, msg):
    global fails
    print(("ok    " if c else "FAIL  ") + msg)
    if not c: fails += 1

def unb64(s): return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))

class Fake:
    """A fake provider: records what it receives and answers with whatever `status` is set to."""
    def __init__(self): self.got = []; self.status = 200; self.runner = None; self.port = 0
    async def handler(self, request):
        body = await request.read(); self.got.append({"path": request.path, "headers": dict(request.headers), "body": body})
        return web.json_response({"reason": getattr(self, "reason", "")}, status=self.status)
    async def start(self, extra=None):
        app = web.Application(); app.router.add_route("*", "/{tail:.*}", self.handler)
        self.runner = web.AppRunner(app, access_log=None); await self.runner.setup(); site = web.TCPSite(self.runner, "127.0.0.1", 0); await site.start()
        self.port = site._server.sockets[0].getsockname()[1]
    async def stop(self): await self.runner.cleanup()

async def main():
    tmp = tempfile.mkdtemp()
    # keys: an APNs p8 key (EC P-256) and an FCM service account (RSA)
    ec_key = ec.generate_private_key(ec.SECP256R1()); kf = os.path.join(tmp, "AuthKey.p8")
    open(kf, "wb").write(ec_key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    rsa_key = rsa.generate_private_key(65537, 2048)
    class Oauth(Fake):             # the OAuth token endpoint answers with a token
        async def handler(self, request): self.got.append({"body": await request.read()}); return web.json_response({"access_token": "ya29.test", "expires_in": 3600})
    apns_f, fcm_f, up_f, oauth_f = Fake(), Fake(), Fake(), Oauth()
    for f in (apns_f, fcm_f, up_f, oauth_f): await f.start()
    sa = os.path.join(tmp, "sa.json")
    json.dump({"client_email": "relay@proj.iam", "project_id": "proj-1", "private_key": rsa_key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()).decode(),
               "token_uri": f"http://127.0.0.1:{oauth_f.port}/token"}, open(sa, "w"))
    senders = {
        "apns": R.Apns(kf, "KEYID12345", "TEAM123456", "com.livenet.l1ne", host=f"127.0.0.1:{apns_f.port}", sandbox_host=f"127.0.0.1:{apns_f.port}/sandbox", http2=False, scheme="http"),
        "fcm": R.Fcm(sa, api=f"http://127.0.0.1:{fcm_f.port}"),
        "unifiedpush": R.UnifiedPush(allow_private=True),
    }
    dbp = os.path.join(tmp, "relay.db"); store = R.Store(dbp)
    app = R.make_app(store, senders, allow_private=True, wake_per_min=5, register_per_min=500)
    runner = web.AppRunner(app, access_log=None); await runner.setup(); site = web.TCPSite(runner, "127.0.0.1", 0); await site.start()
    base = f"http://127.0.0.1:{site._server.sockets[0].getsockname()[1]}"
    async with aiohttp.ClientSession() as s:
        async def call(method, path, body=None, secret=None):
            h = {"authorization": f"Bearer {secret}"} if secret else {}
            async with s.request(method, base + path, json=body, headers=h) as r:
                try: j = await r.json()
                except Exception: j = None
                return r.status, j

        st, j = await call("GET", "/v1/health"); CHECK(st == 200 and set(j["platforms"]) == {"apns", "fcm", "unifiedpush"}, "health lists the platforms that are set up")

        # --- registering
        st, _ = await call("POST", "/v1/devices", {"platform": "apns", "token": "not hex!"}); CHECK(st == 400, "an APNs token that is not hex is refused")
        st, _ = await call("POST", "/v1/devices", {"platform": "carrier-pigeon", "token": "ab"}); CHECK(st == 400, "an unknown platform is refused")
        st, _ = await call("POST", "/v1/devices", {"platform": "apns"}); CHECK(st == 400, "a registration without a token is refused")
        tok = "ab" * 32
        st, j = await call("POST", "/v1/devices", {"platform": "apns", "token": tok}); CHECK(st == 201 and j["push_id"] and j["secret"], "an iPhone registers and gets a push id and a secret")
        apns_id, apns_secret = j["push_id"], j["secret"]
        rows = sqlite3.connect(dbp).execute("select * from devices").fetchall()
        CHECK(len(rows) == 1 and apns_secret not in json.dumps(rows) and len(rows[0]) == 8, "only a hash of the secret is stored, in a record of eight fields")
        cols = [c[1] for c in sqlite3.connect(dbp).execute("pragma table_info(devices)")]
        CHECK(cols == ["push_id", "secret_hash", "platform", "token", "sandbox", "created", "last_seen", "alert_token"], "the record holds nothing else (columns: %s)" % ",".join(cols))
        CHECK(rows[0][5] == time.strftime("%Y-%m-%d", time.gmtime()) and len(rows[0][6]) == 10, "dates are days, not times")

        # --- waking an iPhone
        st, j = await call("POST", f"/v1/wake/{apns_id}", secret=apns_secret); CHECK(st == 202 and j["call_id"], "a wake-up is accepted and returns a call id")
        g = apns_f.got[-1]; body = json.loads(g["body"]); h = {k.lower(): v for k, v in g["headers"].items()}
        CHECK(g["path"] == f"/3/device/{tok}" and h["apns-push-type"] == "voip" and h["apns-topic"] == "com.livenet.l1ne.voip" and h["apns-priority"] == "10", "APNs gets a VoIP push for the app's .voip topic at priority 10")
        CHECK(body == {"call_id": j["call_id"]}, "the push carries a call id and nothing else")
        jwt = h["authorization"].split()[1]; hd, bd, sg = jwt.split("."); r_, s_ = int.from_bytes(unb64(sg)[:32], "big"), int.from_bytes(unb64(sg)[32:], "big")
        try: ec_key.public_key().verify(utils.encode_dss_signature(r_, s_), f"{hd}.{bd}".encode(), ec.ECDSA(hashes.SHA256())); good = True
        except Exception: good = False
        CHECK(good and json.loads(unb64(hd)) == {"alg": "ES256", "kid": "KEYID12345"} and json.loads(unb64(bd))["iss"] == "TEAM123456", "the provider token is a valid ES256 JWT with the key id and team id")
        n = len(apns_f.got); await call("POST", f"/v1/wake/{apns_id}", secret=apns_secret); CHECK({k.lower(): v for k, v in apns_f.got[-1]["headers"].items()}["authorization"] == h["authorization"], "the provider token is reused, not made for every push")
        st, _ = await call("POST", f"/v1/wake/{apns_id}", secret="wrong"); CHECK(st == 404, "a wrong secret is answered like an unknown device")
        st, _ = await call("POST", "/v1/wake/nosuchid", secret=apns_secret); CHECK(st == 404, "an unknown push id is refused")
        st, _ = await call("POST", f"/v1/wake/{apns_id}"); CHECK(st == 404, "a wake-up without a secret is refused")

        # sandbox builds use Apple's sandbox host
        st, j = await call("POST", "/v1/devices", {"platform": "apns", "token": "cd" * 32, "sandbox": True}); sb_id, sb_secret = j["push_id"], j["secret"]
        await call("POST", f"/v1/wake/{sb_id}", secret=sb_secret); CHECK(apns_f.got[-1]["path"].startswith("/sandbox/3/device/"), "a development build is pushed through the sandbox host")

        # --- Android: FCM
        st, j = await call("POST", "/v1/devices", {"platform": "fcm", "token": "fcm-token-1"}); fcm_id, fcm_secret = j["push_id"], j["secret"]
        st, j = await call("POST", f"/v1/wake/{fcm_id}", secret=fcm_secret); CHECK(st == 202, "a phone with Google services is woken through FCM")
        g = fcm_f.got[-1]; m = json.loads(g["body"])["message"]; h = {k.lower(): v for k, v in g["headers"].items()}
        CHECK(g["path"] == "/v1/projects/proj-1/messages:send" and h["authorization"] == "Bearer ya29.test", "FCM v1 is called for the project with the OAuth token")
        CHECK(m == {"token": "fcm-token-1", "data": {"call_id": j["call_id"], "event": "call"}, "android": {"priority": "HIGH", "ttl": "30s"}}, "a data-only, high-priority message with a call id and the kind of wake-up, nothing else")
        form = dict(x.split("=", 1) for x in oauth_f.got[-1]["body"].decode().split("&")); a = unb64(form["assertion"].split(".")[2]); hd, bd, _ = form["assertion"].split(".")
        try: rsa_key.public_key().verify(a, f"{hd}.{bd}".encode(), padding.PKCS1v15(), hashes.SHA256()); good = True
        except Exception: good = False
        CHECK(good and json.loads(unb64(bd))["scope"].endswith("firebase.messaging"), "the service-account assertion is a valid RS256 JWT for the messaging scope")
        n = len(oauth_f.got); await call("POST", f"/v1/wake/{fcm_id}", secret=fcm_secret); CHECK(len(oauth_f.got) == n, "the OAuth token is reused until it expires")

        # --- Android: UnifiedPush
        st, j = await call("POST", "/v1/devices", {"platform": "unifiedpush", "token": f"http://127.0.0.1:{up_f.port}/up/abc123"}); up_id, up_secret = j["push_id"], j["secret"]
        st, j = await call("POST", f"/v1/wake/{up_id}", secret=up_secret); g = up_f.got[-1]; h = {k.lower(): v for k, v in g["headers"].items()}
        CHECK(st == 202 and g["path"] == "/up/abc123" and json.loads(g["body"]) == {"call_id": j["call_id"], "event": "call"} and h["urgency"] == "high", "a deGoogled phone is woken by a POST to its UnifiedPush endpoint, urgency high, call id and kind only")
        strict = R.make_app(R.Store(":memory:"), senders, allow_private=False)
        r2 = web.AppRunner(strict, access_log=None); await r2.setup(); s2 = web.TCPSite(r2, "127.0.0.1", 0); await s2.start(); b2 = f"http://127.0.0.1:{s2._server.sockets[0].getsockname()[1]}"
        for url in ("https://127.0.0.1/x", "https://localhost/x", "https://10.0.0.5/x", "https://169.254.169.254/latest", "http://example.com/x", "ftp://example.com/x", "https://[::1]/x", "https://100.64.0.1/x", "https://0.0.0.0/x", "https://[fc00::1]/x", "https://192.0.2.1/x", "https://example.com:99999/x"):
            async with s.post(b2 + "/v1/devices", json={"platform": "unifiedpush", "token": url}) as r: CHECK(r.status == 400, f"a relay on the open internet refuses the endpoint {url}")
        await r2.cleanup()

        # --- a provider that says the token is dead: the record goes
        apns_f.status = 410; st, _ = await call("POST", f"/v1/wake/{sb_id}", secret=sb_secret); CHECK(st == 410 and store.get(sb_id) is None, "APNs says the token is gone (410): the record is deleted at once")
        apns_f.status = 400; apns_f.reason = "BadDeviceToken"; st, _ = await call("POST", f"/v1/wake/{apns_id}", secret=apns_secret); CHECK(st == 410 and store.get(apns_id) is None, "APNs BadDeviceToken: deleted")
        fcm_f.status = 404; st, _ = await call("POST", f"/v1/wake/{fcm_id}", secret=fcm_secret); CHECK(st == 410 and store.get(fcm_id) is None, "FCM says the token is not registered (404): deleted")
        up_f.status = 410; st, _ = await call("POST", f"/v1/wake/{up_id}", secret=up_secret); CHECK(st == 410 and store.get(up_id) is None, "a UnifiedPush endpoint that is gone (410): deleted")
        # --- a provider that is merely down: the record stays
        st, j = await call("POST", "/v1/devices", {"platform": "unifiedpush", "token": f"http://127.0.0.1:{up_f.port}/up/keep"}); k_id, k_secret = j["push_id"], j["secret"]
        up_f.status = 503; st, _ = await call("POST", f"/v1/wake/{k_id}", secret=k_secret); CHECK(st == 502 and store.get(k_id) is not None, "a push service that fails does not cost the device its record (502)")
        up_f.status = 200

        # --- the registration limiter tells clients apart by X-Forwarded-For only when asked to (behind a proxy), and by the last address in it
        behind = R.make_app(R.Store(":memory:"), senders, allow_private=True, register_per_min=3, behind_proxy=True)
        r3 = web.AppRunner(behind, access_log=None); await r3.setup(); s3 = web.TCPSite(r3, "127.0.0.1", 0); await s3.start(); b3 = f"http://127.0.0.1:{s3._server.sockets[0].getsockname()[1]}"
        async def reg(h): 
            async with s.post(b3 + "/v1/devices", json={"platform": "fcm", "token": "t"}, headers=h) as r: return r.status
        a_codes = [await reg({"X-Forwarded-For": "198.51.100.7"}) for _ in range(5)]; b_code = await reg({"X-Forwarded-For": "203.0.113.9"})
        CHECK(a_codes[:3] == [201, 201, 201] and 429 in a_codes[3:] and b_code == 201, "behind a proxy one client's registrations are limited without limiting another (%s then %s)" % (a_codes, b_code))
        spoof = [await reg({"X-Forwarded-For": f"10.9.9.{i}, 198.51.100.7"}) for i in range(5)]; CHECK(429 in spoof, "a client cannot dodge the limit by putting made-up addresses first in X-Forwarded-For")
        await r3.cleanup()

        # --- limits against using the relay to flood someone, or to fill its disk
        async def limited(n_reg=500, **kw):
            st_ = R.Store(":memory:"); run_ = web.AppRunner(R.make_app(st_, senders, allow_private=True, register_per_min=n_reg, **kw), access_log=None); await run_.setup()
            site_ = web.TCPSite(run_, "127.0.0.1", 0); await site_.start(); return run_, f"http://127.0.0.1:{site_._server.sockets[0].getsockname()[1]}"
        async def post(url, body=None, token=None):
            async with s.post(url, json=body, headers={"authorization": f"Bearer {token}"} if token else {}) as r: return r.status, await r.json()
        up_f.status = 200
        async def phone(b, endpoint): _, j_ = await post(b + "/v1/devices", {"platform": "unifiedpush", "token": endpoint}); return j_
        async def wake(b, d_): return (await post(b + f"/v1/wake/{d_['push_id']}", token=d_["secret"]))[0]
        r4, b4 = await limited(host_wake_per_min=2)
        two = [await phone(b4, f"http://127.0.0.1:{up_f.port}/up/{i}") for i in (1, 2)]
        codes = [await wake(b4, two[0]), await wake(b4, two[1]), await wake(b4, two[0])]
        CHECK(codes == [202, 202, 429], "one UnifiedPush server is sent only so much, however many devices point at it (%s)" % codes); await r4.cleanup()
        r5, b5 = await limited(total_wake_per_min=1)
        one = await phone(b5, f"http://127.0.0.1:{up_f.port}/up/a"); codes = [await wake(b5, one), await wake(b5, one)]
        CHECK(codes == [202, 429], "the relay caps its wake-ups in all (%s)" % codes); await r5.cleanup()
        r6, b6 = await limited(max_devices=1)
        codes = [(await post(b6 + "/v1/devices", {"platform": "fcm", "token": "t"}))[0] for _ in range(2)]
        CHECK(codes == [201, 503], "a full relay takes no new devices (%s)" % codes); await r6.cleanup()
        r7, b7 = await limited(register_token="s3cret")
        codes = [(await post(b7 + "/v1/devices", {"platform": "fcm", "token": "t"}, token=t))[0] for t in (None, "wrong", "s3cret")]
        CHECK(codes == [401, 401, 201], "with a registration token set, only those who have it register (%s)" % codes); await r7.cleanup()

        # --- chosen ids and secrets (derived from the PBX's push key)
        apns_f.status = 200; apns_f.reason = ""
        cid, csec = "a" * 40, "b" * 40
        st, j = await call("POST", "/v1/devices", {"platform": "apns", "token": "12" * 32, "push_id": cid, "secret": csec}); CHECK(st == 201 and j == {"push_id": cid}, "a phone may choose its own push id and secret (the secret is not echoed)")
        st, _ = await call("POST", f"/v1/wake/{cid}", secret=csec); CHECK(st == 202 and apns_f.got[-1]["path"].endswith("12" * 32), "a wake-up with the chosen secret reaches the chosen token")
        rows = sqlite3.connect(dbp).execute("select secret_hash from devices where push_id=?", (cid,)).fetchall(); CHECK(csec not in json.dumps(rows), "a chosen secret is stored as a hash too")
        st, j = await call("POST", "/v1/devices", {"platform": "apns", "token": "34" * 32, "push_id": cid, "secret": csec}); CHECK(st == 200 and store.get(cid)[3] == "34" * 32, "registering the same id and secret again updates the token")
        st, _ = await call("POST", "/v1/devices", {"platform": "apns", "token": "56" * 32, "push_id": cid, "secret": "c" * 40}); CHECK(st == 409 and store.get(cid)[3] == "34" * 32, "the same id with another secret is refused and changes nothing")
        for bad in ({"push_id": "short", "secret": csec}, {"push_id": cid, "secret": "short"}, {"push_id": "a" * 40, "secret": "a" * 40}, {"push_id": "x y" * 20, "secret": csec}, {"push_id": cid}):
            st, _ = await call("POST", "/v1/devices", dict({"platform": "apns", "token": "78" * 32}, **bad)); CHECK(st == 400, "a chosen id or secret that is too short, equal, odd or half missing is refused: %s" % list(bad.keys()))

        # --- the derivation the phones and the PBX hook share (the same vectors are checked in Kotlin and Swift)
        import hashlib
        k = "pbx-push-key-0123456789abcdef"; d = lambda label, e: hashlib.sha1(f"{k}:{label}:{e}".encode()).hexdigest()
        CHECK(d("id", "7100") == "3221b074d0777cf1e8d75c107dd58845cbbea58f" and d("secret", "7100") == "ea8209b49a1e942a5d143f47379b68519614612a" and d("id", "1001") == "84d7837748758ee770cf78c2911cad49fa8f62b9", "the derivation vectors the apps check too")
        CHECK(R.chosen_ok(d("id", "7100"), d("secret", "7100")), "a derived id and secret are accepted by the relay's rules")

        # --- events: a wake-up is for a call, a message, a voicemail or a missed call; the push says which and nothing more
        st, j = await call("POST", "/v1/devices", {"platform": "fcm", "token": "fcm-ev"}); ev_id, ev_secret = j["push_id"], j["secret"]
        async def wake(pid, secret, body=None):
            async with s.post(base + f"/v1/wake/{pid}", json=body, headers={"authorization": f"Bearer {secret}"}) as r: return r.status, (await r.json())
        fcm_f.status = 200
        for ev in ("message", "voicemail", "missed", "call"):
            st, j = await wake(ev_id, ev_secret, {"event": ev}); m = json.loads(fcm_f.got[-1]["body"])["message"]["data"]
            CHECK(st == 202 and j["event"] == ev and m == {"call_id": j["call_id"], "event": ev}, "FCM carries the event (%s) and the id, nothing else" % ev)
        st, j = await wake(ev_id, ev_secret); CHECK(st == 202 and j["event"] == "call" and json.loads(fcm_f.got[-1]["body"])["message"]["data"]["event"] == "call", "a wake-up with no body is a call, as before")
        st, j = await call("POST", "/v1/devices", {"platform": "fcm", "token": "fcm-ev2"}); ev2_id, ev2_secret = j["push_id"], j["secret"]          # (a device is limited to a few wake-ups a minute)
        st, _ = await wake(ev2_id, ev2_secret, {"event": "gossip"}); CHECK(st == 400, "an unknown event is refused")
        st, _ = await wake(ev2_id, ev2_secret, {"event": "message", "from": "7101", "text": "hi"}); CHECK(st == 202 and "7101" not in fcm_f.got[-1]["body"].decode() and "hi" not in fcm_f.got[-1]["body"].decode(), "a sender or text sent along is never forwarded")
        st, j = await call("POST", "/v1/devices", {"platform": "unifiedpush", "token": f"http://127.0.0.1:{up_f.port}/up/ev"}); up_ev, up_sec = j["push_id"], j["secret"]
        up_f.status = 200; await wake(up_ev, up_sec, {"event": "voicemail"}); CHECK(json.loads(up_f.got[-1]["body"])["event"] == "voicemail", "UnifiedPush carries the event too")
        # an iPhone: a call is a VoIP push; anything else is an ordinary alert to its other token, with fixed generic words
        apns_f.status = 200; apns_f.reason = ""
        st, j = await call("POST", "/v1/devices", {"platform": "apns", "token": "aa" * 32, "alert_token": "bb" * 32}); ip_id, ip_sec = j["push_id"], j["secret"]
        n = len(apns_f.got); await wake(ip_id, ip_sec, {"event": "call"}); g = apns_f.got[-1]; h = {k.lower(): v for k, v in g["headers"].items()}
        CHECK(g["path"].endswith("aa" * 32) and h["apns-push-type"] == "voip" and h["apns-topic"].endswith(".voip"), "a call is still a VoIP push to the VoIP token")
        for ev, words in (("message", "New message"), ("voicemail", "New voicemail"), ("missed", "Missed call")):
            await wake(ip_id, ip_sec, {"event": ev}); g = apns_f.got[-1]; h = {k.lower(): v for k, v in g["headers"].items()}; b = json.loads(g["body"])
            CHECK(g["path"].endswith("bb" * 32) and h["apns-push-type"] == "alert" and h["apns-topic"] == "com.livenet.l1ne" and b["aps"]["alert"]["body"] == words and "call_id" not in b, "%s is an ordinary alert to the alert token with the words '%s' only" % (ev, words))
        st, j = await call("POST", "/v1/devices", {"platform": "apns", "token": "dd" * 32}); no_id, no_sec = j["push_id"], j["secret"]; n = len(apns_f.got)
        st, _ = await wake(no_id, no_sec, {"event": "message"}); CHECK(st == 202 and len(apns_f.got) == n, "an iPhone with no alert token gets nothing for a message (and nothing breaks)")
        st, _ = await call("PUT", f"/v1/devices/{no_id}", {"platform": "apns", "token": "dd" * 32, "alert_token": "ee" * 32}, secret=no_sec); await wake(no_id, no_sec, {"event": "missed"})
        CHECK(st == 200 and apns_f.got[-1]["path"].endswith("ee" * 32), "the alert token can be added later")
        st, _ = await call("POST", "/v1/devices", {"platform": "apns", "token": "ff" * 32, "alert_token": "not hex"}); CHECK(st == 201, "a bad alert token is ignored, not an error")

        # --- limits
        codes = [(await call("POST", f"/v1/wake/{k_id}", secret=k_secret))[0] for _ in range(8)]; CHECK(codes[:5].count(202) >= 3 and 429 in codes, "wake-ups for one device are rate limited (%s)" % codes)

        # --- update and delete
        st, j = await call("POST", "/v1/devices", {"platform": "apns", "token": "11" * 32}); u_id, u_secret = j["push_id"], j["secret"]
        st, _ = await call("PUT", f"/v1/devices/{u_id}", {"platform": "apns", "token": "22" * 32}, secret=u_secret); CHECK(st == 200, "a new token replaces the old one")
        apns_f.status = 200; await call("POST", f"/v1/wake/{u_id}", secret=u_secret); CHECK(apns_f.got[-1]["path"].endswith("22" * 32), "wake-ups go to the new token")
        st, _ = await call("PUT", f"/v1/devices/{u_id}", {"platform": "apns", "token": "33" * 32}, secret="wrong"); CHECK(st == 404, "a changed token needs the secret")
        st, _ = await call("DELETE", f"/v1/devices/{u_id}", secret="wrong"); CHECK(st == 404 and store.get(u_id) is not None, "removing a device needs the secret")
        st, _ = await call("DELETE", f"/v1/devices/{u_id}", secret=u_secret); CHECK(st == 200 and store.get(u_id) is None, "'Remove this device' deletes the record at once")
        st, _ = await call("POST", f"/v1/wake/{u_id}", secret=u_secret); CHECK(st == 404, "a removed device cannot be woken")

        # --- purge
        old = time.strftime("%Y-%m-%d", time.gmtime(time.time() - 61 * 86400)); store.db.execute("update devices set last_seen=? where push_id=?", (old, k_id))
        before = store.count(); n = store.purge(); CHECK(n == 1 and store.count() == before - 1 and store.get(k_id) is None, "a device unseen for more than 60 days is purged")

        # --- nothing written down
        import io, contextlib
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            st, j = await call("POST", "/v1/devices", {"platform": "apns", "token": "44" * 32}); w_id, w_secret = j["push_id"], j["secret"]; apns_f.status = 410
            await call("POST", f"/v1/wake/{w_id}", secret=w_secret)
        out = err.getvalue(); CHECK(out.strip() == "event: token-gone" and w_id not in out and "44" * 32 not in out and w_secret not in out, "an error logs an event type only, never an id, a token or a secret (%r)" % out.strip())
    for f in (apns_f, fcm_f, up_f, oauth_f): await f.stop()
    await runner.cleanup()

asyncio.run(main())
print("\n%d FAILED" % fails if fails else "\nALL PASSED"); sys.exit(1 if fails else 0)
