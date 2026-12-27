# Push for the apps: VMflow Push Relay

The VMflow apps from the App Store and Google Play can only be reached through Apple's (APNs) and Google's (FCM) push services, and only with the keys of whoever published the apps. A self-hosted server does not have those keys. The **VMflow Push Relay** (`https://push-vmflow.kerl-handel.de`) holds them and forwards pushes for registered servers.

- **Encrypted end to end.** This server encrypts every push for the one phone it goes to (RFC 8291, the same scheme as web push). The relay passes on ciphertext it cannot read; it only sees which device, when and how many.
- **No phone tokens on this server.** The app registers its Apple/Firebase token with the relay itself and gives this server only a relay device id plus its encryption keys.
- **Free, with limits.** New servers start with small limits that grow after two weeks without problems. Servers that abuse the relay are blocked.
- **Own keys win.** A server with its own `APNS_*` / `FCM_SERVICE_ACCOUNT_JSON` keeps sending directly for that platform; the relay is used only for the platform without keys.

Web push in the browser (VAPID) never goes through the relay.

## Setting it up

Requirements: the server's API (`SUPABASE_PUBLIC_URL`, e.g. `https://supabase.example.com`) is reachable from the internet over HTTPS, and `jq` is installed (`apt install jq`).

```bash
cd Docker
bash push-relay.sh register
```

The script shows the relay's terms, asks for a contact email (the relay operator writes there only if something is wrong) and then:

1. creates this server's signing key (Ed25519) and writes it to `.env` (`PUSH_RELAY_PRIVATE_KEY`),
2. restarts the edge functions so they know the key,
3. signs the server up; the relay immediately calls `https://<your API>/functions/v1/push-relay-challenge` to check that the key really belongs to this URL,
4. writes the server id to `.env` (`PUSH_RELAY_SERVER_ID`) and restarts the functions again.

Nothing has to be done on the phones, apart from having an app version that knows the relay (the first iOS and Android releases after this change): the apps ask the server how to register (`notification-channels` → `native`) whenever they start and switch to the relay, or back to direct, by themselves. Older app versions keep registering their token directly and get no pushes from a server without keys.

`update.sh` offers the same registration once when the server has no Apple/Firebase keys (interactive runs only). `bash update.sh --push-relay=yes` registers without questions (terms accepted, contact email from `VAPID_SUBJECT`), `--push-relay=no` turns the relay off for good and stops the question. `setup.sh` points to the command at the end, because DNS and the reverse proxy are usually not ready at that moment.

**Settings → Push for the apps** in the web app shows the current state: own keys, relay active (with today's usage and limits), pending, blocked, or not set up.

## Commands

| Command | What it does |
|---|---|
| `bash push-relay.sh register` | Sign up (see above). `--yes` skips the questions, `--email` / `--name` set the contact and display name. |
| `bash push-relay.sh status` | The relay's view: status, limits, today's usage, devices. |
| `bash push-relay.sh verify` | Repeat the ownership check, e.g. after fixing DNS or the reverse proxy. `update.sh` does this by itself while the server is pending, and so does **Check again** in the settings. |
| `bash push-relay.sh rotate` | Replace the signing key (signed with the old one). |
| `bash push-relay.sh recover` | The key in `.env` is lost (new server, restored backup without `.env`): proves the URL again with a new key. Same server id, the phones keep working. |
| `bash push-relay.sh leave` | Sign off: the relay deletes all device bindings of this server, `.env` gets `PUSH_RELAY_DISABLED=true`. |

## Settings in `Docker/.env`

| Variable | Meaning |
|---|---|
| `PUSH_RELAY_URL` | Relay address, default `https://push-vmflow.kerl-handel.de`. |
| `PUSH_RELAY_SERVER_ID` | `srv_…`, written by `register` / `recover`. |
| `PUSH_RELAY_PRIVATE_KEY` | This server's Ed25519 key (PKCS#8, base64url). Treat it like a password and keep it in your `.env` backup; without it `recover` is needed. |
| `PUSH_RELAY_DISABLED` | `true` = never use the relay and never ask. |

## Troubleshooting

- **Pending, `challenge_unreachable` / `challenge_http_…`**: the relay could not reach `https://<your API>/functions/v1/push-relay-challenge`. It has to be reachable from the internet, without VPN or IP filter, with a valid certificate. Fix it, then `bash push-relay.sh verify`.
- **Pending, `manual_approval`**: the relay operator approves new servers by hand at the moment. Nothing to do.
- **`url_taken`**: this URL is already registered with another key (e.g. the server was set up again). Run `bash push-relay.sh recover`.
- **Blocked**: the reason is shown by `status` and in the settings. Contact the relay operator.
- **Pushes over the limit** are dropped by the relay (`limited`) and logged by the edge functions (`[push-relay] … over the relay limit`).

## Logging out and switching servers

A phone only gets pushes from the server it is signed in to:

- Logging out deletes the device binding at the relay and the subscription on the server.
- After signing in to another server the app tells the relay which bindings to keep (`/v1/devices/sync`); the relay deletes the others, so the old server's pushes stop even if that server was offline during the logout.
- A binding unused for 30 days expires; a token Apple/Google report as gone is removed everywhere.
- One relay device id belongs to one user on this server: if somebody else signs in on the same phone, `register-push` moves the binding to them.

## For developers

- Database: `push_subscriptions.delivery` (`direct` | `relay`) and `relay_device_id`; relay rows have no `fcm_token`, but `p256dh`/`auth` like web push (migration `20261227000000_push_relay_subscriptions.sql`).
- `register-push`: `POST {relay_device_id, keys: {p256dh, auth}, platform, bundle_id, capabilities}`, `DELETE {relay_device_id}`.
- `_shared/push-relay.ts`: config from the environment, request signing (`VMflow-Sig server=…, ts=…, sig=…` over `METHOD\npath\nts\nsha256(body)`), batch sending; `_shared/web-push.ts` encrypts per device (`relayPlaintext`: the `PushPayload` fields as JSON, at most 2400 bytes, the body is shortened when needed).
- `push-relay-challenge` (public) signs `vmflow-push-relay-challenge\n<server_id>\n<nonce>`; `push-relay-status` (admin) backs the settings card.
- `notification-channels` GET answers `native: {ios, android: 'direct' | 'relay' | 'none', relay: {url, server_id} | null}` so the apps know how to register.
- Tests: `Docker/supabase/functions/_shared/push-relay.test.ts`.

### In the apps

Both apps do the same thing:

1. Read `native.ios` / `native.android` from `notification-channels`. `relay` → step 2, anything else → register the token directly as before (and drop an old relay binding).
2. `POST <relay>/v1/devices {server_id, platform, token, bundle_id, apns_env}` → `device_id` + `device_secret`; create a P-256 key pair and 16 random auth bytes on the phone. A new token later is `PUT /v1/devices/:id`.
3. `register-push` with `relay_device_id` and the public keys, then `POST /v1/devices/sync` keeping only this binding.
4. On logout: `register-push` DELETE, `DELETE /v1/devices/:id`, sync with an empty keep list.

Decryption is RFC 8291 (aes128gcm), the same scheme as web push. The plaintext is the JSON of the server's `PushPayload` (`title`, `subtitle`, `body`, `image`, `group`, `tag`, `data`, `type`).

- **iOS**: the relay sends a visible alert with the localized placeholder `VMF_PUSH_TITLE` / `VMF_PUSH_BODY` (`Localizable.xcstrings`) and `vmf: {v, s, c}` with `mutable-content`; the Notification Service Extension decrypts `c` and puts in the real text, `userInfo` and image. Binding and private key are in the keychain group `<team>.de.kerl-handel.app.push`, shared by app and extension (`keychain-access-groups` in both entitlements, `VMFRelayKeychainGroup` in both Info.plists). Code: `ios/Shared/RelayCrypto.swift`, `ios/Shared/RelayBindingStore.swift` (also the relay calls), `NotificationService` (app and extension). Debug builds register with `apns_env: sandbox`. Test: `ios/HostTests/RelayCrypto/run.sh` (macOS).
- **Android**: the relay sends a data-only FCM message (`vmf_v`, `vmf_s`, `vmf_c`, `vmf_group`, `vmf_channel`, `vmf_badge`); `VMflowMessagingService` decrypts it and shows it like a direct push. Code: `push/RelayCrypto.kt`, `RelayPayload.kt`, `RelayPush.kt`, `PushRepository.kt`. Test: `RelayCryptoTest.kt`.
- A push for a server the phone is not bound to (`s` differs) is never decrypted; iOS leaves the placeholder, Android shows a generic one and registers again on the next start.
- Both test vectors are the RFC 8291 example and a push encrypted by this server's `encryptPayload`, so all three sides are checked against each other.
- The relay itself (API contract, admin UI, limits) lives in a separate private repository.
