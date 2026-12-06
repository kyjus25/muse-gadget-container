#!/bin/bash
# Container entrypoint: bring up the pieces `musegadget` needs, then run it
# as the unprivileged `muse` user. Usage: entrypoint.sh [musegadget args...]
# Default (CMD ["run"]): start the service. `docker compose run --rm
# musegadget pair` runs pairing instead, in a one-off container sharing
# the same state volume.
set -e

mkdir -p /run/dbus /run/musegadget /var/lib/musegadget /var/lib/bluetooth \
         /etc/musegadget/commands.d
chown muse:muse /run/musegadget
# Recursive: files the installer/pairing drop in as root (sdk_token,
# pairing.json) must be readable by the `muse` user the service runs as.
chown -R muse:muse /var/lib/musegadget
chmod 0700 /var/lib/musegadget
export HOME=/home/muse

# System bus: BlueZ and `musegadget pair` talk over it.
# /run survives `docker compose restart` (same container), so a socket left
# behind by the previous dbus-daemon would fool the old "start only if no
# socket" check into skipping dbus-daemon entirely — bluetoothd then fails
# to connect. Always start a fresh daemon and wait for its socket.
rm -f /run/dbus/system_bus_socket /run/dbus/pid
dbus-uuidgen --ensure 2>/dev/null || true
if ! dbus-daemon --system --fork; then
    echo "warning: dbus-daemon failed to start; pairing will fail" >&2
fi
for _ in $(seq 1 20); do
    [ -S /run/dbus/system_bus_socket ] && break
    sleep 0.25
done

# Bluetooth daemon: only `musegadget pair` needs it (10-minute BLE setup
# window), but starting it now means pairing works whenever Justin runs it.
# --noplugin=battery mirrors the installer: phones are never asked to bond.
bluetoothd -n --noplugin=battery &
BT_PID=$!
sleep 2
if kill -0 "$BT_PID" 2>/dev/null; then
    echo "bluetoothd running (pid $BT_PID)"
else
    echo "warning: bluetoothd did not stay up; pairing will fail until it is fixed" >&2
fi

# The service itself. As `muse`, so Muse's commands run with exactly that
# account's permissions (no sudo). `musegadget run` with no token/pairing
# just logs "not paired" every 30s until pairing happens.
exec runuser -u muse -- /opt/musegadget/venv/bin/musegadget "$@"
