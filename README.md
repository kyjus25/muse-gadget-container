# musegadget-container

Dockerized [Meta Muse Gadget Linux SDK](https://github.com/facebookincubator/muse-gadget-sdk)
(`musegadget`), running on a Raspberry Pi as a **push-message bridge**:
`musegadget send-user-msg` pushes a message into your Muse.

Push-only. No voice, no audio, no mic/speaker.

Verified working Dec 6, 2026 on a Raspberry Pi 5 (ARM64, ~435 MB image),
musegadget 0.1.0 on Debian bookworm-slim.

## How it works

`send-user-msg` is a thin client: it writes JSON to the running service
over a Unix socket (`/run/musegadget/musegadget.sock`). The service
(`musegadget run`) holds the encrypted tunnel to Muse. So this container
runs the service as its foreground process, as the unprivileged `muse`
user (no sudo) — Muse's commands (`system.run` / `file.read` /
`file.write`) then run with exactly that account's permissions.

Bluetooth is only needed for the initial 10-minute pairing window: the
Muse phone app talks to BlueZ over D-Bus. The entrypoint therefore also
starts `dbus-daemon` and `bluetoothd` inside the container, sharing the
host's adapter via `--net=host` + `NET_ADMIN`. After pairing, the service
just holds a network tunnel to `api.muse.ai`.

## Layout

```
Dockerfile            Debian bookworm-slim + musegadget venv (/opt/musegadget/venv)
docker-compose.yml    host networking, NET_ADMIN, state + bluetooth volumes
entrypoint.sh         dbus-daemon + bluetoothd, then `musegadget run` as `muse`
state/                pairing store (identity.json, pairing.json, sdk_token)
                      — created on first run, NEVER committed
bluetooth/            BlueZ bonding state — also never committed
```

## Run it

```sh
docker compose up -d --build
docker compose logs -f
```

Until pairing, the service logs `not paired; run 'musegadget pair' to
set up` every 30 seconds. That is the expected pre-pairing state.

## Pair it

1. Get an SDK token at **gadgets.muse.ai** (Account > SDK tokens) and
   save it, mode `0600`, as `state/sdk_token` — one line, `mgst_…`.
   The service also reads `MUSEGADGET_SDK_TOKEN`, but the file keeps the
   token out of process listings.
2. Open the pairing window from the **running** container, so it reuses
   the bluetoothd that is already up:
   ```sh
   docker exec musegadget musegadget pair
   ```
   It prints the device name and opens BLE setup for 10 minutes.
   Do not use `docker compose run --rm musegadget pair` — that starts a
   second bluetoothd which fights the service's over the same adapter.
3. In the Muse app: turn on **Settings > Devices > Developer mode**,
   then **Add Device** and choose the printed name
   (`MuseGadgetXXXXXX`). When asked for Wi-Fi, pick the network shown —
   no password needed. The log shows pairing confirmed,
   `wifi_connected`, `auth_ok`, then `Paired.`
4. Restart so the service picks up the pairing:
   ```sh
   docker compose restart
   ```
   The logs should then show `Noise session established` and
   `registered with the Muse`.

If no gadget appears in Add Device, or the app says "make sure the
device you are connecting to is plugged in and nearby", one of these
is true: pairing isn't open yet (run step 2), Developer mode is off,
or the phone is out of Bluetooth range of the Pi.

## Push a message

```sh
docker exec musegadget musegadget send-user-msg "Hello from the Pi"
docker exec musegadget musegadget send-user-msg --wait 30 "Ping me back?"
```

`--wait N` holds the connection open for Muse's reply (up to 600s).
The short form works because the Dockerfile symlinks the binary into
`/usr/local/bin` (it lives at
`/opt/musegadget/venv/bin/musegadget`, which is not on `$PATH`).

### Side chats

`--session-id <id>` sends to a side chat instead of the main chat:

```sh
docker exec musegadget musegadget send-user-msg --session-id pi-alerts "disk is getting full"
```

A new id starts a new side chat; reusing the same id keeps talking in
that side chat. The id must be a UUID — Muse rejects a plain name with
`invalid session_id`.

## Gotchas

- **Token ownership.** The service runs as `muse`. A `state/sdk_token`
  written as root with mode `0600` is unreadable to it until the
  entrypoint's recursive `chown` runs at container start. Symptom:
  the service logs about running without a token, or pairing fails on
  the token. Fix: restart the container.
- **Stale D-Bus socket.** `/run` survives `docker compose restart`, and
  a leftover socket once made the entrypoint skip starting
  `dbus-daemon`, which killed bluetoothd. Fixed in `entrypoint.sh`
  (it always starts a fresh daemon and waits for its socket). If you
  ever see `bluetoothd did not stay up; pairing will fail until it is
  fixed`, recreate the container:
  `docker compose up -d --force-recreate`.
- **Pairing window is 10 minutes.** If it lapses, run `pair` again.
- **Pre-pairing, `send-user-msg` answers `Not delivered: not
  connected to the Muse`** (exit 1). That is expected until pairing
  completes.
- **The service exposes `system.run` / `file.read` / `file.write` to
  Muse on the host.** By design it runs as unprivileged `muse` with
  no sudo. Do not run it as root.
- **Log noise you can ignore:** bluetoothd rfkill/SAP/privacy lines,
  and the emSign retired-root trust-store warning. Both non-fatal.
- **Token rules (SDK Token Terms).** Personal, non-commercial use with
  your own Muse account only. Never commit the token or bake it into
  an image — `state/` is gitignored. One container counts as one
  device; a token links at most 50 devices. Rotate or revoke it at
  gadgets.muse.ai any time.
- **No support.** Meta says the SDK "may change, stop working, or be
  withdrawn at any time, with or without notice." The image builds
  from upstream `main` at build time — rebuild to pick up changes.
- Pairing has no manufacturer verification and can't prevent an active
  man-in-the-middle attack; set it up on a network you trust.
