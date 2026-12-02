# Setting up the push relay and the Firebase project

This is the one-time setup for `https://push.l1ne.livenet.host`. [PUSH.md](PUSH.md) explains what the relay is for and what it may keep.

## 1. The relay on a VPS

You need a small Linux VPS (the relay uses next to nothing; 1 GB is plenty) with ports 80 and 443 reachable from the internet.

**DNS.** Make an `A` record (and `AAAA` if the server has IPv6) for `push.l1ne.livenet.host` pointing at the VPS. Note that a wildcard certificate for `*.livenet.host` does not cover this name (a wildcard covers one level):
Caddy below gets its own certificate for the exact name, so you do not need yours.

**Install Docker** on the VPS (Debian or Ubuntu):
```bash
curl -fsSL https://get.docker.com | sh
```

**Get the relay and start it:**
```bash
git clone https://github.com/Livinglive234/l1ne.git
cd l1ne/relay/deploy
cp .env.example .env            # RELAY_HOST is already right; leave the APNs and FCM lines commented for now
mkdir secrets
docker compose up -d --build
```
Caddy fetches the certificate the first time it is asked (give it a minute). Then check it from anywhere:
```bash
curl https://push.l1ne.livenet.host/v1/health
```
It answers `{"ok": true, "platforms": ["unifiedpush"]}`. UnifiedPush phones already work at this point; `apns` and `fcm` appear as you add their keys below.

**Port 80 is already in use** (`failed to bind host port 0.0.0.0:80`): the VPS already runs a web server. Find it with `sudo ss -ltnp 'sport = :80 or sport = :443'`. If you want to keep it (nginx, Apache), skip Caddy: start only the relay on the loopback address with
`docker compose -f docker-compose.yml -f docker-compose.existing-proxy.yml up -d --build relay`, add a site for `push.l1ne.livenet.host` that passes everything to `http://127.0.0.1:8080` with **`access_log off`** and
`proxy_set_header X-Forwarded-For $remote_addr;`, and get its certificate with certbot. If it is something you do not need, stop and disable it and use the normal start above.

**Certificate issued on another machine and pushed over ssh** (for example a machine that already runs certbot for the rest of your domain): the new name needs its own certificate (an existing `*.livenet.host` one does not cover `push.l1ne.livenet.host`).
1. On the certbot machine, issue it with the DNS challenge (the name points at the VPS, so the usual web check cannot reach the certbot machine), with the plugin and credentials your wildcard already uses:
   `sudo certbot certonly --dns-<provider> --dns-<provider>-credentials <file> -d push.l1ne.livenet.host`.
2. On the VPS: `apt install nginx rsync`, a user `certpush`, and the folder `/etc/ssl/l1ne-push` owned by it. On the certbot machine make a key only for this (`ssh-keygen -t ed25519 -N "" -f /root/.ssh/push_deploy`) and add its public key to
   `/home/certpush/.ssh/authorized_keys` on the VPS as `command="rrsync /etc/ssl/l1ne-push",restrict ssh-ed25519 AAAA... pelican-certs`, so that key can only copy files into that folder.
3. On the certbot machine, `/etc/letsencrypt/renewal-hooks/deploy/push-l1ne.sh` (executable) copies the two files after each renewal:
   `[ "$RENEWED_LINEAGE" = "/etc/letsencrypt/live/push.l1ne.livenet.host" ] || exit 0` then
   `rsync -L -e "ssh -i /root/.ssh/push_deploy -o BatchMode=yes" "$RENEWED_LINEAGE/fullchain.pem" "$RENEWED_LINEAGE/privkey.pem" certpush@VPS:/`. Run it once by hand for the first copy.
4. On the VPS, an nginx site for the name (`listen 443 ssl`, `ssl_certificate /etc/ssl/l1ne-push/fullchain.pem`, `ssl_certificate_key /etc/ssl/l1ne-push/privkey.pem`, **`access_log off`**,
   `proxy_pass http://127.0.0.1:8080` and `proxy_set_header X-Forwarded-For $remote_addr;`), and a systemd path unit that reloads nginx when `/etc/ssl/l1ne-push/fullchain.pem` changes (a `.path` unit with `PathChanged=` and a oneshot
   `.service` running `systemctl reload nginx`), so the restricted key never needs to run a command. Open 443 only; nothing needs port 80.

**Firewall:** allow only 22, 80 and 443 (`ufw allow 22,80,443/tcp && ufw enable`). The relay itself is not published; only Caddy is.

**Privacy:** there is no access log: the relay writes none and the Caddyfile has no `log` block. Keep it that way if you change the proxy. `docker compose logs` shows only event names ("token-gone", "push-failed").

**Backups are optional, and the project's relay keeps none.** The database holds only push ids, push tokens and secret hashes. If it is lost, phones register
again by themselves the next time L1ne starts, and with the PBX push key the ids are derived, so the PBX hook needs no change. If you do want a copy:
```bash
docker run --rm -v deploy_relay-data:/data -v "$PWD":/backup alpine tar czf /backup/relay-data.tgz -C /data .
```
(The volume is named after the folder, so `deploy_relay-data` here; `docker volume ls` shows it.)

**Updating:** `cd l1ne && git pull && cd relay/deploy && docker compose up -d --build`.

**Adding a platform's key later:** put the file in `relay/deploy/secrets/`, uncomment its lines in `.env`, then `docker compose up -d`. `curl .../v1/health` should now list it.

## 2. The Firebase project (Google phones)

1. Go to <https://console.firebase.google.com> and sign in with the Google account that should own the project (use one you will keep: it owns the push key for every Google-edition user).
2. **Add project** → name it `L1ne` → you can turn Google Analytics **off** → Create.
3. **Add an Android app** (the Android icon on the project's start page):
   - Package name: **`com.livenet.l1ne`**
   - Nickname: `L1ne`. Leave the SHA-1 box empty (push does not need it).
   - Register the app, **download `google-services.json`**, then skip the remaining steps (the SDK is already in the app). Do **not** commit this file anywhere.
4. Open `google-services.json` and note four values:

   | Value | Where in the file |
   |---|---|
   | project id | `project_info.project_id` |
   | app id | `client[0].client_info.mobilesdk_app_id` (looks like `1:123456789:android:abcdef`) |
   | api key | `client[0].api_key[0].current_key` |
   | sender id | `project_info.project_number` (digits only) |

5. **The relay's key:** Project settings (gear icon) → **Service accounts** → **Generate new private key** → Generate key. That downloads a JSON file. Copy it to the VPS as `relay/deploy/secrets/firebase-service-account.json` (for example `scp`), uncomment `L1NE_FCM_SERVICE_ACCOUNT` in `.env`, and `docker compose up -d`. Treat this file like a password: whoever has it can send pushes to your users. Delete the copy on your computer when it is on the server.
6. Check **Project settings → Cloud Messaging**: "Firebase Cloud Messaging API (V1)" must say **Enabled** (it is for new projects; if not, enable it there).
7. **Give the build the four values** as GitHub repository secrets (run on your computer, with the values from step 4; each command asks for the value):
   ```bash
   gh secret set L1NE_FCM_PROJECT_ID  -R Livinglive234/l1ne
   gh secret set L1NE_FCM_APP_ID      -R Livinglive234/l1ne
   gh secret set L1NE_FCM_API_KEY     -R Livinglive234/l1ne
   gh secret set L1NE_FCM_SENDER_ID   -R Livinglive234/l1ne
   ```
   The next release then also contains the Google edition APKs (`L1ne-<tag>-android-google-<abi>.apk`).
8. Optional, recommended: in the Google Cloud console (<https://console.cloud.google.com/apis/credentials>, same project) open the API key and restrict it to Android apps with package `com.livenet.l1ne` and your release signing key's SHA-1 (`keytool -list -v -keystore <your release keystore>`). The key is inside every APK anyway; the restriction stops others from using it.

When both parts are done, install the Google edition on a phone with Google services, choose Push in an account, and the account's status should say Registered. A wake-up through the relay then reaches it through Google. (This is the part that has not run yet: see "What is left to check" in [PUSH.md](PUSH.md).)

## 3. Apple (later)

When the paid Apple account exists, the APNs key goes in the same way as the Firebase file: see "When the Apple account exists" in [PUSH.md](PUSH.md).
