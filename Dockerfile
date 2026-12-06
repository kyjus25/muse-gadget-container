# Muse Gadget Linux SDK (musegadget) — push-message bridge, Dockerized
#
# Runs the `musegadget` service on a Raspberry Pi (or any ARM64/x86_64 Linux
# box with Bluetooth) so `musegadget send-user-msg` can push messages into
# Justin's Muse. Push-only: no voice, no audio, no mic/speaker.
#
# Design (verified against facebookincubator/muse-gadget-sdk, linux/):
# - `musegadget run` is the service: it holds the encrypted tunnel to Muse
#   and serves a Unix socket (/run/musegadget/musegadget.sock) that
#   `send-user-msg` writes JSON to. No service, no push.
# - The service runs as the unprivileged `muse` user (no sudo). Muse's
#   commands (system.run / file.read / file.write) then run with exactly
#   that account's permissions, and nothing else.
# - Bluetooth is only needed for the initial 10-minute pairing window
#   (`musegadget pair`): the phone app talks to BlueZ over D-Bus. After
#   pairing, the service just holds a network tunnel. So this image runs
#   dbus-daemon + bluetoothd inside the container (entrypoint), sharing the
#   host's adapter via --net=host + NET_ADMIN.
# - State (identity.json, pairing.json, sdk_token) lives in
#   /var/lib/musegadget, a bind-mounted volume that survives restarts.
#   The SDK token is NOT baked into the image: put it in
#   ./state/sdk_token (mode 0600) before pairing, or pass
#   MUSEGADGET_SDK_TOKEN to the pair command.

FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONUNBUFFERED=1 \
    MUSEGADGET_STATE_DIR=/var/lib/musegadget \
    MUSEGADGET_SOCKET=/run/musegadget/musegadget.sock

# Same apt set as the SDK installer's APT_PACKAGES, plus dbus (system bus),
# git (pip installs the SDK from git) and procps (debugging).
RUN apt-get update && apt-get install -y --no-install-recommends \
      bluez dbus python3 python3-venv python3-dbus python3-gi \
      python3-cryptography curl ca-certificates git procps \
    && rm -rf /var/lib/apt/lists/* \
    # Match the installer: keep the negotiated ATT MTU at 256, as the
    # ESP32 firmware does (the Muse app writes (MTU-3)-byte packets).
    && sed -i -E 's/^#?[[:space:]]*ExchangeMTU[[:space:]]*=.*/ExchangeMTU = 256/' /etc/bluetooth/main.conf \
    && (grep -q '^ExchangeMTU' /etc/bluetooth/main.conf \
        || sed -i '/^\[General\]/a ExchangeMTU = 256' /etc/bluetooth/main.conf)

# Unprivileged account the service (and Muse's commands) run as.
RUN useradd -m -s /bin/bash -u 1000 muse \
    && mkdir -p /opt/musegadget /etc/musegadget/commands.d \
    && python3 -m venv --system-site-packages /opt/musegadget/venv \
    && /opt/musegadget/venv/bin/pip install --no-cache-dir --upgrade pip \
    && /opt/musegadget/venv/bin/pip install --no-cache-dir \
         "musegadget @ git+https://github.com/facebookincubator/muse-gadget-sdk@main#subdirectory=linux" \
    && /opt/musegadget/venv/bin/musegadget --help >/dev/null

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh \
    # Passthrough helper: put `musegadget` on $PATH so the short form
    # works — `docker exec musegadget musegadget send-user-msg "…"` —
    # instead of the full /opt/musegadget/venv/bin/musegadget path.
    && ln -s /opt/musegadget/venv/bin/musegadget /usr/local/bin/musegadget

VOLUME ["/var/lib/musegadget", "/var/lib/bluetooth"]

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["run"]
